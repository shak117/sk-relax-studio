#!/usr/bin/env bash
# =============================================================================
# SK RELAX BEAUTY ACADEMY & SALON — PRODUCTION DEPLOYMENT HELPER SCRIPT
# Path: /usr/local/bin/skrelax-deploy.sh
# Ownership: root:root | Permissions: 750
# Managed by: Cloud Technologies
# Target: Hostinger VPS (Ubuntu 26.04 / 24.04 LTS)
# 
# Purpose:
# Narrowly-scoped root-owned helper script that safely handles:
# 1. Atomic pre-deployment snapshots of application code before rsync
# 2. Granular permission enforcement without broad recursive chown/chmod
# 3. Production runtime dependency updates (npm ci --omit=dev)
# 4. Safe root PM2 reload of sk-relax-api only
# 5. Deterministic rollback with failed-artifact cleanup and re-verification
#
# Parameterization:
# Can be reused across Cloud Technologies client apps by overriding environment variables.
#
# Usage (Strictly 3 Modes):
#   sudo /usr/local/bin/skrelax-deploy.sh --pre-backup  # Snapshot live code before rsync
#   sudo /usr/local/bin/skrelax-deploy.sh               # Apply deploy, reload PM2, verify
#   sudo /usr/local/bin/skrelax-deploy.sh --rollback    # Manual rollback to snapshot
# =============================================================================

set -euo pipefail

# -----------------------------------------------------------------------------
# CONFIGURATION & PARAMETERIZATION (Supports multi-client overrides)
# -----------------------------------------------------------------------------
APP_DIR="${SK_APP_DIR:-/var/www/sk-relax-studio}"
BACKUP_ROOT="${SK_BACKUP_ROOT:-/var/backups/sk-relax}"
SNAPSHOT_DIR="${BACKUP_ROOT}/deploy-snapshots"
PM2_APP_NAME="${SK_PM2_APP:-sk-relax-api}"
ECOSYSTEM_FILE="${SK_ECOSYSTEM_FILE:-$APP_DIR/ecosystem.config.cjs}"
PORT="${PORT:-3000}"
DEPLOY_USER="${SK_DEPLOY_USER:-deploy}"
WEB_GROUP="${SK_WEB_GROUP:-www-data}"
MAX_SNAPSHOTS="${SK_MAX_SNAPSHOTS:-5}"

TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
ROLLBACK_ARCHIVE="${SNAPSHOT_DIR}/rollback_release.tar.gz"
HISTORY_ARCHIVE="${SNAPSHOT_DIR}/pre_deploy_${TIMESTAMP}.tar.gz"
HEALTH_URL="http://127.0.0.1:${PORT}/api/health"

# -----------------------------------------------------------------------------
# ROOT EXECUTION ENFORCEMENT
# -----------------------------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
  echo "::error::[DeployHelper] This script must be executed as root (via sudo)." >&2
  exit 1
fi

# -----------------------------------------------------------------------------
# PREREQUISITE UTILITIES & PM2 EXECUTABLE VERIFICATION
# -----------------------------------------------------------------------------
for util in tar curl node npm; do
  if ! command -v "$util" >/dev/null 2>&1; then
    echo "::error::[DeployHelper] Required system utility '$util' is not installed or not in PATH." >&2
    exit 1
  fi
done

# Locate PM2 executable across standard VPS installation paths
PM2_BIN=""
for candidate in /usr/local/bin/pm2 /usr/bin/pm2 $(command -v pm2 2>/dev/null); do
  if [ -n "$candidate" ] && [ -x "$candidate" ]; then
    PM2_BIN="$candidate"
    break
  fi
done

if [ -z "$PM2_BIN" ]; then
  echo "::error::[DeployHelper] PM2 executable not found in /usr/local/bin/pm2, /usr/bin/pm2, or system PATH." >&2
  exit 1
fi

