# Phase 6 — Garage S3 Object Storage Deployment

> **Hoàn thành:** 2026-06-20
> **Mục tiêu:** Deploy Garage v2.3.0 (S3-compatible object storage) production trên `lanh-pc`,
> kèm webui quản trị, provisioning script per-app, và tích hợp deprovision — sẵn sàng cho
> `my-portfolio` lưu trữ object (ảnh, file upload...).

---

## 1. Bối cảnh

Trước Phase 6, homelab đã có Postgres + Redis làm shared services cho mọi app (Phase 2),
nhưng chưa có giải pháp lưu trữ object/file (ảnh upload, media...). Garage được chọn vì:

- Self-hosted, nhẹ, S3-compatible (API tương thích AWSSDK.S3 chuẩn .NET dùng cho `my-portfolio`)
- Single-node phù hợp quy mô homelab hiện tại (replication factor 1)
- Roadmap rõ: đánh giá migrate sang RustFS khi RustFS đạt GA ổn định (không vội ngay)

Quá trình deploy trải qua 1 lần đổi hướng storage quan trọng (xem ADR-016 mục a) trước khi
tới được trạng thái cuối ổn định.

---

## 2. Hạ tầng phần cứng (đã setup ở bước riêng, xem `homelab-disk-setup-2026-06-19.md`)

| Device | Size | Label | Mount point | Mục đích |
|---|---|---|---|---|
| `/dev/sda1` (SSD) | 110G | `ssd-garage-data` | `/mnt/ssd-garage-data` | Garage `meta/` + `data/` — **data chính** |
| `/dev/sdb1` (HDD) | 458G | `hdd-backup-data` | `/mnt/hdd-backup-data` | Backup chung toàn homelab — **KHÔNG liên quan Garage** |

Cả 2 ổ mount qua UUID trong `/etc/fstab`, `nofail` để không chặn boot nếu ổ rời bị rút.

---

## 3. Trạng thái cuối Phase 6 (đã verify đầy đủ)

| Thành phần | Giá trị |
|---|---|
| Garage version | v2.3.0 |
| DB engine | LMDB (Heed crate) |
| Node ID | `f274e65f78a6e8be95bf228669cec0160e8ceb5ec296733ae0d74996dab143d2` |
| Zone | `homelab` |
| Layout version | 1 |
| Capacity gán | 90G khai báo → hiển thị `83.8 GiB` (Garage quy đổi GB thập phân → GiB) |
| Replication factor | 1 (single-node) |
| `garage-webui` | Deployed, 2-layer auth (CF Access OTP + bcrypt basic auth) |
| nginx vhost | `garage.lanhdev.io.vn` → `garage-webui:3909` |
| Cloudflare | Published route + Access Application (Owner only, Email OTP) — verify thật từ internet |
| Provisioning script | `create-garage-user.sh` — 1 key/app, pattern 2-bucket (`<app>` + `<app>-public`) |
| Deprovisioning | `deprovision-app.sh` đã tích hợp Garage cleanup |
| App test đầu tiên | `my-portfolio` — key `GKb735321a20cb81d8685b7f38`, bucket `my-portfolio` + `my-portfolio-public` |

---

## 4. Các bước đã làm (tóm tắt theo checklist B1-B11)

### B1-B3 — Secrets + config + compose (chi tiết: carryover gốc)
- `/srv/secrets/garage.env` (600 root:root): 3 secret hex thật (`rpc_secret`, `admin_token`, `metrics_token`)
- `garage.toml` render từ template qua `envsubst` allowlist, không chứa secret thật trong template
- `docker-compose.yml` tại `/srv/databases/garage/` — KHÔNG publish port ra host

### B-storage — Setup ổ SSD/HDD (chi tiết: `homelab-disk-setup-2026-06-19.md`)
- Wipe, format ext4, label, mount, fstab cho cả 2 ổ

### B4-reload — Đổi volume path NVMe→SSD
- Container restart sạch trên path mới, **Node ID đổi hoàn toàn** (vì `meta/` trống mới) —
  Node ID cũ trên NVMe (`565597184934ec22...`) bị bỏ, Node ID mới `f274e65f78a6e8be...` là
  chính thức từ đây

