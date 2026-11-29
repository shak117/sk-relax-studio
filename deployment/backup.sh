#!/usr/bin/env bash
# =============================================================================
# SK RELAX BEAUTY ACADEMY & SALON — SEPARATED DATABASE & MEDIA BACKUP SCRIPT
# Prepared by: Cloud Technologies
# Target: Cron job running daily at 02:00 AM on Ubuntu VPS
# Backups:
#   1. server/data/   -> /var/backups/sk-relax/data-backups/ (JSON DBs)
#   2. public/uploads/ -> /var/backups/sk-relax/upload-backups/ (Media Flyers & Videos)
# =============================================================================

set -euo pipefail

BACKUP_ROOT="${SK_BACKUP_ROOT:-/var/backups/sk-relax}"
APP_DIR="${SK_APP_DIR:-/var/www/sk-relax-studio}"
TIMESTAMP="$(date +'%Y%m%d_%H%M%S')"

DATA_DIR="$APP_DIR/server/data"
UPLOADS_DIR="$APP_DIR/public/uploads"

DATA_BACKUP_DIR="$BACKUP_ROOT/data-backups"
UPLOADS_BACKUP_DIR="$BACKUP_ROOT/upload-backups"

DATA_ARCHIVE="$DATA_BACKUP_DIR/skrelax_data_${TIMESTAMP}.tar.gz"
UPLOADS_ARCHIVE="$UPLOADS_BACKUP_DIR/skrelax_uploads_${TIMESTAMP}.tar.gz"

# Ensure backup directories exist with restricted root-only permissions (0700)
mkdir -p "$DATA_BACKUP_DIR" "$UPLOADS_BACKUP_DIR"
chmod 700 "$BACKUP_ROOT" "$DATA_BACKUP_DIR" "$UPLOADS_BACKUP_DIR"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starting SK RELAX separated production backup..."

# -----------------------------------------------------------------------------
# 1. DATABASE BACKUP (server/data/)
# -----------------------------------------------------------------------------
if [ -d "$DATA_DIR" ]; then
    TMP_DATA="${DATA_BACKUP_DIR}/tmp_data_$$.tar.gz"
    tar -czf "$TMP_DATA" -C "$APP_DIR" server/data
    
    # Verify archive integrity
    if tar -tzf "$TMP_DATA" >/dev/null 2>&1; then
        mv -f "$TMP_DATA" "$DATA_ARCHIVE"
        DATA_SIZE=$(du -sh "$DATA_ARCHIVE" | cut -f1)
        echo "[SUCCESS] Database backup verified: $DATA_ARCHIVE ($DATA_SIZE)"
    else
        echo "[ERROR] Database archive integrity check failed!" >&2
        rm -f "$TMP_DATA"
        exit 1
    fi
else
    echo "[WARNING] Database directory $DATA_DIR does not exist. Skipping database backup."
fi

# -----------------------------------------------------------------------------
# 2. MEDIA UPLOADS BACKUP (public/uploads/)
# -----------------------------------------------------------------------------
if [ -d "$UPLOADS_DIR" ]; then
    TMP_UPLOADS="${UPLOADS_BACKUP_DIR}/tmp_uploads_$$.tar.gz"
    tar -czf "$TMP_UPLOADS" -C "$APP_DIR" public/uploads
    
    # Verify archive integrity
    if tar -tzf "$TMP_UPLOADS" >/dev/null 2>&1; then
        mv -f "$TMP_UPLOADS" "$UPLOADS_ARCHIVE"
        UPLOADS_SIZE=$(du -sh "$UPLOADS_ARCHIVE" | cut -f1)
        echo "[SUCCESS] Media uploads backup verified: $UPLOADS_ARCHIVE ($UPLOADS_SIZE)"
    else
        echo "[ERROR] Media uploads archive integrity check failed!" >&2
        rm -f "$TMP_UPLOADS"
        exit 1
    fi
else
    echo "[WARNING] Uploads directory $UPLOADS_DIR does not exist. Skipping uploads backup."
fi

# -----------------------------------------------------------------------------
# 3. RETENTION POLICY: Keep 30 days of DB backups, 14 days of uploads
# -----------------------------------------------------------------------------
find "$DATA_BACKUP_DIR" -name "skrelax_data_*.tar.gz" -type f -mtime +30 -delete 2>/dev/null || true
find "$UPLOADS_BACKUP_DIR" -name "skrelax_uploads_*.tar.gz" -type f -mtime +14 -delete 2>/dev/null || true

echo "[$(date '+%Y-%m-%d %H:%M:%S')] Separated backup and retention rotation completed."
