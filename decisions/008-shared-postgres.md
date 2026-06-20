# ADR-008: Shared Postgres Cluster vs Isolated Per-App

> **Status:** Accepted
> **Date:** 2026-05-25

## Context

Mỗi app trong homelab cần persistent storage. Quyết định: 1 Postgres cluster shared hay mỗi app 1 container Postgres riêng?

## Options đã xét

| Option | RAM cost | Isolation | Backup complexity | Verdict |
|--------|----------|-----------|-------------------|---------|
| **A. 1 shared cluster, N databases** | ~200MB cố định | Postgres-level (user/role) | 1 backup job | ✅ Chọn |
| B. 1 container per app | ~80MB × N apps | Container-level | N backup jobs | ❌ |
| C. SQLite per app | <10MB | File-level | Mỗi app tự backup | ❌ |
| D. Managed cloud (RDS/Supabase) | $0 server | Cloud-level | Provider handle | ❌ |

## Decision

**Option A: 1 shared Postgres 16 cluster, mỗi app 1 database + user riêng.**

## Rationale

### Tại sao không 1 container per app

Với 16GB RAM server, target ~20-30 apps:
- N containers × 80MB = 1.6-2.4GB chỉ cho Postgres
- Mỗi container có overhead (autovacuum worker, WAL writer, checkpoint)
- Backup phải script N pg_dump

Shared cluster:
- 200MB cố định, chứa được 20+ databases (mỗi DB chỉ là directory trong PGDATA)
- 1 instance autovacuum/WAL
- 1 lệnh `pg_dumpall` backup tất cả

### Tại sao không SQLite

SQLite tốt cho dev/test, nhưng:
- Không concurrent write hiệu quả
- Không có user/permission system → phải implement ở app layer
- Backup từng file riêng phức tạp khi N apps
- Một số .NET framework tools không tốt với SQLite production

### Tại sao không managed cloud

- Tốn $25-50+/tháng cho Postgres managed
- Latency thêm khi data ở external provider
- Mất control, vendor lock-in
- Self-hosting là mục đích của homelab

### Isolation đạt được bằng cách nào với shared cluster

Postgres có built-in multi-tenancy:

1. **Database-level:** mỗi app 1 database riêng (`CREATE DATABASE app1`)
2. **User-level:** mỗi app 1 role/user (`CREATE USER app1`)
3. **Ownership:** database owner = user của app đó
4. **Public role hardening:** REVOKE CONNECT khỏi system DB → user app1 không peek `template1`, không peek `postgres`
5. **Schema-level:** GRANT ALL ON SCHEMA public TO app1 chỉ trong DB app1
6. **Network-level (extra):** `pg_hba.conf` chỉ accept từ `data-net` subnet, không phải mọi container

→ Effectively, app1 user thấy đúng 1 database = app1. Không thể `\l` thấy DB app2.

## Consequences

### Tích cực

- ✅ RAM efficient: 200MB cố định cho 20+ apps
- ✅ Backup đơn giản: 1 cron job pg_dumpall
- ✅ Tuning tập trung: 1 postgresql.conf
- ✅ Monitoring tập trung: 1 instance Prometheus exporter
- ✅ Version upgrade 1 lần (downtime ngắn)
- ✅ Cluster-level features: pg_stat_statements, parallel query

### Tiêu cực

- ❌ Single point of failure cho mọi app
- ❌ Resource contention: app1 query nặng làm chậm app2
- ❌ Version Postgres giống nhau cho mọi app
- ❌ Compromise superuser = compromise mọi data

### Mitigation

| Risk | Mitigation |
|------|-----------|
| Single point of failure | Healthcheck + restart policy, backup hourly snapshot |
| Resource contention | `work_mem` limit, `statement_timeout` per role, monitoring |
| Version stuck | Plan upgrade window 2 năm/lần, test trên staging |
| Superuser compromise | Strong password, rotation procedure, master.env chmod 600 |

### Compromise scenarios

Nếu app1 có RCE vulnerability → attacker chiếm app1 container:
- ✅ Có thể đọc `/srv/secrets/apps/app1.env` → biết DB app1 credentials
- ✅ Connect Postgres với user app1 → đọc/xóa data app1
- ❌ KHÔNG thể login database `postgres` (PUBLIC revoked)
- ❌ KHÔNG thể đọc database `app2` (user app1 chỉ có quyền trên app1)
- ❌ KHÔNG thể `DROP USER app2` (không phải superuser)
- ❌ KHÔNG thể `pg_dump` cluster (cần superuser)

→ Blast radius giới hạn ở data app1, không leak sang app khác.

## Implementation

### Cấu trúc

```
postgres-shared (container)
├── PGDATA = /var/lib/postgresql/data/pgdata
├── DATABASES:
│   ├── postgres        (system, PUBLIC revoked)
│   ├── template0, template1 (PUBLIC revoked)
│   ├── app1            (owner=app1)
│   ├── app2            (owner=app2)
│   └── ...
└── ROLES:
    ├── postgres        (SUPERUSER)
    ├── app1            (LOGIN, no superuser)
    ├── app2            (LOGIN, no superuser)
    └── ...
```

### Provisioning script

`/srv/scripts/create-db.sh <app>` tự động:
1. Generate password 32 chars
2. CREATE USER + CREATE DATABASE OWNER
3. REVOKE ALL FROM PUBLIC trên DB đó
4. GRANT ALL TO owner
5. INSERT vào tracking table `public.app_databases`
6. Write `/srv/secrets/apps/<app>.env`

### Tuning cho server 16GB RAM, container 4GB limit

```
shared_buffers = 1GB              # 25% container RAM
effective_cache_size = 3GB        # 75% (Postgres + OS cache)
work_mem = 8MB                    # per operation, 100 conn = 800MB max
maintenance_work_mem = 256MB
max_connections = 100
random_page_cost = 1.1            # NVMe SSD
effective_io_concurrency = 200    # NVMe SSD
```

## Revisit conditions

Tách thành multi-cluster khi:
- 1 app có query workload chiếm >50% resources sustained
- Compliance yêu cầu data isolation tuyệt đối (HIPAA, GDPR healthcare)
- Số app > 50 (single cluster bottleneck)
- Cần version Postgres khác nhau cho từng app

## References

- Postgres multi-tenancy patterns: https://www.postgresql.org/docs/16/ddl-priv.html
- pgtune for config: https://pgtune.leopard.in.ua/
