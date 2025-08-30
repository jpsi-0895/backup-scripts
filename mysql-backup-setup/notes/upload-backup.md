🔥 Perfect — let’s add **cloud storage integration** (S3 / GCS) to make your MySQL backup truly **production-grade**.

We’ll extend our **backup/restore system** to:

* Upload backups to **AWS S3** or **Google Cloud Storage (GCS)**.
* Restore directly from cloud storage.
* Keep security best practices (no hardcoding keys, use IAM roles or env vars).

---

# 📦 Updated `backup.sh` (with S3/GCS upload)

```bash
#!/bin/bash
set -euo pipefail

# === Config ===
BACKUP_DIR="/backups"
DB_HOST="${MYSQL_HOST:-db}"
DB_USER="${MYSQL_USER}"
DB_PASS="${MYSQL_PASSWORD}"
DB_NAME="${MYSQL_DATABASE}"
TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")
BACKUP_FILE="$BACKUP_DIR/${DB_NAME}_${TIMESTAMP}.sql.zst"

# === Dump & compress ===
echo "📦 Dumping and compressing database $DB_NAME..."
docker exec -i laravel_db \
  mysqldump --single-transaction --quick --lock-tables=false \
    -u"$DB_USER" -p"$DB_PASS" "$DB_NAME" \
  | zstd -T0 -19 > "$BACKUP_FILE"

echo "✅ Backup saved locally: $BACKUP_FILE"

# === Upload to S3 (if enabled) ===
if [[ "${UPLOAD_TO_S3:-false}" == "true" ]]; then
  echo "☁️ Uploading to AWS S3..."
  aws s3 cp "$BACKUP_FILE" "s3://${S3_BUCKET}/mysql-backups/"
fi

# === Upload to GCS (if enabled) ===
if [[ "${UPLOAD_TO_GCS:-false}" == "true" ]]; then
  echo "☁️ Uploading to Google Cloud Storage..."
  gsutil cp "$BACKUP_FILE" "gs://${GCS_BUCKET}/mysql-backups/"
fi

# === Cleanup local backups older than 7 days ===
find "$BACKUP_DIR" -type f -mtime +7 -name "*.sql.zst" -delete
```

---

# 🔄 Updated `restore.sh` (with S3/GCS support)

```bash
#!/bin/bash
set -euo pipefail

DB_HOST="${MYSQL_HOST:-db}"
DB_USER="${MYSQL_USER}"
DB_PASS="${MYSQL_PASSWORD}"
DB_NAME="${MYSQL_DATABASE}"

if [ $# -lt 1 ]; then
  echo "Usage: $0 <backup_file.sql.zst|s3://bucket/...|gs://bucket/...>"
  exit 1
fi

BACKUP_SOURCE="$1"

# === If file is on S3, download it ===
if [[ "$BACKUP_SOURCE" == s3://* ]]; then
  TMP_FILE="/tmp/restore.sql.zst"
  echo "☁️ Downloading from AWS S3..."
  aws s3 cp "$BACKUP_SOURCE" "$TMP_FILE"
  BACKUP_SOURCE="$TMP_FILE"
fi

# === If file is on GCS, download it ===
if [[ "$BACKUP_SOURCE" == gs://* ]]; then
  TMP_FILE="/tmp/restore.sql.zst"
  echo "☁️ Downloading from Google Cloud Storage..."
  gsutil cp "$BACKUP_SOURCE" "$TMP_FILE"
  BACKUP_SOURCE="$TMP_FILE"
fi

# === Drop & recreate DB ===
echo "⚠️ Dropping and recreating database $DB_NAME..."
docker exec -i laravel_db \
  mysql -u"$DB_USER" -p"$DB_PASS" -e "DROP DATABASE IF EXISTS $DB_NAME; CREATE DATABASE $DB_NAME;"

# === Restore ===
zstd -d "$BACKUP_SOURCE" -c | docker exec -i laravel_db \
  mysql -u"$DB_USER" -p"$DB_PASS" "$DB_NAME"

echo "✅ Restore completed!"
```

---

# ⚙️ Environment Variables (`.env`)

```dotenv
# Database
MYSQL_USER=laravel
MYSQL_PASSWORD=secret
MYSQL_DATABASE=laravel_db
MYSQL_HOST=db

# Backup settings
UPLOAD_TO_S3=true
S3_BUCKET=my-prod-backups

UPLOAD_TO_GCS=false
GCS_BUCKET=my-gcs-backups
```

---

# 🛡️ Security Best Practices

✅ **Never hardcode secrets** → use `.env` or better: Docker secrets / Vault.
✅ On AWS → use **IAM role with limited S3 permissions** (no full access).
✅ On GCP → use **Service Account with Storage Object Admin role**.
✅ Encrypt at rest → you can **pipe to GPG before uploading**:

```bash
mysqldump ... | zstd -19 | gpg --encrypt -r "your-key" | aws s3 cp - s3://bucket/mysql-backups/backup.sql.zst.gpg
```

---

# 📌 Usage Examples

### Backup to S3

```bash
UPLOAD_TO_S3=true ./mysql-backup/backup.sh
```

### Restore from S3

```bash
./mysql-backup/restore.sh s3://my-prod-backups/mysql-backups/laravel_db_2025-08-29_02-00-00.sql.zst
```

---

⚡ Now you’ve got **enterprise-grade MySQL backup + restore**:

* Local + Cloud storage (S3 / GCS).
* Encrypted (optional GPG).
* Automatic retention.
* IAM/service accounts for least-privilege security.

👉 Do you also want me to extend this with **Point-in-Time Recovery (PITR) using binary logs** (like the big companies do for zero data loss)?
