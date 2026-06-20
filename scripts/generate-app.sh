#!/usr/bin/env bash
# =============================================================================
# generate-app.sh - Render service templates từ app.yml (PURE generator)
# =============================================================================
# Usage: sudo /srv/scripts/generate-app.sh /srv/apps/<app>/app.yml
# KHÔNG tạo DB/Redis, KHÔNG reload nginx, KHÔNG đụng Cloudflare.
# =============================================================================
set -euo pipefail

TEMPLATES_DIR="/srv/service-templates"
APPS_DIR="/srv/apps"

log()  { echo -e "\033[1;34m[GEN]\033[0m $*" >&2; }
die()  { echo -e "\033[1;31m[FAIL]\033[0m $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root."

APP_YML="${1:-}"
[[ -n "$APP_YML" ]] || die "Usage: $0 <path-to-app.yml>"
[[ -f "$APP_YML" ]] || die "app.yml not found: $APP_YML"

# --- parse flat YAML: 'key: value', strip quotes/comment/space ---
yval() {
    sed -n "s/^${1}:[[:space:]]*//p" "$APP_YML" \
        | sed 's/[[:space:]]*#.*$//; s/^["'\'']//; s/["'\'']$//; s/[[:space:]]*$//' \
        | head -1
}

APP_NAME=$(yval name)
TYPE=$(yval type)
SUBDOMAIN=$(yval subdomain)
DOMAIN=$(yval domain)
ACCESS=$(yval access)
APP_PORT=$(yval port)
APP_MEMORY=$(yval memory)
APP_CPUS=$(yval cpus)

# --- validate ---
[[ "$APP_NAME" =~ ^[a-z][a-z0-9_-]{0,29}$ ]] || die "Invalid name: '$APP_NAME'"
[[ -n "$TYPE" ]]      || die "Missing 'type'"
[[ -n "$SUBDOMAIN" ]] || die "Missing 'subdomain'"
[[ -n "$DOMAIN" ]]    || die "Missing 'domain'"
[[ "$APP_PORT" =~ ^[0-9]+$ ]] || die "Invalid port: '$APP_PORT'"
[[ "$ACCESS" == "owner" || "$ACCESS" == "public" ]] || die "access phải owner|public, got '$ACCESS'"
[[ -n "$APP_MEMORY" ]] || die "Missing 'memory'"
[[ -n "$APP_CPUS" ]]   || die "Missing 'cpus'"

TMPL_SUBDIR="$TEMPLATES_DIR/$TYPE"
[[ -d "$TMPL_SUBDIR" ]] || die "Template type '$TYPE' không tồn tại: $TMPL_SUBDIR"

APP_OUT_DIR="$APPS_DIR/$APP_NAME"
# Idempotent guard: từ chối nếu đã có file generated
if [[ -f "$APP_OUT_DIR/docker-compose.yml" || -f "$APP_OUT_DIR/nginx.conf" ]]; then
    die "App '$APP_NAME' đã có file generated trong $APP_OUT_DIR. Xoá trước nếu muốn re-gen."
fi

mkdir -p "$APP_OUT_DIR"

# --- export đúng các biến cho envsubst (allowlist) ---
export APP_NAME APP_PORT SUBDOMAIN DOMAIN APP_MEMORY APP_CPUS TYPE
ALLOW='${APP_NAME} ${APP_PORT} ${SUBDOMAIN} ${DOMAIN} ${APP_MEMORY} ${APP_CPUS} ${TYPE}'

log "Render docker-compose.yml..."
envsubst "$ALLOW" < "$TMPL_SUBDIR/docker-compose.tmpl" > "$APP_OUT_DIR/docker-compose.yml"

log "Render nginx.conf (giữ nguyên \$host, \$remote_addr...)..."
envsubst "$ALLOW" < "$TMPL_SUBDIR/nginx.conf.tmpl" > "$APP_OUT_DIR/nginx.conf"

if [[ -f "$TMPL_SUBDIR/Jenkinsfile.tmpl" ]]; then
    log "Render Jenkinsfile..."
    envsubst "$ALLOW" < "$TMPL_SUBDIR/Jenkinsfile.tmpl" > "$APP_OUT_DIR/Jenkinsfile"
fi

# --- non-secret config .env (port + env name). Secret KHÔNG ở đây (gotcha) ---
cat > "$APP_OUT_DIR/.env.app" <<ENV
# Non-secret app config for '${APP_NAME}'. DB/Redis secrets ở /srv/secrets/apps/${APP_NAME}.env
APP_NAME=${APP_NAME}
SUBDOMAIN=${SUBDOMAIN}
DOMAIN=${DOMAIN}
ACCESS=${ACCESS}
APP_PORT=${APP_PORT}
ENV

log "✓ Generated vào $APP_OUT_DIR"
ls -la "$APP_OUT_DIR" >&2
