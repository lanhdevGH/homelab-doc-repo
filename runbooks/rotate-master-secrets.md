# Runbook: Rotate Master Secrets

> **Version:** 1.0 | **Updated:** 2026-05-25
>
> **Thời gian:** ~20 phút | **Khó:** ⭐⭐⭐☆☆
>
> **Tần suất khuyến nghị:** mỗi 6-12 tháng, hoặc ngay khi nghi password lộ

## Khi nào dùng runbook này

- Password trong `/srv/secrets/master.env` lộ ra screenshot/log/chat public
- Định kỳ rotation (security best practice)
- Sau khi có nhân viên rời tổ chức (nếu nhiều người access)
- Sau security incident

## Scope

Runbook này rotate:
- `POSTGRES_SUPERUSER_PASSWORD`
- `REDIS_PASSWORD` (admin user)

**KHÔNG** rotate:
- Per-app passwords trong `/srv/secrets/apps/*.env` (chạy `deprovision-app.sh` + `create-db.sh` + `create-redis-user.sh` cho từng app)
- `BACKUP_GPG_PASSPHRASE` (chỉ ảnh hưởng backup, rotate riêng)
- `JENKINS_ADMIN_PASSWORD` (rotate trong Jenkins UI riêng)
- Cloudflare Tunnel Token (regenerate trong Cloudflare dashboard)

## Prerequisites

- Stack đang chạy (postgres-shared, redis-shared healthy)
- Quyền sudo
- 1 terminal mở suốt quá trình (không close)
- Bitwarden Desktop sẵn sàng cho R.7

## ⚠️ Critical safety rules

1. **Mở 1 terminal duy nhất**, KHÔNG close giữa các step → biến `NEW_*_PWD` chỉ tồn tại trong shell session
2. Đừng `unset` variables giữa chừng
3. Mọi password sẽ in ra terminal - **đừng screenshot session**
4. Có file `master.env.bak-*` để rollback nếu cần

## Procedure

### R.0 - Preflight

```bash
# Verify state
whoami
docker ps --filter "name=postgres-shared" --filter "name=redis-shared" \
    --format "table {{.Names}}\t{{.Status}}"
sudo ls -la /srv/secrets/master.env

# Backup
sudo cp /srv/secrets/master.env /srv/secrets/master.env.bak-$(date +%Y%m%d-%H%M%S)
sudo bash -c 'ls -la /srv/secrets/ | grep master'
```

✅ Cả 2 container `(healthy)`, master.env tồn tại, backup tạo OK.

### R.1 - Generate new passwords

```bash
NEW_PG_PWD=$(openssl rand -base64 48 | tr -d '\n=+/' | cut -c1-32)
NEW_REDIS_PWD=$(openssl rand -base64 48 | tr -d '\n=+/' | cut -c1-32)

echo "NEW_PG_PWD length:    ${#NEW_PG_PWD}"
echo "NEW_REDIS_PWD length: ${#NEW_REDIS_PWD}"

if [[ "$NEW_PG_PWD" == "$NEW_REDIS_PWD" ]]; then
    echo "✗ TRÙNG nhau - dừng lại"
else
    echo "✓ 2 password khác nhau"
fi
```

✅ Cả 2 = 32, khác nhau.

### R.2 - Rotate Postgres runtime

```bash
OLD_PG_PWD=$(sudo grep '^POSTGRES_SUPERUSER_PASSWORD' /srv/secrets/master.env | cut -d= -f2)

docker exec -e PGPASSWORD="$OLD_PG_PWD" postgres-shared \
    psql -U postgres -d postgres -c "ALTER USER postgres WITH PASSWORD '$NEW_PG_PWD';"

# Test new password (TCP via data-net)
docker run --rm --network data-net -e PGPASSWORD="$NEW_PG_PWD" \
    postgres:16-alpine psql -h postgres-shared -U postgres \
    -c "SELECT 'NEW PG OK' AS r;" 2>&1 | grep -E '(NEW PG OK|FATAL)' | head -2

# Test old password must FAIL
docker run --rm --network data-net -e PGPASSWORD="$OLD_PG_PWD" \
    postgres:16-alpine psql -h postgres-shared -U postgres \
    -c "SELECT 'OLD' AS r;" 2>&1 | grep -E '(OLD|FATAL)' | head -2

unset OLD_PG_PWD
```

