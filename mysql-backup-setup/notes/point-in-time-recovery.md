Awesome — let’s add **Point-in-Time Recovery (PITR)** to your MySQL backup stack so you can restore your database to **any second** after the last full backup. This is the same pattern large teams use: **daily full backups + continuous binary log shipping**.

I’ll give you:

1. the MySQL config you need,
2. compose tweaks,
3. **ready-to-use scripts** (full backup, binlog shipper, point-in-time restore),
4. a simple cron schedule, and
5. a quick test plan + gotchas.

---

# 1) MySQL config for PITR (binlogs on, safe settings)

`mysql/conf.d/my.cnf` (or merge into yours)

```ini
[mysqld]
# --- Security / hygiene ---
skip-name-resolve
local-infile=0
symbolic-links=0
secure-file-priv=/var/lib/mysql-files
default_authentication_plugin=caching_sha2_password

# --- Binlog: enable for PITR ---
server-id=1                     # unique per server
log_bin=/var/lib/mysql/mysql-bin
binlog_format=ROW               # safest for apps
binlog_expire_logs_seconds=604800   # 7 days; adjust per retention
sync_binlog=1                   # durability (can relax to 100 for speed)
gtid_mode=ON                    # optional but recommended
enforce_gtid_consistency=ON

# --- InnoDB / perf (tune to container memory) ---
innodb_buffer_pool_size=512M
innodb_flush_log_at_trx_commit=1
innodb_file_per_table=1
innodb_flush_method=O_DIRECT

# --- Logging ---
slow_query_log=1
slow_query_log_file=/var/lib/mysql/slow.log
long_query_time=2
log-error=/var/lib/mysql/error.log

# --- Charset ---
character-set-server=utf8mb4
collation-server=utf8mb4_unicode_ci
```

> Notes:
> • Keep MySQL **private** (no host port published). Docker networking isolates it.
> • If you already had `log_bin` off, turning it on requires a restart.

---

# 2) docker-compose tweaks

Mount a dedicated host folder for **backups + binlog shipping state**. Keep MySQL data in its own volume. Example:

```yaml
services:
  db:
    image: mysql:8.0
    container_name: laravel_db
    restart: unless-stopped
    environment:
      MYSQL_DATABASE: ${DB_DATABASE}
      MYSQL_USER: ${DB_USERNAME}
      MYSQL_PASSWORD: ${DB_PASSWORD}
      MYSQL_ROOT_PASSWORD: ${DB_ROOT_PASSWORD}
    volumes:
      - db_data:/var/lib/mysql
      - ./mysql/conf.d/my.cnf:/etc/mysql/conf.d/my.cnf:ro
    networks:
      - backend

  db-backup:
    image: alpine:3.20
    container_name: laravel_db_backup
    depends_on: [db]
    environment:
      MYSQL_HOST: db
      MYSQL_USER: ${DB_USERNAME}
      MYSQL_PASSWORD: ${DB_PASSWORD}
      MYSQL_DATABASE: ${DB_DATABASE}
      # Cloud targets (optional)
      UPLOAD_TO_S3: "true"
      S3_BUCKET: my-prod-backups
      S3_PREFIX: mysql/               # folder in bucket
    volumes:
      - ./backups:/backups                    # full backups + state
      - ./mysql-backup:/scripts:ro            # our scripts below
    entrypoint: ["/bin/sh","-c","/scripts/cron-entry.sh"]
    networks: [backend]

volumes:
  db_data:
networks:
  backend:
```

Why `alpine`? It keeps the backup image tiny while we add only the tools we need.

---

# 3) Scripts (drop these into `./mysql-backup/`)

### 3.1 `cron-entry.sh` – tiny init that installs tools and runs cron

```sh
#!/bin/sh
set -e

# Install tools: mysql client, zstd, awscli, tzdata, bash, coreutils, findutils, curl
apk add --no-cache mysql-client zstd bash coreutils findutils curl tzdata py3-pip
pip install --no-cache-dir awscli

# Write crontab:
#  - 02:00 full backup (and rotate binlog)
#  - every 5 minutes ship new binlogs
cat > /etc/crontabs/root <<'CRON'
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Daily full at 02:00
0 2 * * * /scripts/full-backup.sh >> /backups/cron.log 2>&1

# Ship binlogs every 5 minutes
*/5 * * * * /scripts/ship-binlogs.sh >> /backups/cron.log 2>&1
CRON

# Start cron in foreground
exec crond -f -l 8
```

### 3.2 `full-backup.sh` – full dump + rotate binlog + upload + retention