### B5 — Bootstrap layout
```bash
docker exec garage /garage layout assign -z homelab -c 90G <node-id>
docker exec garage /garage layout apply --version 1
```
Verify: `garage layout show` + `garage status` → node `healthy`, capacity đúng.

### B6 — `garage-webui` container
- Image `khairul169/garage-webui:latest`, mount `garage.toml` read-only
- 2-layer auth: Cloudflare Access OTP (lớp ngoài) + `AUTH_USER_PASS` bcrypt (lớp trong, theo
  pattern Jenkins)
- **Sự cố G42** (xem mục gotchas) — phải set `API_BASE_URL`/`S3_ENDPOINT_URL` qua env, không
  để webui tự suy luận từ `garage.toml`
- **Sự cố healthcheck** — bỏ healthcheck tự viết (đoán nhầm `wget`); image tự có
  `HEALTHCHECK` riêng dùng `curl` sẵn trong Dockerfile gốc, kế thừa tự động đúng hơn

### B7 — nginx vhost
- `garage.lanhdev.io.vn` → `set $upstream garage-webui:3909` (lazy-resolve, theo gotcha 20)
- Verify nội bộ: `docker exec nginx curl -H "Host: garage.lanhdev.io.vn" http://localhost/__health` → `ok`

### B8 — Cloudflare route + Access OTP
- Published application route: subdomain `garage`, domain `lanhdev.io.vn` → `http://nginx:80`
- Access Application: Owner only, Email OTP
- Verify thật từ internet: dashboard `garage-webui` load đúng, Cluster page hiện đúng node
  sau khi fix G42

### B9 — `create-garage-user.sh`
- Pattern: 1 key/app (`<app>-garage`), 2 bucket (`<app>` private + `<app>-public`), full
  read+write cho key trên cả 2 bucket
- Append `GARAGE_*` vào `/srv/secrets/apps/<app>.env`
- Rollback trap `ERR EXIT` (theo gotcha 26), guard `ROLLBACK_RAN` tránh double-fire
- **Sự cố G43** — mọi lệnh gọi binary phải `/garage` (đường dẫn tuyệt đối), không phải `garage`
- Test thành công trên `garage-test01` trước khi chạy thật cho `my-portfolio`

### B10 — Provision thật cho `my-portfolio`
```bash
sudo /srv/scripts/create-garage-user.sh my-portfolio --print-bw
```
Verify: key + 2 bucket đúng, quyền RW đúng, secret file không duplicate section.

### B11 — Tích hợp Garage cleanup vào `deprovision-app.sh`
- Thêm khối Garage cleanup vào đúng file thật trên server (đã nâng cấp từ Phase 4, có thêm
  vhost + app-dir cleanup mà bản project knowledge cũ không có — cần đối chiếu file thật
  trước khi sửa, không sửa mù theo bản cũ)
- Logic an toàn: nếu bucket còn object, KHÔNG tự xóa — cảnh báo + hỏi xác nhận riêng để bỏ
  qua bucket đó hoặc dừng hẳn
- Idempotent: bucket/key không tồn tại → skip êm
- Test thành công trên `garage-test01`: Postgres/Redis skip êm (app không qua `new-app.sh`),
  Garage cleanup xóa sạch cả 2 bucket + key

---

## 5. Quyết định kiến trúc

### ADR-016 — Garage storage: SSD-only, không tier nóng/lạnh giữa SSD/HDD

**Lựa chọn loại bỏ:** dùng HDD rời cho 1 phần data Garage (ví dụ lưu block cũ ít truy cập) để
tiết kiệm SSD, "rotate" data theo lịch giữa 2 ổ.

**Quyết định:** Garage `meta/` + `data/` đều nằm trên SSD (`ssd-garage-data`). HDD
(`hdd-backup-data`) chỉ dành cho backup chung toàn homelab (Postgres, Jenkins, secrets...),
hoàn toàn tách biệt khỏi Garage.

