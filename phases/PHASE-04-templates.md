# Phase 4 - Service Template Engine

> **Status:** ✅ DONE (2026-05-30)
> Mục tiêu: 1 lệnh `new-app.sh` → DB + Redis + compose + nginx vhost + checklist Cloudflare.

---

## 1. Kết quả

```
sudo /srv/scripts/new-app.sh <app> --type dotnet-web --subdomain <sub> [--port N] \
     [--domain d] [--access owner|public] [--no-db] [--no-redis] [--memory 512M] [--cpus 1.0]
```

Một lệnh làm trọn phần **local**: tạo Postgres DB+user, Redis ACL user, render docker-compose + nginx vhost, copy vhost vào conf.d, `nginx -t` + reload, rồi in checklist Cloudflare để làm tay (phương án C). Container app chưa chạy (chưa có image — Phase 5).

---

## 2. Thành phần

### Templates: `/srv/service-templates/dotnet-web/`

| File | Vai trò |
|------|---------|
| `docker-compose.tmpl` | image, env_file (secret tập trung), networks proxy-net+data-net, resource limits |
| `nginx.conf.tmpl` | server block, lazy-resolve upstream qua biến (gotcha 20) |
| `Jenkinsfile.tmpl` | checkout → build → **Deploy TODO Phase 5** (bridge DinD→host) |
| `app.yml.example` | mẫu input flat-key |

### Scripts: `/srv/scripts/`

| Script | Vai trò |
|--------|---------|
| `generate-app.sh` | PURE renderer: đọc app.yml → render template (envsubst allowlist). KHÔNG tạo DB/Redis, KHÔNG reload nginx |
| `new-app.sh` | Orchestrator: gọi create-db + create-redis + generate-app + nginx + checklist CF. Có `trap ERR` rollback |
| `deprovision-app.sh` | Nâng cấp Phase 4: ngoài DB/Redis/secret, gỡ thêm vhost + app dir + reload nginx (đối xứng new-app) |

### Output mỗi app: `/srv/apps/<app>/`

```
app.yml             input metadata
docker-compose.yml  generated
nginx.conf          generated (bản gốc, copy sang conf.d)
.env.app            config non-secret (port, subdomain...). SECRET KHÔNG ở đây
Jenkinsfile         generated
```

---

## 3. Quyết định kiến trúc (chi tiết: ADR-012)

| Quyết định | Chọn | Lý do |
|-----------|------|-------|
| Cloudflare route | **C - checklist tay** | Không cần lưu API token; an toàn; bấm tay ~3 bước/app |
| Parse app.yml | grep/sed flat-key | Tránh thêm dep `yq` |
| Render | envsubst **allowlist** | Giữ nguyên `$host`/`$remote_addr` của nginx |
| Secret | env_file → `/srv/secrets/apps/<app>.env` | Tập trung 1 chỗ, không copy vào /srv/apps |
| vhost vào conf.d | **copy** (không symlink) | nginx container không mount /srv/apps → symlink dangling |
| upstream nginx | **lazy-resolve qua biến** | vhost load được khi container chưa chạy |

---

## 4. Sự cố đã xử lý triệt để

1. **`host not found in upstream`** — upstream block resolve ngay lúc `nginx -t`; container app chưa tồn tại → fail. Sửa: bỏ upstream block, dùng `resolver 127.0.0.11` + `set $upstream_<app> <app>:port` + `proxy_pass http://$upstream_<app>`. Biến → nginx hoãn resolve tới lúc có request. (Gotcha 20)

2. **Symlink dangling trong container** — định symlink conf.d → /srv/apps/<app>/nginx.conf, nhưng nginx container chỉ mount conf.d/snippets/nginx.conf, KHÔNG mount /srv/apps. Symlink trỏ path không tồn tại trong namespace container → `nginx -t` fail. Sửa: copy file thật. (Gotcha 19)

3. **Rollback sót DB/Redis/secret** — hàm rollback dùng `&&` chain dưới `set -e`; mắt xích đầu (`[[ -e $VHOST ]]`) false làm cả dòng false → các bước sau (deprovision) bị bỏ qua. Sửa: tách `&&` thành `if/fi`. (Gotcha 21)

4. **deprovision không đối xứng** — bản Phase 2 chỉ dọn DB/Redis/secret, để sót vhost + app dir. Nâng cấp: thêm block gỡ vhost (nginx -t trước reload) + app dir.

---

## 5. Smoke test (verified 2026-05-30)

App `smoke01`, chạy `new-app.sh` full:
- ✅ create-db → create-redis → generate-app → nginx -t (successful) → reload → checklist CF. Zero rollback.
- ✅ Verify 4 tầng: secret 600 (DB+REDIS keys), pg db tồn tại, redis ACL `~smoke01:*`, `nginx -T` chứa vhost (config sống, không chỉ disk), tracking row có.
- ✅ deprovision --force: dọn sạch DB/Redis/secret + vhost + app dir + nginx reload. Verify cả 6 đều No such file/rỗng.

---

## 6. Mở (Phase 5)

- **Bridge DinD → host**: image build trong DinD, host docker không thấy. Chốt registry (`registry:2` + insecure-registries) hay `docker save|load`. Đây là `TODO` trong Jenkinsfile.tmpl stage Deploy.
- **keepalive upstream**: mất khi dùng biến lazy-resolve. App nội bộ sau CF không đáng kể; tối ưu sau nếu cần.
