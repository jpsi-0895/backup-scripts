Got it — you want a **production-ready incremental backup setup** for a Laravel project (code + storage) that’s Docker-ready, efficient, and follows industry standards. Let’s break it down and make a professional solution.

---

## **1️⃣ What is Incremental Backup?**

* **Full backup**: Everything (code, configs, storage) — usually daily/weekly.
* **Incremental backup**: Only files that changed since the last backup — reduces storage and speeds up the process.
* Uses tools like `rsync`, `tar` with `--listed-incremental`, or filesystem snapshots.

---

## **2️⃣ Structure for Laravel Project**

Typical directories to backup:

```
/opt/laravel-app
├── app
├── bootstrap
├── config
├── database
├── public
├── resources
├── routes
├── storage  <-- Important for uploaded files
├── vendor   <-- optional, can be restored via composer
├── .env     <-- optional, sensitive
```

We can **exclude `vendor/`** (rebuild via composer) and **node\_modules/** (rebuild via npm/yarn).

---

## **3️⃣ Using `rsync` for Incremental Backup**

`rsync` supports incremental backups and is **fast and standard in industry**.

Example script: `incremental_backup.sh`

```bash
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
```

---

## **4️⃣ Notes / Industry Standards**

1. **Exclusions**: Skip `vendor/`, `node_modules/`, logs, cache — reduce backup size.
2. **Encryption**: Always encrypt backups if sensitive (`.env`, storage uploads).
3. **Retention**: Keep 30-90 days, remove old backups automatically.
4. **Storage**: Prefer **offsite** or cloud (S3, GCS, Backblaze B2).
5. **Automation**: Use a cron job or Docker cron container:

```cron
0 2 * * * /backups/incremental_backup.sh >> /var/log/laravel_backup.log 2>&1
```

6. **Full + Incremental Rotation**: Full backup weekly, incremental daily.
7. **Restore**: Use `tar --listed-incremental` restore sequence:

```bash
tar --restore --listed-incremental=/backups/laravel/full_backup.snar -xzf backup_incremental_2025-08-30.tar.gz -C /restore/path
```

---

## **5️⃣ Docker Integration**

* Mount `/backups` as a volume.
* Run backup script from a **lightweight container** (alpine + tar + rsync + gpg).
* Connect to project volume:

```yaml
volumes:
  - ./src:/opt/laravel-app
  - ./backups:/backups
```

* Schedule container cron or use host cron.

---

✅ **Benefits**

* Saves storage space (incremental).
* Safe and encrypted.
* Automatable.
* Compatible with Dockerized Laravel apps.
* Follows **industry standards** for security and retention.

---

If you want, I can **combine this Laravel incremental backup + MySQL backup + GPG + S3 upload** into **one fully automated, Docker-ready `backup.sh`**, so it handles **code + storage + database** professionally.

Do you want me to do that?
