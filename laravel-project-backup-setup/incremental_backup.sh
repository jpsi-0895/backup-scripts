#!/bin/bash
set -euo pipefail

# ================= Config =================
PROJECT_DIR="/opt/laravel-app"
BACKUP_DIR="/backups/laravel"
DATE=$(date +%F)
RETENTION_DAYS=30

# Optional: GPG encryption
GPG_RECIPIENT="${GPG_RECIPIENT:-}" 

# Create backup directories
mkdir -p "$BACKUP_DIR"

# Full backup if first time
FULL_BACKUP="${BACKUP_DIR}/full_backup.snar"
if [ ! -f "$FULL_BACKUP" ]; then
    echo "📦 Creating initial full backup..."
    tar --listed-incremental="$FULL_BACKUP" -czf "${BACKUP_DIR}/backup_${DATE}.tar.gz" \
        --exclude='vendor' --exclude='node_modules' "$PROJECT_DIR"
    echo "✅ Full backup completed"
else
    # Incremental backup
    echo "📦 Creating incremental backup for $DATE..."
    tar --listed-incremental="$FULL_BACKUP" -czf "${BACKUP_DIR}/backup_incremental_${DATE}.tar.gz" \
        --exclude='vendor' --exclude='node_modules' "$PROJECT_DIR"
    echo "✅ Incremental backup completed"
fi

# Optional: Encrypt incremental backups
if [ -n "$GPG_RECIPIENT" ]; then
    ENCRYPTED_FILE="${BACKUP_DIR}/backup_incremental_${DATE}.tar.gz.gpg"
    echo "🔐 Encrypting backup..."
    gpg --yes --batch --output "$ENCRYPTED_FILE" --encrypt --recipient "$GPG_RECIPIENT" "${BACKUP_DIR}/backup_incremental_${DATE}.tar.gz"
    rm -f "${BACKUP_DIR}/backup_incremental_${DATE}.tar.gz"
    echo "✅ Encrypted backup: $ENCRYPTED_FILE"
fi

# Retention cleanup
find "$BACKUP_DIR" -type f -mtime +$RETENTION_DAYS -delete
echo "🧹 Old backups older than $RETENTION_DAYS days removed."
