# ADR-019 — Log ứng dụng tập trung tại `/srv/logs/<app>/`

> Ngày: 2026-07-29 | Trạng thái: Accepted | Liên quan: ADR-015, G45

## Bối cảnh

App .NET dùng Serilog ghi file vào `ContentRootPath/Logs` (mặc định `appsettings.json`:
`Logging:LogFilePath = "Logs"`). Path này nằm **trong container** → mất sạch mỗi lần
`docker compose up -d --force-recreate` (tức mỗi lần deploy, theo ADR-013).

Verify thực tế trên `my-portfolio`: `/app/Logs/log-20260729.txt` tồn tại trong container,
không có bản sao nào trên host.

## Quyết định

Log file ghi ra **host** tại `/srv/logs/<app>/`, bind-mount vào `/app/logs` trong container.
Cấu hình bằng **env var**, KHÔNG sửa code app:

```yaml
environment:
  Logging__LogFilePath: /app/logs
volumes:
  - /srv/logs/${APP_NAME}:/app/logs
```

Owner log dir: `<APP_UID>:<APP_UID>` mode `755` (mặc định `1654` — chuẩn `$APP_UID` của
image .NET runtime).

## Lý do

- Code app `LoggingExtensions.cs` **đã hỗ trợ sẵn** absolute path (`Path.IsPathRooted` check)
  → zero code change, đúng tinh thần ADR-015 (wire bằng env, tách app khỏi infra)
- Log sống sót qua deploy/rollback/recreate
- Đọc log không cần `docker exec`, không cần sudo (mode 755, file 644)
- Dozzle không ảnh hưởng: Serilog vẫn `WriteTo.Console()`
- Rotation do Serilog lo (`RollingInterval.Day` + `retainedFileCountLimit: 30`) →
  KHÔNG cần logrotate của host

## Các lựa chọn đã cân nhắc

| Lựa chọn | Trade-off |
|---|---|
| Named volume Docker | Vẫn phải `docker volume inspect` để tìm path, khó backup/grep |
| Chỉ dùng json-file driver + Dozzle | Mất format Serilog (CorrelationId, FileName:LineNumber), giới hạn 10m×3 |
| Sửa `appsettings.json` trong repo | Phải sửa code mỗi app, hardcode path infra vào source |
| **Bind mount + env override** | ✅ Chọn |

## Owner `1654` dù container hiện chạy root

`my-portfolio` Dockerfile chưa có `USER` → container chạy uid 0, ghi được mọi nơi.
Vẫn chown `1654` để khi siết Dockerfile thành `USER $APP_UID` thì **không phải làm lại gì**.

> ⚠️ TODO bảo mật riêng: `my-portfolio` là app public internet-facing đang chạy root
> trong container. Cần thêm `USER $APP_UID` vào Dockerfile — tách khỏi thay đổi này.

## Deprovision

`deprovision-app.sh` **KHÔNG tự xóa** `/srv/logs/<app>`, chỉ in cảnh báo + lệnh xóa tay.
Đối xứng chính sách Garage data (ADR-018): script không tự hủy data.

## Thay đổi kèm theo

| File | Thay đổi |
|---|---|
| `service-templates/dotnet-web/docker-compose.tmpl` | +`Logging__LogFilePath`, +`volumes` |
| `scripts/new-app.sh` | +`LOGS_DIR`, +`--uid` (default 1654), +tạo/chown log dir, +rollback dọn dir rỗng, +`uid:` vào `app.yml`, +dòng `logs:` trong checklist |
| `scripts/deprovision-app.sh` | +cảnh báo log dir được giữ lại |
| `generate-app.sh` | **Không đổi** (PURE generator, không được có side-effect `mkdir`) |

## Verified (2026-07-29)

- `my-portfolio`: mount `rw=true`, `WRITABLE`, log sinh thật trên host sau request, `/app/Logs` cũ biến mất
- E2E `logtest01`: rollback dọn dir rỗng ✓ | happy path uid 1654 ✓ | deprovision giữ file ✓