**Lý do:**
- Garage là **content-addressed storage (CAS)**: `meta/` (LMDB) giữ index trỏ thẳng tới block
  trong `data/`. Xóa block mà không đồng bộ xóa entry LMDB tương ứng → lỗi "block not found"
  khi đọc lại object cũ. Không thể rotate dữ liệu Garage theo lịch như rsync thư mục thường.
- Muốn tier nóng/lạnh thật cần multi-node Garage cluster (mỗi node 1 zone vật lý) — vượt quá
  nhu cầu hiện tại (single-node homelab).
- SSD 110G đủ cho giai đoạn đầu; backup tầng ngoài (rsync/restic/borg — copy, không xóa
  nguồn) là cách đúng để bảo vệ dữ liệu, không phải rotate ổ.

**Trade-off:** không tận dụng được dung lượng HDD rời cho Garage trực tiếp — nhưng đổi lại
tránh hoàn toàn rủi ro mất dữ liệu logic do thao tác sai với CAS.

### ADR-017 — Capacity layout: buffer ~14G dưới dung lượng filesystem thật

**Quyết định:** gán layout capacity `90G` (hiển thị `83.8 GiB`) trên SSD có dung lượng
filesystem thật `103.9G`, để chừa buffer.

**Lý do:**
- ext4 tự trích ~5% reserved blocks + inode tables + journal → dung lượng khả dụng thật luôn
  thấp hơn dung lượng partition raw.
- Garage tự enforce capacity đã khai báo, **không tự dò disk còn trống** — khai sát giới hạn
  disk thật có rủi ro disk đầy 100% khi Garage vẫn tin còn chỗ, gây treo cả filesystem (không
  chỉ Garage, mà cả ghi log/metadata khác trên cùng mount point).
- LMDB (`meta/`) cần khoảng trống riêng để compact/grow, không tính vào "data" object.

**Trade-off:** chưa dùng hết dung lượng vật lý — chấp nhận được ở giai đoạn đầu khi chưa có
dữ liệu thật để tham khảo pattern sử dụng. Garage hỗ trợ tăng capacity sau qua `layout assign`
lại mà không cần bootstrap lại cluster, nên có thể điều chỉnh khi cần.

### ADR-018 — Quyền key Garage: full read+write trên cả 2 bucket, chưa bật website mode

**Quyết định:** mỗi key app có quyền `RW` đầy đủ trên cả bucket private và bucket public.
Bucket public **chưa** bật `garage bucket website` (S3 static website / media gateway).

**Lý do:** đơn giản hóa provisioning ban đầu — tách quyền đọc/viết chi tiết hơn (ví dụ
public chỉ-đọc cho client ngoài) là việc của tầng ứng dụng (presigned URL, hoặc media gateway
riêng), không cần Garage-level ACL phức tạp ngay từ đầu. Website mode để dành cho media
gateway (`media.lanhdev.io.vn`) — quyết định triển khai riêng, chưa cần ngay.

---

## 6. Gotchas mới (G40-G44)

- **G40** — `systemctl isolate graphical.target` qua SSH không có display vật lý treo vô thời
  hạn ở `plymouth-quit-wait.service`. Chỉ bật graphical target khi ngồi trực tiếp tại console.
  *(Phát sinh trong OS optimization, không phải Garage, nhưng cùng đợt — xem
  `OS-OPTIMIZATION-update.md`)*

- **G41** — Đừng tự đoán binary cho healthcheck custom khi image đã có `HEALTHCHECK` sẵn.
  `garage-webui` tự định nghĩa `HEALTHCHECK` dùng `curl` trong Dockerfile gốc. Khai
  `healthcheck:` riêng trong compose (đoán nhầm `wget`, không có trong image) gây
  `unhealthy` giả dù app chạy bình thường. Trước khi viết healthcheck tay, chạy
  `docker inspect <image> --format '{{json .Config.Healthcheck}}'` để biết image đã có sẵn
  chưa — nếu có, không khai đè, để kế thừa.

