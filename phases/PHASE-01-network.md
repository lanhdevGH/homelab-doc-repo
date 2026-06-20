# PHASE 01 - Network Layer

> **Version:** 1.0 | **Updated:** 2026-05-13 | **Status:** ✅ Completed
>
> **Thời gian thực tế:** ~50 phút (bao gồm debug healthcheck) | **Khó:** ⭐⭐⭐☆☆

## 1. Mục tiêu

Build "đường vào" cho server: từ Internet → Cloudflare → tunnel → server → nginx.

Cuối Phase 1, có thể:
- Truy cập subdomain qua HTTPS từ Internet
- Cloudflare terminate TLS, server không cần cert riêng
- Vượt CGNAT (không cần IP public, không port forward)
- Nginx route theo subdomain qua vhost trong `/srv/infrastructure/nginx/conf.d/`

## 2. Prerequisites

- ✅ Phase 0 done (foundation, secrets, networks)
- Cloudflare account + domain đã trỏ về Cloudflare nameservers
- Bitwarden để lưu tunnel token

## 3. Kiến trúc

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant CF as Cloudflare Edge
    participant CFD as cloudflared<br/>(server)
    participant NGX as nginx
    participant APP as app vhost

    User->>CF: HTTPS request<br/>https://app.example.com
    Note over CF: DNS resolve to CF IP<br/>TLS terminate<br/>WAF + DDoS check
    CF->>CFD: HTTP/2 over tunnel<br/>(outbound conn từ server)
    Note over CFD: Trong edge-net network<br/>Distroless image
    CFD->>NGX: HTTP forward<br/>Host: app.example.com
    NGX->>NGX: Match vhost server_name
    alt Host matches a vhost
        NGX->>APP: proxy_pass
        APP-->>NGX: 200 response
    else No vhost match
        NGX-->>CFD: return 444 (close)
        Note over CF: CF interpret EOF<br/>render 502 cho user
    end
    NGX-->>CFD: response
    CFD-->>CF: response
    CF-->>User: response
```

## 4. Step-by-step

### Step 1A.1 - Setup Cloudflare Zero Trust

1. Firefox → https://dash.cloudflare.com/
2. Sidebar → **Zero Trust**
3. Onboarding lần đầu:
   - Team name: chọn ngắn gọn (vd `mylab`), KHÔNG đổi được
   - Plan: **Free** (50 users)
   - Có thể yêu cầu credit card verify (không charge)

✅ Verify: URL `https://one.dash.cloudflare.com/<account-id>/...`

### Step 1A.2 - Tạo Tunnel trong dashboard

1. Sidebar → **Networks** → **Tunnels** → **Create a tunnel**
2. Connector type: **Cloudflared**
3. Tunnel name: `homelab-prod`
4. Save tunnel
5. **Install and run connector** screen:
   - Chọn tab **Docker**
   - Copy **TOKEN** (chuỗi `eyJ...` sau `--token ` trong lệnh docker)
6. **Lưu token vào Bitwarden NGAY:**
   - New Item → **Login**
   - Name: `Cloudflare Tunnel - homelab-prod`
   - Folder: `Infrastructure`
   - Custom field type Hidden: `TUNNEL_TOKEN` = `<paste>`
7. **KHÔNG click Next** - giữ tab mở

✅ Verify: Token bắt đầu bằng `eyJ`, dài 200-400 ký tự

### Step 1B - Deploy cloudflared container

```bash
sudo bash /srv/scripts/10-deploy-cloudflared.sh
# Paste token khi prompt (terminal KHÔNG hiển thị token - normal)
```

✅ Verify:

```bash
# Container chạy
docker ps --filter "name=cloudflared"

# 4 connections tới Cloudflare edge
docker logs cloudflared 2>&1 | grep "Registered tunnel connection" | head -5
# Expected: 4 dòng với location=sinXX, protocol=http2

# Cloudflare dashboard: tunnel status HEALTHY (chấm xanh)
```

⚠️ **Known issue:** Healthcheck có thể hiển thị "unhealthy" do image distroless không có shell. Fix: xóa block `healthcheck` trong `docker-compose.yml`, restart. Tunnel monitoring đã có ở Cloudflare dashboard - là source of truth.

### Step 1C - Deploy nginx

```bash
sudo bash /srv/scripts/11-deploy-nginx.sh
```

✅ Verify:

```bash
# Container healthy
docker ps --filter "name=nginx"

# Nginx join cả 2 networks
docker inspect nginx --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}'
# Expected: edge-net proxy-net

# Test routing nội bộ (dùng alpine vì cloudflared distroless)
docker run --rm --network edge-net alpine sh -c \
  "apk add -q curl && curl -s -H 'Host: nginx-health.local' http://nginx/health"
# Expected: ok
```

