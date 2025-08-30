#!/bin/bash
set -euo pipefail

# === Config ===
BACKUP_DIR="/backups"
DB_HOST="${MYSQL_HOST:-db}"
DB_USER="${MYSQL_USER}"
DB_PASS="${MYSQL_PASSWORD}"
DB_NAME="${MYSQL_DATABASE}"

# === Input ===
if [ $# -lt 1 ]; then
  echo "Usage: $0 <backup_file.sql.zst|.gpg|.sql.gz|.sql>"
  exit 1
fi

BACKUP_FILE="$1"

if [ ! -f "$BACKUP_FILE" ]; then
  echo "❌ Backup file not found: $BACKUP_FILE"
  exit 1
fi

echo "🔄 Restoring $BACKUP_FILE into $DB_NAME..."

# === Drop & recreate DB (optional safety step) ===
echo "⚠️ Dropping and recreating database $DB_NAME..."
docker exec -i laravel_db \
  mysql -u"$DB_USER" -p"$DB_PASS" -e "DROP DATABASE IF EXISTS $DB_NAME; CREATE DATABASE $DB_NAME;"

# === Decompress & Restore ===
case "$BACKUP_FILE" in
  *.sql.zst)
    zstd -d "$BACKUP_FILE" -c | docker exec -i laravel_db \
      mysql -u"$DB_USER" -p"$DB_PASS" "$DB_NAME"
    ;;
  *.sql.gz)
    gunzip -c "$BACKUP_FILE" | docker exec -i laravel_db \
      mysql -u"$DB_USER" -p"$DB_PASS" "$DB_NAME"
    ;;
  *.sql.gpg)
    gpg -d "$BACKUP_FILE" | docker exec -i laravel_db \
      mysql -u"$DB_USER" -p"$DB_PASS" "$DB_NAME"
    ;;
  *.sql)
    docker exec -i laravel_db \
      mysql -u"$DB_USER" -p"$DB_PASS" "$DB_NAME" < "$BACKUP_FILE"
    ;;
  *)
    echo "❌ Unsupported file format: $BACKUP_FILE"
    exit 1
    ;;
esac

echo "✅ Restore completed successfully!"
