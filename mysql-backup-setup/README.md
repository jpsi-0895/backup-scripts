In Bash, you can **load variables from a `.env` file** using `export` or `source`. Here’s the standard way:

---

### 1️⃣ Using `export` in `.env`

Example `.env` file:

```dotenv
DB_USERNAME=laravel_user
DB_PASSWORD=secret
DB_DATABASE=laravel
GPG_RECIPIENT=backup@mydomain.com
S3_BUCKET=my-secure-bucket
CONTAINER_NAME=laravel_db
```

Then in your `.sh` script:

```bash
#!/bin/bash
set -euo pipefail

# Load environment variables from .env
if [ -f .env ]; then
    export $(grep -v '^#' .env | xargs)
fi

echo "DB User: $DB_USERNAME"
echo "DB Name: $DB_DATABASE"
```

* `grep -v '^#'` → ignore comments
* `xargs` → convert `KEY=VALUE` lines into `export KEY=VALUE`

---

### 2️⃣ Using `source` directly

If your `.env` file uses proper `VAR=VALUE` lines (no spaces around `=`):

```bash
#!/bin/bash
set -euo pipefail

# Load .env
if [ -f .env ]; then
    source .env
fi

echo "DB User: $DB_USERNAME"
```

* Simpler, but if the `.env` has quotes or special characters, make sure it’s valid Bash syntax.

---

### ✅ Best Practice

* Keep `.env` **outside the project** or **gitignored**.
* Use `source` or `export $(...)` at the **start of the script** before accessing variables.
* Combine with defaults for safety:

```bash
DB_USER="${DB_USERNAME:-root}"
DB_PASS="${DB_PASSWORD:-rootpass}"
```

#### Absolutely! Here’s a **production-ready Docker MySQL backup script** as a `.sh` file, including:

* Safe environment variables (with defaults)
* Backup from Docker container
* zstd compression
* Optional GPG encryption
* Retention
* Optional S3 upload

Save it as `backup.sh`:

```bash
#!/bin/bash
set -euo pipefail

# ================= Config =================
BACKUP_DIR="/backups"
DATE=$(date +%F_%H-%M-%S)
RETENTION_DAYS=7
CONTAINER_NAME="${CONTAINER_NAME:-laravel_db}"

# DB credentials with defaults (safe for unset env vars)
DB_USER="${DB_USERNAME:-root}"
DB_PASS="${DB_PASSWORD:-rootpass}"
DB_NAME="${DB_DATABASE:-laravel}"

# GPG encryption (optional)
GPG_RECIPIENT="${GPG_RECIPIENT:-}" # set in env to enable encryption

# Optional S3 upload
S3_BUCKET="${S3_BUCKET:-}"
S3_PREFIX="${S3_PREFIX:-mysql/}"

# Create backup directories
mkdir -p "$BACKUP_DIR"
mkdir -p "$BACKUP_DIR/encrypted"

# ================= Backup =================
BACKUP_FILE="${BACKUP_DIR}/${DB_NAME}_${DATE}.sql.zst"
echo "📦 Starting backup for ${DB_NAME} at ${DATE}..."

docker exec -i "$CONTAINER_NAME" \
  mysqldump --single-transaction --routines --triggers --events \
    -u"$DB_USER" -p"$DB_PASS" "$DB_NAME" \
  | zstd -19 > "$BACKUP_FILE"

echo "✅ Backup completed: $BACKUP_FILE"

# ================= Encrypt (Optional) =================
if [ -n "$GPG_RECIPIENT" ]; then
    ENCRYPTED_FILE="${BACKUP_DIR}/encrypted/${DB_NAME}_${DATE}.sql.zst.gpg"
    echo "🔐 Encrypting backup for recipient $GPG_RECIPIENT..."
    gpg --yes --batch --output "$ENCRYPTED_FILE" --encrypt --recipient "$GPG_RECIPIENT" "$BACKUP_FILE"
    rm -f "$BACKUP_FILE"  # remove unencrypted backup
    echo "✅ Encrypted backup: $ENCRYPTED_FILE"
fi

# ================= Retention =================
echo "🧹 Cleaning up backups older than $RETENTION_DAYS days..."
find "$BACKUP_DIR" -type f -mtime +$RETENTION_DAYS -delete
find "$BACKUP_DIR/encrypted" -type f -mtime +$RETENTION_DAYS -delete

# ================= S3 Upload (Optional) =================
if [ -n "$S3_BUCKET" ] && [ -n "$GPG_RECIPIENT" ]; then
    echo "☁️ Uploading encrypted backup to S3..."
    aws s3 cp "$ENCRYPTED_FILE" "s3://${S3_BUCKET}/${S3_PREFIX}"
    echo "✅ Upload completed."
fi

echo "🎉 Backup process finished."
```

---

### Usage

1. Make executable:

```bash
chmod +x backup.sh
```

2. Run locally or inside a backup container:

```bash
export DB_USERNAME=laravel_user
export DB_PASSWORD=secret
export DB_DATABASE=laravel
export GPG_RECIPIENT=backup@mydomain.com
export S3_BUCKET=my-secure-bucket

./backup.sh
```

3. Encrypted backups will appear in:

```
/backups/encrypted/
```
