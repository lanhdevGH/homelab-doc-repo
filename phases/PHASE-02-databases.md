# PHASE 02 - Shared Databases

> **Version:** 1.0 | **Updated:** 2026-05-25 | **Status:** ✅ Completed
>
> **Thời gian thực tế:** ~120 phút (bao gồm debug + rotation) | **Khó:** ⭐⭐⭐⭐☆

## 1. Mục tiêu

Build "data tier" cho homelab: 1 Postgres + 1 Redis container shared cho mọi app, nhưng **isolation logic** - mỗi app chỉ access được data của riêng mình.

Cuối Phase 2 có thể:
- App mới chạy 1 lệnh `create-db.sh <app>` là có DB Postgres + user riêng
- App mới chạy 1 lệnh `create-redis-user.sh <app>` là có ACL user Redis với key namespace
- App1 KHÔNG đọc được DB/key của app2 (Postgres permission + Redis ACL)
- 1 lệnh `deprovision-app.sh <app>` cleanup hoàn toàn
- Rotation master password an toàn (runbook riêng)

## 2. Prerequisites

- ✅ Phase 0 done (foundation, secrets, networks)
- ✅ Phase 1 done (cloudflared, nginx) - optional cho data tier nhưng cần cho stack hoàn chỉnh

## 3. Kiến trúc

```mermaid
flowchart TB
    subgraph data_net["data-net (172.20.2.0/24)"]
        APP1[app1 container]
        APP2[app2 container]
        APP3[app3 container]

        subgraph PG["postgres-shared container (4GB)"]
            DB1[(db: app1<br/>user: app1)]
            DB2[(db: app2<br/>user: app2)]
            DB3[(db: app3<br/>user: app3)]
            META[(public.app_databases<br/>tracking - admin only)]
        end

        subgraph RD["redis-shared container (512MB)"]
            U_ADMIN[user: admin<br/>~* +@all]
            U_DEFAULT[user: default<br/>OFF]
            ACL1[user: app1<br/>~app1:* +@all -@dangerous]
            ACL2[user: app2<br/>~app2:* +@all -@dangerous]
        end
    end

    APP1 -.->|user=app1<br/>scram-sha-256| DB1
    APP2 -.->|user=app2| DB2
    APP3 -.->|user=app3| DB3

    APP1 -.->|ACL app1<br/>key=app1:*| ACL1
    APP2 -.->|ACL app2| ACL2

    style PG fill:#dbeafe,stroke:#3b82f6
    style RD fill:#fee2e2,stroke:#ef4444
    style META fill:#fef3c7,stroke:#f59e0b
```

**Nguyên tắc isolation:**

| Layer | Mechanism |
|-------|-----------|
| **Network** | Postgres/Redis chỉ listen trong `data-net`. App KHÔNG cùng network → không thể connect |
| **Postgres pg_hba** | Chỉ accept connection từ subnet `data-net` |
| **Postgres user/DB** | Mỗi app có user + database riêng, owner = user đó |
| **Postgres PUBLIC** | REVOKE CONNECT khỏi `postgres`, `template1` → user app không peek vào system DB |
| **Redis ACL** | User chỉ access key match `<app>:*` pattern + channel `<app>:*` |
| **Redis @dangerous** | User KHÔNG được FLUSHALL, KEYS, CONFIG, DEBUG, SHUTDOWN |

## 4. Step-by-step

### 4A. Deploy Postgres

#### File 1: `/srv/databases/postgres/docker-compose.yml`

