# Phase 5b — App thật đầu tiên: `my-portfolio` qua Jenkins CI/CD

> **Hoàn thành:** 2026-06-08
> **Mục tiêu:** Deploy app thật đầu tiên (`my-portfolio`, .NET 10 modular monolith) lên domain chính
> `lanhdev.io.vn` qua flow Jenkins↔GitHub CI/CD đã thống nhất ở Phase 5.

---

## 1. Bối cảnh

Phase 5 đã verify được cơ chế bridge DinD↔registry↔host bằng `sample-api` (demo). Phase 5b
là **lần đầu tiên** chạy trọn vòng đời với app thực tế:

- Repo private trên GitHub (`lanhdevGH/my-portfolio`)
- Deploy lên **root domain** (không phải subdomain — case mới chưa gặp ở Phase 5)
- App có **migration tự động khi start** + module Identity tự seed admin
- Verify từ internet → HTTP/2 200 trên cả `lanhdev.io.vn` và `www.lanhdev.io.vn`

Trạng thái cuối phase: bootstrap + build tay đã xong, Jenkins Pipeline job đang trong quá trình
setup (G3-J4 còn dang dở vì thiếu plugin).

---

## 2. App `my-portfolio` — đặc điểm

| Thuộc tính | Giá trị |
|------------|---------|
| Stack | .NET 10 modular monolith |
| Modules | WebUI + Blog, Catalog, Contact, Experience, Identity, Portfolio, Profile |
| Frontend assets | Node/npm build trong Docker (multi-stage) |
| Port | `8080` (mặc định, không có `UseUrls` override) |
| DB | Postgres (Npgsql) — auto-migrate khi start |
| Redis | Không dùng (`--no-redis`) |
| Access | `public` (portfolio công khai; admin do module Identity tự lo) |
| Domain | **Root** `lanhdev.io.vn` + `www.lanhdev.io.vn` |

---

## 3. Các bước đã làm (verified)

### B0 — Verify cổng app

```bash
grep -rin "ASPNETCORE_URLS\|UseUrls\|\"Urls\"\|Kestrel" \
  /srv/apps-src/my-portfolio --include=*.cs --include=*.json | grep -vi test | head
```

Không có override → cổng mặc định 8080.

### B1 — `new-app.sh` với subdomain `www`

```bash
sudo /srv/scripts/new-app.sh my-portfolio \
  --type dotnet-web \
  --subdomain www --port 8080 --access public --no-redis
```

→ Sinh: Postgres DB `my_portfolio` + user, secret file, `/srv/apps/my-portfolio/` (compose +
nginx + Jenkinsfile), copy vhost vào nginx conf.d, reload.

### B1b — Sửa vhost cho root domain (G29)

`new-app.sh` không hỗ trợ root domain trực tiếp. Sửa `server_name` để nhận cả root + www:

```bash
sudo sed -i 's/server_name www\.lanhdev\.io\.vn;/server_name lanhdev.io.vn www.lanhdev.io.vn;/' \
  /srv/infrastructure/nginx/conf.d/my-portfolio.conf
docker exec nginx nginx -t && docker exec nginx nginx -s reload
```

### B2 — Connection string vào secret

`create-db.sh` sinh `DB_HOST/DB_PORT/DB_PASSWORD/DATABASE_URL` nhưng .NET cần
`ConnectionStrings__DefaultConnection` (G30):

```bash
# Trích password từ DATABASE_URL có sẵn
DB_PWD=$(sudo grep '^DATABASE_URL=' /srv/secrets/apps/my-portfolio.env | \
  sed 's|.*://[^:]*:\([^@]*\)@.*|\1|')

# Append connection string (lưu ý dấu __ = : trong .NET key)
sudo tee -a /srv/secrets/apps/my-portfolio.env <<EOF

# .NET connection string override
ConnectionStrings__DefaultConnection=Host=postgres-shared;Port=5432;Database=my_portfolio;Username=my_portfolio;Password=${DB_PWD};Include Error Detail=true
EOF
```

