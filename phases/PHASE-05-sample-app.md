# Phase 5 - Sample App + DinD→Host Bridge

> **Status:** ✅ DONE (2026-05-31). E2E verified từ internet.

---

## Mục tiêu & kết quả

Chứng minh trọn vòng đời 1 app trên homelab:

```
DinD build → registry:5000 → host pull → compose up
                                              ↓
Internet → Cloudflare (Access OTP) → tunnel homelab-prod → nginx → sample-api → postgres-shared + redis-shared
```

Tất cả các mắt xích đã verify thật, không mô phỏng.

---

## 1. Quyết định chặn: bridge DinD → host (ADR-013)

**Vấn đề:** ADR-011 chốt build trong DinD (cô lập, không mount host sock). Nhưng app phải chạy trên **host daemon** để join `data-net` (postgres/redis) + `proxy-net` (nginx). DinD daemon và host daemon là 2 kho image riêng → image build xong "kẹt" trong DinD.

**Chọn: Option A — private registry `registry:2`** (loại Option B `docker save|load`).
- A cho versioning + rollback (mỗi build 1 tag) + layer dedup → hợp Phase 6 ops.
- B không cache, không history, mỗi lần full tar.

**Deploy = bán tự động:** Jenkins chỉ build + push + in checklist. User chạy `compose pull && up -d` trên host. → Jenkins KHÔNG chạm host sock, giữ đúng ADR-011.

---

## 2. Registry container

`/srv/infrastructure/registry/docker-compose.yml`:
- image `registry:2`, join `ci-net`, publish `127.0.0.1:5000` (KHÔNG ra ngoài).
- `REGISTRY_STORAGE_DELETE_ENABLED=true` (cho GC ở Phase 6).
- bind mount `./data:/var/lib/registry`.

**Đường tag duy nhất:** `registry:5000/<app>:<tag>` chạy cả 2 phía:
- DinD push: resolve `registry` qua Docker DNS ci-net (IP 172.20.3.x).
- Host pull: `/etc/hosts` thêm `127.0.0.1 registry` → trúng cổng publish.

---

## 3. insecure-registries (registry chạy HTTP nội bộ)

Cả 2 daemon phải khai báo `registry:5000` insecure.

**Host daemon** — `/etc/docker/daemon.json` thêm `"insecure-registries": ["registry:5000"]`.
- Reloadable: `systemctl reload docker` (KHÔNG restart, container không gián đoạn nhờ `live-restore:true`).
- Giữ nguyên `default-address-pools` (dải 172.20.0.0/16) — merge cẩn thận, không clobber.

**DinD daemon** — mount file `dind-daemon.json` vào `jenkins-dind:/etc/docker/daemon.json:ro`.
- KHÔNG override `command` (gotcha 10 - entrypoint tự sinh mTLS).
- insecure-registries của DinD cần **recreate** DinD (không reload được như host).

---

## 4. Jenkins controller build trong DinD

**Vấn đề:** image `jenkins/jenkins:lts-jdk21` KHÔNG có docker CLI → `sh 'docker build'` trong pipeline sẽ fail.

**Sửa:** `Dockerfile.controller` (FROM lts-jdk21 + cài `docker-ce-cli` + `docker-compose-plugin`), image `jenkins-controller-docker:lts-jdk21`. Controller dùng DinD qua `DOCKER_HOST` (build thực thi trong DinD daemon → vẫn cô lập đúng ADR-011).

**Vấn đề TLS:** cert mTLS DinD tự sinh có SAN `DNS:docker, DNS:localhost`, KHÔNG có `jenkins-dind`. Controller verify TLS theo SAN → x509 fail nếu trỏ `tcp://jenkins-dind:2376`.

**Sửa (canonical):** cho `jenkins-dind` network **alias `docker`** trên ci-net, đổi controller `DOCKER_HOST=tcp://docker:2376`. Tên `docker` khớp SAN → TLS verify sạch (không cần `-k`).

Verified: `docker exec jenkins-controller docker version` → Server=27.5.1, không x509.

---

## 5. Template fixes (Phase 4 chưa chạy được với registry)

`Jenkinsfile.tmpl`: tag `registry:5000/${APP_NAME}:${BUILD_NUMBER}` + `:latest`, stage Build→Push→Deploy notice. `${BUILD_NUMBER}`/`${IMAGE}`/`${TAG}` giữ nguyên cho Jenkins runtime (allowlist envsubst không nuốt — gotcha 18).

