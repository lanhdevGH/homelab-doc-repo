# ADR-015 — Connection string env override thay vì sửa appsettings.json

> Trích từ `PHASE-05b-my-portfolio.md`, tách riêng theo convention ADR.

## Bối cảnh

`create-db.sh` sinh `DB_*` vars chung — không match `ConnectionStrings:DefaultConnection`
của .NET.

## Các lựa chọn

| Lựa chọn | Trade-off |
|----------|-----------|
| A. Sửa `create-db.sh` sinh thêm `ConnectionStrings__...` cho .NET | Script biết stack → vi phạm separation |
| B. Sửa `appsettings.json` trong code đọc `DB_*` | Phải sửa code mỗi app |
| **C. Append biến vào secret file sau bước tạo app** | App giữ nguyên, infra giữ nguyên |

## Quyết định

**Chọn C.** Pattern tổng quát: mỗi app sau `new-app.sh` cần "wire" biến env theo stack
riêng, append vào `/srv/secrets/apps/<app>.env`.

## Cách làm (gotcha G30)

Trích password trước, dùng `${VAR}` trong heredoc không quote `EOF` để expand:

```bash
DB_PWD=$(sudo grep '^DATABASE_URL=' /srv/secrets/apps/<app>.env | \
  sed 's|.*://[^:]*:\([^@]*\)@.*|\1|')

sudo tee -a /srv/secrets/apps/<app>.env <<EOF

ConnectionStrings__DefaultConnection=Host=postgres-shared;Port=5432;Database=<db>;Username=<user>;Password=${DB_PWD};Include Error Detail=true
EOF
```

Lưu ý: `tee -a <<EOF` mà quote `'EOF'` sẽ không expand biến → file chứa literal
`${DB_PWD}` hoặc `<DB_PASSWORD>` thay vì giá trị thật, gây lỗi
`password authentication failed`.
