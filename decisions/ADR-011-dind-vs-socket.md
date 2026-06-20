# ADR-011 — Docker-in-Docker (DinD) thay vì mount docker.sock cho Jenkins

> **Status:** Accepted
> **Ngày:** 2026-05-29
> **Context:** Phase 3 — Jenkins cần build Docker image trong pipeline. Có 2 cách cho phép Jenkins "chạy Docker": mount socket của host, hoặc chạy một Docker daemon riêng (DinD).

---

## Bối cảnh

Jenkins pipeline sẽ build image cho các app rồi deploy. Để build image, Jenkins controller cần truy cập một Docker daemon. Hai mô hình phổ biến:

- **Mount docker.sock:** bind `/var/run/docker.sock` của host vào container Jenkins. Jenkins dùng luôn Docker daemon của host.
- **Docker-in-Docker (DinD):** chạy một container `docker:dind` riêng làm Docker daemon độc lập; Jenkins controller nối tới nó qua TCP + TLS.

---

## Các phương án

### 1. Mount docker.sock (`/var/run/docker.sock:/var/run/docker.sock`)
- **Ưu:** Đơn giản nhất, không cần container phụ, nhẹ, build cache dùng chung với host.
- **Nhược — RỦI RO BẢO MẬT NGHIÊM TRỌNG:** Truy cập docker.sock = **quyền tương đương root trên host**. Bất kỳ ai control được Jenkins (hoặc một build job độc hại / pipeline bị inject) đều có thể: chạy container privileged mount `/` của host, đọc mọi secret, escape ra host. Với Jenkins — nơi chạy code tùy ý từ pipeline — đây là bề mặt tấn công cực lớn. Một CVE Jenkins hoặc một Jenkinsfile độc → toàn bộ host bị chiếm.

### 2. Docker-in-Docker (ĐÃ CHỌN)
- **Ưu:** Docker daemon của CI **cô lập hoàn toàn** khỏi host. Build job chạy trong daemon riêng (`jenkins-dind`); kể cả bị chiếm cũng chỉ ảnh hưởng phạm vi DinD, không phải Docker host. Kết nối controller↔DinD mã hóa bằng **mTLS**. Môi trường build sạch, tách biệt.
- **Nhược:** Phức tạp hơn (2 container thay vì 1). DinD cần `privileged: true` (rủi ro riêng, nhưng khoanh vùng trong container DinD, không phải mở socket host). Không dùng chung build cache với host. Tốn thêm RAM/disk cho daemon riêng.

---

## Quyết định

Chọn **DinD** vì **bảo mật là ưu tiên cao hơn sự đơn giản** trong bối cảnh này:

- Jenkins chạy code tùy ý từ pipeline → không thể tin tưởng tuyệt đối → không được cho nó quyền root-host qua docker.sock.
- Cô lập daemon CI khỏi daemon host giới hạn được "blast radius" nếu Jenkins bị xâm phạm.
- mTLS giữa controller và DinD đảm bảo chỉ controller nói chuyện được với daemon CI.

So sánh rủi ro privileged:
- **docker.sock:** mở quyền root-host cho một service chạy code không tin cậy. Blast radius = **toàn bộ host**.
- **DinD privileged:** quyền cao nhưng **khoanh trong container DinD**. Blast radius = container DinD (vẫn cần vá, nhưng không phải host).

DinD là đánh đổi tốt hơn.

---

## Hệ quả

- **Tích cực:** Cô lập bảo mật tốt, môi trường build sạch tách biệt, kết nối mã hóa.
- **Tiêu cực / cần quản lý:**
  - 2 container, cấu hình phức tạp hơn.
  - DinD `privileged: true` — vẫn là quyền cao, cần theo dõi CVE của image `docker:dind`.
  - Tốn thêm tài nguyên (đã đặt limit: DinD 1G/1.5CPU, controller 2G/2CPU).
  - Build cache không chia sẻ với host (chấp nhận được).

---

## Gotcha quan trọng khi triển khai

> ⚠️ **KHÔNG override `command:` của container DinD.** Entrypoint mặc định của `docker:dind` tự generate mTLS cert vào `/certs` lúc khởi động. Nếu override command, bước generate cert bị bỏ qua → controller không kết nối được → **crash loop**. Để nguyên entrypoint.

Cấu hình kết nối controller → DinD:
```yaml
# DinD
environment:
  DOCKER_TLS_CERTDIR: /certs
volumes:
  - ./certs:/certs/client
# KHÔNG có "command:"

# Controller
environment:
  DOCKER_HOST: tcp://jenkins-dind:2376
  DOCKER_CERT_PATH: /certs/client
  DOCKER_TLS_VERIFY: "1"
volumes:
  - ./certs:/certs/client:ro   # controller chỉ đọc cert
depends_on:
  jenkins-dind:
    condition: service_healthy  # chờ daemon sẵn sàng
```

DinD healthcheck `start_period: 90s` — cho đủ thời gian generate cert + khởi động daemon trước khi controller kết nối.
