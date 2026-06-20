# ADR-016 — Garage storage: SSD-only, không tier nóng/lạnh giữa SSD/HDD

> Trích từ `PHASE-06-garage-deploy.md`, tách riêng theo convention ADR.

## Lựa chọn loại bỏ

Dùng HDD rời cho 1 phần data Garage (ví dụ lưu block cũ ít truy cập) để tiết kiệm SSD,
"rotate" data theo lịch giữa 2 ổ.

## Quyết định

Garage `meta/` + `data/` đều nằm trên SSD (`ssd-garage-data`). HDD (`hdd-backup-data`)
chỉ dành cho backup chung toàn homelab (Postgres, Jenkins, secrets...), hoàn toàn tách
biệt khỏi Garage.

## Lý do

- Garage là **content-addressed storage (CAS)**: `meta/` (LMDB) giữ index trỏ thẳng tới
  block trong `data/`. Xóa block mà không đồng bộ xóa entry LMDB tương ứng → lỗi
  "block not found" khi đọc lại object cũ. Không thể rotate dữ liệu Garage theo lịch
  như rsync thư mục thường.
- Muốn tier nóng/lạnh thật cần multi-node Garage cluster (mỗi node 1 zone vật lý) —
  vượt quá nhu cầu hiện tại (single-node homelab).
- SSD 110G đủ cho giai đoạn đầu; backup tầng ngoài (rsync/restic/borg — copy, không xóa
  nguồn) là cách đúng để bảo vệ dữ liệu, không phải rotate ổ.

## Trade-off

Không tận dụng được dung lượng HDD rời cho Garage trực tiếp — nhưng đổi lại tránh hoàn
toàn rủi ro mất dữ liệu logic do thao tác sai với CAS.