# -----------------------------------------------------------------------------
# APPLICATION DIRECTORY VERIFICATION
# -----------------------------------------------------------------------------
if [ ! -d "$APP_DIR" ]; then
  echo "::error::[DeployHelper] Application directory '$APP_DIR' does not exist." >&2
  exit 1
fi

# Ensure snapshot directory exists with restricted access (0700)
mkdir -p "$SNAPSHOT_DIR"
chmod 700 "$BACKUP_ROOT" "$SNAPSHOT_DIR"

# -----------------------------------------------------------------------------
# HELPER FUNCTION: CLEAN DETERMINISTIC ROLLBACK EXTRACTION
# -----------------------------------------------------------------------------
perform_deterministic_rollback() {
  echo ">>> [DeployHelper] Performing clean deterministic code rollback..."

  if [ ! -f "$ROLLBACK_ARCHIVE" ]; then
    echo "::error::[DeployHelper] Rollback archive '$ROLLBACK_ARCHIVE' does not exist." >&2
    return 1
  fi

  # Verify archive integrity before touching live files
  if ! tar -tzf "$ROLLBACK_ARCHIVE" >/dev/null 2>&1; then
    echo "::error::[DeployHelper] Rollback archive is corrupt or invalid! Cannot extract." >&2
    return 1
  fi

  # Clean removal of failed-release code artifacts to prevent orphan files
  # NEVER touch server/data/, public/uploads/, or static public media directories
  rm -rf "$APP_DIR/dist" "$APP_DIR/scripts" "$APP_DIR/public/api"
  if [ -d "$APP_DIR/server" ]; then
    find "$APP_DIR/server" -mindepth 1 -maxdepth 1 ! -name data -exec rm -rf {} +
  fi
  rm -f "$APP_DIR/package.json" "$APP_DIR/package-lock.json" "$APP_DIR/ecosystem.config.cjs"

  # Extract the verified previous snapshot
  tar -xzf "$ROLLBACK_ARCHIVE" -C "$APP_DIR"

  # Re-enforce granular permissions
  chown "$DEPLOY_USER:$WEB_GROUP" "$APP_DIR" 2>/dev/null || true
  for code_dir in dist scripts src api deployment audit-report scratch .github; do
    if [ -e "$APP_DIR/$code_dir" ]; then
      chown -R "$DEPLOY_USER:$WEB_GROUP" "$APP_DIR/$code_dir" 2>/dev/null || true
    fi
  done
  find "$APP_DIR" -maxdepth 1 -type f ! -name '.env*' -exec chown "$DEPLOY_USER:$WEB_GROUP" {} + 2>/dev/null || true
  find "$APP_DIR/server" -path "$APP_DIR/server/data" -prune -o -exec chown "$DEPLOY_USER:$WEB_GROUP" {} + 2>/dev/null || true
  if [ -d "$APP_DIR/public" ]; then
    chown "$DEPLOY_USER:$WEB_GROUP" "$APP_DIR/public" 2>/dev/null || true
    find "$APP_DIR/public" -path "$APP_DIR/public/uploads" -prune -o -exec chown "$DEPLOY_USER:$WEB_GROUP" {} + 2>/dev/null || true
  fi

  # Reload PM2 under root
  export PM2_HOME="/root/.pm2"
  "$PM2_BIN" reload "$ECOSYSTEM_FILE" --only "$PM2_APP_NAME" --update-env || "$PM2_BIN" reload "$PM2_APP_NAME"

  # Re-verify health after rollback
  sleep 4
  local rollback_health
  rollback_health="$(curl -s -o /dev/null -w "%{http_code}" "$HEALTH_URL" || echo "000")"
  if [ "$rollback_health" -eq 200 ]; then
    echo ">>> [DeployHelper] Rollback completed and application confirmed healthy (HTTP 200)."
    "$PM2_BIN" save
    return 0
  else
    echo "::error::[DeployHelper] CRITICAL: Post-rollback health check failed (HTTP $rollback_health)!" >&2
    return 1
  fi
}

