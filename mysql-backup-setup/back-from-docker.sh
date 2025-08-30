#!/bin/bash
set -euo pipefail

# Load .env
if [ -f .env ]; then
    source .env
fi

# === Config ===
BACKUP_DIR="/backups"
DATE=$(date +%F_%H-%M-%S)
RETENTION_DAYS=7
CONTAINER_NAME=laravel_db
DB_HOST="${MYSQL_HOST:-db}"
DB_USER="${DB_USERNAME}"
DB_PASS="${DB_PASSWORD}"
DB_NAME="${DB_DATABASE}"

# === Backup ===
mkdir -p "$BACKUP_DIR"

BACKUP_FILE="${BACKUP_DIR}/${DB_NAME}_${DATE}.sql.zst"
echo "📦 Starting backup for ${DB_NAME} at ${DATE}..."

# Recommended Approach for Dockerized MySQL:

docker exec -i "$CONTAINER_NAME" \
  mysqldump --single-transaction --routines --triggers --events --no-tablespaces \
  -u"$DB_USER" -p"$DB_PASS" "$DB_NAME" \
  | zstd -19 > "$BACKUP_FILE"

# Optional: encrypt with GPG
# gpg --symmetric --cipher-algo AES256 "$BACKUP_FILE"

echo "✅ Backup completed: $BACKUP_FILE"

# === Retention (delete old backups) ===
find "$BACKUP_DIR" -type f -mtime +$RETENTION_DAYS -delete
echo "🧹 Old backups older than $RETENTION_DAYS days removed."

# === (Optional) Push to S3 ===
# aws s3 cp "$BACKUP_FILE" s3://my-secure-bucket/db-backups/
