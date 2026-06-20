# PHASE 00 - Foundation Setup

> **Version:** 1.1 | **Updated:** 2026-05-12 | **Status:** ✅ Completed
>
> **Thời gian thực tế:** ~30 phút | **Khó:** ⭐⭐☆☆☆

## 1. Mục tiêu

Thiết lập nền tảng cho toàn bộ homelab:

- Tạo cấu trúc thư mục `/srv/` chuẩn
- Sinh master secrets cho stack
- Tạo Docker networks isolation (4 networks)
- Hardening Docker daemon (log rotation, network defaults)
- Cấu hình UFW firewall (deny all inbound trừ SSH từ LAN)
- Enable fail2ban + unattended security updates

**Sau phase này:** sẵn sàng cài Cloudflare Tunnel + Nginx ở Phase 1.

## 2. Prerequisites

| Yêu cầu | Mô tả |
|---------|-------|
| OS | Ubuntu 22.04 LTS (server hoặc desktop) |
| Docker | v20.10+ với Compose v2 plugin |
| RAM | Tối thiểu 4GB, khuyến nghị 8GB+ |
| Disk | Tối thiểu 20GB free trên partition chứa `/srv` |
| Network | LAN có DHCP/static IP, có thể out Internet |
| User | Có sudo privilege |
| Backup | Đã backup data quan trọng nếu server đang có container khác |

## 3. Kiến trúc sau Phase 0

```mermaid
flowchart TB
    subgraph host["🖥️ Host: Ubuntu 22.04"]
        ufw[UFW Firewall<br/>deny inbound]
        f2b[fail2ban<br/>SSH protection]
        docker[Docker Engine<br/>+ daemon.json hardening]

        subgraph srv["/srv/ filesystem"]
            inf[infrastructure/]
            db[databases/]
            tpl[service-templates/]
            apps[apps/]
            scr[scripts/]
            sec[secrets/<br/>chmod 700]
        end

        subgraph nets["Docker Networks"]
            n1[edge-net<br/>172.20.x]
            n2[proxy-net<br/>172.21.x]
            n3[data-net<br/>172.22.x]
            n4[ci-net<br/>172.23.x]
        end

        sec -.contains.-> me[master.env<br/>chmod 600]
    end

    style sec fill:#fee2e2,stroke:#ef4444
    style me fill:#fee2e2,stroke:#ef4444
    style nets fill:#dbeafe,stroke:#3b82f6
```

Chưa có container nào chạy ở phase này. Phase 1 mới deploy app đầu tiên.

## 4. Step-by-step

### Step 0.1 - Extract package vào /srv

Giả sử đã download `homelab-phase-0-1.tar.gz` từ trước.

```bash
# Extract vào /
sudo tar xzvf ~/Downloads/homelab-phase-0-1.tar.gz -C /

# Verify cấu trúc
ls /srv/
# Expected: apps backups databases infrastructure logs scripts secrets service-templates

# Verify scripts có quyền execute
ls -la /srv/scripts/*.sh
```

### Step 0.2 - Pre-flight check

Xác định LAN CIDR (quan trọng cho UFW rule):

```bash
ip route | grep -E '^192\.|^10\.|^172\.' | head -3
```

Ví dụ output:
```
192.168.1.0/24 dev eth0 proto kernel scope link src 192.168.1.10
```
→ LAN CIDR là `192.168.1.0/24`

Check resource:
```bash
docker --version
docker compose version
df -h /
free -h
docker ps  # phải trống hoặc chỉ có container bạn muốn giữ
```

✅ **Verify checklist:**
- [ ] Docker + Compose v2 hoạt động
- [ ] Disk free ≥ 20GB
- [ ] RAM ≥ 4GB
- [ ] Đã biết LAN CIDR
- [ ] Không có container quan trọng đang chạy (sẽ bị restart)

### Step 0.3 - Chạy bootstrap

⚠️ **Cảnh báo:** Script sẽ:
- Restart Docker daemon (container đang chạy bị restart)
- Bật UFW firewall (nếu LAN CIDR sai, có thể mất SSH)
- Ghi đè `/etc/docker/daemon.json` nếu có

