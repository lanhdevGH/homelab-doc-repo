# ADR-017 — Capacity layout: buffer ~14G dưới dung lượng filesystem thật

> Trích từ `PHASE-06-garage-deploy.md`, tách riêng theo convention ADR.

## Quyết định

Gán layout capacity `90G` (hiển thị `83.8 GiB`) trên SSD có dung lượng filesystem thật
`103.9G`, để chừa buffer.

## Lý do

- ext4 tự trích ~5% reserved blocks + inode tables + journal → dung lượng khả dụng thật
  luôn thấp hơn dung lượng partition raw.
- Garage tự enforce capacity đã khai báo, **không tự dò disk còn trống** — khai sát giới
  hạn disk thật có rủi ro disk đầy 100% khi Garage vẫn tin còn chỗ, gây treo cả
  filesystem (không chỉ Garage, mà cả ghi log/metadata khác trên cùng mount point).
- LMDB (`meta/`) cần khoảng trống riêng để compact/grow, không tính vào "data" object.

## Trade-off

Chưa dùng hết dung lượng vật lý — chấp nhận được ở giai đoạn đầu khi chưa có dữ liệu
thật để tham khảo pattern sử dụng. Garage hỗ trợ tăng capacity sau qua `layout assign`
lại mà không cần bootstrap lại cluster, nên có thể điều chỉnh khi cần.
