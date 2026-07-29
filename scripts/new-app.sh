#!/usr/bin/env bash
# =============================================================================
# new-app.sh - Orchestrator: DB + Redis + compose + nginx vhost + CF checklist
# =============================================================================
# Usage: sudo /srv/scripts/new-app.sh <app> --type <type> --subdomain <sub> \
#          [--domain <d>] [--access owner|public] [--port N] \
#          [--no-db] [--no-redis] [--memory 512M] [--cpus 1.0]
# =============================================================================
set -euo pipefail

SCRIPTS_DIR="/srv/scripts"
APPS_DIR="/srv/apps"
LOGS_DIR="/srv/logs"
NGINX_CONFD="/srv/infrastructure/nginx/conf.d"
NGINX_CONTAINER="nginx"

log()  { echo -e "\033[1;34m[NEW]\033[0m $*" >&2; }
warn() { echo -e "\033[1;33m[WARN]\033[0m $*" >&2; }
die()  { echo -e "\033[1;31m[FAIL]\033[0m $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root."

# --- defaults ---
APP_NAME=""; TYPE=""; SUBDOMAIN=""; DOMAIN="lanhdev.io.vn"; ACCESS="owner"
PORT="8080"; NEED_DB="true"; NEED_REDIS="true"; MEMORY="512M"; CPUS="1.0"
APP_UID="1654"   # UID non-root chuan cua image .NET runtime (env APP_UID)

APP_NAME="${1:-}"; shift || true
[[ -n "$APP_NAME" && "$APP_NAME" != --* ]] || die "Usage: $0 <app> --type <type> --subdomain <sub> [...]"
[[ "$APP_NAME" =~ ^[a-z][a-z0-9_-]{0,29}$ ]] || die "Invalid app name."

while [[ $# -gt 0 ]]; do
    case "$1" in
        --type)      TYPE="$2"; shift 2;;
        --subdomain) SUBDOMAIN="$2"; shift 2;;
        --domain)    DOMAIN="$2"; shift 2;;
        --access)    ACCESS="$2"; shift 2;;
        --port)      PORT="$2"; shift 2;;
        --memory)    MEMORY="$2"; shift 2;;
        --cpus)      CPUS="$2"; shift 2;;
        --uid)       APP_UID="$2"; shift 2;;
        --no-db)     NEED_DB="false"; shift;;
        --no-redis)  NEED_REDIS="false"; shift;;
        *) die "Unknown arg: $1";;
    esac
done

[[ -n "$TYPE" ]]      || die "Missing --type"
[[ -n "$SUBDOMAIN" ]] || die "Missing --subdomain"
[[ -d "/srv/service-templates/$TYPE" ]] || die "Template '$TYPE' không tồn tại."
[[ "$ACCESS" == "owner" || "$ACCESS" == "public" ]] || die "--access phải owner|public"
[[ "$APP_UID" =~ ^[0-9]+$ ]] || die "--uid phải là số nguyên (UID non-root của image)"

APP_DIR="$APPS_DIR/$APP_NAME"
VHOST="$NGINX_CONFD/${APP_NAME}.conf"
SECRET_FILE="/srv/secrets/apps/${APP_NAME}.env"
APP_LOG_DIR="$LOGS_DIR/$APP_NAME"
LOG_DIR_CREATED=0

# --- pre-flight: không đè app đang tồn tại ---
[[ -e "$APP_DIR/docker-compose.yml" ]] && die "App dir đã có generated file: $APP_DIR"
[[ -e "$VHOST" ]]       && die "vhost đã tồn tại: $VHOST"
[[ -e "$SECRET_FILE" ]] && die "secret đã tồn tại: $SECRET_FILE"

# --- rollback trap ---
PROVISION_DONE=0
rollback() {
    [[ "$PROVISION_DONE" == "1" ]] && return
    warn "ROLLBACK '$APP_NAME'..."
    if [[ -e "$VHOST" ]]; then
        rm -f "$VHOST"
        docker exec "$NGINX_CONTAINER" nginx -s reload >/dev/null 2>&1 || true
        warn "  removed vhost + reloaded nginx"
    fi
    "$SCRIPTS_DIR/deprovision-app.sh" "$APP_NAME" --force >/dev/null 2>&1 || warn "  deprovision warn"
    if [[ -d "$APP_DIR" ]]; then
        rm -rf "$APP_DIR"
        warn "  removed app dir"
    fi
    if [[ "$LOG_DIR_CREATED" == "1" && -d "$APP_LOG_DIR" ]]; then
        if rmdir "$APP_LOG_DIR" 2>/dev/null; then
            warn "  removed empty log dir"
        else
            warn "  log dir không rỗng -> GIỮ LẠI: $APP_LOG_DIR"
        fi
    fi
    warn "Rollback done."
}
trap rollback ERR EXIT