### B4 — Build tay lần đầu

```bash
# Copy source vào DinD bằng tar-pipe (G27)
cd /srv/apps-src/my-portfolio
tar czf - . | docker exec -i jenkins-dind sh -c \
  'mkdir -p /root/build/my-portfolio && tar xzf - -C /root/build/my-portfolio'

# Build + tag latest + push
docker exec jenkins-dind docker build -t registry:5000/my-portfolio:1 /root/build/my-portfolio
docker exec jenkins-dind docker push registry:5000/my-portfolio:1
docker exec jenkins-dind docker tag registry:5000/my-portfolio:1 registry:5000/my-portfolio:latest
docker exec jenkins-dind docker push registry:5000/my-portfolio:latest

# Host pull + up (PHẢI sudo vì secret 600 — G28)
cd /srv/apps/my-portfolio
sudo docker compose pull
sudo docker compose up -d
```

### B5 — Cloudflare (2 routes)

Trong CF Zero Trust → Tunnels → `homelab-prod` → Public Hostname → Add **2 lần**:

| Route | Subdomain | Domain | Service |
|-------|-----------|--------|---------|
| 1 | *(trống)* | `lanhdev.io.vn` | `http://nginx:80` |
| 2 | `www` | `lanhdev.io.vn` | `http://nginx:80` |

→ CF tự tạo CNAME. Verify:
```bash
curl -I https://lanhdev.io.vn         # HTTP/2 200 ✓
curl -I https://www.lanhdev.io.vn     # HTTP/2 200 ✓
```

---

## 4. Setup Jenkins Pipeline job (đang dở dang ở J3)

### J1 — Đưa Jenkinsfile vào repo ✅

```bash
sudo cp /srv/apps/my-portfolio/Jenkinsfile /srv/apps-src/my-portfolio/Jenkinsfile
cd /srv/apps-src/my-portfolio
git add Jenkinsfile && git commit -m "ci: add Jenkinsfile" && git push
```

### J2 — Credential GitHub vào Jenkins ✅

Manage Jenkins → Credentials → System → Global → Add:
- Kind: `Username with password`
- Username: `lanhdevGH`
- Password: PAT `homelab-jenkins` (classic, scope `repo`)
- ID: `github-homelab`

### J3 — Cài Pipeline + Git plugin (G31) ⚠️ Phát hiện mới

Jenkins controller image `jenkins/jenkins:lts-jdk21` (Phase 5) **không cài sẵn**:
- Pipeline suite
- Git plugin

→ New Item chỉ thấy `Freestyle project`, không có `Pipeline`. SCM dropdown chỉ có `None`.

**Fix:** Manage Jenkins → Plugins → Available plugins → cài:
- ☑ **Pipeline** (`workflow-aggregator` — suite, kéo theo Pipeline: API, Step API, SCM Step, Job, Groovy)
- ☑ **Pipeline: Stage View**
- ☑ **Git plugin**

Tick "Restart Jenkins when installation is complete" → đợi restart.

### J3 (tiếp) — Tạo Pipeline job

Sau khi plugin cài xong:

1. **New Item** → `my-portfolio` → **Pipeline** → OK
2. Tab **Build Triggers:** ☑ Poll SCM → `H/2 * * * *`
3. Tab **Pipeline:**
   - Definition: `Pipeline script from SCM`
   - SCM: `Git`
   - Repository URL: `https://github.com/lanhdevGH/my-portfolio.git`
   - Credentials: `github-homelab`
   - Branches: `*/main`
   - Script Path: `Jenkinsfile`
4. **Save** → **Build Now** → verify Console Output

### J4 — Verify build + deploy

Sau khi Jenkins báo "Finished: SUCCESS":

```bash
cd /srv/apps/my-portfolio
sudo docker compose pull
sudo docker compose up -d
sudo docker logs my-portfolio --tail 30
```

---

## 5. Vòng lặp ngày thường