✅ `ALTER ROLE`, `NEW PG OK`, `FATAL: password authentication failed`.

⚠️ **Nếu thấy `NOTICE: empty string is not a valid password`:** biến `NEW_PG_PWD` đã unset/empty. Dừng lại, regenerate, làm lại.

### R.3 - Rotate Redis runtime

```bash
OLD_REDIS_PWD=$(sudo grep '^REDIS_PASSWORD' /srv/secrets/master.env | cut -d= -f2)

docker exec redis-shared redis-cli --user admin -a "$OLD_REDIS_PWD" --no-auth-warning \
    ACL SETUSER admin resetpass ">${NEW_REDIS_PWD}"

# Test new
docker exec redis-shared redis-cli --user admin -a "$NEW_REDIS_PWD" --no-auth-warning PING

# Test old must FAIL
docker exec redis-shared redis-cli --user admin -a "$OLD_REDIS_PWD" --no-auth-warning PING 2>&1 | head -1

unset OLD_REDIS_PWD
```

✅ `OK`, `PONG`, `WRONGPASS`.

### R.4 - Sync files (master.env + users.acl)

```bash
# Verify NEW vars still present
echo "NEW_PG_PWD length:    ${#NEW_PG_PWD}"
echo "NEW_REDIS_PWD length: ${#NEW_REDIS_PWD}"

# Update master.env Postgres
sudo sed -i.tmp "s|^POSTGRES_SUPERUSER_PASSWORD=.*|POSTGRES_SUPERUSER_PASSWORD=${NEW_PG_PWD}|" \
    /srv/secrets/master.env
FILE_PWD=$(sudo grep '^POSTGRES_SUPERUSER_PASSWORD' /srv/secrets/master.env | cut -d= -f2)
[[ "$FILE_PWD" == "$NEW_PG_PWD" ]] && echo "✓ master.env PG synced" || echo "✗ PG MISMATCH"

# Update master.env Redis
sudo sed -i.tmp "s|^REDIS_PASSWORD=.*|REDIS_PASSWORD=${NEW_REDIS_PWD}|" \
    /srv/secrets/master.env
FILE_PWD=$(sudo grep '^REDIS_PASSWORD' /srv/secrets/master.env | cut -d= -f2)
[[ "$FILE_PWD" == "$NEW_REDIS_PWD" ]] && echo "✓ master.env REDIS synced" || echo "✗ REDIS MISMATCH"

unset FILE_PWD
sudo rm /srv/secrets/master.env.tmp

# Rewrite users.acl clean
sudo tee /srv/databases/redis/users.acl > /dev/null <<EOF
user default off
user admin on >${NEW_REDIS_PWD} ~* &* +@all
EOF
sudo chmod 644 /srv/databases/redis/users.acl

# Reload Redis ACL
docker exec redis-shared redis-cli --user admin -a "$NEW_REDIS_PWD" --no-auth-warning ACL LOAD
```

✅ `✓ master.env PG synced`, `✓ master.env REDIS synced`, `OK` (ACL LOAD).

### R.5 - Restart containers

```bash
cd /srv/databases/postgres
sudo docker compose up -d --force-recreate

cd /srv/databases/redis
sudo docker compose up -d --force-recreate

sleep 30
docker ps --filter "name=postgres-shared" --filter "name=redis-shared" \
    --format "table {{.Names}}\t{{.Status}}"
```

✅ Cả 2 `Up X seconds (healthy)`.

❌ Nếu unhealthy → check log: `docker logs postgres-shared --tail 30`, `docker logs redis-shared --tail 30`.

### R.6 - Final smoke test

