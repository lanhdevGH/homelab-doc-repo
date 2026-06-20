# Cập nhật hạ tầng disk — LanhDEVIT Homelab

**Ngày:** 19/06/2026
**Máy:** `lanh-pc` — server homelab production (Ubuntu Server 24.04 LTS)
**Bối cảnh:** Chuẩn bị storage vật lý cho Garage v2.3.0 (S3-compatible object storage) trước khi tiến hành cài đặt.

---

## Tóm tắt

Đã gắn thêm 2 ổ cứng rời qua USB, format ext4, đặt label theo mục đích sử dụng, mount cố định qua `/etc/fstab`.

## Bảng thông tin disk

| Device | Size | Label | UUID | Mount point | Mục đích |
|---|---|---|---|---|---|
| `/dev/sda1` (Kingmax SSD) | 110G | `ssd-garage-data` | `8929298e-7715-4bda-9d7f-24eb4f4d0116` | `/mnt/ssd-garage-data` | Garage object storage — data chính |
| `/dev/sdb1` (HDD) | 458G | `hdd-backup-data` | `3e27f5a4-a913-420b-965a-7e9774fbbac9` | `/mnt/hdd-backup-data` | Backup data |

## Thao tác đã thực hiện

1. Nhận diện 2 ổ USB qua `lsblk -d -o NAME,SIZE,MODEL,TRAN` (xuất hiện là `sda`, `sdb`, phân biệt với `nvme0n1` là ổ hệ thống).
2. Format cả 2 ổ bằng `mkfs.ext4` — dữ liệu cũ trên ổ không cần giữ, đã xác nhận trước khi xóa.
3. Đổi label: `Data` → `ssd-garage-data`, `garage-hdd` → `hdd-backup-data`.
4. Tạo mount point: `/mnt/ssd-garage-data`, `/mnt/hdd-backup-data`.
5. Thêm vào `/etc/fstab` theo UUID (không theo `/dev/sdX` vì tên device có thể đổi giữa các lần boot):
   ```
   UUID=8929298e-7715-4bda-9d7f-24eb4f4d0116  /mnt/ssd-garage-data   ext4  defaults,nofail  0  2
   UUID=3e27f5a4-a913-420b-965a-7e9774fbbac9  /mnt/hdd-backup-data   ext4  defaults,nofail  0  2
   ```
   Dùng `nofail` để tránh server không boot được nếu ổ USB bị rút khi khởi động.
6. Set ownership ban đầu: `chown 1000:1000` + `chmod 755` trên `/mnt/ssd-garage-data` — **cần xác nhận lại** khi cài Garage container, vì UID/GID phải khớp với user mà container Garage chạy (image official Garage có thể chạy bằng root).
7. Verify qua `mount -a` + `df -h` + `lsblk -f` — cả 2 ổ mount đúng, bền qua remount.

## Kết quả cuối (lsblk -f)

```
sda
└─sda1      ext4   ssd-garage-data 8929298e-7715-4bda-9d7f-24eb4f4d0116  103.9G  0%  /mnt/ssd-garage-data
sdb
└─sdb1      ext4   hdd-backup-data 3e27f5a4-a913-420b-965a-7e9774fbbac9  434.1G  0%  /mnt/hdd-backup-data
```

---

## Việc cần làm tiếp (khi quay lại bước cài Garage)

- [ ] Xác nhận UID/GID mà container Garage chạy, chỉnh `chown` trên `/mnt/ssd-garage-data` cho khớp (hiện đang set `1000:1000`).
- [ ] Trỏ `data_dir` trong `garage.toml` → `/mnt/ssd-garage-data`.
- [ ] Quyết định `metadata_dir` — giữ trên SSD cùng `data_dir` hay tách riêng tùy chiến lược I/O.
- [ ] Setup `/mnt/hdd-backup-data` cho backup job (rsync/restic/borg — chưa chọn tool).
- [ ] Volume mapping trong `docker-compose.yml` cho service `garage` (trỏ vào 2 mount point trên).
- [ ] Tiếp tục `layout assign` + `layout apply` (bootstrap bắt buộc — xem gotcha G33) trước khi tạo bucket/key.
- [ ] Sau khi Garage chạy ổn, mở khóa Jenkins↔GitHub Phase 5b (J3/J4) đang bị block bởi bước này.

## Ghi chú liên quan (gotchas đã biết, áp dụng khi cấu hình Garage)

- Tên bucket S3 cấm dấu gạch dưới (`_`) — dùng `${APP_NAME//_/-}` khi đặt tên (G32).
- `layout assign` + `layout apply` là bước bootstrap bắt buộc trước khi Garage hoạt động (G33).
- Không đặt `garage.toml` trong `/tmp` (G34).
- Tránh BOM khi tạo file TOML trên Windows Notepad — dùng UTF-8 không BOM + LF (G35).
- Với .NET client (AWSSDK.S3): bắt buộc `ForcePathStyle=true`, `AuthenticationRegion` khớp `s3_region` trong toml (`"garage"`), và xử lý `DisablePayloadSigning` qua custom `DisableChunkEncodingHandler` pipeline (không dùng flag thô) (G36).