**Đọc script trước khi chạy:**
```bash
less /srv/scripts/00-bootstrap.sh
```

**Chạy (thay LAN_CIDR bằng giá trị thực):**
```bash
sudo LAN_CIDR="192.168.1.0/24" bash /srv/scripts/00-bootstrap.sh
```

Output sẽ có nhiều dòng `[BOOT]` màu xanh. Đợi đến khi thấy `BOOTSTRAP COMPLETE`.

✅ **Verify checklist:**

```bash
# 1. Secrets
sudo ls -la /srv/secrets/master.env
# -rw------- 1 root root ... master.env

# 2. Networks
docker network ls | grep -E 'edge-net|proxy-net|data-net|ci-net'
# 4 networks phải xuất hiện

# 3. Firewall
sudo ufw status verbose
# Status: active, Default: deny (incoming), allow rule cho SSH

# 4. Fail2ban
sudo systemctl is-active fail2ban
# active

# 5. Docker daemon config
cat /etc/docker/daemon.json
# Có log-driver json-file, max-size 10m
```

### Step 0.4 - Backup master secrets vào Bitwarden

⚠️ **CRITICAL - làm ngay sau bootstrap.** Nếu mất `/srv/secrets/master.env` mà chưa có backup → phải reset tất cả DB passwords, mất downtime nhiều giờ.

**Setup Bitwarden lần đầu:** → Xem chi tiết tại [`../runbooks/setup-bitwarden.md`](../runbooks/setup-bitwarden.md)

**Quick steps:**

```bash
# 1. Install Bitwarden
sudo snap install bitwarden
sudo snap install bw

# 2. Tạo account tại https://bitwarden.com (master password ≥14 ký tự)

# 3. Login Bitwarden Desktop

# 4. Copy master.env vào clipboard
sudo apt install -y xclip
sudo cat /srv/secrets/master.env | xclip -selection clipboard

# 5. Tạo Secure Note "Homelab Master Secrets" trong folder "Infrastructure"
#    Paste vào Notes field

# 6. Add Custom Fields type "Hidden":
sudo grep -E '_PASSWORD|_PASSPHRASE' /srv/secrets/master.env
#    Copy từng giá trị vào: POSTGRES_SUPERUSER_PASSWORD, REDIS_PASSWORD,
#    JENKINS_ADMIN_PASSWORD, BACKUP_GPG_PASSPHRASE

# 7. Clear clipboard
echo -n "" | xclip -selection clipboard
```

**Bắt buộc - ghi giấy master password Bitwarden:**

Cất tờ giấy 2 nơi khác nhau (két, ngân hàng safe). KHÔNG để cùng máy.
Master password mất = vault mất, không recover được.

✅ **Verify checklist Step 0.4:**
- [ ] Bitwarden Desktop login được
- [ ] Entry "Homelab Master Secrets" tồn tại với 4 custom fields hidden
- [ ] Test logout/login lại Bitwarden, vẫn xem được entry
- [ ] Master password Bitwarden đã ghi giấy backup

## 5. Files & Locations

| File | Mục đích | Quyền |
|------|----------|-------|
| `/srv/secrets/master.env` | Master credentials | `chmod 600`, owner root |
| `/etc/docker/daemon.json` | Docker daemon hardening | root |
| `/etc/ufw/user.rules` | UFW rules | root |
| `/etc/fail2ban/jail.d/sshd.local` | SSH brute-force protection | root |
| `/tmp/homelab-bootstrap-*.log` | Log của bootstrap run | root |

### Docker networks tạo bởi Phase 0

| Network | Subnet | Mục đích | Containers sẽ join |
|---------|--------|----------|---------------------|
| `edge-net` | 172.20.x | Internet ingress | cloudflared, nginx |
| `proxy-net` | 172.21.x | Reverse proxy → apps | nginx, all apps, jenkins, portainer |
| `data-net` | 172.22.x | Data tier | postgres, redis, all apps |
| `ci-net` | 172.23.x | CI/CD isolated | jenkins, docker socket proxy |

→ Quyết định tại sao chia 4: [`decisions/003-docker-network-segmentation.md`](../decisions/003-docker-network-segmentation.md)