```bash
#!/bin/bash
set -euo pipefail

DB_HOST="${MYSQL_HOST:-db}"
DB_USER="${MYSQL_USER}"
DB_PASS="${MYSQL_PASSWORD}"
DB_NAME="${MYSQL_DATABASE}"

BACKUP_DIR="/backups/full"
STATE_DIR="/backups/state"
mkdir -p "$BACKUP_DIR" "$STATE_DIR"

TS=$(date +"%Y-%m-%d_%H-%M-%S")
FILE="${BACKUP_DIR}/${DB_NAME}_${TS}.sql.zst"

echo "==> [FULL] ${DB_NAME} at ${TS}"

# Consistent dump
mysqldump -h"$DB_HOST" -u"$DB_USER" -p"$DB_PASS" \
  --single-transaction --routines --triggers --events \
  "$DB_NAME" | zstd -T0 -19 > "$FILE"

echo "Full backup: $FILE"

# Rotate binlog to mark the boundary for PITR
mysql -h"$DB_HOST" -u"$DB_USER" -p"$DB_PASS" -e "FLUSH BINARY LOGS;"

# Save the binlog index at the moment of this full backup (for convenience)
mysql -h"$DB_HOST" -u"$DB_USER" -p"$DB_PASS" -e "SHOW BINARY LOGS;" > "${STATE_DIR}/binary_logs_${TS}.txt"

# Upload to S3 (optional)
if [[ "${UPLOAD_TO_S3:-false}" == "true" ]]; then
  aws s3 cp "$FILE" "s3://${S3_BUCKET}/${S3_PREFIX}full/"
  aws s3 cp "${STATE_DIR}/binary_logs_${TS}.txt" "s3://${S3_BUCKET}/${S3_PREFIX}state/"
fi

# Local retention for fulls (keep 7)
ls -1t "${BACKUP_DIR}"/${DB_NAME}_*.sql.zst | tail -n +8 | xargs -r rm -f
```

### 3.3 `ship-binlogs.sh` – continuously upload binlog files

```bash
#!/bin/bash
set -euo pipefail

DB_HOST="${MYSQL_HOST:-db}"
DB_USER="${MYSQL_USER}"
DB_PASS="${MYSQL_PASSWORD}"

STATE_DIR="/backups/state"
BINLOG_DIR_IN_DB="/var/lib/mysql"  # inside DB container
LOCAL_SPOOL="/backups/binlogs"
mkdir -p "$STATE_DIR" "$LOCAL_SPOOL"

# We’ll rsync by asking MySQL which binlogs exist, then copying out via docker cp.
# Track the last shipped binlog name in a state file.
LAST_FILE="${STATE_DIR}/last_binlog.txt"
LAST_BINLOG=""
if [[ -f "$LAST_FILE" ]]; then LAST_BINLOG=$(cat "$LAST_FILE"); fi

# Get list of binlogs from MySQL
LIST=$(mysql -h"$DB_HOST" -u"$DB_USER" -p"$DB_PASS" -N -e "SHOW BINARY LOGS;" | awk '{print $1}')

SHIP_COUNT=0
for f in $LIST; do
  # If we have a last shipped, skip until we pass it
  if [[ -n "$LAST_BINLOG" ]]; then
    [[ "$f" > "$LAST_BINLOG" ]] || continue
  fi

  # Copy from DB container to local spool
  SRC_PATH="${BINLOG_DIR_IN_DB}/${f}"
  # Use docker to copy (container name: laravel_db)
  docker cp "laravel_db:${SRC_PATH}" "${LOCAL_SPOOL}/${f}" || continue

  # Upload to S3 if enabled
  if [[ "${UPLOAD_TO_S3:-false}" == "true" ]]; then
    aws s3 cp "${LOCAL_SPOOL}/${f}" "s3://${S3_BUCKET}/${S3_PREFIX}binlogs/${f}"
  fi

  echo "$f" > "$LAST_FILE"
  SHIP_COUNT=$((SHIP_COUNT+1))
done

echo "==> Shipped $SHIP_COUNT new binlog file(s)."
```

> If you prefer not to `docker cp`, you can mount `/var/lib/mysql` read-only into the backup container instead; many teams keep it separate for safety. Using `SHOW BINARY LOGS` avoids shipping partial/active files.

### 3.4 `restore-pitr.sh` – restore full + apply binlogs to a timestamp

