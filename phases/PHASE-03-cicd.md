# Phase 03 — CI/CD Stack (Jenkins + Portainer + Dozzle)

> **Status:** ✅ Done
> **Ngày hoàn thành:** 2026-05-29
> **Scope:** Dựng 3 service quản trị (Jenkins CI, Portainer container management, Dozzle log viewer), đặt sau nginx + Cloudflare Access, mỗi service có lớp auth riêng.

---

## 1. Mục tiêu Phase

| Service | Subdomain | Vai trò | Auth lớp ngoài | Auth lớp trong |
|---------|-----------|---------|----------------|----------------|
| Jenkins | `build.lanhdev.io.vn` | CI/CD controller | Cloudflare Access (Email OTP) | Native auth (Jenkins own user DB) |
| Portainer | `admin.lanhdev.io.vn` | Quản lý container | Cloudflare Access (Email OTP) | Admin account (Portainer) |
| Dozzle | `logs.lanhdev.io.vn` | Xem log realtime | Cloudflare Access (Email OTP) | (không có — read-only viewer) |

Nguyên tắc xuyên suốt: **defense-in-depth** — Cloudflare Access lọc ai vào được tới service, native auth của từng app là lớp thứ hai phòng khi lớp ngoài lỗi/bypass.

---

## 2. Kiến trúc luồng request

```
Internet
   │  HTTPS
   ▼
Cloudflare Edge  ── Access policy (Email OTP) ──┐
   │  tunnel                                     │ chặn nếu không pass OTP
   ▼
cloudflared (edge-net)
   │  http://nginx:80
   ▼
nginx (edge-net + proxy-net)  ── vhost theo server_name ──┐
   │  http://<service>:<port>                              │ route theo subdomain
   ▼
Jenkins / Portainer / Dozzle (proxy-net)
```

Điểm cốt lõi: **mọi subdomain đều trỏ về `http://nginx:80`** ở tầng Cloudflare. nginx mới là nơi phân luồng theo `server_name`. Cloudflare lo HTTPS bên ngoài; nội bộ container-to-container là HTTP thường.

---

## 3. Các bước thực hiện (theo thứ tự đã làm)

### 3A — Jenkins (controller + DinD)

Jenkins dựng theo cặp **controller + Docker-in-Docker (DinD)** (xem `ADR-011` về lý do chọn DinD thay vì mount docker.sock).

- `jenkins-dind`: `docker:27-dind`, `privileged: true`, tự sinh mTLS cert vào `/certs`.
- `jenkins-controller`: `jenkins/jenkins:lts-jdk21`, nối tới DinD qua `tcp://jenkins-dind:2376` với TLS verify.
- Controller `depends_on` DinD `service_healthy` để không khởi động trước khi Docker daemon sẵn sàng.

> ⚠️ **Gotcha (đã ghi từ trước):** KHÔNG override `command:` của DinD. Entrypoint của image tự generate mTLS cert; override sẽ gây crash loop.

### 3B — Portainer

- Image: `portainer/portainer-ce:latest` (hiện tại 2.39.2).
- Mount `docker.sock` chế độ **read-write** (Portainer cần điều khiển container, khác Dozzle).
- Data persist tại bind mount `./data:/data` → `/srv/infrastructure/portainer/data/`.

### 3C — Dozzle

- Image: `amir20/dozzle:latest`.
- Mount `docker.sock` chế độ **read-only** (`:ro`) — Dozzle chỉ đọc log, không điều khiển Docker → least-privilege.
- KHÔNG có volume data (Dozzle stateless, đọc log realtime trực tiếp từ Docker).

### 3D — Verify Dozzle + dựng vhost

Quy trình verify theo lớp, từ trong ra ngoài:

```bash
# 1. Container chạy + healthy?
docker ps --filter "name=dozzle" --format "table {{.Names}}\t{{.Status}}"
# Mong đợi: Up X (healthy)

# 2. Tạo vhost nginx
sudo tee /srv/infrastructure/nginx/conf.d/logs-dozzle.conf > /dev/null <<'CONF'
upstream dozzle_backend {
    server dozzle:8080;
}
server {
    listen 80;
    server_name logs.lanhdev.io.vn;
    include /etc/nginx/snippets/security-headers.conf;
    location = /__health {
        access_log off;
        return 200 "ok";
        add_header Content-Type text/plain;
    }
    location / {
        proxy_pass http://dozzle_backend;
        include /etc/nginx/snippets/proxy-headers.conf;
        proxy_buffering off;         # Dozzle SSE streaming
        proxy_cache off;
    }
}
CONF

# 3. Test config TRƯỚC khi reload (không bao giờ reload mù)
docker exec nginx nginx -t
# Mong đợi: syntax is ok + test is successful

# 4. Reload (KHÔNG restart — reload không downtime)
docker exec nginx nginx -s reload

# 5. Verify nội bộ nginx→dozzle TRƯỚC khi đụng Cloudflare
docker exec nginx curl -s -o /dev/null -w "%{http_code}\n" \
    -H "Host: logs.lanhdev.io.vn" http://localhost/
# Mong đợi: 200 (hoặc 30x)
```

