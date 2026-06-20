# Architecture Decision Records (ADR)

Mỗi quyết định kiến trúc quan trọng được ghi lại ở đây để **future-self** hiểu **tại sao** chọn cách đó.

## Format

Mỗi ADR có structure:
- **Context** - vấn đề là gì
- **Options** - các lựa chọn đã xét
- **Decision** - chọn gì
- **Rationale** - tại sao chọn
- **Consequences** - hệ quả tích cực + tiêu cực
- **Revisit conditions** - khi nào cần xem lại

## Index

| # | Topic | Status | Phase liên quan |
|---|-------|--------|-----------------|
| **001** | [**Cloudflare Tunnel vs ngrok/Tailscale/VPS**](001-cloudflare-tunnel.md) | ✅ Accepted | Phase 1 |
| **002** | [**Nginx alpine vs Caddy/Traefik**](002-nginx-choice.md) | ✅ Accepted | Phase 1 |
| **003** | [**Docker network segmentation - 4 networks**](003-docker-network-segmentation.md) | ✅ Accepted | Phase 0 |
| 004 | Security model & threat assumptions | Pending | All |
| **005** | [**Secrets management - local file**](005-secrets-management.md) | ✅ Accepted | Phase 0 |
| **006** | [**UFW vs other firewalls**](006-firewall-choice.md) | ✅ Accepted | Phase 0 |
| **007** | [**Password manager - Bitwarden**](007-password-manager-bitwarden.md) | ✅ Accepted | Phase 0 |
| **008** | [**Shared Postgres cluster vs isolated**](008-shared-postgres.md) | ✅ Accepted | Phase 2 |
| **009** | [**Redis ACL isolation**](009-redis-acl-isolation.md) | ✅ Accepted | Phase 2 |
| 010 | Jenkins vs GitHub Actions self-hosted vs Drone | Pending | Phase 3 |
| 011 | Service template engine - bash + envsubst vs Cookiecutter | Pending | Phase 4 |
| 012 | Image base - aspnet:8.0-jammy-chiseled | Pending | Phase 5 |
| 013 | Backup strategy - GPG + rotate | Pending | Phase 6 |

## Status legend

- ✅ **Accepted** - đã implement, đang dùng
- 🟡 **Proposed** - đề xuất, chưa quyết
- ❌ **Rejected** - đã xét, không chọn
- 🔄 **Superseded by ADR-NNN** - đã thay thế bởi ADR khác

## Khi nào tạo ADR mới

Tạo ADR khi:
- Có quyết định kiến trúc có thể thay đổi cách hệ thống vận hành
- Có >1 option khả thi mà mình phải chọn
- Future-self/người khác có thể đặt câu hỏi "tại sao không làm theo cách Y?"

KHÔNG tạo ADR cho:
- Tweak cấu hình nhỏ
- Naming convention (đưa vào CONVENTIONS.md)
- Implementation detail không ảnh hưởng kiến trúc
