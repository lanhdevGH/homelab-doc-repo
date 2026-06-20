#!/usr/bin/env bash
# create-db.sh - Provision Postgres database + user for an app
set -euo pipefail

SECRETS_MASTER="/srv/secrets/master.env"
SECRETS_APPS_DIR="/srv/secrets/apps"
PG_CONTAINER="postgres-shared"

log()  { echo -e "\033[1;34m[CDB]\033[0m $*" >&2; }
die()  { echo -e "\033[1;31m[FAIL]\033[0m $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root."
[[ -f "$SECRETS_MASTER" ]] || die "Master secrets not found."
docker ps --filter "name=$PG_CONTAINER" --filter "status=running" | grep -q "$PG_CONTAINER" \
    || die "Postgres container not running."

APP_NAME="${1:-}"
PRINT_BW="${2:-}"
[[ -n "$APP_NAME" ]] || die "Usage: $0 <app-name> [--print-bw]"

if [[ ! "$APP_NAME" =~ ^[a-z][a-z0-9_-]{0,29}$ ]]; then
    die "Invalid app name."
fi

PG_NAME="${APP_NAME//-/_}"

set -a; source "$SECRETS_MASTER"; set +a

APP_SECRET_FILE="$SECRETS_APPS_DIR/${APP_NAME}.env"
[[ -f "$APP_SECRET_FILE" ]] && die "Secret file đã tồn tại: $APP_SECRET_FILE"

EXISTS=$(docker exec -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
    psql -U "$POSTGRES_SUPERUSER" -tAc "SELECT 1 FROM pg_database WHERE datname='$PG_NAME'")
[[ -z "$EXISTS" ]] || die "Database $PG_NAME đã tồn tại."

APP_DB_PASSWORD=$(openssl rand -base64 48 | tr -d '\n=+/' | cut -c1-32)

log "Creating Postgres user/db '$PG_NAME'..."

docker exec -i -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
    psql -U "$POSTGRES_SUPERUSER" -d postgres -v ON_ERROR_STOP=1 <<SQL
CREATE USER ${PG_NAME} WITH PASSWORD '${APP_DB_PASSWORD}';
CREATE DATABASE ${PG_NAME} OWNER ${PG_NAME};
REVOKE ALL ON DATABASE ${PG_NAME} FROM PUBLIC;
GRANT ALL PRIVILEGES ON DATABASE ${PG_NAME} TO ${PG_NAME};
INSERT INTO public.app_databases (app_name, db_name, db_user, notes)
VALUES ('${APP_NAME}', '${PG_NAME}', '${PG_NAME}', 'Auto-created');
SQL

docker exec -i -e PGPASSWORD="$POSTGRES_SUPERUSER_PASSWORD" "$PG_CONTAINER" \
    psql -U "$POSTGRES_SUPERUSER" -d "$PG_NAME" -v ON_ERROR_STOP=1 <<SQL
ALTER SCHEMA public OWNER TO ${PG_NAME};
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT ALL ON SCHEMA public TO ${PG_NAME};
CREATE EXTENSION IF NOT EXISTS pgcrypto;
SQL

mkdir -p "$SECRETS_APPS_DIR"
chmod 700 "$SECRETS_APPS_DIR"

cat > "$APP_SECRET_FILE" <<ENV
# App: ${APP_NAME}
# Generated: $(date -u +%Y-%m-%dT%H:%M:%SZ)

DB_HOST=postgres-shared
DB_PORT=5432
DB_NAME=${PG_NAME}
DB_USER=${PG_NAME}
DB_PASSWORD=${APP_DB_PASSWORD}
DATABASE_URL=postgresql://${PG_NAME}:${APP_DB_PASSWORD}@postgres-shared:5432/${PG_NAME}
ENV

chmod 600 "$APP_SECRET_FILE"
log "✓ Saved to $APP_SECRET_FILE"

cat <<INFO

  DATABASE CREATED for '$APP_NAME'
  Host:     postgres-shared
  Port:     5432
  Database: ${PG_NAME}
  User:     ${PG_NAME}
INFO

if [[ "$PRINT_BW" == "--print-bw" ]]; then
    cat <<BWJSON

  BITWARDEN ENTRY
  Name:     Postgres - ${APP_NAME}
  Username: ${PG_NAME}
  Password: ${APP_DB_PASSWORD}
BWJSON
fi
