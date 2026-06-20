# ADR-010 — Chọn Jenkins làm CI/CD engine

> **Status:** Accepted
> **Ngày:** 2026-05-29
> **Context:** Phase 3 — cần một CI/CD engine self-hosted cho homelab, chạy build/deploy cho các app (chủ yếu .NET web, xem Phase 4).

---

## Bối cảnh & ràng buộc

Homelab một người dùng, chạy trên 1 máy Ubuntu 22.04, mọi service đóng gói trong Docker Compose, đứng sau nginx + Cloudflare Access. Yêu cầu CI/CD:

- **Self-hosted hoàn toàn** — không phụ thuộc SaaS bên ngoài (GitHub Actions cloud, CircleCI...).
- **Chạy được trên Docker**, đóng gói bằng Compose như phần còn lại của stack.
- **Build được Docker image** (app deploy dạng container) → cần Docker daemon truy cập được từ CI.
- **Hệ sinh thái plugin trưởng thành** — đa dạng tích hợp (Git, Docker, notification, credentials...).
- Chạy ổn định trên tài nguyên hạn chế của 1 máy homelab.

---

## Các phương án đã cân nhắc

### 1. Jenkins (ĐÃ CHỌN)
- **Ưu:** Engine CI/CD trưởng thành nhất, hệ plugin khổng lồ, tài liệu/cộng đồng dồi dào (gặp lỗi gì search ra ngay). Pipeline-as-code (Jenkinsfile). Self-hosted gốc, chạy Docker tốt. LTS image chính thức (`jenkins/jenkins:lts-jdk21`).
- **Nhược:** Nặng (JVM, ~2G RAM cấp cho controller), UI cũ kỹ, cấu hình ban đầu rườm rà. Plugin nhiều nhưng chất lượng không đồng đều.

### 2. Gitea Actions / Forgejo Actions
- **Ưu:** Nhẹ, tích hợp sẵn với Git server, cú pháp tương thích GitHub Actions (dễ migrate). Đang lên.
- **Nhược:** Cần dựng kèm Gitea/Forgejo (thêm 1 service). Hệ sinh thái action chưa bằng GitHub gốc. Còn tương đối mới, ít tài liệu xử lý sự cố sâu.

### 3. Drone CI
- **Ưu:** Rất nhẹ, container-native từ đầu, pipeline YAML đơn giản.
- **Nhược:** Bắt buộc gắn với một Git provider để OAuth (không đứng độc lập tốt). Hệ plugin nhỏ. Hướng phát triển thương mại hóa (Harness) gây bất định.

### 4. GitLab CI (self-hosted)
- **Ưu:** CI/CD mạnh, tích hợp trọn gói Git + registry + CI.
- **Nhược:** GitLab CE cực nặng (ngốn RAM gấp nhiều lần Jenkins) — quá tải cho 1 máy homelab. Overkill nếu chỉ cần CI.

---

## Quyết định

Chọn **Jenkins** vì:

1. **Trưởng thành & nhiều tài liệu** — quan trọng nhất cho môi trường tự học/tự vận hành: gần như mọi lỗi đều có người gặp trước và có lời giải.
2. **Độc lập với Git provider** — Jenkins không bắt buộc gắn cứng vào một forge cụ thể; linh hoạt nguồn code.
3. **Plugin Docker trưởng thành** — kết hợp tốt với mô hình DinD (xem ADR-011) để build image an toàn.
4. **Pipeline-as-code** qua Jenkinsfile, khớp với hướng template hóa ở Phase 4.

Chấp nhận đánh đổi **độ nặng** (cấp 2G RAM / 2 CPU cho controller) — máy homelab đủ tài nguyên, và sự ổn định + tài liệu bù lại cho chi phí RAM.

---

## Hệ quả

- **Tích cực:** Nền CI/CD vững, dễ tra cứu khi gặp sự cố, mở rộng bằng plugin khi cần.
- **Tiêu cực / cần quản lý:**
  - Tốn RAM — phải đặt resource limit (`memory: 2G`) để không ảnh hưởng service khác.
  - Cấu hình ban đầu rườm (đã giải quyết: tắt setup wizard qua `JAVA_OPTS`, native auth setup tay — xem PHASE-03 mục 3E).
  - Plugin cần bảo trì/update định kỳ → cần Jenkins ra được internet (đã verify ở Phase 3).
- **Liên quan:** Cách Jenkins build Docker image → xem **ADR-011 (DinD vs docker.sock)**.

---

## Ghi chú cấu hình thực tế

- Image: `jenkins/jenkins:lts-jdk21`.
- `JAVA_OPTS: -Djenkins.install.runSetupWizard=false` → bỏ qua wizard, cấu hình thủ công.
- Resource limit: 2G RAM / 2.0 CPU (controller).
- Native auth setup qua UI sau khi dựng (không dùng JCasC ở giai đoạn này — có thể chuyển sang JCasC sau để reproducible hơn).
