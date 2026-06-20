# HANDOFF — Deploy `my-portfolio` (Jenkins↔GitHub CI/CD)

> Dán file này vào chat mới để tiếp tục đúng chỗ. Bối cảnh: homelab Phase 5 xong,
> đang bootstrap app thật đầu tiên qua flow CI/CD đã thống nhất.

---

## Mục tiêu

Deploy repo **`https://github.com/lanhdevGH/my-portfolio.git`** (private) lên homelab
theo flow CI/CD đã chốt (kiểu **B — per-app render Jenkinsfile từ template**).

---

## Flow đã thống nhất (kiểu B)

### Bootstrap (chạy MỘT lần / dự án)
```
[LOCAL]   Code + Dockerfile + .dockerignore (đã có sẵn trong repo)
   ↓
[HOMELAB] sudo new-app.sh <app> --subdomain <sub> --port <N> --access <owner|public> [--no-db|--no-redis]
            → Postgres DB+user, (Redis nếu cần), secret /srv/secrets/apps/<app>.env
            → render /srv/apps/<app>/ (docker-compose.yml, nginx.conf, Jenkinsfile, app.yml)
            → copy vhost vào nginx conf.d + nginx -t + reload
            → in checklist Cloudflare (route + Access) — LÀM TAY
   ↓
[→ REPO]  scp homelab:/srv/apps/<app>/Jenkinsfile  ./   (đưa Jenkinsfile vào repo)
   ↓
[LOCAL]   git add/commit/push  (Code + Dockerfile + Jenkinsfile lên GitHub)
   ↓
[HOMELAB] Jenkins: New Pipeline job → "Pipeline script from SCM"
            → Git repo private (+ credential PAT) → branch main
            → Script Path: Jenkinsfile → Poll SCM: H/2 * * * *
   ↓
          làm CF checklist (route + Access nếu cần)
```

### Vòng lặp thường ngày (3 lệnh git)
```
[LOCAL]   git add . && git commit -m "..." && git push
   ↓
[HOMELAB] Jenkins poll thấy commit (≤2 phút) → checkout → đọc Jenkinsfile
            → docker build trong DinD → push registry:5000/<app>:<BUILD_NUMBER> + :latest
            → in "Deploy checklist"
   ↓
[HOMELAB] host (TAY — ADR-011/013, Jenkins KHÔNG chạm host sock):
            cd /srv/apps/<app> && docker compose pull && docker compose up -d
   ↓
[INTERNET] CF (Access nếu owner) → tunnel → nginx → <app> → Postgres
```

### Rollback một deploy
```
[HOMELAB] host:
  docker tag registry:5000/<app>:<PREV_BUILD> registry:5000/<app>:latest
  cd /srv/apps/<app> && docker compose up -d
```

### Khi nào chạy `new-app.sh`?
- ✅ Tạo app MỚI (DB/Redis/vhost/CF lần đầu) — chạy 1 lần/dự án
- ❌ Đổi code → chỉ `git push` + `compose pull && up -d`
- ❌ Deploy bản mới / rollback → thao tác host, không chạm new-app.sh
- Xóa app hẳn → `deprovision-app.sh <app>`

---

## Trạng thái Jenkins↔GitHub (từ PROJECT-CONTEXT-phare5)

- Git = GitHub, repo **private**. Trigger = **Poll SCM H/2** (KHÔNG webhook — Jenkins sau CF Access OTP).
- Bước 1 (repo + PAT): **XONG** — đã tạo PAT classic scope `repo` tên `homelab-jenkins`.
- Bước 2 (thêm credential GitHub vào Jenkins): **CHƯA**.
- Bước 3 (tạo Pipeline job from SCM, poll H/2): **CHƯA**.
- Bước 4 (Build Now + verify): **CHƯA**.

> Lưu ý: bản clone tay ở `/srv/apps-src/` chỉ để soi/build tay. **Jenkins dùng credential
> riêng trong Jenkins** (Manage Jenkins → Credentials), KHÔNG dùng token trong git config bản clone.

---

## Phân tích repo my-portfolio (ĐÃ SOI)

- **Stack:** .NET 10 modular monolith. WebUI (`MyrProject.WebUI`) + modules
  (Blog/Catalog/Contact/Experience/**Identity**/Portfolio/Profile) + shared (Kernel/Infrastructure).
  Frontend assets build bằng Node/npm trong Docker.
- **Dockerfile:** ĐÃ CÓ, multi-stage chuẩn, self-contained (npm ci + npm build + dotnet publish).
  Jenkins chỉ cần `docker build .`. KHỚP flow.
- **Port:** `EXPOSE 8080` → `APP_PORT=8080`.
- Source clone tại: `/srv/apps-src/my-portfolio` (đã `chown lanhnt47:lanhnt47 /srv/apps-src`).

### DB
- App cần **Postgres** (Npgsql). Connection string đọc từ `ConnectionStrings:DefaultConnection`.
- `appsettings.json` hardcode dev-local: `Host=localhost;Port=5479;Database=my_blog;Username=admin;Password=password123;Include Error Detail=true`.
- **App TỰ migrate khi start** (auto-migrate). DB owner = app user → đủ quyền tạo bảng. ✓

