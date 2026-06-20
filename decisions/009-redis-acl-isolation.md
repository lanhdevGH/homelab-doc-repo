# ADR-009: Redis ACL Isolation vs Separate Instance

> **Status:** Accepted
> **Date:** 2026-05-25

## Context

Mỗi app cần cache + pub/sub. Quyết định: 1 Redis instance shared với ACL, hay mỗi app 1 Redis container?

## Options đã xét

| Option | RAM | Isolation | Verdict |
|--------|-----|-----------|---------|
| **A. 1 shared instance + ACL per app** | ~30MB cố định + dùng chung pool | Strong (ACL key pattern) | ✅ Chọn |
| B. 1 instance, N databases (0-15) | 30MB | Weak (database số không bảo vệ key) | ❌ |
| C. 1 container per app | 30MB × N | Container-level | ❌ |
| D. KeyDB / Dragonfly / Valkey | Tương đương | Tương tự | ❌ Không đủ lý do switch |

## Decision

**Option A: 1 Redis 7 instance + ACL per app với key namespace prefix.**

## Rationale

### Tại sao không Redis databases (option B)

Redis có 16 databases mặc định (DB 0-15), select bằng `SELECT 2`. Nhưng:

- **Không phải security boundary**: bất kỳ client nào cũng SELECT được DB khác
- Cluster mode không hỗ trợ multi-DB
- Bị deprecated trong nhiều use case
- ACL không apply per-DB

→ Không đủ isolation cho multi-tenant.

### Tại sao không 1 container per app (option C)

Tương tự ADR-008 cho Postgres:
- N × 30MB RAM nhỏ nhưng accumulate
- N × volume, N × healthcheck
- Backup phức tạp

Khác với Postgres, Redis container nhẹ hơn → tradeoff nhỏ hơn nhưng vẫn không đáng.

### Redis 6+ ACL system mạnh hơn

Redis 6+ có ACL pattern tương tự Postgres role:

```
user app1 on >password ~app1:* &app1:* +@all -@dangerous
       │   │      │     │       │      │         │
       │   │      │     │       │      │         └─ blacklist dangerous commands
       │   │      │     │       │      └─ whitelist all commands
       │   │      │     │       └─ pub/sub channel pattern
       │   │      │     └─ key pattern (chỉ access key match app1:*)
       │   │      └─ password
       │   └─ enabled
       └─ user name
```

→ Đảm bảo:
- App1 SET/GET key `app1:user:1` ✅
- App1 SET key `app2:user:1` → NOPERM ❌
- App1 FLUSHALL → NOPERM ❌
- App1 KEYS * → NOPERM ❌ (in @dangerous)

### Tại sao không Dragonfly/KeyDB

Dragonfly tuyên bố faster, nhưng:
- Mới hơn, ít production track record
- ACL support có nhưng feature parity chưa 100%
- Ecosystem (clients, monitoring) vẫn dùng Redis API

Redis 7 stable, đủ tốt cho homelab. Migrate sau nếu cần performance.

## Implementation

### users.acl format

```
user default off
user admin on >${ADMIN_PWD} ~* &* +@all
user app1 on >${APP1_PWD} ~app1:* &app1:* +@all -@dangerous +ping
user app2 on >${APP2_PWD} ~app2:* &app2:* +@all -@dangerous +ping
```

⚠️ `users.acl` strict format - **chỉ chứa dòng `user ...`, không cho phép comment hay blank line.**

### Default user disabled

Mặc định Redis có `default` user no-password. **Phải tắt** để buộc named auth:

```
user default off
```

→ Mọi connection phải `redis-cli --user <name> -a <password>`.

### Key naming convention bắt buộc

```
<app-name>:<purpose>:<id>

Examples:
  app1:cache:user:42
  app1:session:abc123
  app1:queue:pending
  app2:cache:product:99
```

→ Pattern `~app1:*` chỉ match key bắt đầu `app1:`. Nếu app code hardcode key không có prefix → connection bị NOPERM.

### Dangerous commands blocked

Redis có command category `@dangerous`:
- `FLUSHALL`, `FLUSHDB`
- `KEYS *`
- `CONFIG GET/SET`
- `DEBUG`
- `SHUTDOWN`
- `REPLICAOF`, `SLAVEOF`
- `MIGRATE`

→ App user không thể accidentally clear cluster hay leak config.

### Provisioning script

`/srv/scripts/create-redis-user.sh <app>`:

```bash
ACL SETUSER <app> on ">${PWD}" \
    "~${app}:*" \
    "&${app}:*" \
    "+@all" "-@dangerous" \
    "+ping"
ACL SAVE   # persist to users.acl
```

### Persistence

- **RDB** (snapshot): mỗi 60s nếu có 10000 thay đổi, hoặc 900s nếu có 1 thay đổi
- **AOF** (append-only log): fsync mỗi giây
- → Recovery: load RDB rồi replay AOF

⚠️ AOF cần `vm.overcommit_memory=1` ở host để không fail under low memory:

```bash
echo 'vm.overcommit_memory = 1' | sudo tee /etc/sysctl.d/99-redis.conf
```

## Consequences

### Tích cực

- ✅ RAM efficient: 30MB cho 20+ apps
- ✅ Strong isolation: key pattern + dangerous commands blocked
- ✅ Backup đơn giản: 1 RDB file + 1 AOF file
- ✅ ACL changes hot reload: không cần restart container

### Tiêu cực

- ❌ Compromise admin password = full access mọi app data
- ❌ Resource contention: 1 app eat memory budget → eviction xảy ra cho app khác
- ❌ Single point of failure

### Mitigation

| Risk | Mitigation |
|------|-----------|
| Memory eviction unfair | `maxmemory-policy allkeys-lru` - LRU công bằng cross-tenant |
| Admin compromise | Strong password, rotation, master.env chmod 600 |
| SPOF | Healthcheck + restart, RDB+AOF persistence, hourly backup |

### Compromise scenarios

Nếu app1 RCE → attacker đọc `/srv/secrets/apps/app1.env`:
- ✅ Connect Redis với user app1
- ✅ Đọc/xóa key `app1:*`
- ❌ KHÔNG đọc được `app2:*` → NOPERM
- ❌ KHÔNG `FLUSHALL` được → NOPERM
- ❌ KHÔNG `CONFIG GET` để leak admin password

## Revisit conditions

Tách thành dedicated instance khi:
- 1 app dùng >70% memory budget sustained
- Cần Redis Streams / RedisJSON / RedisSearch (modules) cho app cụ thể
- Compliance yêu cầu data isolation tuyệt đối
- Số app > 50

## References

- Redis ACL: https://redis.io/docs/management/security/acl/
- Command categories: https://redis.io/docs/management/security/acl/#command-categories
