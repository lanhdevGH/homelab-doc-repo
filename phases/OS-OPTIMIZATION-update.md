# Cập nhật PROJECT-CONTEXT — Tối ưu Ubuntu Desktop (OS-level)

> **Ngày:** 2026-06-19
> **Phạm vi:** Tầng OS (systemd targets/services), KHÔNG đụng Docker/containers/apps.
> Dán các mục dưới vào đúng vị trí tương ứng trong `PROJECT-CONTEXT-phare5.md`.

---

## 1. Bổ sung vào bảng "Server info"

| Item | Value |
|------|-------|
| Boot target | `multi-user.target` (đổi từ `graphical.target` — 2026-06-19) |
| GUI access | Chỉ bật tay khi ngồi trực tiếp tại console vật lý có màn hình cắm |

---

## 2. Mục mới — "OS optimization (2026-06-19)"

Mục tiêu: giảm tải tài nguyên nền do GUI desktop gây ra, vì server vận hành 100% qua SSH,
GUI chỉ cần khi thỉnh thoảng ngồi trực tiếp (cắm màn hình/bàn phím vật lý — KHÔNG dùng remote
desktop).

### Đã đổi default boot target

```bash
sudo systemctl set-default multi-user.target
```

- Trước: `graphical.target` (full GNOME desktop load mỗi lần boot)
- Sau: `multi-user.target` (text-only, console)
- Runtime hiện tại cũng đã chuyển sang `multi-user.target` (không cần reboot để có hiệu lực
  ngay; default chỉ quyết định boot **lần kế tiếp**)

### Đã tắt vĩnh viễn các service desktop không cần cho server

| Service | Lý do tắt |
|---------|-----------|
| `gnome-remote-desktop.service` | Không dùng RDP — chỉ cắm màn hình vật lý. Đang là attack surface mở thừa. |
| `bluetooth.service` | Server không cần Bluetooth |
| `cups.service` + `cups-browsed.service` + `cups.socket` + `cups.path` | Server không in ấn |
| `avahi-daemon.service` + `avahi-daemon.socket` | mDNS discovery, không cần (dùng domain riêng qua Cloudflare) |
| `ModemManager.service` | Không có modem 3G/4G |
| `kerneloops.service` | Tự động gửi crash report kernel, không cần |
| `switcheroo-control.service` | Chuyển GPU tích hợp/rời, không áp dụng |

Lệnh đã dùng (mẫu, đã chạy thật và verify sạch):
```bash
sudo systemctl disable --now gnome-remote-desktop.service
sudo systemctl disable --now bluetooth.service
sudo systemctl disable --now cups.service cups-browsed.service
sudo systemctl disable --now cups.socket cups.path
sudo systemctl disable --now avahi-daemon.service
sudo systemctl disable --now avahi-daemon.socket
sudo systemctl disable --now ModemManager.service
sudo systemctl disable --now kerneloops.service
sudo systemctl disable --now switcheroo-control.service
```

Verify sạch (output phải trống):
```bash
systemctl list-units --type=service,socket,path --state=running \
  | grep -E "cups|avahi|bluetooth|modem|kerneloops|switcheroo|remote-desktop"
```

### KHÔNG tắt (giữ nguyên — lý do)

| Service | Lý do giữ |
|---------|-----------|
| `colord.service` | On-demand qua D-Bus, không có `[Install]` section nên không thể disable theo cách thường — không tốn tài nguyên nền, an toàn để mặc kệ |
| `snapd.service` | Có nhiều app GUI thật đang dùng cho lúc ngồi trực tiếp (Bitwarden, Firefox, VSCode, IntelliJ, Thunderbird...) — chỉ load khi mở app, không phải daemon tốn tài nguyên |
| `accounts-daemon`, `polkit`, `dbus`, `systemd-logind` | Phụ thuộc của GDM/graphical session — cần để `graphical.target` còn khởi động được khi cần GUI |
| `power-profiles-daemon`, `upower`, `thermald`, `fwupd` | Quản lý nguồn/nhiệt độ/firmware, hữu ích cho máy chạy 24/7 |
| `gdm.service` | Cần để bật GUI khi ngồi trực tiếp |

### Kết quả đo được

| Mốc | RAM used |
|-----|----------|
| Trước (graphical.target, GUI load sẵn) | 2.1Gi / 15Gi |
| Sau (multi-user.target, GUI tắt) | 1.7–1.8Gi / 15Gi |

Verify không còn tiến trình GUI sống:
```bash
ps aux | grep -E "gdm|Xorg|gnome-shell|wayland|Xwayland" | grep -v grep
# → output trống = sạch
```

Top RAM consumer sau khi tắt GUI toàn là service hạ tầng thật (Jenkins JVM ~498MB, dockerd,
containerd, Portainer, fail2ban, postgres, cloudflared, NetworkManager) — không còn gì
liên quan desktop.

Đã verify **không ảnh hưởng** 10 container đang chạy (bao gồm `garage` mới deploy) — tất cả
vẫn `Up (healthy)` xuyên suốt quá trình thao tác.

---

## 3. Gotcha mới — thêm vào danh sách "Known issues / Gotchas"

**28. `systemctl isolate graphical.target` qua SSH (không có display vật lý) treo vô thời
hạn ở `plymouth-quit-wait.service`** (2026-06-19): Khi test/bật graphical.target từ xa qua
SSH mà không có ai ngồi trước màn hình thật, Plymouth (boot splash) chờ tín hiệu "quit" không
bao giờ đến → job `plymouth-quit-wait.service` kẹt ở `running` mãi, treo cả lệnh `isolate`.

- **KHÔNG ảnh hưởng SSH session khác hay Docker/containers** — chỉ kẹt phiên gọi lệnh đó.
- **Fix:** mở phiên SSH mới (phiên cũ vẫn treo, để đó không cần Ctrl+C) →
  `systemctl list-jobs` tìm job ID của `plymouth-quit-wait.service` →
  `sudo systemctl cancel <job_id>` → `sudo systemctl isolate multi-user.target` để ổn định lại.
- **Quy tắc rút ra:** chỉ chạy `sudo systemctl isolate graphical.target` (hoặc bất kỳ cách
  bật GUI nào) **khi đang ngồi trực tiếp tại console vật lý có màn hình cắm**, không bao giờ
  qua SSH remote.

---

## 4. Cập nhật "Last updated" header

Đổi dòng đầu file thành:
```
> **Last updated:** 2026-06-19 (OS optimization: multi-user.target, dọn service desktop dư)
```