### Redis
- App có ý định dùng nhưng **CHƯA tích hợp** → dùng `--no-redis`.
  Sau này tích hợp thì chạy bổ sung `create-redis-user.sh my-portfolio`.

### Access
- **`--access public`** (portfolio là trang công khai; khu admin do module Identity tự lo auth).
- ⚠️ An ninh: Identity là lớp phòng thủ DUY NHẤT cho admin → đảm bảo mật khẩu mạnh, KHÔNG để default admin/password.

---

## CÁCH NỐI DB (đã chốt — Cách B: thêm biến vào secret, KHÔNG sửa code)

`create-db.sh` sinh `DB_HOST/DB_PORT/DB_NAME/DB_USER/DB_PASSWORD/DATABASE_URL` —
KHÔNG khớp key app cần (`ConnectionStrings:DefaultConnection`).

→ Thêm **1 dòng** vào `/srv/secrets/apps/my-portfolio.env` (env override .NET, `__` = `:`):
```
ConnectionStrings__DefaultConnection=Host=postgres-shared;Port=5432;Database=my_portfolio;Username=my_portfolio;Password=<DB_PASSWORD>;Include Error Detail=true
```
- App đọc qua `env_file` → override appsettings.json → kết nối `postgres-shared`.
- `appsettings.json` trong repo GIỮ NGUYÊN localhost (chỉ dùng khi dev local).
- Secret KHÔNG vào Git, nằm ở `/srv/secrets/apps/` (đúng nguyên tắc homelab).
- Tên DB: `my-portfolio` → Postgres đổi `-`→`_` = `my_portfolio`.

---

## CÁC BƯỚC TIẾP THEO (làm theo thứ tự)

### B0 — Kiểm cổng app (chắc chắn listen 8080)
```bash
grep -rin "ASPNETCORE_URLS\|UseUrls\|\"Urls\"\|Kestrel" \
  /srv/apps-src/my-portfolio --include=*.cs --include=*.json | grep -vi test | head
```
Không có dòng ép cổng khác → mặc định 8080, khớp `--port 8080`.

### B1 — Tạo hạ tầng (chạy new-app.sh)
```bash
sudo /srv/scripts/new-app.sh my-portfolio --subdomain portfolio --port 8080 --access public --no-redis
```
Paste TOÀN BỘ output, đặc biệt:
- có rollback/lỗi không (trap ERR EXIT — gotcha 26),
- phần checklist Cloudflare,
- `nginx -t` OK.
→ KHÔNG làm checklist CF vội (soi cùng Claude — `public` có thể khác `owner`).

### B2 — Thêm connection string vào secret
Sau khi B1 sinh `/srv/secrets/apps/my-portfolio.env`:
```bash
# đọc DB_PASSWORD rồi append (Claude sẽ đưa lệnh chính xác sau khi xem file thật)
sudo grep '^DB_PASSWORD=' /srv/secrets/apps/my-portfolio.env
```
Rồi append dòng `ConnectionStrings__DefaultConnection=...` (format ở trên).

### B3 — Kiểm compose render có `env_file` trỏ đúng secret
```bash
cat /srv/apps/my-portfolio/docker-compose.yml
```
Xác nhận có `env_file: /srv/secrets/apps/my-portfolio.env` (hoặc tương đương).

### B4 — Build tay lần đầu (verify app chạy được trước khi nối Jenkins)
Build trong DinD → push registry → host compose pull && up → kiểm `portfolio.lanhdev.io.vn`.
(Claude đưa lệnh chi tiết sau B3.)

### B5 — Nối Jenkins (bước 2-3-4 của Jenkins↔GitHub)
- Credential GitHub (user + PAT) vào Jenkins
- Pipeline job from SCM, poll H/2, Script Path Jenkinsfile
- Build Now → verify

---

## Gotchas liên quan (từ project context)

- **G18 envsubst allowlist:** render template chỉ thay `${APP_NAME}` (+app vars); GIỮ `${BUILD_NUMBER}`, `${IMAGE}`, `${TAG}` cho Jenkins runtime. `envsubst` trần nuốt sạch.
- **G25 nginx var name:** dùng `set $upstream <app>:<port>` (không `set $upstream_<app>` vì `-` cắt biến).
- **G19 vhost COPY không symlink** vào conf.d.
- **G20 nginx upstream lazy-resolve:** resolver 127.0.0.11 + biến.
- **G26 new-app.sh rollback:** trap rollback ERR EXIT; success trap - ERR EXIT.
- **G27 docker cp vào DinD silent-fail:** dùng tar-pipe.
- **ADR-011/013:** Jenkins KHÔNG chạm host docker sock. Deploy bán tự động (host chạy compose tay).
- Registry: `registry:5000`, host có `/etc/hosts` dòng `127.0.0.1 registry` + insecure-registries.

---

## Lệnh chạy NGAY khi vào chat mới

```bash
# 0. xác nhận state
ls -la /srv/apps-src/my-portfolio
ls -la /srv/apps/my-portfolio/ 2>/dev/null || echo "app dir chưa tạo (đúng — chưa chạy new-app.sh)"

# B0 kiểm cổng
grep -rin "ASPNETCORE_URLS\|UseUrls\|\"Urls\"\|Kestrel" \
  /srv/apps-src/my-portfolio --include=*.cs --include=*.json | grep -vi test | head
```
Rồi chạy **B1** và paste output.
