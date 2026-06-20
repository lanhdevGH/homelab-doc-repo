# Runbook: Add Database & Cache cho App Mới

> **Version:** 1.0 | **Updated:** 2026-05-25
>
> **Thời gian:** ~2 phút | **Khó:** ⭐☆☆☆☆

## Khi nào dùng

Mỗi khi deploy app mới cần persistent storage (Postgres) và/hoặc cache (Redis).

## Prerequisites

- ✅ Phase 2 done (postgres-shared, redis-shared running)
- Tên app: lowercase, alphanumeric + dash, max 30 chars (vd `my-api`, `auth-service`)

## Procedure

### Step 1: Provision Postgres database

```bash
sudo /srv/scripts/create-db.sh <app-name> --print-bw
```

Hành vi:
- Tạo Postgres user `<app-name>` với password random 32 chars
- Tạo database `<app-name>` owner = user đó
- REVOKE PUBLIC, GRANT ALL ON SCHEMA public to owner
- Enable pgcrypto extension trong DB đó
- Insert tracking row vào `public.app_databases`
- Lưu credentials vào `/srv/secrets/apps/<app-name>.env` chmod 600
- Print JSON template để paste Bitwarden

Output mẫu:
```
[CDB] Creating Postgres user 'my_api' and database 'my_api'...
[CDB] ✓ Postgres setup complete for 'my-api'
[CDB] ✓ Secrets saved: /srv/secrets/apps/my-api.env (chmod 600)

  DATABASE CREATED for 'my-api'
  Host:     postgres-shared
  Port:     5432
  Database: my_api
  User:     my_api
  Password: (xem /srv/secrets/apps/my-api.env)
```

⚠️ **Lưu ý naming:** Postgres convention dùng `_` thay vì `-`. Script tự convert `my-api` → DB/user name `my_api`.

### Step 2: Provision Redis ACL user (nếu app cần cache)

```bash
sudo /srv/scripts/create-redis-user.sh <app-name> --print-bw
```

Hành vi:
- Sinh password random
- ACL SETUSER `<app-name>` với key pattern `<app-name>:*`
- Block @dangerous commands
- ACL SAVE persist vào users.acl
- Append Redis section vào `/srv/secrets/apps/<app-name>.env` (file đã có sẵn từ Step 1)

### Step 3: Lưu credentials vào Bitwarden

Output từ `--print-bw` của 2 scripts cho ra template. Copy vào Bitwarden:

```
Type:     Login
Name:     Postgres - <app-name>
Folder:   Infrastructure / App Databases
Custom Fields (Hidden):
  DB_HOST, DB_PORT, DB_NAME, DB_USER, DATABASE_URL
```

Tương tự cho Redis (`Redis - <app-name>` entry).

### Step 4: Test connection

```bash
# Postgres
APP_PWD=$(sudo grep '^DB_PASSWORD' /srv/secrets/apps/<app-name>.env | cut -d= -f2)
docker run --rm --network data-net -e PGPASSWORD="$APP_PWD" \
    postgres:16-alpine psql -h postgres-shared -U <app-name> -d <app-name> \
    -c "SELECT current_user, current_database();"
unset APP_PWD

# Redis (nếu đã tạo)
APP_PWD=$(sudo grep '^REDIS_PASSWORD' /srv/secrets/apps/<app-name>.env | cut -d= -f2)
docker run --rm --network data-net -e PWD="$APP_PWD" redis:7-alpine sh -c '
  redis-cli -h redis-shared --user <app-name> --pass "$PWD" --no-auth-warning \
    SET <app-name>:test "hello"
  redis-cli -h redis-shared --user <app-name> --pass "$PWD" --no-auth-warning \
    GET <app-name>:test
'
unset APP_PWD
```

✅ Expected:
- Postgres: `current_user = <app-name>`, `current_database = <app-name>`
- Redis: `OK`, `hello`

### Step 5: Use trong app's docker-compose.yml

```yaml
services:
  my-api:
    image: my-api:latest
    env_file:
      - /srv/secrets/apps/my-api.env
    networks:
      - data-net      # connect Postgres + Redis
      - proxy-net     # nhận traffic từ nginx
    # ...
```

