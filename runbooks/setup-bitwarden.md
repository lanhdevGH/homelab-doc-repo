# Runbook: Setup Bitwarden Password Manager

> **Version:** 1.0 | **Updated:** 2026-05-12
>
> **Thời gian:** ~15 phút | **Tần suất:** 1 lần khi setup homelab lần đầu

## Mục đích

Setup Bitwarden để lưu master secrets của homelab và toàn bộ credentials sẽ phát sinh sau này (Cloudflare API token, app DB passwords, Jenkins admin, v.v.).

## Tại sao Bitwarden?

→ Chi tiết tại [`../decisions/007-password-manager-bitwarden.md`](../decisions/007-password-manager-bitwarden.md)

Tóm tắt:
- Free tier đủ dùng, unlimited entries
- Có CLI (`bw`) để automation sau này
- Cross-device sync (mất máy vẫn login web vào lấy được)
- Self-host được nếu muốn (Vaultwarden)
- Zero-knowledge encryption

## Prerequisites

- Ubuntu desktop có UI
- Internet
- Email để verify tài khoản
- **Master password mạnh** sẽ tạo ở Step 1

## Step 1: Tạo tài khoản Bitwarden

1. Mở Firefox → vào https://bitwarden.com/
2. Click **Get Started** (góc trên phải) → **Create Account**
3. Điền form:

   | Field | Value |
   |-------|-------|
   | **Email** | Email chính của bạn |
   | **Name** | Tùy |
   | **Master password** | ⚠️ Xem hướng dẫn bên dưới |
   | **Re-type master password** | Lặp lại |
   | **Master password hint** | Gợi ý cho bản thân (không phải password) |

### ⚠️ Yêu cầu master password

- **Tối thiểu 14 ký tự** (Bitwarden bắt buộc ≥12)
- Mix chữ hoa/thường, số, ký tự đặc biệt
- **KHÔNG được quên** - không có cách recover, mất là mất hết

**Đề xuất format passphrase** (dễ nhớ + đủ mạnh):

```
<từ 1>-<từ 2>-<từ 3>-<số>-<ký tự đặc biệt>

Ví dụ:
  correct-horse-battery-2026!
  mountain-river-forest-Spring-42
  homelab-server-secure-vault-99#
```

Tránh:
- Tên người thân, ngày sinh
- Password dùng ở chỗ khác
- Câu trích dẫn nổi tiếng

4. Tick "I have read and agree..."
5. **Submit**

## Step 2: Verify email

1. Check inbox email vừa đăng ký
2. Click link verify trong email từ Bitwarden
3. Quay lại Firefox → đã verified

## Step 3: Cài Bitwarden Desktop + CLI trên Ubuntu

```bash
# Desktop app
sudo snap install bitwarden

# CLI tool (cho automation sau này)
sudo snap install bw

# Verify (CHẠY VỚI USER THƯỜNG, KHÔNG sudo)
bw --version
```

⚠️ **Lưu ý:** Chỉ chạy `bw` với user thường, **không** `sudo bw`. Nếu lỡ chạy với sudo:

```bash
# Cleanup data root vô tình tạo
sudo rm -rf /root/snap/bw/
```

## Step 4: Login vào Bitwarden Desktop

1. Mở "Bitwarden" từ Activities (icon shield xanh)
2. **Self-hosted?** → No
3. Email + Master password → **Log In**

## Step 5: Copy nội dung master.env vào clipboard

```bash
# Cài xclip nếu chưa có
sudo apt install -y xclip

# Copy file content vào clipboard
sudo cat /srv/secrets/master.env | xclip -selection clipboard

echo "✓ Đã copy. Giờ paste vào Bitwarden Notes."
```

## Step 6: Tạo entry "Homelab Master Secrets"

Trong Bitwarden Desktop:

### 6.1 - Tạo folder Infrastructure

1. Sidebar bên trái → **Folders** → click icon **+** cạnh "Folders"
2. Name: `Infrastructure`
3. **Save**

### 6.2 - Tạo entry

1. Click nút **+** (Add Item) - thường ở góc dưới phải hoặc Ctrl+N
2. Type: chọn **Secure Note** (không phải Login)
3. Điền:

   | Field | Value |
   |-------|-------|
   | **Name** | `Homelab Master Secrets` |
   | **Folder** | `Infrastructure` |
   | **Notes** | `Ctrl+V` (paste nội dung master.env) |

### 6.3 - Add Custom Fields

Cuộn xuống section **Custom Fields** → click **+ New custom field**.

Add từng field một, type chọn **Hidden** (để mask):

| Field name | Cách lấy value |
|------------|----------------|
| `POSTGRES_SUPERUSER_PASSWORD` | Chạy: `sudo grep '^POSTGRES_SUPERUSER_PASSWORD' /srv/secrets/master.env \| cut -d= -f2` |
| `REDIS_PASSWORD` | Chạy: `sudo grep '^REDIS_PASSWORD' /srv/secrets/master.env \| cut -d= -f2` |
| `JENKINS_ADMIN_PASSWORD` | Chạy: `sudo grep '^JENKINS_ADMIN_PASSWORD' /srv/secrets/master.env \| cut -d= -f2` |
| `BACKUP_GPG_PASSPHRASE` | Chạy: `sudo grep '^BACKUP_GPG_PASSPHRASE' /srv/secrets/master.env \| cut -d= -f2` |