> 💡 **Vì sao `proxy_buffering off` + `proxy_cache off`:** Dozzle stream log realtime qua SSE (Server-Sent Events). Nếu nginx buffer, log sẽ bị khựng từng cục thay vì chảy realtime.

Cloudflare (làm trên dashboard, không phải terminal):
- **Published application routes** (tunnel `homelab-prod`): subdomain `logs` → service `http://nginx:80`.
- **Access Application** `Homelab - Dozzle`: policy Owner only, Email OTP = `thanhlanhlit@gmail.com`.

### 3E — Jenkins native auth (qua UI)

Jenkins ban đầu chạy `Unsecured` + `securityRealm None` (anonymous full admin). Setup native auth theo **thứ tự an toàn tránh tự khóa mình ra**:

```bash
# Check trạng thái security trước
docker exec jenkins-controller cat /var/jenkins_home/config.xml \
    | grep -A2 -E 'useSecurity|authorizationStrategy|securityRealm'
# Ban đầu: authorizationStrategy=Unsecured, securityRealm=None
```

Các bước trên UI (`Manage Jenkins → Security`):

1. **Tạo user TRƯỚC, siết quyền SAU** (quan trọng nhất):
   - Security Realm → "Jenkins' own user database"
   - **Tạm bật** "Allow users to sign up"
   - Authorization → **GIỮ NGUYÊN** "Anyone can do anything" (chưa đổi!)
   - Save.
2. Vào `/signup` → tạo admin user (username + password ≥12 ký tự + email). Lưu password vào Bitwarden.
3. Xác nhận đăng nhập được bằng user mới.
4. **Chỉ sau khi confirm login OK** → quay lại Security:
   - **Tắt** "Allow users to sign up" (chặn self-registration vĩnh viễn)
   - Authorization → "Logged-in users can do anything", **TẮT** "Allow anonymous read access"
   - Save.
5. **Verify bằng cửa sổ Incognito** (session sạch): truy cập `build.lanhdev.io.vn` → phải hiện **form login** (không vào thẳng) → đăng nhập lại được.

> ⚠️ **Vì sao thứ tự này:** Nếu đổi Authorization sang "Logged-in users" *trước khi* có user đăng nhập được, Jenkins sẽ khóa chính bạn ra. Phải sửa `config.xml` thủ công + restart để gỡ. Bind mount `./jenkins_home` cho phép sửa được, nhưng phiền — nên làm đúng thứ tự ngay từ đầu.

> 💡 **Phân biệt với Portainer:** "Allow users to sign up" của Jenkins ≠ cơ chế bootstrap admin của Portainer. Portainer chỉ cho tạo *một* admin đầu, rồi tự đóng. Jenkins sign-up mở cho *bất kỳ ai bất kỳ lúc nào* → phải tự tay tắt sau khi tạo admin. Thêm user về sau: `Manage Jenkins → Users → Create User`.

### 3F — Final E2E verify

Cả 3 URL qua browser (Email OTP):

| URL | Kết quả mong đợi | Trạng thái |
|-----|------------------|-----------|
| `build.lanhdev.io.vn` | OTP → Jenkins login form → dashboard | ✅ |
| `admin.lanhdev.io.vn` | OTP → Portainer dashboard | ✅ |
| `logs.lanhdev.io.vn` | OTP → Dozzle log viewer (đủ 8 container) | ✅ |

---

## 4. Sự cố gặp phải & cách xử lý (phần quan trọng nhất để hướng dẫn lại)

### Sự cố #1 — Portainer container báo `(unhealthy)` nhưng app vẫn chạy

**Triệu chứng:** `docker ps` hiện `Up X (unhealthy)`, nhưng web UI Portainer truy cập bình thường.

**Chẩn đoán:**
```bash
docker inspect portainer --format '{{range .State.Health.Log}}--- exit={{.ExitCode}} ---{{"\n"}}{{.Output}}{{end}}' | tail -20
# Output: exit=-1, "wget": executable file not found in $PATH
```

**Nguyên nhân gốc:** Image `portainer-ce` build từ **scratch** (rỗng hoàn toàn) — không có `/bin/sh`, không có `wget`/`curl`/`nc`. Healthcheck cũ dùng `wget` → binary không tồn tại → exit -1 → Docker mark unhealthy. App thật ra hoàn toàn khỏe.

Đã thử và loại trừ:
- `/portainer --ping` → `unknown long flag '--ping'` (version này không support).
- `/bin/sh` → `no such file or directory` (xác nhận scratch).

**Cách xử lý (đã chọn):** **Bỏ hẳn block `healthcheck`** khỏi compose. Container không khai báo healthcheck → Docker để status `Up` (không phải unhealthy). App được `restart: unless-stopped` bảo vệ; sống/chết theo dõi qua Dozzle + Cloudflare uptime.

```yaml
# XÓA block này khỏi portainer compose:
#   healthcheck:
#     test: ["CMD", "wget", "-qO-", "http://localhost:9000/api/system/status"]
#     ...
```