```bash
# Máy local
git add . && git commit -m "..." && git push

# Homelab (sau khi Jenkins build xong, có thông báo / check Build History)
cd /srv/apps/my-portfolio
sudo docker compose pull && sudo docker compose up -d
```

---

## 6. Rollback

```bash
# Tag build cũ thành :latest + push
docker exec jenkins-dind docker tag registry:5000/my-portfolio:<BUILD_NUMBER> registry:5000/my-portfolio:latest
docker exec jenkins-dind docker push registry:5000/my-portfolio:latest

cd /srv/apps/my-portfolio
sudo docker compose pull && sudo docker compose up -d
```

---

## 7. Kiểm tra registry (chuẩn bị Phase 6 GC)

```bash
# Liệt kê tất cả repo
curl -s http://127.0.0.1:5000/v2/_catalog | jq

# Tag của 1 image
curl -s http://127.0.0.1:5000/v2/my-portfolio/tags/list | jq

# Digest của tag
curl -sI http://127.0.0.1:5000/v2/my-portfolio/manifests/latest \
  -H "Accept: application/vnd.docker.distribution.manifest.v2+json" \
  | grep -i docker-content-digest

# Size registry trên host
sudo du -sh /srv/infrastructure/registry/data/

# Size DinD (build cache + tagged images)
sudo du -sh /srv/infrastructure/jenkins/dind_data/

# Image trong DinD
docker exec jenkins-dind docker images
docker exec jenkins-dind docker images registry:5000/my-portfolio
docker exec jenkins-dind docker system df

# Dọn dangling DinD (an toàn — chỉ xóa untagged)
docker exec jenkins-dind docker image prune -f
docker exec jenkins-dind docker builder prune -f
```

> **Lưu ý:** Mỗi Jenkins build push CẢ `:<BUILD_NUMBER>` lẫn `:latest`. Tag số tích lũy theo
> thời gian → cần GC ở Phase 6. Registry KHÔNG tự dọn — phải chạy `garbage-collect` thủ công
> (config `DELETE_ENABLED` đã bật sẵn từ Phase 5).

---

## 8. Quyết định kiến trúc (mới ở phase này)

### ADR-014 — Root domain workaround

`new-app.sh` thiết kế cho subdomain (truyền `--subdomain`). Hỗ trợ root domain trực tiếp
sẽ phải:
- Validate `--subdomain ""` riêng
- Tạo nhánh logic trong template render
- Sửa checklist CF

→ **Quyết định:** không sửa script. Workaround = `--subdomain www` + sửa `server_name` tay
sau khi script chạy xong. Lý do:
- Root domain là case hiếm (chỉ portfolio chính)
- Workaround chỉ 1 lệnh `sed` + 1 lệnh reload — đơn giản hơn sửa script
- Giữ script lean, không sinh edge case khó test

### ADR-015 — Connection string env override thay vì sửa appsettings.json

`create-db.sh` sinh `DB_*` vars chung — không match `ConnectionStrings:DefaultConnection`
của .NET. Có 3 lựa chọn:

| Lựa chọn | Trade-off |
|----------|-----------|
| A. Sửa `create-db.sh` sinh thêm `ConnectionStrings__...` cho .NET | Script biết stack → vi phạm separation |
| B. Sửa `appsettings.json` trong code đọc `DB_*` | Phải sửa code mỗi app |
| **C. Append biến vào secret file sau B1** | App giữ nguyên, infra giữ nguyên |

**Chọn C.** Pattern tổng quát: mỗi app sau `new-app.sh` cần "wire" biến env theo stack riêng,
append vào `/srv/secrets/apps/<app>.env`. Sẽ document pattern này trong template README.

---

## 9. Gotchas mới

### G28 — Compose phải chạy `sudo` vì secret file `600 root:root`

Secret tại `/srv/secrets/apps/<app>.env` permission `600 root:root` (đúng nguyên tắc bảo mật).
Docker daemon là root nên đọc được, nhưng `docker compose` CLI chạy với user thường
(`lanhnt47`) sẽ fail với `permission denied` khi tải compose file vì compose CLI đọc file
trước khi gọi daemon.

