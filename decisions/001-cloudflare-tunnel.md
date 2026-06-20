# ADR-001: Cloudflare Tunnel cho CGNAT

> **Status:** Accepted
> **Date:** 2026-05-13

## Context

Server ở nhà sau CGNAT (Carrier-Grade NAT của ISP) → không có IP public, không thể port-forward để expose service ra Internet.

Cần giải pháp expose HTTP service ra Internet với:
- Domain riêng (HTTPS)
- Không cần thuê VPS riêng
- DDoS protection cơ bản
- Có thể bảo vệ admin endpoints bằng SSO

## Options đã xét

| Option | Pros | Cons |
|--------|------|------|
| **Cloudflare Tunnel** | Free, có DDoS/WAF, Access (SSO), không port forward, no IP exposure | Phụ thuộc Cloudflare, latency thêm ~50ms |
| ngrok | Setup nhanh, miễn phí cho dev | Subdomain ngẫu nhiên ở free tier; paid plan ~$8-$25/tháng cho custom domain |
| Tailscale Funnel | Phần Funnel cho phép expose service ra Internet với domain `*.ts.net` | Subdomain cố định `*.ts.net` (không dùng domain riêng được), chỉ HTTPS reverse proxy |
| Reverse SSH tunnel + VPS | Quyền tự chủ tuyệt đối | Phải có VPS ($5+/tháng), tự setup nginx, certbot, fail2ban; phức tạp |
| WireGuard + VPS reverse proxy | Hiệu năng cao, full control | Như trên + setup VPN |
| FRP (Fast Reverse Proxy) | Open source, self-host | Phải có VPS public IP, tự setup |

## Decision

**Cloudflare Tunnel.**

## Rationale

### Tại sao không ngrok

- Free tier subdomain ngẫu nhiên `*.ngrok-free.app`, không dùng được domain riêng → không phù hợp production
- Paid tier ~$8-$25/tháng cho custom domain - giải pháp tốt nhưng tốn phí

### Tại sao không Tailscale Funnel

- Chỉ cho phép domain `*.ts.net` (vd `mylab.tailXXX.ts.net`) - không dùng được domain riêng `mylab.com`
- Phù hợp dev/staging, không phù hợp production có domain riêng

### Tại sao không VPS + reverse SSH

- Phải thuê VPS ~$5+/tháng (Hetzner, DigitalOcean, Vultr)
- Tự setup nginx, certbot Let's Encrypt, fail2ban, monitor uptime VPS
- VPS trở thành single point of failure mới
- Không có DDoS protection tự nhiên (phải tự setup)

### Tại sao Cloudflare Tunnel thắng

| Feature | Đánh giá |
|---------|----------|
| Free tier không giới hạn traffic | ✅ Đủ cho homelab |
| Custom domain | ✅ Dùng domain riêng đã có |
| DDoS + WAF tự động | ✅ Bao gồm trong free |
| TLS termination | ✅ Cloudflare tự handle cert |
| Outbound connection only | ✅ Không cần mở port, an toàn |
| Zero Trust Access | ✅ Free 50 users - bảo vệ admin endpoints |
| Multi-region routing | ✅ Edge nearest user (Singapore cho VN) |

## Consequences

### Tích cực

- ✅ Không cần IP public, vượt CGNAT
- ✅ Không expose port nào ra Internet (UFW deny all)
- ✅ HTTPS tự động qua Cloudflare cert
- ✅ Có thể thêm Access (SSO Google/GitHub) cho admin URLs không tốn phí
- ✅ DDoS protection tự nhiên
- ✅ Cloudflare cache static content (Phase sau tận dụng)
- ✅ Migration easy: chỉ cần đổi DNS record nếu sau này có IP public

### Tiêu cực

- ❌ Phụ thuộc Cloudflare uptime (~99.99%, hiếm khi down)
- ❌ Latency thêm ~30-50ms (HCMC → SIN edge)
- ❌ TLS terminate ở Cloudflare → Cloudflare có thể xem plaintext traffic (chấp nhận được cho homelab, không cho banking/healthcare)
- ❌ Bị "lock-in" - migrate sang provider khác cần đổi cách expose
- ❌ Đôi khi 1033 errors khi tunnel reconnect

### Mitigation

| Risk | Mitigation |
|------|-----------|
| Cloudflare downtime | Hiếm, ~5 phút/năm. Chấp nhận được cho homelab |
| Cloudflare đọc traffic | Không host data nhạy cảm (banking, health) qua tunnel |
| Vendor lock-in | Kiến trúc app không phụ thuộc Cloudflare, chỉ "ống dẫn" |
| Latency | Edge SIN ~30-50ms từ VN - chấp nhận được cho hầu hết app |

## Implementation

### Cài đặt

`cloudflared` chạy như Docker container, không cài host:
- Image: `cloudflare/cloudflared:latest`
- Protocol: HTTP/2 (`--protocol http2`) - stable hơn QUIC ở VN
- Token-based auth (lấy từ dashboard, lưu Bitwarden)
- Network: chỉ join `edge-net` (isolated khỏi app data)

### Sample compose

```yaml
services:
  cloudflared:
    image: cloudflare/cloudflared:latest
    command: tunnel --no-autoupdate --protocol http2 run
    environment:
      TUNNEL_TOKEN: ${TUNNEL_TOKEN}
    networks:
      - edge-net
```

### Operational notes

- **Token rotation:** dashboard → Tunnels → ... → Refresh token. Update `/srv/infrastructure/cloudflared/.env`, restart container.
- **Monitoring:** Cloudflare dashboard cho HEALTHY status (source of truth). Docker healthcheck local không reliable cho distroless image.
- **Logs:** `docker logs cloudflared` cho operational; Cloudflare dashboard cho request-level analytics.

## References

- Cloudflare Tunnel docs: https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/
- Pricing comparison: https://www.cloudflare.com/plans/zero-trust-services/
- Free tier limits: 50 users for Access; unlimited tunnel traffic

## Revisit conditions

Migrate sang giải pháp khác khi:
- Có IP public dedicated (FTTH business plan)
- Compliance bắt buộc không qua bên thứ 3 (GDPR healthcare, banking)
- Traffic quá lớn vượt fair use Cloudflare (>1Gbps sustained - không lo cho homelab)
- Cloudflare đổi pricing không có lợi