⚠️ **Known issue:** Healthcheck với `wget` fail vì nginx:alpine không có wget. Fix: thay bằng `pgrep -f 'nginx: master'`.

### Step 1D - Add Public Hostname trong Cloudflare

1. Quay lại tab Cloudflare → trang `homelab-prod` tunnel
2. Tab **Published application routes** (KHÔNG phải "Hostname routes" - cái đó là cho private network/VPN)
3. **Add a published application route**
4. Điền form:

| Field | Value |
|-------|-------|
| Subdomain | `test` (hoặc tên muốn) |
| Domain | dropdown chọn domain |
| Path | **để trống** (regex match all) |
| Service Type | `HTTP` |
| Service URL | `nginx:80` |
| HTTP Host Header (trong Additional settings) | `test.<domain>` (full) |

5. **Save**

✅ Verify từ máy ngoài:

```bash
sleep 30  # DNS propagate

dig test.<domain> +short
# Expected: 2 IPs Cloudflare (104.21.x.x, 172.67.x.x)

# Tạo vhost test tạm trả 200
sudo tee /srv/infrastructure/nginx/conf.d/zz-test.conf > /dev/null <<'EOF'
server {
    listen 80;
    server_name test.<domain>;
    location / {
        return 200 "Phase 1 OK - $time_iso8601\n";
        add_header Content-Type text/plain;
    }
}
EOF
docker exec nginx nginx -s reload

curl -s https://test.<domain>
# Expected: "Phase 1 OK - 2026-05-13T..."

# Cleanup
sudo rm /srv/infrastructure/nginx/conf.d/zz-test.conf
docker exec nginx nginx -s reload
```

## 5. Files & Locations

### Cloudflared

| File | Mục đích | Quyền |
|------|----------|-------|
| `/srv/infrastructure/cloudflared/docker-compose.yml` | Container definition | root |
| `/srv/infrastructure/cloudflared/.env` | Tunnel token | chmod 600 root |

### Nginx

| File | Mục đích |
|------|----------|
| `/srv/infrastructure/nginx/docker-compose.yml` | Container definition |
| `/srv/infrastructure/nginx/nginx.conf` | Main config - global directives |
| `/srv/infrastructure/nginx/conf.d/00-health.conf` | Internal health endpoint |
| `/srv/infrastructure/nginx/conf.d/*.conf` | Per-app vhost (auto-generated từ Phase 4) |
| `/srv/infrastructure/nginx/snippets/proxy-headers.conf` | Reusable proxy block |
| `/srv/infrastructure/nginx/snippets/security-headers.conf` | Reusable security headers |

## 6. Operations

### Lệnh thường dùng

```bash
# Cloudflared
docker logs cloudflared --tail 50
docker logs cloudflared -f                          # follow
docker restart cloudflared
cd /srv/infrastructure/cloudflared && docker compose down
cd /srv/infrastructure/cloudflared && docker compose up -d

# Nginx
docker exec nginx nginx -t                          # test config
docker exec nginx nginx -s reload                   # reload mà không downtime
docker logs nginx --tail 50
docker exec nginx tail -f /var/log/nginx/access.log

# Test routing nội bộ
docker run --rm --network edge-net alpine sh -c \
  "apk add -q curl && curl -s -H 'Host: <hostname>' http://nginx/"
```

### Add public hostname mới

Mỗi app mới cần 2 thứ:
1. Vhost file trong `/srv/infrastructure/nginx/conf.d/<app>.conf` (Phase 4 auto-generate)
2. Public hostname trong Cloudflare dashboard → manual add hoặc qua API

→ Runbook: `runbooks/deploy-new-app.md` (sẽ viết ở Phase 4)

## 7. Troubleshooting

### Issue: Healthcheck "unhealthy" cho cloudflared

**Triệu chứng:** `docker ps` thấy `STATUS: Up X minutes (unhealthy)` cho cloudflared.

**Nguyên nhân:** Image cloudflared là **distroless** (không có shell, không có `sh`, không có `pgrep`, chỉ có binary `cloudflared`). Healthcheck dùng `cloudflared tunnel info` cần Cloudflare API token, không có sẵn trong container.

**Fix:** Bỏ block healthcheck trong `docker-compose.yml`:

```bash
sudo nano /srv/infrastructure/cloudflared/docker-compose.yml
# Xóa toàn bộ block healthcheck:

cd /srv/infrastructure/cloudflared
sudo docker compose up -d --force-recreate
```

**Monitoring thực tế:** Cloudflare dashboard → Networks → Tunnels → status HEALTHY là source of truth. Cloudflared có cơ chế tự reconnect built-in.

### Issue: 502 Bad Gateway từ Cloudflare

**Triệu chứng:** `curl https://<sub>.<domain>` trả 502.

**Có 2 nguyên nhân khác nhau:**