`docker-compose.tmpl`: `image:` đổi thành `registry:5000/${APP_NAME}:latest`.

`nginx.conf.tmpl` (gotcha 25): tên biến nginx chỉ `[A-Za-z0-9_]`. Cũ `set $upstream_${APP_NAME}` → app có dấu `-` (sample-api) làm cắt biến → "unknown upstream_sample variable". Sửa: `set $upstream ${APP_NAME}:${APP_PORT}; proxy_pass http://$upstream;` (mỗi vhost file riêng, dùng tên cố định an toàn).

`new-app.sh` rollback (gotcha 26): `die()` gọi `exit`, mà `trap rollback ERR` KHÔNG bắt exit; thêm nữa `nginx -t` fail nằm trong `if !` nên ERR không nổ → rollback im lặng, để rác. Sửa: `trap rollback ERR EXIT` + khi thành công `trap - ERR EXIT` (guard `PROVISION_DONE`). Verified rollback dọn sạch DB/Redis/secret/vhost/appdir.

---

## 6. Sample app (dotnet-web)

.NET 8 minimal API, source ở `/srv/apps-src/sample-api/`:
- `/` → JSON (app name, version, status).
- `/health` → liveness "ok".
- `/health/deps` → kết nối THẬT: Postgres `SELECT 1` (Npgsql) + Redis `PING` (StackExchange.Redis). Trả 200 + `{postgres:ok, redis:ok}` hoặc 503.

App parse `DATABASE_URL=postgresql://...` và `REDIS_URL=redis://...` (định dạng create-db.sh/create-redis-user.sh sinh) sang format thư viện (Npgsql cần key-value connstring; Redis cần ConfigurationOptions với User+Password cho ACL).

Dockerfile multi-stage (sdk:8.0 build → aspnet:8.0 runtime, non-root user).

---

## 7. E2E provision + verify

```
sudo /srv/scripts/new-app.sh sample-api --type dotnet-web --subdomain sample \
     --port 8080 --access owner --memory 512M --cpus 1.0
```
→ DB+Redis+secret, render compose/nginx/Jenkinsfile, copy vhost, nginx -t + reload, in checklist CF. Zero rollback.

Build chain (thủ công, sẽ thay bằng Jenkins job khi có Git):
- tar-pipe source vào DinD `/root/build` (KHÔNG docker cp — gotcha 27).
- build trong DinD → push `registry:5000/sample-api:test1`+`:latest`.
- host pull (cùng digest).
- `cd /srv/apps/sample-api && docker compose up -d`.

Verified từng tầng:
- local app: `/health/deps` → postgres ok + redis ok.
- qua nginx (Host: sample.lanhdev.io.vn): full chain OK.
- qua internet: `https://sample.lanhdev.io.vn/health/deps` → 200 (trước Access).
- sau Access: 302 → CF login OTP (khóa đúng).

---

## 8. Cloudflare (phương án C - làm tay)

1. Published application route (homelab-prod): hostname `sample.lanhdev.io.vn`, service `http://nginx:80`, **Path để TRỐNG** (match all). Form này TỰ tạo DNS — KHÔNG tạo CNAME tay trước (trùng → lỗi).
2. Access (Self-hosted): `Homelab - sample-api`, domain `sample.lanhdev.io.vn`, policy Owner only (Email OTP → thanhlanhlit@gmail.com).

---

## 9. Jenkins-SCM (LÀM SAU khi có Git repo)

Cơ chế đã verify gián tiếp (controller build/push thật chạy). Khi có Git:
1. Repo chứa: `app.csproj`, `Program.cs`, `Dockerfile`, `.dockerignore`, `Jenkinsfile` (lấy từ `/srv/apps/sample-api/Jenkinsfile`).
2. Jenkins → New Item → Pipeline → "Pipeline script from SCM" → trỏ repo → Script Path = `Jenkinsfile`.
3. Build job: checkout → docker build (trong DinD) → push registry:5000/sample-api:<BUILD_NUMBER> → in deploy checklist.
4. Host: `cd /srv/apps/sample-api && docker compose pull && docker compose up -d`.

---

## 10. TODO cho Phase 6

- Cron GC registry (`registry garbage-collect`) - blob mồ côi (bridge-smoke, sample-api test tags) tích lại.
- Backup (bind mount ≠ backup).
- Điều tra nhỏ: new-app.sh rollback đã vá nhưng nên review các script khác có cùng pattern `die`+`if !` không.