## 6. Operations

### Lệnh thường dùng

```bash
# Xem master secrets (chỉ root đọc được)
sudo cat /srv/secrets/master.env

# UFW status
sudo ufw status verbose

# List Docker networks
docker network ls

# Inspect network để xem ai join
docker network inspect proxy-net

# Fail2ban: xem IP bị ban
sudo fail2ban-client status sshd

# Docker log size hiện tại
sudo du -sh /var/lib/docker/containers/*/
```

### Add/remove UFW rule

```bash
# Allow SSH từ thêm 1 CIDR
sudo ufw allow from 10.0.0.0/8 to any port 22 proto tcp comment 'VPN'

# Reload
sudo ufw reload
```

## 7. Troubleshooting

### "Cannot connect to Docker daemon" sau khi restart

```bash
sudo systemctl status docker
sudo journalctl -u docker.service -n 50
```

Nếu daemon không start, có thể `/etc/docker/daemon.json` syntax sai:
```bash
sudo dockerd --validate
```

**Fix:** sửa JSON, restart Docker.

### Mất SSH sau khi bật UFW (chỉ xảy ra nếu SSH từ máy ngoài LAN)

Bạn cần physical access hoặc console (IPMI/iLO):
```bash
sudo ufw allow from <YOUR_IP> to any port 22 proto tcp
# hoặc tạm thời disable UFW
sudo ufw disable
```

### Network `edge-net already exists`

Bootstrap script idempotent, sẽ skip nếu network đã có. Nếu vì lý do gì cần recreate:
```bash
docker network rm edge-net
docker network create edge-net
```

⚠️ Chỉ làm khi không có container nào đang dùng network đó.

### `gedit: command not found` khi mở master.env

Ubuntu 22.04+ với GNOME 42+ đã thay `gedit` bằng `gnome-text-editor`. Dùng thay:

```bash
sudo gnome-text-editor /srv/secrets/master.env
# Hoặc: sudo nano /srv/secrets/master.env
# Hoặc: sudo apt install -y gedit
```

### Snap không truy cập được /srv/

Snap chạy trong sandbox, không vào `/srv/`. Workaround:
- Đọc file bằng `sudo cat` (chạy ngoài sandbox)
- Copy vào clipboard qua `xclip`, paste vào snap app

### `/srv/secrets/master.env` bị `chmod` sai

```bash
sudo chmod 600 /srv/secrets/master.env
sudo chmod 700 /srv/secrets
sudo chown -R root:root /srv/secrets
```

## 8. Rollback

Nếu Phase 0 fail và muốn xóa hoàn toàn để chạy lại:

```bash
# Stop tất cả container (cẩn thận nếu có cái khác)
docker stop $(docker ps -q) 2>/dev/null || true

# Xóa networks
for n in edge-net proxy-net data-net ci-net; do
    docker network rm "$n" 2>/dev/null || true
done

# Xóa /srv (CẨN THẬN - dữ liệu mất)
sudo rm -rf /srv/*

# Disable UFW
sudo ufw --force disable

# Restore Docker daemon config nếu có backup
sudo rm /etc/docker/daemon.json
sudo systemctl restart docker
```

Sau đó chạy lại từ Step 0.1.

## 9. Decisions Log

| ID | Quyết định | Link |
|----|-----------|------|
| 003 | Tại sao 4 Docker networks, không phải 1 hay 2 | [`003-docker-network-segmentation.md`](../decisions/003-docker-network-segmentation.md) |
| 005 | Tại sao secrets local file, không phải Vault | [`005-secrets-management.md`](../decisions/005-secrets-management.md) |
| 006 | Tại sao UFW chứ không phải iptables raw | [`006-firewall-choice.md`](../decisions/006-firewall-choice.md) |

## 10. Changelog

| Version | Date | Thay đổi |
|---------|------|----------|
| 1.0 | 2026-05-12 | Initial - bootstrap script, UFW, fail2ban, Docker hardening |
| 1.1 | 2026-05-12 | Add Step 0.4 Bitwarden setup, troubleshooting gedit/snap |
