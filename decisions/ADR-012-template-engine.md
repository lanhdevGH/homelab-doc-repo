# ADR-012: Service Template Engine — design decisions

**Status:** Accepted
**Date:** 2026-05-30
**Context:** Phase 4 — tự động hoá provision app mới (DB + Redis + compose + nginx + Cloudflare).

---

## Decision 1 — Cloudflare route: phương án C (checklist tay)

**Quyết định:** Script làm trọn phần local rồi in checklist các bước Cloudflare để làm tay. KHÔNG gọi Cloudflare API.

**Phương án loại:**
- **A (wildcard `*.domain` + 1 Access policy chung):** zero-CF mỗi app mới, nhưng phải dùng 1 policy chung cho mọi app nội bộ. Loại vì muốn giữ Access policy riêng từng app.
- **B (Cloudflare API tự động):** linh hoạt nhất nhưng phải lưu scoped API token vào master.env (thêm secret + thêm điểm gãy + rollback API).

**Lý do chọn C:** không thêm secret, không thêm điểm gãy. Đổi lại bấm tay ~3 bước/app (~30s). Tunnel remote-managed (token) nên checklist hướng dashboard. Nếu sau cần quy mô lớn → nâng lên B.

---

## Decision 2 — Parse app.yml bằng grep/sed (không yq)

Format flat-key (`key: value`), hàm `yval` cắt value + strip nháy/comment/space. Tránh cài thêm binary `yq` vào host chỉ để đọc YAML phẳng.

---

## Decision 3 — envsubst với allowlist tường minh

**Quyết định:** `envsubst '${APP_NAME} ${APP_PORT} ${SUBDOMAIN} ${DOMAIN} ${APP_MEMORY} ${APP_CPUS} ${TYPE}'`.

**Lý do:** envsubst trần thay MỌI `$var` → nuốt sạch `$host`, `$remote_addr`, `$proxy_add_x_forwarded_for` của nginx. Allowlist chỉ thay biến của mình, để nguyên biến runtime nginx. (Gotcha 18)

---

## Decision 4 — Secret tập trung, không copy vào /srv/apps

docker-compose dùng `env_file: /srv/secrets/apps/<app>.env` (file 600 do create-db/create-redis sinh). `/srv/apps/<app>/.env.app` chỉ chứa config non-secret. Secret sống đúng 1 nơi, quyền chặt.

---

## Decision 5 — vhost COPY vào conf.d, không symlink

**Quyết định:** new-app.sh copy `nginx.conf` → `/srv/infrastructure/nginx/conf.d/<app>.conf`.

**Lý do:** nginx chạy trong container chỉ mount conf.d + snippets + nginx.conf, KHÔNG mount /srv/apps. Symlink trỏ /srv/apps/<app>/nginx.conf → dangling trong namespace container → nginx -t fail. Cái lợi "1 nguồn sự thật" của symlink mất nghĩa vì conf đổi đằng nào cũng phải reload. (Gotcha 19)

**Hệ quả:** `/srv/apps/<app>/nginx.conf` là bản gốc; conf.d là bản sao do script quản. Regenerate = copy đè.

---

## Decision 6 — Lazy-resolve upstream qua biến

**Quyết định:** Không dùng `upstream { server <app>:port; }` block. Dùng:
```nginx
resolver 127.0.0.11 valid=10s ipv6=off;
set $upstream_<app> <app>:port;
proxy_pass http://$upstream_<app>;
```

**Lý do:** upstream block resolve DNS ngay lúc load config → container app chưa chạy (chưa có image, Phase 5) → `host not found in upstream` → nginx từ chối load. Đưa target vào biến → nginx hoãn resolve tới lúc có request → vhost load được trước khi container tồn tại. (Gotcha 20)

**Trade-off:** mất `keepalive` của upstream block. Không đáng kể với app nội bộ sau Cloudflare.

---

## Decision 7 — Rollback an toàn (trap ERR + if/fi)

new-app.sh dùng `trap rollback ERR`, gọi deprovision-app.sh --force + gỡ vhost + xoá app dir. Cờ `PROVISION_DONE=1` tắt trap khi xong.

Trong hàm rollback KHÔNG dùng `&&` chain: dưới `set -e`, mắt xích cuối false làm cả dòng false → bỏ qua bước sau. Dùng `if [[...]]; then ... fi`. (Gotcha 21)