```bash
echo "--- Postgres ---"
PG=$(sudo grep '^POSTGRES_SUPERUSER_PASSWORD' /srv/secrets/master.env | cut -d= -f2)
docker run --rm --network data-net -e PGPASSWORD="$PG" \
    postgres:16-alpine psql -h postgres-shared -U postgres \
    -c "SELECT current_user, version();" 2>&1 | head -5
unset PG

echo "--- Redis ---"
RD=$(sudo grep '^REDIS_PASSWORD' /srv/secrets/master.env | cut -d= -f2)
docker exec redis-shared redis-cli --user admin -a "$RD" --no-auth-warning PING
docker exec redis-shared redis-cli --user admin -a "$RD" --no-auth-warning INFO server | grep version
unset RD
```

✅ Postgres returns user+version, Redis returns PONG+version.

### R.7 - Update Bitwarden

```bash
echo "POSTGRES_SUPERUSER_PASSWORD:"
sudo grep '^POSTGRES_SUPERUSER_PASSWORD' /srv/secrets/master.env | cut -d= -f2
echo
echo "REDIS_PASSWORD:"
sudo grep '^REDIS_PASSWORD' /srv/secrets/master.env | cut -d= -f2
```

Trong Bitwarden Desktop:
1. Mở entry **Homelab Master Secrets** → **Edit**
2. **Custom Fields**: update `POSTGRES_SUPERUSER_PASSWORD` và `REDIS_PASSWORD`
3. (Tùy chọn) **Notes**: paste toàn bộ master.env mới
4. **Save**
5. Logout + login + verify entry còn nguyên

### R.8 - Cleanup shell

```bash
unset NEW_PG_PWD NEW_REDIS_PWD
echo -n "" | xclip -selection clipboard 2>/dev/null || true

echo "NEW_PG_PWD=[${NEW_PG_PWD:-EMPTY}]"
echo "NEW_REDIS_PWD=[${NEW_REDIS_PWD:-EMPTY}]"

clear
history -c
```

### R.9 - Sau 1-2 ngày: xóa backup

```bash
sudo bash -c 'ls /srv/secrets/master.env.bak-*'
sudo rm /srv/secrets/master.env.bak-*
```

## Rollback (nếu rotation fail)

Nếu R.4-R.6 fail và stack không up:

```bash
# Restore master.env từ backup gần nhất
sudo cp /srv/secrets/master.env.bak-<latest> /srv/secrets/master.env

# Reset Postgres password về backup value
OLD=$(sudo grep '^POSTGRES_SUPERUSER_PASSWORD' /srv/secrets/master.env | cut -d= -f2)
# Postgres runtime đã có password mới, phải dùng password ĐÃ ROTATE (NEW_PG_PWD trong shell)
# Nếu shell mất biến: phải reset Postgres password qua docker exec với trust auth local
docker exec -it postgres-shared psql -U postgres -c "ALTER USER postgres WITH PASSWORD '$OLD';"

# Tương tự Redis
# Restart containers
cd /srv/databases/postgres && sudo docker compose up -d --force-recreate
cd /srv/databases/redis && sudo docker compose up -d --force-recreate

unset OLD
```

## Common pitfalls

| Pitfall | Symptom | Fix |
|---------|---------|-----|
| Đóng terminal giữa chừng | `NEW_PG_PWD` empty → ALTER set password thành text literal `${NEW_PG_PWD}` hoặc empty | Generate lại trong terminal mới, restart toàn quy trình |
| Dùng single quotes ngoài | Variable không expand | Dùng `"...'$VAR'..."` (double outside, single inside) |
| Test bằng `docker exec psql` | Luôn PASS vì local socket dùng trust | Test qua TCP với `docker run --network data-net ... psql -h postgres-shared` |
| `redis-cli -a` không có `--user admin` | WRONGPASS vì default user disabled | Luôn dùng `--user admin -a $PWD` |
| Forget update users.acl | Sau restart, ACL load từ file → password cũ | R.4 phải rewrite users.acl đồng thời với master.env |

## Changelog

| Version | Date | Thay đổi |
|---------|------|----------|
| 1.0 | 2026-05-25 | Initial - đóng gói quy trình R.0-R.8 đã verify thực tế |