```yaml
services:
  postgres-shared:
    image: postgres:16-alpine
    container_name: postgres-shared
    restart: unless-stopped
    environment:
      POSTGRES_USER: ${POSTGRES_SUPERUSER}
      POSTGRES_PASSWORD: ${POSTGRES_SUPERUSER_PASSWORD}
      POSTGRES_DB: postgres
      POSTGRES_INITDB_ARGS: "--data-checksums --encoding=UTF-8 --locale=C.UTF-8"
      PGDATA: /var/lib/postgresql/data/pgdata
      TZ: Asia/Ho_Chi_Minh
    volumes:
      - ./data:/var/lib/postgresql/data
      - ./init:/docker-entrypoint-initdb.d:ro
      - ./postgresql.conf:/etc/postgresql/postgresql.conf:ro
      - ./pg_hba.conf:/etc/postgresql/pg_hba.conf:ro
    command: >
      postgres
      -c config_file=/etc/postgresql/postgresql.conf
      -c hba_file=/etc/postgresql/pg_hba.conf
    networks:
      - data-net
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U ${POSTGRES_SUPERUSER} -d postgres"]
      interval: 30s
      timeout: 10s
      retries: 5
      start_period: 30s
    deploy:
      resources:
        limits:
          memory: 4G
          cpus: '2.0'

networks:
  data-net:
    external: true
```

#### File 2: `/srv/databases/postgres/postgresql.conf`

Tuning cho 4GB memory limit, server 16GB RAM, NVMe SSD. Tham khảo pgtune.leopard.in.ua "mixed workload". Key settings:

```
shared_buffers = 1GB              # 25% RAM container
effective_cache_size = 3GB        # 75% RAM container
work_mem = 8MB
maintenance_work_mem = 256MB
random_page_cost = 1.1            # SSD
effective_io_concurrency = 200    # SSD
max_connections = 100
log_min_duration_statement = 1000  # log query > 1s
password_encryption = scram-sha-256
```

#### File 3: `/srv/databases/postgres/pg_hba.conf`

```
# Local socket
local   all   postgres                                trust
local   all   all                                     scram-sha-256

# Data-net subnet (verified runtime: 172.20.2.0/24)
host    all   all   172.20.2.0/24                     scram-sha-256

# Fallback: Docker pool 172.20.0.0/16 (defense in depth)
host    all   all   172.20.0.0/16                     scram-sha-256

# Explicit reject mọi nguồn khác
host    all   all   0.0.0.0/0                         reject
```

⚠️ **Verify subnet thực tế trước khi deploy:**

```bash
docker network inspect data-net --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}'
```

Docker cấp subnet động từ pool `172.20.0.0/16`. Subnet có thể khác nếu network bị recreate.

#### File 4: `/srv/databases/postgres/init/01-extensions.sql`

```sql
CREATE EXTENSION IF NOT EXISTS "pgcrypto";
CREATE EXTENSION IF NOT EXISTS "pg_stat_statements";
```

#### File 5: `/srv/databases/postgres/init/02-tracking.sql`

```sql
-- Tracking table
CREATE TABLE IF NOT EXISTS public.app_databases (
    id           SERIAL PRIMARY KEY,
    app_name     TEXT NOT NULL UNIQUE,
    db_name      TEXT NOT NULL,
    db_user      TEXT NOT NULL,
    created_at   TIMESTAMPTZ DEFAULT NOW(),
    notes        TEXT
);

-- Cluster hardening
REVOKE CONNECT ON DATABASE postgres FROM PUBLIC;
REVOKE CONNECT ON DATABASE template1 FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM PUBLIC;
```

#### Deploy

```bash
sudo ln -sf /srv/secrets/master.env /srv/databases/postgres/.env
cd /srv/databases/postgres
sudo docker compose up -d

# Wait healthy
sleep 30
docker ps --filter "name=postgres-shared"
```

### 4B. Deploy Redis

#### File 1: `/srv/databases/redis/docker-compose.yml`

```yaml
services:
  redis-shared:
    image: redis:7-alpine
    container_name: redis-shared
    restart: unless-stopped
    command: redis-server /usr/local/etc/redis/redis.conf
    volumes:
      - ./data:/data
      - ./redis.conf:/usr/local/etc/redis/redis.conf:ro
      - ./users.acl:/usr/local/etc/redis/users.acl   # writable - ACL SAVE writes back
    networks:
      - data-net
    healthcheck:
      test: ["CMD-SHELL", "redis-cli --user admin -a $$REDIS_PASSWORD --no-auth-warning PING | grep -q PONG"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 10s
    environment:
      REDIS_PASSWORD: ${REDIS_PASSWORD}
    deploy:
      resources:
        limits:
          memory: 768M
          cpus: '1.0'

networks:
  data-net:
    external: true
```