Triệu chứng:
```
open /srv/secrets/apps/my-portfolio.env: permission denied
Error response from daemon: No such container: my-portfolio
```

**Fix:** Luôn `sudo docker compose ...` cho mọi app dùng env_file từ /srv/secrets/.

### G29 — `new-app.sh` không hỗ trợ root domain native

Truyền `--subdomain ""` báo lỗi validation. Workaround:
1. `--subdomain www` (script sinh `www.<domain>` vhost bình thường)
2. `sed -i 's/server_name www\.<domain>;/server_name <domain> www.<domain>;/' /srv/infrastructure/nginx/conf.d/<app>.conf`
3. `docker exec nginx nginx -t && docker exec nginx nginx -s reload`
4. CF tạo 2 routes: 1 root (`""`), 1 `www`

### G30 — Connection string template có literal `<DB_PASSWORD>` chưa thay

Lệnh `tee -a <<EOF ... Password=<DB_PASSWORD> ... EOF` mà không expand biến → file chứa
literal `<DB_PASSWORD>`, app fail với `password authentication failed`.

**Fix đúng:** trích password trước, dùng `${VAR}` trong heredoc (không quote `EOF` để expand):
```bash
DB_PWD=$(sudo grep '^DATABASE_URL=' /srv/secrets/apps/<app>.env | sed 's|.*://[^:]*:\([^@]*\)@.*|\1|')
sudo tee -a /srv/secrets/apps/<app>.env <<EOF
ConnectionStrings__DefaultConnection=Host=postgres-shared;...;Password=${DB_PWD};...
EOF
```

Hoặc sửa sau khi đã ghi sai:
```bash
sudo sed -i "s|Password=<DB_PASSWORD>|Password=${DB_PWD}|" /srv/secrets/apps/<app>.env
```

### G31 — Jenkins LTS image không có Pipeline + Git plugin sẵn

`jenkins/jenkins:lts-jdk21` (image controller Phase 5) chỉ có core, không có:
- Pipeline suite (`workflow-aggregator`)
- Git plugin

Triệu chứng: New Item chỉ thấy Freestyle, SCM dropdown chỉ có None.

**Fix một lần:** Manage Jenkins → Plugins → cài "Pipeline" (suite) + "Pipeline: Stage View" +
"Git plugin" → tick "Restart when complete".

**Đề xuất Phase 5c hoặc Phase 6:** thêm vào `Dockerfile.controller` (đã có sẵn — chỉ thêm
`RUN jenkins-plugin-cli --plugins workflow-aggregator git pipeline-stage-view`) để mọi
controller rebuild đã sẵn plugin, không cần install qua UI.

---

## 10. Cập nhật PROJECT-CONTEXT

Sau khi `j3 + j4` xong, cập nhật trong `PROJECT-CONTEXT-phare5.md`:

- **Containers state:** đổi dòng sample-api → thêm `my-portfolio` (image `registry:5000/my-portfolio:1`)
- **Cloudflare:** thêm 2 routes (root + www) → nginx → my-portfolio
- **Phase status table:** thêm dòng Phase 5b ✅, mở Phase 5c (Dockerfile.controller có plugins) hoặc gộp vào Phase 6
- **Gotchas catalogue:** thêm G28-G31

---

## 11. TODO còn lại

- [ ] J3 — cài Pipeline + Git plugin
- [ ] J3 — tạo Pipeline job từ SCM
- [ ] J4 — Build Now → verify Console Output success
- [ ] J4 — `sudo docker compose pull && up -d` → verify lanhdev.io.vn vẫn 200
- [ ] (Phase 5c hoặc 6) sửa `Dockerfile.controller` cài sẵn plugin → rebuild controller image
- [ ] (Phase 6) registry GC cron + DinD prune cron
- [ ] (Phase 6) backup `/srv/databases/postgres/data` + secret + jenkins_home
