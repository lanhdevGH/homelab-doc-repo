#!/usr/bin/env bash
# =============================================================================
# deprovision-app.sh - Xóa hoàn toàn 1 app (DB + Redis + secrets)
# =============================================================================
# Usage: sudo /srv/scripts/deprovision-app.sh <app-name> [--force]
# =============================================================================
set -euo pipefail

SECRETS_MASTER="/srv/secrets/master.env"
SECRETS_APPS_DIR="/srv/secrets/apps"
PG_CONTAINER="postgres-shared"
REDIS_CONTAINER="redis-shared"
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
[[ "$APP_NAME" =~ ^[a-z][a-z0-9_-]{0,29}$ ]] || die "Invalid app name."

PG_NAME="${APP_NAME//-/_}"
APP_SECRET_FILE="$SECRETS_APPS_DIR/${APP_NAME}.env"

if [[ "$FORCE" != "--force" ]]; then
    warn "XÓA VĨNH VIỄN cho '$APP_NAME':"
    warn "  - Postgres DB: $PG_NAME"
    warn "  - Postgres user: $PG_NAME"
    warn "  - Redis ACL user: $APP_NAME"
    warn "  - Secret file: $APP_SECRET_FILE"
    read -rp "Type '$APP_NAME' để confirm: " CONFIRM
    [[ "$CONFIRM" == "$APP_NAME" ]] || die "Aborted."
fi

set -a; source "$SECRETS_MASTER"; set +a

# Postgres - dùng -c flags riêng, KHÔNG heredoc (heredoc cần -i flag + có thể silent fail)
if docker ps --filter "name=$PG_CONTAINER" --filter "status=running" | grep -q "$PG_CONTAINER"; then
    log "Postgres cleanup..."
    docker exec -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
        psql -U "$POSTGRES_SUPERUSER" -d postgres -c \
        "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='${PG_NAME}' AND pid <> pg_backend_pid();" \
        > /dev/null 2>&1 || true
    docker exec -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
        psql -U "$POSTGRES_SUPERUSER" -d postgres -c "DROP DATABASE IF EXISTS ${PG_NAME};" || warn "DROP DB fail"
    docker exec -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
        psql -U "$POSTGRES_SUPERUSER" -d postgres -c "DROP USER IF EXISTS ${PG_NAME};" || warn "DROP USER fail"
    docker exec -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
        psql -U "$POSTGRES_SUPERUSER" -d postgres -c \
        "DELETE FROM public.app_databases WHERE app_name='${APP_NAME}';" || warn "DELETE row fail"
    log "✓ Postgres done"
fi

if docker ps --filter "name=$REDIS_CONTAINER" --filter "status=running" | grep -q "$REDIS_CONTAINER"; then
    log "Redis cleanup..."
    docker exec "$REDIS_CONTAINER" redis-cli --user admin -a "$REDIS_PASSWORD" --no-auth-warning \
        ACL DELUSER "$APP_NAME" > /dev/null 2>&1 || true
    docker exec "$REDIS_CONTAINER" redis-cli --user admin -a "$REDIS_PASSWORD" --no-auth-warning \
        ACL SAVE > /dev/null 2>&1 || true
    log "✓ Redis done"
fi

[[ -f "$APP_SECRET_FILE" ]] && rm -f "$APP_SECRET_FILE" && log "✓ Secret file deleted"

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

log "✓ Deprovisioning '$APP_NAME' complete."