mkdir -p "$APP_DIR"

# --- write app.yml ---
cat > "$APP_DIR/app.yml" <<YML
name: $APP_NAME
type: $TYPE
subdomain: $SUBDOMAIN
domain: $DOMAIN
access: $ACCESS
port: $PORT
needs_db: $NEED_DB
needs_redis: $NEED_REDIS
memory: $MEMORY
cpus: "$CPUS"
uid: $APP_UID
YML

# --- DB + Redis (secret sinh ra TRƯỚC khi generate compose) ---
[[ "$NEED_DB" == "true" ]]    && { log "create-db..."; "$SCRIPTS_DIR/create-db.sh" "$APP_NAME"; }
[[ "$NEED_REDIS" == "true" ]] && { log "create-redis..."; "$SCRIPTS_DIR/create-redis-user.sh" "$APP_NAME"; }

# --- log dir trên host (bind mount -> /app/logs trong container) ---
log "Log dir $APP_LOG_DIR (uid $APP_UID)..."
mkdir -p "$LOGS_DIR"
chown root:root "$LOGS_DIR"
chmod 755 "$LOGS_DIR"
if [[ -d "$APP_LOG_DIR" ]]; then
    warn "log dir đã tồn tại -> giữ nguyên nội dung: $APP_LOG_DIR"
else
    mkdir -p "$APP_LOG_DIR"
    LOG_DIR_CREATED=1
fi
chown "$APP_UID:$APP_UID" "$APP_LOG_DIR"
chmod 755 "$APP_LOG_DIR"

# --- render templates ---
log "generate-app..."
"$SCRIPTS_DIR/generate-app.sh" "$APP_DIR/app.yml"

# --- nginx: COPY vhost (KHÔNG symlink - gotcha 19), test, reload ---
log "Copy vhost -> $VHOST"
cp "$APP_DIR/nginx.conf" "$VHOST"

log "nginx -t..."
if ! docker exec "$NGINX_CONTAINER" nginx -t 2>&1; then
    die "nginx -t FAIL -> rollback"
fi
docker exec "$NGINX_CONTAINER" nginx -s reload
log "✓ nginx reloaded"

PROVISION_DONE=1
trap - ERR EXIT

# --- checklist Cloudflare (phương án C) ---
cat <<INFO

================================================================================
  ✓ LOCAL XONG cho '$APP_NAME'  ($SUBDOMAIN.$DOMAIN)
    app dir: $APP_DIR | vhost: $VHOST
    secret:  $SECRET_FILE
    logs:    $APP_LOG_DIR  (uid $APP_UID - verify: docker exec $APP_NAME id)
================================================================================

  CLOUDFLARE - LÀM TAY (tunnel remote-managed / token):

  1. DNS (zone $DOMAIN): thêm CNAME
       $SUBDOMAIN  ->  <TUNNEL-ID>.cfargotunnel.com   (Proxied, cam)

  2. Tunnel 'homelab-prod' -> Published application routes -> Add:
       Hostname: $SUBDOMAIN.$DOMAIN
       Service:  http://nginx:80
INFO

if [[ "$ACCESS" == "owner" ]]; then
cat <<INFO
  3. Zero Trust -> Access -> Add application (Self-hosted):
       Name:   Homelab - $APP_NAME
       Domain: $SUBDOMAIN.$DOMAIN
       Policy: Owner only (Email OTP -> thanhlanhlit@gmail.com)
INFO
else
cat <<INFO
  3. Access: KHÔNG cần (access=public). App mở công khai.
       ⚠️  Đảm bảo app tự lo auth nếu cần.
INFO
fi

cat <<INFO

  Sau khi xong CF: container app chưa chạy (chưa có image - Phase 5).
  Khi có image trên host: cd $APP_DIR && docker compose up -d
================================================================================
INFO
