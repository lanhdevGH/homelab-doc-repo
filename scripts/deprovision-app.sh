#!/usr/bin/env bash
# ==============================================================================
# deprovision-app.sh - Xóa hoàn toàn 1 app: DB + Redis user + Garage + secrets
# ==============================================================================
set -euo pipefail

SECRETS_MASTER="/srv/secrets/master.env"
SECRETS_APPS_DIR="/srv/secrets/apps"
PG_CONTAINER="postgres-shared"
REDIS_CONTAINER="redis-shared"
GARAGE_CONTAINER="garage"
APPS_DIR="/srv/apps"
NGINX_CONFD="/srv/infrastructure/nginx/conf.d"
NGINX_CONTAINER="nginx"

log()  { echo -e "\033[1;34m[DEP]\033[0m $*" >&2; }
warn() { echo -e "\033[1;33m[WARN]\033[0m $*" >&2; }
die()  { echo -e "\033[1;31m[FAIL]\033[0m $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root."

APP_NAME="${1:-}"
FORCE="${2:-}"
[[ -n "$APP_NAME" ]] || die "Usage: $0 <app-name> [--force]"

if [[ ! "$APP_NAME" =~ ^[a-z][a-z0-9_-]{0,29}$ ]]; then
    die "Invalid app name format."
fi

PG_NAME="${APP_NAME//-/_}"
APP_SECRET_FILE="$SECRETS_APPS_DIR/${APP_NAME}.env"
APP_LOG_DIR="/srv/logs/${APP_NAME}"

# Garage: tên bucket cấm dấu gạch dưới (G32) - convert _ thành -
BUCKET_NAME="${APP_NAME//_/-}"
BUCKET_PUBLIC="${BUCKET_NAME}-public"
GARAGE_KEY_NAME="${APP_NAME}-garage"

if [[ "$FORCE" != "--force" ]]; then
    warn "Sẽ XÓA VĨNH VIỄN cho app '$APP_NAME':"
    warn "  - Postgres database: $PG_NAME"
    warn "  (log dir $APP_LOG_DIR sẽ ĐƯỢC GIỮ LẠI, không xóa)"
    warn "  - Postgres user: $PG_NAME"
    warn "  - Redis ACL user: $APP_NAME"
    warn "  - Garage key: $GARAGE_KEY_NAME"
    warn "  - Garage buckets: $BUCKET_NAME, $BUCKET_PUBLIC"
    warn "  - Secret file: $APP_SECRET_FILE"
    read -rp "Type '$APP_NAME' để confirm: " CONFIRM
    [[ "$CONFIRM" == "$APP_NAME" ]] || die "Aborted."
fi

set -a; source "$SECRETS_MASTER"; set +a

# --- Postgres cleanup - dùng -c flags riêng, KHÔNG heredoc ---
if docker ps --filter "name=$PG_CONTAINER" --filter "status=running" | grep -q "$PG_CONTAINER"; then
    log "Cleaning Postgres database '$PG_NAME'..."

    # Terminate active connections trước khi DROP DATABASE
    docker exec -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
        psql -U "$POSTGRES_SUPERUSER" -d postgres -c \
        "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='${PG_NAME}' AND pid <> pg_backend_pid();" \
        > /dev/null 2>&1 || true

    # Drop database
    docker exec -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
        psql -U "$POSTGRES_SUPERUSER" -d postgres -c "DROP DATABASE IF EXISTS ${PG_NAME};" \
        || warn "DROP DATABASE failed (có thể app đã không tồn tại)"

    # Drop user
    docker exec -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
        psql -U "$POSTGRES_SUPERUSER" -d postgres -c "DROP USER IF EXISTS ${PG_NAME};" \
        || warn "DROP USER failed"

    # Delete tracking row
    docker exec -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
        psql -U "$POSTGRES_SUPERUSER" -d postgres -c \
        "DELETE FROM public.app_databases WHERE app_name='${APP_NAME}';" \
        || warn "DELETE tracking row failed"

    log "✓ Postgres cleanup done"
else
    warn "Postgres container not running, skipped."
fi

# --- Redis cleanup ---
if docker ps --filter "name=$REDIS_CONTAINER" --filter "status=running" | grep -q "$REDIS_CONTAINER"; then
    log "Removing Redis ACL user '$APP_NAME'..."
    docker exec "$REDIS_CONTAINER" redis-cli --user admin -a "$REDIS_PASSWORD" --no-auth-warning \
        ACL DELUSER "$APP_NAME" > /dev/null 2>&1 || true
    docker exec "$REDIS_CONTAINER" redis-cli --user admin -a "$REDIS_PASSWORD" --no-auth-warning \
        ACL SAVE > /dev/null 2>&1 || true
    log "✓ Redis cleanup done"
else
    warn "Redis container not running, skipped."
fi

# --- Garage cleanup (G43: binary tại /garage, không qua PATH) ---
if docker ps --filter "name=$GARAGE_CONTAINER" --filter "status=running" | grep -q "$GARAGE_CONTAINER"; then
    log "Cleaning Garage resources cho '$APP_NAME'..."

    for BUCKET in "$BUCKET_NAME" "$BUCKET_PUBLIC"; do
        BUCKET_INFO=$(docker exec "$GARAGE_CONTAINER" /garage bucket info "$BUCKET" 2>/dev/null) || BUCKET_INFO=""

        if [[ -z "$BUCKET_INFO" ]]; then
            # Bucket không tồn tại - bỏ qua, idempotent
            continue
        fi

        OBJECT_COUNT=$(echo "$BUCKET_INFO" | grep -oP 'Objects:\s*\K[0-9]+' || echo "0")

        if [[ "$OBJECT_COUNT" -gt 0 ]]; then
            warn "Bucket '$BUCKET' còn $OBJECT_COUNT object(s) - KHÔNG tự xóa data."
            warn "Tự xóa object tay rồi chạy lại nếu muốn xóa sạch bucket này:"
            warn "  docker exec $GARAGE_CONTAINER /garage bucket info $BUCKET"
            read -rp "Bỏ qua bucket '$BUCKET' và tiếp tục phần còn lại? (y/N): " SKIP_BUCKET
            if [[ "$SKIP_BUCKET" != "y" && "$SKIP_BUCKET" != "Y" ]]; then
                die "Aborted - bucket '$BUCKET' còn dữ liệu, chưa xóa gì thêm."
            fi
            continue
        fi

        docker exec "$GARAGE_CONTAINER" /garage bucket delete --yes "$BUCKET" 2>/dev/null \
            && log "  ✓ Bucket '$BUCKET' deleted" \
            || warn "  ✗ Xóa bucket '$BUCKET' fail"
    done

    docker exec "$GARAGE_CONTAINER" /garage key delete --yes "$GARAGE_KEY_NAME" > /dev/null 2>&1 \
        && log "✓ Garage key '$GARAGE_KEY_NAME' deleted" \
        || warn "Garage key '$GARAGE_KEY_NAME' không xóa được (có thể đã xóa hoặc không tồn tại)"

    log "✓ Garage cleanup done"
else
    warn "Garage container not running, skipped."
fi

# --- Delete secrets file ---
if [[ -f "$APP_SECRET_FILE" ]]; then
    rm -f "$APP_SECRET_FILE"
    log "✓ Secret file deleted: $APP_SECRET_FILE"
fi

VHOST="$NGINX_CONFD/${APP_NAME}.conf"
if [[ -e "$VHOST" ]]; then
    rm -f "$VHOST"
    if docker exec "$NGINX_CONTAINER" nginx -t >/dev/null 2>&1; then
        docker exec "$NGINX_CONTAINER" nginx -s reload >/dev/null 2>&1 || true
        log "✓ vhost removed + nginx reloaded"
    else
        warn "vhost removed nhưng nginx -t fail - check thủ công"
    fi
fi
APP_DIR="$APPS_DIR/${APP_NAME}"
if [[ -d "$APP_DIR" ]]; then
    rm -rf "$APP_DIR"
    log "✓ app dir removed: $APP_DIR"
fi

if [[ -d "$APP_LOG_DIR" ]]; then
    warn "Log dir GIỮ LẠI (không tự xóa): $APP_LOG_DIR"
    warn "  Xóa tay nếu chắc chắn: sudo rm -rf $APP_LOG_DIR"
fi

log "✓ Deprovisioning '$APP_NAME' complete."
