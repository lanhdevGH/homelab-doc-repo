# ADR-005: Secrets Management - Local File `/srv/secrets/`

> **Status:** Accepted (MVP)
> **Date:** 2026-05-12
> **Revisit:** Khi có 10+ apps hoặc có team member thứ 2

## Context

Cần lưu trữ secrets: DB passwords, API keys, Jenkins admin password, backup encryption key.

## Options đã xét

| Option | Phù hợp khi | Effort setup | Effort vận hành |
|--------|-------------|--------------|-----------------|
| **A. Local file (chosen)** | Solo, <20 apps | Thấp | Thấp |
| B. HashiCorp Vault | Team, audit needed | Cao | Cao |
| C. Docker Swarm secrets | Đã dùng Swarm | Vừa | Vừa |
| D. SOPS + age + git | Multi-env, GitOps | Vừa | Thấp |
| E. Cloud KMS (AWS/GCP) | Đã trên cloud | Thấp | Vừa |

## Decision

MVP: **Option A** - file `/srv/secrets/master.env` + per-app files trong `/srv/secrets/apps/<app>.env`.

Permissions:
- `/srv/secrets/` chmod 700 (chỉ root đọc)
- File trong đó chmod 600
- Owner root:root

## Rationale

**Tại sao không Vault ngay từ đầu:**

- Vault tự nó là 1 stack (server + storage backend + auto-unseal). Overhead so với problem hiện tại (homelab solo, <20 apps).
- Vault cần TLS, policies, tokens - phức tạp để setup, dễ sai và bị stuck "sealed state" khi restart.
- Bootstrap problem: Vault cần unseal key, lưu key ở đâu? Lại quay về problem ban đầu.

**Tại sao không SOPS + git:**

- SOPS tốt cho team workflow + GitOps, nhưng cần GPG/age key management.
- Solo dev thì git repo không thêm value (đã có local file).
- Có thể migrate sau (ADR-005 sẽ revisit).

**Tại sao file local đủ tốt cho MVP:**

- Threat model: physical access vào server = game over rồi, mọi giải pháp đều thua
- Remote attacker phải đã có root → đã có Docker socket → đã có tất cả secret rồi (Vault cũng vô dụng)
- Backup encrypted (GPG passphrase từ master.env) ra B2/R2 → DR vẫn ổn

## Implementation

### Cấu trúc

```
/srv/secrets/                    chmod 700, owner root
├── master.env                   chmod 600 - DB superuser, Redis, Jenkins admin
└── apps/
    ├── <app1>.env               chmod 600 - DB password riêng của app1
    ├── <app2>.env               chmod 600
    └── ...
```

### master.env nội dung

```bash
POSTGRES_SUPERUSER_PASSWORD=<random-32-chars>
REDIS_PASSWORD=<random-32-chars>
JENKINS_ADMIN_PASSWORD=<random-32-chars>
BACKUP_GPG_PASSPHRASE=<random-32-chars>
# ... network names, hosts
```

### Per-app secret generation

Khi `new-app.sh` chạy (Phase 4):

```bash
APP_NAME="$1"
APP_DB_PASSWORD=$(openssl rand -base64 32 | tr -d '\n=+/' | cut -c1-32)
cat > "/srv/secrets/apps/${APP_NAME}.env" <<EOF
DB_HOST=postgres-shared
DB_PORT=5432
DB_NAME=${APP_NAME}
DB_USER=${APP_NAME}
DB_PASSWORD=${APP_DB_PASSWORD}
EOF
chmod 600 "/srv/secrets/apps/${APP_NAME}.env"
```

Đồng thời tạo Postgres user + database với password này.

### Inject vào container

Trong `docker-compose.yml` per-app (auto-generated):

```yaml
services:
  <app-name>:
    env_file:
      - /srv/secrets/apps/<app-name>.env
```

Container nhận được env vars, nhưng file gốc vẫn chmod 600 root, container không mount.

## Consequences

### Tích cực

- ✅ Setup tức thì, không có "bootstrap secret" problem
- ✅ Backup chỉ cần encrypt `/srv/secrets/` là xong
- ✅ Performance: không có network call cho mỗi secret lookup
- ✅ Dễ debug: `cat file` là thấy

### Tiêu cực

- ❌ Không có audit log (ai đọc secret khi nào)
- ❌ Không rotate được dynamic (Vault có dynamic credentials)
- ❌ Compromise root = lộ hết - nhưng đây là root, mọi giải pháp đều thua
- ❌ Không scale cho team (không có RBAC)

### Mitigation

- **Backup mã hóa:** `backup-all.sh` (Phase 6) encrypt `/srv/secrets/` bằng GPG trước khi sync remote
- **Rotation thủ công:** runbook `rotate-secrets.md` hướng dẫn rotate từng loại
- **Audit minimal:** auditd rule log access vào `/srv/secrets/*`

```bash
# Future: thêm audit rule
sudo auditctl -w /srv/secrets/ -p rwxa -k homelab_secrets
```

## Revisit triggers

Migrate sang Vault/SOPS khi:
- Có team member thứ 2 cần access
- >20 apps - quản lý per-app file thủ công bắt đầu mệt
- Cần audit log cho compliance
- Multi-environment (dev/staging/prod) - secrets khác nhau

Migration path → ADR mới (vd ADR-015).

## References

- 12-factor app config: https://12factor.net/config
- HashiCorp Vault threat model: https://www.vaultproject.io/docs/internals/security
- SOPS: https://github.com/getsops/sops
