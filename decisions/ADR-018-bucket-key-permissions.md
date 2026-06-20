# ADR-018 — Quyền key Garage: full read+write trên cả 2 bucket, chưa bật website mode

> Trích từ `PHASE-06-garage-deploy.md`, tách riêng theo convention ADR.

## Quyết định

Mỗi key app có quyền `RW` đầy đủ trên cả bucket private và bucket public. Bucket public
**chưa** bật `garage bucket website` (S3 static website / media gateway).

## Lý do

Đơn giản hóa provisioning ban đầu — tách quyền đọc/viết chi tiết hơn (ví dụ public
chỉ-đọc cho client ngoài) là việc của tầng ứng dụng (presigned URL, hoặc media gateway
riêng), không cần Garage-level ACL phức tạp ngay từ đầu. Website mode để dành cho media
gateway (`media.lanhdev.io.vn`) — quyết định triển khai riêng, chưa cần ngay.