#### File 2: `/srv/databases/redis/redis.conf`

⚠️ **QUAN TRỌNG: Redis config KHÔNG cho phép inline comments.** Comment phải ở dòng riêng.

```
bind 0.0.0.0
port 6379
protected-mode yes
aclfile /usr/local/etc/redis/users.acl
appendonly yes
maxmemory 512mb
maxmemory-policy allkeys-lru
maxclients 1000
databases 16
```

#### File 3: `/srv/databases/redis/users.acl`

⚠️ **QUAN TRỌNG: users.acl KHÔNG cho phép comment hay blank line.** Chỉ chứa dòng `user ...`.

```
user default off
user admin on >${REDIS_PASSWORD} ~* &* +@all
```

Sau khi tạo, replace `${REDIS_PASSWORD}` bằng giá trị thật từ master.env.

#### Fix sysctl cho Redis AOF

```bash
echo 'vm.overcommit_memory = 1' | sudo tee /etc/sysctl.d/99-redis.conf
sudo sysctl -p /etc/sysctl.d/99-redis.conf
```

### 4C. Provisioning scripts

#### `/srv/scripts/create-db.sh`

Tạo Postgres user + database isolated per app. Usage:

```bash
sudo /srv/scripts/create-db.sh <app-name> [--print-bw]
```

Hành vi:
- Sinh password random 32 chars
- Tạo user `<app-name>` với SCRAM password
- Tạo database `<app-name>` owner = user đó
- REVOKE PUBLIC, GRANT ALL → owner
- Insert tracking row vào `public.app_databases`
- Lưu credentials vào `/srv/secrets/apps/<app>.env` chmod 600

#### `/srv/scripts/create-redis-user.sh`

Tạo Redis ACL user với key namespace. Usage:

```bash
sudo /srv/scripts/create-redis-user.sh <app-name> [--print-bw]
```

Hành vi:
- Sinh password random
- ACL SETUSER `<app>` on >password ~app:* &app:* +@all -@dangerous +ping
- ACL SAVE để persist vào users.acl
- Append credentials vào `/srv/secrets/apps/<app>.env`

#### `/srv/scripts/deprovision-app.sh`

Xóa hoàn toàn 1 app. Usage:

```bash
sudo /srv/scripts/deprovision-app.sh <app-name>
# Hoặc skip confirmation:
sudo /srv/scripts/deprovision-app.sh <app-name> --force
```

Hành vi:
- DROP DATABASE + DROP USER (Postgres)
- ACL DELUSER (Redis)
- Delete tracking row
- Xóa secret file

⚠️ **Implementation note:** Phải dùng nhiều lệnh `psql -c "..."` riêng, KHÔNG dùng heredoc `<<SQL`. Heredoc trong `docker exec` không có flag `-i` sẽ silent fail.

## 5. Files & Locations

| File | Mục đích | Quyền |
|------|----------|-------|
| `/srv/databases/postgres/docker-compose.yml` | Postgres container | root |
| `/srv/databases/postgres/postgresql.conf` | Tuning | root |
| `/srv/databases/postgres/pg_hba.conf` | Network auth | root |
| `/srv/databases/postgres/init/*.sql` | First-run init | root |
| `/srv/databases/postgres/data/` | DATA VOLUME | postgres uid 70 |
| `/srv/databases/postgres/.env` | Symlink master.env | symlink |
| `/srv/databases/redis/docker-compose.yml` | Redis container | root |
| `/srv/databases/redis/redis.conf` | Redis config | root |
| `/srv/databases/redis/users.acl` | ACL definitions | root, **644** (Redis cần write) |
| `/srv/databases/redis/data/` | RDB + AOF | redis uid 999 |
| `/srv/secrets/apps/<app>.env` | Per-app DB/Redis credentials | root **600** |
| `/srv/scripts/create-db.sh` | Provision DB | root +x |
| `/srv/scripts/create-redis-user.sh` | Provision Redis ACL | root +x |
| `/srv/scripts/deprovision-app.sh` | Cleanup app | root +x |
| `/etc/sysctl.d/99-redis.conf` | vm.overcommit_memory=1 | root |

