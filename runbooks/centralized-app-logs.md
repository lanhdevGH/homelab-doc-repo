# Runbook — Log ứng dụng tập trung `/srv/logs/<app>/`

> Ngày: 2026-07-29 | Quyết định: ADR-019 | Gotcha mới: G45

## Tóm tắt

Log Serilog của app .NET ghi ra host tại `/srv/logs/<app>/` thay vì trong container.
App mới: `new-app.sh` lo tự động. App đã tồn tại: làm tay theo mục 2.

## 1. App mới — tự động

```bash
sudo /srv/scripts/new-app.sh <app> --type dotnet-web --subdomain <sub> [--uid 1654]
```

Script sẽ: tạo `/srv/logs/<app>` → `chown <APP_UID>:<APP_UID>` mode 755 → render compose có
sẵn `Logging__LogFilePath` + bind mount. Checklist cuối in dòng `logs:` để verify.

`--uid` mặc định `1654` (chuẩn `$APP_UID` image .NET runtime). Nếu image dùng UID khác:

```bash
docker exec <app> printenv APP_UID     # hoặc: grep -iE "^USER|APP_UID" Dockerfile
```

Rollback: nếu provision fail, script chỉ xóa log dir khi **do lần chạy này tạo VÀ đang rỗng**.

## 2. App đã tồn tại — làm tay

```bash
# 2.1 Xác định UID
docker exec <app> printenv APP_UID 2>/dev/null || echo "(image không set APP_UID)"
docker inspect <app> --format 'ConfigUser={{.Config.User}}'

# 2.2 Tạo log dir
sudo mkdir -p /srv/logs/<app>
sudo chown 1654:1654 /srv/logs/<app>
sudo chmod 755 /srv/logs/<app>

# 2.3 Backup compose
sudo cp /srv/apps/<app>/docker-compose.yml \
        /srv/apps/<app>/docker-compose.yml.bak-$(date +%F)
```

Thêm vào `/srv/apps/<app>/docker-compose.yml`:

```yaml
    environment:
      ...
      Logging__LogFilePath: /app/logs
    volumes:
      - /srv/logs/<app>:/app/logs
```

```bash
# 2.4 Diff kiểm tra CHỈ 3 dòng thêm, 0 dòng xóa
sudo diff /srv/apps/<app>/docker-compose.yml.bak-$(date +%F) \
          /srv/apps/<app>/docker-compose.yml

# 2.5 Recreate (G28: bắt buộc sudo vì env_file 600 root:root)
cd /srv/apps/<app>
sudo docker compose config | grep -E "Logging__|/srv/logs"
sudo docker compose up -d --force-recreate
```

## 3. Verify (BẮT BUỘC — xem G45)

```bash
docker inspect <app> --format '{{range .Mounts}}{{.Type}} {{.Source}} -> {{.Destination}} rw={{.RW}}{{"\n"}}{{end}}'
docker exec <app> printenv Logging__LogFilePath
docker exec <app> sh -c 'touch /app/logs/.writetest && echo WRITABLE || echo DENIED'
docker exec <app> rm -f /app/logs/.writetest

curl -sI https://<domain> | head -1
sleep 3
ls -la /srv/logs/<app>/
docker exec <app> ls -la /app/Logs 2>/dev/null || echo "(không còn /app/Logs — đúng)"
```

Kỳ vọng: `rw=true` → `/app/logs` → `WRITABLE` → có file `log-YYYYMMDD.txt` trên host →
`/app/Logs` cũ biến mất.

## 4. Deprovision

`deprovision-app.sh` **KHÔNG xóa** log dir, chỉ cảnh báo. Xóa tay:

```bash
sudo rm -rf /srv/logs/<app>
```

## 5. Rotation

Serilog lo: `RollingInterval.Day` + `retainedFileCountLimit: 30`. **Không cần logrotate host.**

⚠️ Mặc định app chưa giới hạn kích thước 1 file. Cần theo dõi khi log verbose
(EF Core ở level Information dump toàn bộ SQL — đo thực tế ~11.6 KB cho 1 request HEAD).
Tối ưu level/size limit thuộc phía code app, không thuộc infra.

## Gotcha G45 — Serilog file sink fail IM LẶNG khi bind mount sai owner

Container .NET non-root (`USER $APP_UID`, uid 1654) + log dir host `root:root 755`:
`Directory.CreateDirectory()` **không throw** (dir đã tồn tại) và Serilog **nuốt lỗi ghi file**.
Kết quả: app chạy bình thường, Dozzle vẫn có log console, nhưng `/srv/logs/<app>/` rỗng vĩnh viễn.
Không có dấu hiệu nào trong `docker logs`.

**Fix:** `chown <APP_UID>:<APP_UID> /srv/logs/<app>`.

**Verify PHẢI bằng** `docker exec <app> sh -c 'touch /app/logs/.writetest && echo WRITABLE || echo DENIED'`
— KHÔNG chỉ nhìn container có `Up` hay không.

**Kèm theo:** Linux phân biệt hoa/thường — mount `/app/logs` KHÁC `/app/Logs` (default cũ của
app). Biến `Logging__LogFilePath=/app/logs` ép Serilog trỏ đúng dir được mount; thiếu biến này
thì app vẫn ghi vào `/app/Logs` trong container và mount thành thùng rỗng.
