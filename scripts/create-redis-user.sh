#!/usr/bin/env bash
set -euo pipefail

SECRETS_MASTER="/srv/secrets/master.env"
SECRETS_APPS_DIR="/srv/secrets/apps"
REDIS_CONTAINER="redis-shared"

log()  { echo -e "\033[1;34m[CRU]\033[0m $*" >&2; }
die()  { echo -e "\033[1;31m[FAIL]\033[0m $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root."
[[ -f "$SECRETS_MASTER" ]] || die "Master secrets not found."
docker ps --filter "name=$REDIS_CONTAINER" --filter "status=running" | grep -q "$REDIS_CONTAINER" \
    || die "Redis container not running."

APP_NAME="${1:-}"
PRINT_BW="${2:-}"
[[ -n "$APP_NAME" ]] || die "Usage: $0 <app-name> [--print-bw]"

if [[ ! "$APP_NAME" =~ ^[a-z][a-z0-9_-]{0,29}$ ]]; then
    die "Invalid app name."
fi

set -a; source "$SECRETS_MASTER"; set +a
ADMIN_PWD="$REDIS_PASSWORD"

EXISTS=$(docker exec "$REDIS_CONTAINER" redis-cli --user admin -a "$ADMIN_PWD" --no-auth-warning \
    ACL GETUSER "$APP_NAME" 2>/dev/null | head -1)
[[ -z "$EXISTS" || "$EXISTS" == "(nil)" ]] || die "ACL user $APP_NAME đã tồn tại."

APP_REDIS_PWD=$(openssl rand -base64 48 | tr -d '\n=+/' | cut -c1-32)

log "Creating Redis ACL user '$APP_NAME'..."

docker exec "$REDIS_CONTAINER" redis-cli --user admin -a "$ADMIN_PWD" --no-auth-warning \
    ACL SETUSER "$APP_NAME" \
        on ">${APP_REDIS_PWD}" \
        "~${APP_NAME}:*" \
        "&${APP_NAME}:*" \
        "+@all" "-@dangerous" \
        "+ping" \
    > /dev/null

docker exec "$REDIS_CONTAINER" redis-cli --user admin -a "$ADMIN_PWD" --no-auth-warning \
    ACL SAVE > /dev/null

APP_SECRET_FILE="$SECRETS_APPS_DIR/${APP_NAME}.env"
mkdir -p "$SECRETS_APPS_DIR"
chmod 700 "$SECRETS_APPS_DIR"

if [[ -f "$APP_SECRET_FILE" ]]; then
    grep -q '^REDIS_HOST=' "$APP_SECRET_FILE" && die "$APP_SECRET_FILE đã có REDIS_HOST."
    cat >> "$APP_SECRET_FILE" <<ENV

REDIS_HOST=redis-shared
REDIS_PORT=6379
REDIS_USER=${APP_NAME}
REDIS_PASSWORD=${APP_REDIS_PWD}
REDIS_URL=redis://${APP_NAME}:${APP_REDIS_PWD}@redis-shared:6379/0
REDIS_KEY_PREFIX=${APP_NAME}:
ENV
else
    cat > "$APP_SECRET_FILE" <<ENV
# App: ${APP_NAME}
REDIS_HOST=redis-shared
REDIS_PORT=6379
REDIS_USER=${APP_NAME}
REDIS_PASSWORD=${APP_REDIS_PWD}
REDIS_URL=redis://${APP_NAME}:${APP_REDIS_PWD}@redis-shared:6379/0
REDIS_KEY_PREFIX=${APP_NAME}:
ENV
fi

chmod 600 "$APP_SECRET_FILE"
log "✓ Saved to $APP_SECRET_FILE"

unset ADMIN_PWD

cat <<INFO

  REDIS USER CREATED for '$APP_NAME'
  User:        ${APP_NAME}
  Key prefix:  ${APP_NAME}:*
INFO

if [[ "$PRINT_BW" == "--print-bw" ]]; then
    cat <<BWJSON

  BITWARDEN ENTRY
  Name:     Redis - ${APP_NAME}
  Username: ${APP_NAME}
  Password: ${APP_REDIS_PWD}
BWJSON
fi