- **G42** — `garage-webui` đọc `rpc_public_addr` từ `garage.toml` để tự suy luận địa chỉ Admin
  API. Nếu `rpc_public_addr = "127.0.0.1:..."` (đúng góc nhìn container `garage` chính nó),
  webui (container riêng) hiểu nhầm và tự nối `127.0.0.1` của **chính nó** → lỗi
  `dial tcp 127.0.0.1:3903: connection refused`, mọi field UI hiện trống/`-`/nút "Connect" dù
  cluster CLI hoàn toàn healthy. **Fix:** đặt thẳng `API_BASE_URL=http://garage:3903` +
  `S3_ENDPOINT_URL=http://garage:3900` qua biến môi trường trong compose — ưu tiên env hơn
  tự suy luận từ file khi 2 service là 2 container riêng trên Docker network.

- **G43** — Garage container là scratch/distroless image: binary duy nhất tại `/garage`
  (đường dẫn tuyệt đối), **không có trong `$PATH`**, và **không có shell/`ls`/`cat`/`which`/
  `printenv`** bên trong. Mọi `docker exec garage <cmd>` phải dùng `/garage <cmd>` (có dấu `/`
  đầu). Không thể debug bằng shell thông thường trong container này — dùng `docker inspect`/
  `docker logs` từ host, hoặc gọi đúng `/garage <subcommand>` trực tiếp.

- **G44** — Bộ gõ tiếng Việt (Unikey/EVKey...) ở chế độ gõ tiếng Việt có thể chèn byte UTF-8
  lỗi/cụt vào input của `read -rp` trên SSH/terminal, khiến chuỗi nhập vào không khớp ký tự
  ASCII thường dù mắt nhìn thấy đúng (ví dụ `g` + 2 byte rác + `arage`). Biểu hiện: confirm
  prompt trong script (`new-app.sh`, `deprovision-app.sh`...) luôn báo "Aborted" dù gõ đúng.
  **Fix:** chuyển bàn phím sang chế độ EN (tắt bộ gõ Việt) trước khi gõ vào bất kỳ `read -rp`
  confirm nào. Debug bằng `read -p "Test: " X; echo -n "$X" | xxd` để thấy byte thật khi nghi ngờ.

---

## 7. Lưu ý đặc biệt — đối chiếu file thật trước khi sửa script

Trong quá trình B11, phát sinh tình huống: bản `deprovision-app.sh` lưu trong project
knowledge (Claude Project files) là bản **cũ hơn** bản thật đang chạy trên server — bản thật
đã được nâng cấp ở Phase 4 với thêm cleanup vhost nginx + app dir, nhưng project knowledge
chưa cập nhật theo. Soạn sửa theo bản cũ suýt làm **mất tính năng** khi đem lên server.

**Nguyên tắc rút ra:** trước khi sửa bất kỳ script nào đã tồn tại, **luôn `cat` file thật trên
server trước**, không tin tưởng hoàn toàn vào bản lưu trong project knowledge — project
knowledge có thể lag so với trạng thái thật do cập nhật không đồng bộ.

---

## 8. Việc còn lại (đã biết từ trước, không phải mới)

- [ ] Bật website hosting mode cho bucket public (deferred — khi cần media gateway thật)
- [ ] Media gateway `media.lanhdev.io.vn` → nginx → Garage web port 3902 (deferred)
- [ ] Verify .NET S3 client (`my-portfolio`) kết nối thật — cần code app tích hợp AWSSDK.S3
      trước (gotcha G36: `ForcePathStyle=true`, `AuthenticationRegion="garage"`,
      `DisableChunkEncodingHandler` pipeline)
- [ ] Đánh giá migrate Garage → RustFS khi RustFS đạt GA ổn định (explicit plan, không vội)
- [ ] Cập nhật `PROJECT-CONTEXT-phare5.md` chính: thêm container `garage` + `garage-webui`
      vào bảng Containers state, thêm route Cloudflare, thêm gotchas G40-G44 vào catalogue
      tổng, đổi Phase status Phase 6 → ✅ Done (phần Garage)