Env vars có sẵn trong container:
- `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `DB_PASSWORD`
- `DATABASE_URL` (cho framework hỗ trợ URL connection string)
- `REDIS_HOST`, `REDIS_PORT`, `REDIS_USER`, `REDIS_PASSWORD`
- `REDIS_URL`
- `REDIS_KEY_PREFIX` (vd `my-api:`, app code prepend vào mọi key)

## Isolation guarantees

Sau khi run scripts, app này:

- ✅ Chỉ thấy database của mình (Postgres `\l` chỉ list 1 DB)
- ✅ Chỉ access key Redis match `<app-name>:*`
- ❌ KHÔNG connect được DB app khác (FATAL: permission denied)
- ❌ KHÔNG set key namespace khác (NOPERM)
- ❌ KHÔNG chạy FLUSHALL/KEYS/CONFIG (@dangerous blocked)

## Verify isolation (smoke test)

```bash
APP1_PWD=$(sudo grep '^DB_PASSWORD' /srv/secrets/apps/<app1>.env | cut -d= -f2)

# App1 thử vào DB app2 - phải FAIL
docker run --rm --network data-net -e PGPASSWORD="$APP1_PWD" \
    postgres:16-alpine psql -h postgres-shared -U <app1> -d <app2> \
    -c "SELECT 1;" 2>&1 | head -3
# Expected: FATAL: permission denied

unset APP1_PWD
```

## Naming conventions

| Type | Format | Example | Notes |
|------|--------|---------|-------|
| App name | `[a-z][a-z0-9_-]{0,29}` | `my-api`, `auth-service-v2` | Dùng dash trong tên app |
| Postgres DB/user | `[a-z][a-z0-9_]{0,29}` | `my_api`, `auth_service_v2` | Auto-convert từ app name |
| Redis ACL user | Same as app name | `my-api` | Giữ dash |
| Redis key prefix | `<app-name>:` | `my-api:cache:user:42` | Auto-set trong env |

## Common questions

### App tôi không cần Redis, chỉ chạy create-db.sh được không?

Được. `create-db.sh` standalone, không phụ thuộc Redis. File `.env` chỉ có Postgres section.

### App tôi không cần Postgres, chỉ chạy create-redis-user.sh được không?

Được. Script sẽ tạo file `.env` mới chỉ với Redis section.

### Tôi đã tạo nhầm, cần xóa lại?

```bash
sudo /srv/scripts/deprovision-app.sh <app-name>
# Confirm bằng cách nhập <app-name>
```

Script này xóa: DB, user, ACL user, secret file, tracking row.

### Password generate ra có đặc biệt không?

32 ký tự từ Base64 đã lọc bỏ `+/=` và newline. Chỉ chứa `[A-Za-z0-9]`. An toàn cho:
- Connection string (không cần URL-encode)
- Env file (không cần escape)
- Docker compose
- SQL string literal

## Troubleshooting

### `create-db.sh` báo "App đã có secret file"

Đã chạy script trước đó. Hoặc xóa: `sudo /srv/scripts/deprovision-app.sh <app>` trước khi recreate.

### `create-redis-user.sh` báo "đã có REDIS_HOST"

File `.env` đã có Redis section. Để recreate chỉ Redis:
```bash
# Edit thủ công xóa section Redis trong .env, rồi rerun script
sudo nano /srv/secrets/apps/<app>.env
# Xóa các dòng REDIS_*
sudo /srv/scripts/create-redis-user.sh <app>
```

### App container connect Postgres báo FATAL "no pg_hba.conf entry"

Container không join `data-net`. Verify:

```bash
docker inspect <container> --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}'
# Phải có "data-net"
```

Fix trong docker-compose:
```yaml
networks:
  - data-net
  - proxy-net
```

## Changelog

| Version | Date | Thay đổi |
|---------|------|----------|
| 1.0 | 2026-05-25 | Initial - workflow 3 bước với create-db.sh + create-redis-user.sh |