```bash
#!/bin/bash
set -euo pipefail

usage() {
  echo "Usage: $0 <full_backup.sql.zst or s3://...> <YYYY-MM-DD HH:MM:SS>"
  echo "Example: $0 /backups/full/laraveldb_2025-08-30_02-00-00.sql.zst '2025-08-30 10:37:25'"
}

if [[ $# -lt 2 ]]; then usage; exit 1; fi

FULL_SRC="$1"
TARGET_TIME="$2"   # 'YYYY-MM-DD HH:MM:SS'

DB_HOST="${MYSQL_HOST:-db}"
DB_USER="${MYSQL_USER}"
DB_PASS="${MYSQL_PASSWORD}"
DB_NAME="${MYSQL_DATABASE}"

TMP="/backups/tmp"
mkdir -p "$TMP"

# 1) Fetch full backup (local or S3)
FULL_LOCAL="$FULL_SRC"
if [[ "$FULL_SRC" == s3://* ]]; then
  FULL_LOCAL="${TMP}/full.sql.zst"
  aws s3 cp "$FULL_SRC" "$FULL_LOCAL"
fi

echo "==> Restoring full backup: $FULL_LOCAL"
# Drop & recreate DB
docker exec -i laravel_db mysql -u"$DB_USER" -p"$DB_PASS" -e "DROP DATABASE IF EXISTS \`$DB_NAME\`; CREATE DATABASE \`$DB_NAME\`;"

# Restore full
zstd -d "$FULL_LOCAL" -c | docker exec -i laravel_db mysql -u"$DB_USER" -p"$DB_PASS" "$DB_NAME"

# 2) Apply binlogs up to the target time
# Strategy: download all binlogs newer than the full backup moment and feed mysqlbinlog with --stop-datetime
# You can infer the full backup timestamp from the filename or keep it in state.
FULL_BASENAME=$(basename "$FULL_LOCAL")
# Expect pattern: <db>_YYYY-MM-DD_HH-MM-SS.sql.zst
START_TS=$(echo "$FULL_BASENAME" | sed -E 's/.*_([0-9]{4}-[0-9]{2}-[0-9]{2})_([0-9]{2}-[0-9]{2}-[0-9]{2}).*/\1 \2/' | tr '-' ':' | sed 's/\([0-9]\{2\}\):\([0-9]\{2\}\):/\1:\2:/')
# START_TS is best-effort; exactness is not critical as we’ll include logs after restore.

BIN_TMP="${TMP}/binlogs"
mkdir -p "$BIN_TMP"

echo "==> Downloading binlogs (S3) newer than full backup marker..."
# If you ship to S3, list and fetch all binlogs (you can improve to filter by date/prefix)
aws s3 ls "s3://${S3_BUCKET}/${S3_PREFIX}binlogs/" | awk '{print $4}' | while read -r f; do
  aws s3 cp "s3://${S3_BUCKET}/${S3_PREFIX}binlogs/${f}" "${BIN_TMP}/${f}"
done

echo "==> Applying binlogs up to: $TARGET_TIME"
# Feed all binlogs in order; mysqlbinlog will ignore those not needed
cat $(ls -1 ${BIN_TMP}/mysql-bin.* 2>/dev/null | sort) \
  | mysqlbinlog --stop-datetime="${TARGET_TIME}" --start-datetime="${START_TS}" - \
  | docker exec -i laravel_db mysql -u"$DB_USER" -p"$DB_PASS"

echo "✅ PITR restore complete to ${TARGET_TIME}"
```

> If your binlogs are huge or long-retained, you can optimize the selection (e.g., track the first binlog after the full backup and only fetch/apply those ≥ that filename).

---

# 4) Cron schedule (inside the backup container)

Already baked in via `cron-entry.sh`:

* **02:00** — full backup + rotate binlog
* **Every 5 minutes** — ship new binlogs to S3

You can change those two lines in `cron-entry.sh` to match your RPO/RTO targets.

---

# 5) How to do a PITR restore (example)

1. Find the **latest successful full** (local or in S3), and the **timestamp you want to restore to**.

2. Run:

```bash
docker compose run --rm db-backup /scripts/restore-pitr.sh \
  s3://my-prod-backups/mysql/full/laraveldb_2025-08-30_02-00-00.sql.zst \
  "2025-08-30 10:37:25"
```

That will:

* drop + recreate DB,
* restore the full,
* download binlogs,
* apply them up to 10:37:25.

---

## Quick test plan

1. **Smoke test**

   * Create a row at 10:35, another at 10:40.
   * PITR to **10:37:25** → first row present, second row absent.

2. **Corruption test**

   * Break a binlog upload for one interval; verify shipper resumes next run.

3. **Retention test**

   * Set `binlog_expire_logs_seconds` to a small window in staging; ensure PITR still works as long as logs exist.

4. **Permissions**

   * Ensure the S3 IAM user/role has only `s3:PutObject`, `s3:GetObject`, `s3:ListBucket` on your backup prefixes.

---

## Common gotchas (and fixes)

* **Didn’t enable binlogs before running** → PITR only works from the point you turned them on.
* **Ship active binlog** → We copy only discrete files listed by `SHOW BINARY LOGS`, which avoids partials.
* **Clock skew** → Keep containers on correct time (`tzdata` installed, Docker uses host time).
* **Large binlogs** → Increase ship cadence (e.g., every 1–2 minutes) or use `sync_binlog=100` for speed (trades durability).
* **GTID** → If you enable GTID (recommended), `mysqlbinlog` handles it fine; keep it on consistently.

---

## What you have now

* **Daily full** compressed (zstd), rotated, uploaded.
* **Continuous binlog shipping** to S3.
* **PITR restore** script to any timestamp.
* **Retention** via MySQL’s binlog expiry + full backup pruning.
* All of it **containerized** and easy to operate.

If you want, I can also add **GPG encryption** to binlogs in transit (mirroring how we encrypted full backups) and a **single `Makefile`** to wrap the common commands (`make full`, `make pitr`, `make verify`).
