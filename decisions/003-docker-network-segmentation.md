# ADR-003: Docker Network Segmentation - 4 Networks Thay Vì 1

> **Status:** Accepted
> **Date:** 2026-05-12
> **Deciders:** Homelab admin
> **Context:** Phase 0 - Foundation setup

## Context

Cần quyết định cách tổ chức Docker networks cho homelab host nhiều app cùng lúc.

**Các option:**

1. **1 network duy nhất** (`bridge` default): tất cả container nói chuyện được với nhau qua DNS name
2. **2 networks** (frontend / backend): nginx ở frontend, app + DB ở backend
3. **4 networks tách theo trách nhiệm**: edge / proxy / data / ci
4. **N networks per-app**: mỗi app có network riêng + 1 shared network cho DB

## Decision

Chọn **option 3: 4 networks** (`edge-net`, `proxy-net`, `data-net`, `ci-net`).

## Rationale

### Threat model

Giả định 1 container bị compromise (vd app .NET có lỗ hổng RCE). Attacker muốn:
- Lateral movement sang DB của app khác
- Spoof traffic giả như từ Cloudflare
- Escape container qua Docker socket

### So sánh các options

| Tiêu chí | Opt 1 (1 net) | Opt 2 (2 nets) | **Opt 3 (4 nets)** | Opt 4 (N nets) |
|----------|---------------|----------------|--------------------|----------------|
| Isolation | ❌ Yếu | 🟡 Trung bình | ✅ Mạnh | ✅ Rất mạnh |
| Operational complexity | ✅ Thấp | ✅ Thấp | 🟡 Vừa | ❌ Cao |
| Lateral movement risk | ❌ Cao | 🟡 Vừa | ✅ Thấp | ✅ Rất thấp |
| Docker socket protection | ❌ Không | ❌ Không | ✅ Có | ✅ Có |
| DNS pollution | ❌ Tất cả thấy nhau | 🟡 Trong group | ✅ Chỉ trong network | ✅ Tối thiểu |

### Tại sao 4 thay vì 2

Option 2 không bảo vệ được:
- **Docker socket** (jenkins dùng): nếu chung network với app → app có thể tấn công Jenkins → mount Docker socket → escape host
- **Edge spoofing**: nếu app cùng network với cloudflared → app có thể giả mạo request như từ Internet vào nginx

4 networks tách rõ:
- `edge-net`: chỉ cloudflared ↔ nginx
- `proxy-net`: nginx ↔ apps (nhận request)
- `data-net`: apps ↔ shared DB (đọc/ghi dữ liệu)
- `ci-net`: jenkins ↔ docker socket proxy (build/deploy)

App container join `proxy-net` + `data-net`. **KHÔNG** join `edge-net` (không spoof được) và **KHÔNG** join `ci-net` (không escape được).

### Tại sao không N networks per-app (Option 4)

Sẽ có N×2 networks (mỗi app 1 net + 1 shared) → 50 app = 100 networks. Quản lý phức tạp, debug khó. Lợi ích isolation không tăng đáng kể so với option 3 vì shared DB vẫn là choke point.

## Consequences

### Tích cực

- ✅ Compromise 1 app không leak sang app khác (qua DB network nhưng cần valid credentials)
- ✅ Docker socket isolated trong `ci-net`
- ✅ cloudflared isolated trong `edge-net` - nếu Cloudflare config sai cũng không expose app
- ✅ DNS resolution clean: mỗi container chỉ thấy peers trong cùng network

### Tiêu cực

- ❌ Phải nhớ join đúng networks khi viết docker-compose cho app mới → giải quyết bằng service templates (Phase 4 auto-generate đúng)
- ❌ Debug network khó hơn 1 chút - cần `docker network inspect <net>` để xem ai join

### Mitigation

Service templates ở Phase 4 sẽ auto-generate đúng network membership:

```yaml
# Generated từ template
services:
  <app-name>:
    networks:
      - proxy-net    # nhận request từ nginx
      - data-net     # connect Postgres/Redis
    # KHÔNG có edge-net, KHÔNG có ci-net
```

## Implementation

Tạo trong `00-bootstrap.sh`:

```bash
for net in edge-net proxy-net data-net ci-net; do
    docker network create --driver bridge "$net"
done
```

Subnet được Docker tự cấp từ pool `172.20.0.0/16` (configured ở `daemon.json`).

## References

- Docker bridge network docs: https://docs.docker.com/network/bridge/
- CIS Docker Benchmark 5.29: "Ensure Docker's default bridge `docker0` is not used"
- OWASP Docker Security Cheat Sheet

## Revisit conditions

Review quyết định này khi:
- Số app vượt 50 (có thể cần network per-tier)
- Có nhu cầu multi-tenancy (khách hàng khác nhau)
- Migrate sang Kubernetes (network model khác hoàn toàn)