Áp dụng: `cd /srv/infrastructure/portainer && sudo docker compose up -d`

> **Phương án thay thế (không chọn):** đổi sang `portainer-ce:lts-alpine` (có `wget`/shell, healthcheck chạy được). Đánh đổi: alpine to hơn, nhiều CVE hơn scratch. Giữ scratch vì ưu tiên image nhỏ/ít CVE.

### Sự cố #2 — Portainer "New installation timed out" — không tạo được admin

**Triệu chứng:** Sau khi recreate container, mở UI thấy *"Your Portainer instance timed out for security purposes. To re-enable... restart Portainer."* Không có form tạo admin.

**Nguyên nhân:** Portainer có cơ chế bảo mật — nếu không tạo admin account trong **~5 phút** sau khi container start lần đầu, nó tự khóa để tránh người lạ chiếm instance mới.

**Cách xử lý:**
```bash
docker restart portainer
docker logs portainer --tail 5   # chờ dòng: starting HTTP server | bind_address=:9000
```
Rồi **trong vòng 5 phút**, vào UI tạo admin ngay.

> 💡 **Mẹo khi vào qua Cloudflare:** Pass OTP TRƯỚC (mở tab, nhập email, nhập OTP, để sẵn ở màn timeout). Session cookie Cloudflare còn sống nên F5 sau không hỏi OTP lại. Rồi mới `docker restart` + F5 → vào thẳng form tạo admin, không tốn thời gian chờ OTP trong lúc đồng hồ 5 phút chạy.

### Sự cố #3 — Jenkins log `java.net.SocketException: Network is unreachable`

**Triệu chứng:** Log Jenkins (xem qua Dozzle) có exception khi check update center.

**Chẩn đoán — KHÔNG vá vội, xác định thủ phạm trước:**
```bash
# 1. Jenkins nối network nào, có gateway không?
docker inspect jenkins-controller --format '{{range $net, $conf := .NetworkSettings.Networks}}{{$net}}: IP={{$conf.IPAddress}} GW={{$conf.Gateway}}{{"\n"}}{{end}}'
# → ci-net: GW=172.20.3.1, proxy-net: GW=172.20.1.1 (đều có gateway ✓)

# 2. Network có bị internal không?
docker network inspect ci-net --format 'Internal={{.Internal}}...'
# → Internal=false (không cô lập ✓)

# 3. Test egress thực tế NGAY BÂY GIỜ
docker exec jenkins-controller sh -c 'curl -sS -o /dev/null -w "HTTP=%{http_code}\n" --max-time 10 https://updates.jenkins.io/update-center.json'
# → HTTP=301 (ra net được ✓)

# 4. Lỗi có lặp lại gần đây không?
docker logs jenkins-controller 2>&1 | grep -c "Network is unreachable"          # → 3 (tổng, lúc boot)
docker logs jenkins-controller --since 5m 2>&1 | grep -c "Network is unreachable" # → 0 (gần đây, sạch)
```

**Nguyên nhân gốc:** **Transient startup race.** Lúc boot, Jenkins controller cố check update-center *trước khi* network stack gắn xong vào cả 2 network → 3 lần fail lúc khởi động → tự hết. Không phải lỗi cấu hình.

**Cách xử lý:** **Không vá gì cả.** Verify đã ổn định (`--since 5m` ra 0) là đóng case. Vá cái không hỏng sẽ tạo ra hỏng.

> 💡 **Bài học:** `Network is unreachable` lúc boot ≠ network sai. Phân biệt transient vs persistent bằng `grep -c --since 5m`. Nếu ra 0 → bỏ qua. Nếu >0 → mới đào DNS/route/UFW.

> ⚠️ **Lưu ý phụ:** image Jenkins không có `nslookup` — đừng dùng nó để test DNS, dùng `curl` (resolve được host nghĩa là DNS OK).

---

## 5. Verify checklist cuối Phase

```bash
# Tất cả container đúng trạng thái
docker ps --format "table {{.Names}}\t{{.Status}}"
# cloudflared: Up (no healthcheck - distroless) — OK
# nginx, postgres-shared, redis-shared, jenkins-dind, jenkins-controller, dozzle: Up (healthy)
# portainer: Up (KHÔNG healthcheck — đã bỏ, đúng)

# nginx config valid
docker exec nginx nginx -t

# 3 URL E2E (browser): build / admin / logs → OTP → service + auth riêng
```

---

## 6. Kết quả

- ✅ Jenkins, Portainer, Dozzle chạy ổn định sau nginx + Cloudflare Access.
- ✅ Jenkins có 2 lớp auth (Cloudflare OTP + native).
- ✅ Jenkins ra internet được (cài/update plugin OK cho Phase 4).
- ✅ Dữ liệu các service persist qua bind mount (xem PROJECT-CONTEXT).
- ✅ Không còn nợ kỹ thuật: 3 sự cố phát sinh đã xử lý triệt để.

**Phase tiếp theo:** Phase 4 — Service template engine.
