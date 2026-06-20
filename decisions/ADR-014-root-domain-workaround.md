# ADR-014 — Root domain workaround

> Trích từ `PHASE-05b-my-portfolio.md`, tách riêng theo convention ADR.

## Bối cảnh

`new-app.sh` thiết kế cho subdomain (truyền `--subdomain`). Hỗ trợ root domain trực tiếp
sẽ phải:
- Validate `--subdomain ""` riêng
- Tạo nhánh logic trong template render
- Sửa checklist CF

## Quyết định

Không sửa script. Workaround = `--subdomain www` + sửa `server_name` tay sau khi script
chạy xong.

## Lý do

- Root domain là case hiếm (chỉ portfolio chính)
- Workaround chỉ 1 lệnh `sed` + 1 lệnh reload — đơn giản hơn sửa script
- Giữ script lean, không sinh edge case khó test

## Cách làm (gotcha G29)

`new-app.sh` không hỗ trợ root domain native. Truyền `--subdomain ""` báo lỗi validation.

1. `--subdomain www` (script sinh `www.<domain>` vhost bình thường)
2. ```bash
   sudo sed -i 's/server_name www\.<domain>;/server_name <domain> www.<domain>;/' \
     /srv/infrastructure/nginx/conf.d/<app>.conf
   ```
3. `docker exec nginx nginx -t && docker exec nginx nginx -s reload`
4. Cloudflare tạo 2 routes: 1 root (subdomain trống), 1 `www`