## 6. Operations

### Daily commands

```bash
# Postgres
docker exec postgres-shared psql -U postgres -c "\l"        # list databases
docker exec postgres-shared psql -U postgres -c "\du"       # list users
docker logs postgres-shared --tail 50

# Redis
docker exec redis-shared redis-cli --user admin -a "$(sudo grep ^REDIS_PASSWORD /srv/secrets/master.env|cut -d= -f2)" --no-auth-warning ACL LIST
docker exec redis-shared redis-cli --user admin -a "<pwd>" --no-auth-warning INFO memory
docker logs redis-shared --tail 50

# Tracking
docker exec postgres-shared psql -U postgres -c "SELECT * FROM public.app_databases;"
```

### Workflow: Add app mới

```bash
sudo /srv/scripts/create-db.sh my-api --print-bw
sudo /srv/scripts/create-redis-user.sh my-api --print-bw

# File /srv/secrets/apps/my-api.env giờ chứa cả Postgres + Redis credentials
# App container chỉ cần env_file: /srv/secrets/apps/my-api.env
```

### Workflow: Xóa app

```bash
sudo /srv/scripts/deprovision-app.sh my-api
# Confirm bằng cách nhập 'my-api' khi prompt
```

### Connect debug từ shell ngoài container

```bash
# Postgres
PG=$(sudo grep ^POSTGRES_SUPERUSER_PASSWORD /srv/secrets/master.env|cut -d= -f2)
docker run --rm -it --network data-net -e PGPASSWORD="$PG" \
    postgres:16-alpine psql -h postgres-shared -U postgres
unset PG

# Redis
RD=$(sudo grep ^REDIS_PASSWORD /srv/secrets/master.env|cut -d= -f2)
docker run --rm -it --network data-net redis:7-alpine \
    redis-cli -h redis-shared --user admin -a "$RD" --no-auth-warning
unset RD
```

## 7. Troubleshooting

### Postgres "permission denied" khi user app kết nối

User app phải connect vào DB của mình, không phải `postgres`:

```bash
psql -h postgres-shared -U <app> -d <app>   # ✅ đúng
psql -h postgres-shared -U <app>             # ❌ defaults to user=postgres DB
```

### Postgres "no pg_hba.conf entry for host"

Container nguồn không ở `data-net` (subnet `172.20.2.x`). Verify:

```bash
docker inspect <container> --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}'
# Phải có "data-net"
```

### Postgres docker exec heredoc silent fail

```bash
# ❌ SAI - không có -i, heredoc không được pass vào psql
docker exec postgres-shared psql -U postgres <<SQL
DROP DATABASE foo;
SQL

# ✅ ĐÚNG - dùng -i, hoặc dùng -c
docker exec -i postgres-shared psql -U postgres <<SQL
DROP DATABASE foo;
SQL

docker exec postgres-shared psql -U postgres -c "DROP DATABASE foo;"
```

### Redis container restart loop với "FATAL CONFIG FILE ERROR"

`redis.conf` có **inline comment** sau directive:

```
# ❌ SAI
maxmemory-policy allkeys-lru     # Evict LRU

# ✅ ĐÚNG
# Evict LRU
maxmemory-policy allkeys-lru
```

### Redis container restart loop với "Aborting Redis startup because of ACL errors"

`users.acl` có **comment hoặc blank line**. ACL parser strict - chỉ chấp nhận dòng `user ...`.

```
# ❌ SAI
# Admin user
user admin on >password ~* &* +@all

# ✅ ĐÚNG
user default off
user admin on >password ~* &* +@all
```