# -----------------------------------------------------------------------------
# STRICT ARGUMENT VALIDATION (Only 3 permitted modes)
# -----------------------------------------------------------------------------
if [ "$#" -gt 1 ]; then
  echo "::error::[DeployHelper] Invalid argument count. Permitted usage: $0 [--pre-backup | --rollback]" >&2
  exit 1
fi

ACTION="${1:-deploy}"

case "$ACTION" in
  # ===========================================================================
  # MODE 1: PRE-BACKUP (Atomic Snapshot Before Code Synchronization)
  # ===========================================================================
  --pre-backup)
    echo ">>> [DeployHelper] Capturing atomic snapshot of currently running application code..."
    cd "$APP_DIR"

    if [ -d "dist" ] || [ -d "server" ]; then
      TMP_ARCHIVE="${SNAPSHOT_DIR}/tmp_snapshot_$$.tar.gz"

      # Snapshot ONLY application code, pre-built dist, and configuration.
      # Exclude data, uploads, node_modules, and logs.
      ARCHIVE_ITEMS=(dist server scripts package.json package-lock.json ecosystem.config.cjs)
      for extra in public/api public/robots.txt public/sitemap.xml; do
        if [ -e "$extra" ]; then
          ARCHIVE_ITEMS+=("$extra")
        fi
      done
      tar -czf "$TMP_ARCHIVE" \
        --exclude='server/data' \
        --exclude='public/uploads' \
        --exclude='node_modules' \
        --exclude='.env*' \
        --exclude='logs' \
        "${ARCHIVE_ITEMS[@]}"

      # Verify archive integrity before declaring success
      if ! tar -tzf "$TMP_ARCHIVE" >/dev/null 2>&1; then
        echo "::error::[DeployHelper] Backup archive integrity verification failed! Discarding temporary archive." >&2
        rm -f "$TMP_ARCHIVE"
        exit 1
      fi

      # Atomic rename: move verified archive into permanent and rollback slots
      chmod 600 "$TMP_ARCHIVE"
      mv -f "$TMP_ARCHIVE" "$HISTORY_ARCHIVE"
      cp -f "$HISTORY_ARCHIVE" "$ROLLBACK_ARCHIVE"
      chmod 600 "$HISTORY_ARCHIVE" "$ROLLBACK_ARCHIVE"

      # Prune older snapshots beyond retention limit
      ls -t "${SNAPSHOT_DIR}"/pre_deploy_*.tar.gz 2>/dev/null | tail -n +$((MAX_SNAPSHOTS + 1)) | xargs -r rm -f
      echo ">>> [DeployHelper] Verified application code snapshot saved to: $ROLLBACK_ARCHIVE"
    else
      echo ">>> [DeployHelper] Initial deployment detected; skipping code snapshot."
    fi
    exit 0
    ;;

  # ===========================================================================
  # MODE 2: ROLLBACK (Manual Verified Code Restoration)
  # ===========================================================================
  --rollback)
    if perform_deterministic_rollback; then
      exit 0
    else
      exit 1
    fi
    ;;

  # ===========================================================================
  # MODE 3: STANDARD DEPLOYMENT (Post-Rsync Application Update)
  # ===========================================================================
  deploy)
    cd "$APP_DIR"

    echo ">>> [1/4] Enforcing granular security permissions..."
    # 1. Base directory and application code owned by deploy:www-data
    chown "$DEPLOY_USER:$WEB_GROUP" "$APP_DIR"
    for code_dir in dist scripts src api deployment audit-report scratch .github; do
      if [ -e "$APP_DIR/$code_dir" ]; then
        chown -R "$DEPLOY_USER:$WEB_GROUP" "$APP_DIR/$code_dir"
      fi
    done
    find "$APP_DIR" -maxdepth 1 -type f ! -name '.env*' -exec chown "$DEPLOY_USER:$WEB_GROUP" {} +

    # 2. Server and public code owned by deploy:www-data, strictly preserving server/data and public/uploads
    find "$APP_DIR/server" -path "$APP_DIR/server/data" -prune -o -exec chown "$DEPLOY_USER:$WEB_GROUP" {} +
    if [ -d "$APP_DIR/public" ]; then
      chown "$DEPLOY_USER:$WEB_GROUP" "$APP_DIR/public"
      find "$APP_DIR/public" -path "$APP_DIR/public/uploads" -prune -o -exec chown "$DEPLOY_USER:$WEB_GROUP" {} +
    fi

    # Set standard directory and file permissions on application code
    for perm_dir in dist scripts; do
      if [ -d "$APP_DIR/$perm_dir" ]; then
        find "$APP_DIR/$perm_dir" -type d -exec chmod 755 {} +
        find "$APP_DIR/$perm_dir" -type f -exec chmod 644 {} +
      fi
    done

    # 3. Customer database and uploaded media: strict ownership & permissions (750 dirs, 640 files)
    if [ -d "$APP_DIR/server/data" ]; then
      chown -R "root:$WEB_GROUP" "$APP_DIR/server/data"
      find "$APP_DIR/server/data" -type d -exec chmod 750 {} +
      find "$APP_DIR/server/data" -type f -exec chmod 640 {} +
    fi

    if [ -d "$APP_DIR/public/uploads" ]; then
      chown -R "root:$WEB_GROUP" "$APP_DIR/public/uploads"
      find "$APP_DIR/public/uploads" -type d -exec chmod 750 {} +
      find "$APP_DIR/public/uploads" -type f -exec chmod 640 {} +
    fi

    # 4. Secure environment files (readable strictly by root)
    find "$APP_DIR" -maxdepth 1 -type f -name '.env*' ! -name '.env.example' -exec chown root:root {} + -exec chmod 600 {} +

    echo ">>> [2/4] Synchronizing production runtime dependencies..."
    # Backend runtime uses pure Node built-ins; npm ci --omit=dev installs minimal production packages
    npm ci --omit=dev --no-audit --no-fund

    echo ">>> [3/4] Reloading root PM2 process: $PM2_APP_NAME..."
    export PM2_HOME="/root/.pm2"

    if "$PM2_BIN" describe "$PM2_APP_NAME" > /dev/null 2>&1; then
      echo ">>> Reloading existing $PM2_APP_NAME with updated environment..."
      "$PM2_BIN" reload "$ECOSYSTEM_FILE" --only "$PM2_APP_NAME" --update-env
    else
      echo ">>> Starting $PM2_APP_NAME from $ECOSYSTEM_FILE..."
      "$PM2_BIN" start "$ECOSYSTEM_FILE"
    fi

    echo ">>> [4/4] Running automated internal health verification on $HEALTH_URL..."
    sleep 4
    HEALTH_CODE="$(curl -s -o /dev/null -w "%{http_code}" "$HEALTH_URL" || echo "000")"

    if [ "$HEALTH_CODE" -ne 200 ]; then
      echo "::error::[DeployHelper] Internal health check failed with HTTP $HEALTH_CODE!" >&2
      echo ">>> [DeployHelper] Triggering automated deterministic rollback..."

      if perform_deterministic_rollback; then
        echo ">>> [DeployHelper] Clean rollback completed successfully." >&2
      else
        echo "::error::[DeployHelper] CRITICAL: Automated rollback failed!" >&2
      fi

      echo "=== RECENT PM2 ERROR LOGS ===" >&2
      "$PM2_BIN" logs "$PM2_APP_NAME" --lines 25 --nostream || true
      exit 1
    fi

    echo ">>> [DeployHelper] Saving PM2 process state..."
    "$PM2_BIN" save

    echo ">>> [DeployHelper] $PM2_APP_NAME deployment succeeded and verified healthy (HTTP 200)."
    exit 0
    ;;

  # ===========================================================================
  # UNKNOWN ARGUMENT (Strict Failure)
  # ===========================================================================
  *)
    echo "::error::[DeployHelper] Unknown argument '$ACTION'. Permitted usage: $0 [--pre-backup | --rollback]" >&2
    exit 1
    ;;
esac