**Lệnh tiện hơn - in tất cả password 1 lần:**

```bash
sudo grep -E '_PASSWORD|_PASSPHRASE' /srv/secrets/master.env
```

Output sẽ như:
```
POSTGRES_SUPERUSER_PASSWORD=AbCdEf123XyZ...
REDIS_PASSWORD=Qwer456Tyu...
JENKINS_ADMIN_PASSWORD=Hjk789Lmn...
BACKUP_GPG_PASSPHRASE=Zxc012Vbn...
```

→ Copy giá trị sau dấu `=` cho từng field tương ứng trong Bitwarden.

### 6.4 - Save

Click **Save** (icon checkmark trên cùng) → entry xuất hiện trong vault.

## Step 7: Verify đã lưu đúng

⚠️ **Quan trọng - test ngay:**

1. Bitwarden Desktop → **File → Log Out** (hoặc Ctrl+Q)
2. Mở lại Bitwarden
3. Login với master password
4. Tìm entry "Homelab Master Secrets"
5. Click vào → check:
   - [ ] Notes hiển thị đầy đủ nội dung master.env
   - [ ] Click reveal (icon mắt) trên từng custom field → password hiện ra
   - [ ] Click icon copy → value vào clipboard

Nếu pass cả 4 check → ✅ secrets đã lưu thành công.

## Step 8: Backup master password Bitwarden

⚠️ **CRITICAL - mất master password = mất vault, không recover được**

### Cách 1: Ghi giấy (khuyến nghị)

```
─────────────────────────────────────
BITWARDEN MASTER PASSWORD
─────────────────────────────────────
Email:    <email>
Password: <viết tay vào đây>
Hint:     <hint đã đặt>
Created:  2026-05-12
─────────────────────────────────────
```

**Cất 2 nơi khác nhau:**
- Két nhà / ngăn kéo có khóa
- Ngân hàng safe deposit box (nếu paranoid)

**KHÔNG được:**
- Để cùng máy tính / cùng phòng server
- Chụp ảnh lưu cloud
- Lưu file trong máy

### Cách 2: Sealed envelope với người tin tưởng

Cất bản ghi tay trong phong bì niêm phong, đưa người thân giữ. Họ chỉ mở khi bạn không liên lạc được (vd accident).

### Cách 3: 2 thẻ Yubikey + multi-step (overkill cho homelab)

Skip - không cần cho mức homelab.

## Step 9: Clear clipboard

Sau khi xong toàn bộ:

```bash
echo -n "" | xclip -selection clipboard
echo "✓ Clipboard cleared"
```

## Step 10: Cài Bitwarden Firefox extension (tùy chọn nhưng tiện)

1. Firefox → vào https://addons.mozilla.org/firefox/addon/bitwarden-password-manager/
2. **Add to Firefox**
3. Click icon Bitwarden trên toolbar → Login
4. Sau này login Cloudflare, Jenkins, Portainer... extension auto-fill

## Bonus: Test Bitwarden CLI (cho Phase 3+)

Lát nữa setup Jenkins, ta sẽ cần lấy `JENKINS_ADMIN_PASSWORD` từ Bitwarden qua CLI.

```bash
# Login
bw login <your-email>
# Nhập master password
# Bitwarden trả về session key dài, copy lại

# Export session vào env var
export BW_SESSION="<paste session key>"

# Test - list items
bw list items | jq '.[].name'
# Expected: ["Homelab Master Secrets"]

# Lấy 1 custom field
bw get item "Homelab Master Secrets" \
  | jq -r '.fields[] | select(.name=="JENKINS_ADMIN_PASSWORD") | .value'
# Expected: <password value>

# Logout khi xong
bw logout
```

→ Không cần làm bây giờ. Để sau khi sang Phase 3.

## Troubleshooting

### Bitwarden snap không mở được

```bash
# Check snap status
snap list bitwarden

# Reinstall
sudo snap remove bitwarden
sudo snap install bitwarden
```

### `bw` CLI báo lỗi "Could not find dir"

Bình thường ở lần đầu chạy - CLI tự tạo data dir. Ignore.

### Master password forgot

**Không có cách recover.** Bitwarden zero-knowledge - họ không có key của bạn.

Workaround:
- Tạo account mới
- Manual reset tất cả credentials (PG password, Redis, Jenkins...) - sẽ tốn hàng giờ

→ Đó là lý do **Step 8 cực kỳ quan trọng**.

### Snap permission lỗi khi truy cập /srv/

Snap chạy trong sandbox, không vào `/srv/` được. Đó là lý do ta dùng:
- `sudo cat /srv/secrets/master.env` (chạy với sudo, không phải Bitwarden trực tiếp)
- Copy qua clipboard rồi paste vào Bitwarden

## Decisions log

Tại sao chọn Bitwarden: [`../decisions/007-password-manager-bitwarden.md`](../decisions/007-password-manager-bitwarden.md)

## Changelog

| Version | Date | Thay đổi |
|---------|------|----------|
| 1.0 | 2026-05-12 | Initial - snap install, secure note + custom fields, backup giấy |