### Redis "WRONGPASS invalid username-password pair"

`redis-cli -a <password>` mặc định auth với user `default`. Vì `default` disabled, phải dùng `--user admin`:

```bash
# ❌ SAI
redis-cli -a "$PWD" PING

# ✅ ĐÚNG
redis-cli --user admin -a "$PWD" --no-auth-warning PING
```

### Redis ACL "memory overcommit" warning

```bash
echo 'vm.overcommit_memory = 1' | sudo tee /etc/sysctl.d/99-redis.conf
sudo sysctl -p /etc/sysctl.d/99-redis.conf
```

### Test isolation Postgres - user app vẫn vào được DB `postgres`?

Postgres mặc định cho PUBLIC role `CONNECT` vào mọi database mới. Phải REVOKE thủ công:

```bash
docker exec postgres-shared psql -U postgres -c "REVOKE CONNECT ON DATABASE postgres FROM PUBLIC;"
docker exec postgres-shared psql -U postgres -c "REVOKE CONNECT ON DATABASE template1 FROM PUBLIC;"
```

(Đã làm trong `init/02-tracking.sql`)

### "Test isolation FAIL nhưng pg_hba đã chặn"

Local socket trong container dùng `local trust` rule → bypass password. **Phải test qua TCP từ container khác:**

```bash
# ❌ Không proof được isolation - dùng local socket trust
docker exec postgres-shared psql -U postgres ...

# ✅ Test qua TCP - đúng cách app thật connect
docker run --rm --network data-net -e PGPASSWORD="$PWD" \
    postgres:16-alpine psql -h postgres-shared -U postgres ...
```

## 8. Rollback

```bash
# Stop và XÓA data (data sẽ mất vĩnh viễn)
cd /srv/databases/postgres && sudo docker compose down -v
cd /srv/databases/redis && sudo docker compose down -v

# Stop nhưng GIỮ data
cd /srv/databases/postgres && sudo docker compose down
cd /srv/databases/redis && sudo docker compose down
```

## 9. Rotation

→ Xem [`runbooks/rotate-master-secrets.md`](../runbooks/rotate-master-secrets.md)

## 10. Decisions

| ADR | Topic |
|-----|-------|
| [008](../decisions/008-shared-postgres.md) | Shared Postgres cluster vs isolated per-app |
| [009](../decisions/009-redis-acl-isolation.md) | Redis ACL isolation vs separate instance |

## 11. Changelog

| Version | Date | Thay đổi |
|---------|------|----------|
| 1.0 | 2026-05-25 | Initial - Postgres + Redis với isolation, provisioning scripts, rotation procedure |

## Lessons learned (từ session thực tế)

1. **Docker subnet không phải lúc nào cũng như plan.** Bootstrap script khai báo "data-net = 172.22.0.0/16" trong comments nhưng Docker daemon `default-address-pools` thực sự cấp `172.20.2.0/24`. **Always verify với `docker network inspect`.**

2. **Postgres PUBLIC role có quyền mặc định quá rộng.** REVOKE CONNECT khỏi `postgres`/`template1` là bắt buộc cho multi-tenant.

3. **Redis config parser strict hơn Postgres/Nginx.** `redis.conf` không cho inline comment, `users.acl` không cho comment hay blank line.

4. **`redis-cli -a` mặc định auth với `default` user.** Phải `--user admin -a <pwd>` khi default đã disabled.

5. **`docker exec` không có `-i` flag sẽ silent fail với heredoc.** SQL không được apply nhưng exit code 0. Dùng `-c "..."` từng lệnh riêng để rõ ràng.

6. **Local socket Postgres trong container dùng `trust` rule.** Test isolation phải qua TCP từ container khác, không phải `docker exec psql`.

7. **Bash quote pattern cho dynamic SQL:** dùng `"ALTER USER postgres WITH PASSWORD '$NEW_PWD';"` (double outside, single inside cho SQL string literal). Sai pattern → password set thành literal `${NEW_PWD}` hoặc empty.