#### 2a. 502 vì nginx return 444 (đúng thiết kế)

Khi không có vhost match `server_name`, nginx fallback về default server return 444 (close connection). Cloudflared nhận EOF, Cloudflare render 502 cho user.

→ **Không phải bug.** Confirm bằng cách thêm vhost trả 200 cho hostname đó, sẽ thấy 200.

Verify trong nginx log:
```bash
docker logs nginx 2>&1 | grep "cf_ray=<your-ray>"
# Phải thấy: "GET / HTTP/1.1" 444 0
```

#### 2b. 502 vì cloudflared không reach nginx

```bash
# Check log cloudflared
docker logs cloudflared 2>&1 | grep -i "unable to reach"

# Check nginx có chạy không
docker ps --filter "name=nginx"

# Check cùng network edge-net
docker network inspect edge-net --format \
  '{{range .Containers}}{{.Name}} {{end}}'
# Expected: cloudflared nginx
```

Fix:
- Nếu nginx chết → `docker compose -f /srv/infrastructure/nginx/docker-compose.yml up -d`
- Nếu network sai → reconnect: `docker network connect edge-net nginx`

### Issue: DNS không resolve sau khi add hostname

```bash
dig <sub>.<domain> +short
# Không trả kết quả
```

**Nguyên nhân:**
- DNS propagate chậm (1-5 phút bình thường)
- Cloudflare DNS proxy chưa active

**Fix:**
1. Cloudflare dashboard → Domain → **DNS** → **Records**: phải thấy CNAME `<sub>` → `<tunnel-uuid>.cfargotunnel.com` với cloud màu cam (Proxied)
2. Nếu cloud màu xám (DNS only) → click → toggle về Proxied
3. Đợi 5 phút rồi test lại

### Issue: 1033 Argo Tunnel error

**Nguyên nhân:** Tunnel không healthy hoặc đang restart.

```bash
docker logs cloudflared --tail 20
# Tìm: "Registered tunnel connection" (4 dòng) - phải có
```

Fix: `docker restart cloudflared`, đợi 30s.

### Issue: Real IP không đúng trong nginx log

**Triệu chứng:** Log nginx thấy `remote_addr` là IP Docker (`172.20.x.x`) thay vì IP client thật.

**Fix:** `nginx.conf` đã có `set_real_ip_from` cho subnet Docker và `real_ip_header CF-Connecting-IP`. Verify:

```bash
docker exec nginx grep -A3 "set_real_ip_from" /etc/nginx/nginx.conf
```

Phải có:
```
set_real_ip_from 172.20.0.0/16;
real_ip_header CF-Connecting-IP;
```

## 8. Rollback

```bash
# Stop và xóa container (giữ config)
cd /srv/infrastructure/nginx && sudo docker compose down
cd /srv/infrastructure/cloudflared && sudo docker compose down

# Xóa hoàn toàn (kể cả volume logs)
sudo docker compose -f /srv/infrastructure/nginx/docker-compose.yml down -v
sudo docker compose -f /srv/infrastructure/cloudflared/docker-compose.yml down -v

# Xóa hostname trong Cloudflare dashboard (manual)
# Xóa tunnel: dashboard → Tunnels → ... menu → Delete
```

## 9. Decisions Log

| ID | Quyết định | Link |
|----|-----------|------|
| 001 | Cloudflare Tunnel vs ngrok / Tailscale / VPS reverse SSH | [`001-cloudflare-tunnel.md`](../decisions/001-cloudflare-tunnel.md) |
| 002 | Nginx alpine vs nginx-full vs Caddy vs Traefik | [`002-nginx-choice.md`](../decisions/002-nginx-choice.md) |

## 10. Changelog

| Version | Date | Thay đổi |
|---------|------|----------|
| 1.0 | 2026-05-13 | Initial - cloudflared tunnel, nginx reverse proxy, E2E verified |

## Lessons learned (từ session thực tế)

1. **Cloudflared image distroless** - không debug được bằng `docker exec`. Dùng alpine container tạm trong cùng network để test connectivity.

2. **UI Cloudflare 2026 đổi:** "Public Hostnames" giờ ở tab **"Published application routes"**, không phải "Hostname routes" (Beta) - cái đó dành cho private network/VPN.

3. **444 → 502 confusion:** Khi nginx return 444 (close connection), Cloudflare nhận EOF và render 502 page cho user. Không phải bug - cần thêm vhost match để trả 200.

4. **Cloudflared `--token` trong dashboard:** Lệnh hiển thị có cả `service install eyJ...`, phần token là phần `eyJ...` sau cùng. Đừng copy cả lệnh.

5. **Path field regex:** Field "Path" trong hostname route dùng regex match, **để trống = match all**. Nếu để `/blog` chỉ match path chứa "blog".
