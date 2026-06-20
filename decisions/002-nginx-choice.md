# ADR-002: Reverse Proxy - Nginx Alpine

> **Status:** Accepted
> **Date:** 2026-05-13

## Decision

Dùng **nginx:1.27-alpine** làm reverse proxy giữa cloudflared và app containers.

## Options đã xét

| Option | Pros | Cons | Verdict |
|--------|------|------|---------|
| **nginx:alpine** | Mature, ecosystem lớn, docs nhiều, ~20MB image | Cấu hình verbose | ✅ Chọn |
| Caddy | Auto HTTPS, config gọn, modern | TLS handle bởi Cloudflare rồi nên auto-HTTPS không value | ❌ |
| Traefik | Auto-discover container labels, dashboard | Phức tạp hơn cần thiết cho 1 server, label-based config khó debug | ❌ |
| HAProxy | Performance cao nhất cho L4 | Mạnh ở L4 hơn L7 HTTP routing với header | ❌ |
| Envoy | Service mesh feature | Overkill cho homelab | ❌ |

## Rationale

### Tại sao không Caddy

Caddy's killer feature là **auto-HTTPS via Let's Encrypt**. Nhưng kiến trúc này:
- Cloudflare đã terminate TLS ở edge
- Connection nội bộ cloudflared → nginx là HTTP (plain)
- → Auto-HTTPS của Caddy không có value

Caddy có config gọn hơn nhưng nginx verbose lại tốt cho explicit/explainable.

### Tại sao không Traefik

Traefik auto-discover service qua Docker labels rất hay:
```yaml
labels:
  - "traefik.http.routers.myapp.rule=Host(`myapp.com`)"
```

Nhưng:
- Debug khó hơn nginx (config dynamic, không grep được file)
- Phase 4 sẽ có template engine tự generate nginx vhost file → mất lợi thế auto-discover
- Nginx ecosystem (lua module, rate limiting zone, geoip...) phong phú hơn

### Tại sao nginx:alpine thay vì nginx:1.27

| Variant | Size | Modules | Verdict |
|---------|------|---------|---------|
| `nginx:1.27` | ~190MB | Đầy đủ + nhiều dynamic modules | Quá lớn |
| `nginx:1.27-alpine` | ~20MB | Đủ cho 95% use case | ✅ Chọn |
| `nginx:1.27-alpine-slim` | ~15MB | Bỏ thêm modules | Có thể thiếu khi cần |

Alpine đủ:
- `http`, `proxy`, `upstream`
- `gzip`, `ssl`, `realip`
- `limit_req`, `limit_conn` (rate limiting)
- `stub_status` (metrics)

Không có sẵn: `brotli`, `lua`, `geoip` - nếu cần, build custom image hoặc dùng nginx-full.

## Implementation

### Cấu trúc

```
/srv/infrastructure/nginx/
├── docker-compose.yml
├── nginx.conf                    ← Main config, ít thay đổi
├── conf.d/                       ← Per-app vhost
│   ├── 00-health.conf           ← Internal health
│   └── <app>.conf               ← Auto-generated từ Phase 4
└── snippets/                     ← Reusable blocks
    ├── proxy-headers.conf
    └── security-headers.conf
```

### Networks

Nginx join 2 networks:
- `edge-net`: nhận traffic từ cloudflared
- `proxy-net`: forward đến app containers

App container chỉ join `proxy-net`, KHÔNG join `edge-net` → không thể giả mạo traffic từ cloudflared.

### Real IP từ Cloudflare

```nginx
set_real_ip_from 172.20.0.0/16;
real_ip_header CF-Connecting-IP;
real_ip_recursive on;
```

Cloudflared forward header `CF-Connecting-IP` chứa IP client thật. Nginx log đúng IP user, không phải IP cloudflared container.

### Default server return 444

```nginx
server {
    listen 80 default_server;
    server_name _;
    return 444;
}
```

Host header lạ → đóng connection. Mục đích: chặn scanner gửi request với Host header rỗng/giả.

⚠️ Hệ quả: user gõ subdomain chưa có vhost → Cloudflare render 502 page (vì cloudflared nhận EOF). Không phải bug.

### Reload không downtime

```bash
docker exec nginx nginx -s reload
```

Master process spawn worker mới với config mới, worker cũ drain pending request rồi exit. Zero downtime.

## Consequences

### Tích cực

- ✅ Image nhẹ (~20MB), pull nhanh
- ✅ Config explicit, debug dễ với `grep`
- ✅ Reload zero-downtime cho thêm vhost mới
- ✅ Rate limiting + connection limit built-in
- ✅ Ecosystem giàu nếu cần extend

### Tiêu cực

- ❌ Config verbose hơn Caddy
- ❌ Phải tự generate vhost (Phase 4 giải quyết bằng template)
- ❌ Alpine thiếu một số modules - cần phải biết trước

## Revisit conditions

Migrate sang giải pháp khác khi:
- Cần WAF rules phức tạp → nginx-modsecurity hoặc Cloudflare WAF Pro
- Cần service mesh (mTLS, circuit breaker) → Envoy/Istio
- Cần auto cert riêng (không qua Cloudflare) → Caddy hoặc Traefik
