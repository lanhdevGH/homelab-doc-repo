# ADR-013: DinD→Host image bridge = private registry (Option A)

**Status:** Accepted (2026-05-31)
**Context:** Phase 5. ADR-011 đã chốt build trong DinD (cô lập, không mount host docker sock). Nhưng app runtime phải chạy trên **host daemon** để join `data-net` (postgres/redis) + `proxy-net` (nginx). DinD daemon và host daemon có 2 image store riêng biệt → image build trong DinD không tự sang host được. Cần một cầu nối.

## Các phương án

**A. Private registry (`registry:2`)** — DinD push → registry → host pull.
- (+) Versioning + rollback (mỗi build 1 tag), layer dedup/cache, pattern CI/CD chuẩn.
- (−) Thêm 1 container; cần GC storage định kỳ; registry HTTP nội bộ cần insecure-registries 2 đầu.

**B. `docker save | load`** — DinD save tar → chuyển host → load.
- (+) Zero infra mới, không reconfig daemon.
- (−) Full tar mỗi lần (không cache → chậm khi image to), không history/rollback, vẫn phải dựng đường truyền tar.

## Decision

**Chọn A.** Container thừa + GC là cái giá đáng trả cho versioning/rollback (phục vụ Phase 6 ops) và tốc độ (layer dedup từ build thứ 2).

## Deploy trigger: bán tự động

Jenkins chỉ **build + push + in checklist**. User chạy `compose pull && up -d` trên host (ngồi trực tiếp tại server). Lý do:
- Jenkins KHÔNG cần host docker sock → giữ đúng cô lập ADR-011.
- Không cần SSH key management từ controller về host.
- Full-auto (SSH từ controller / watchtower) để dành nâng cấp tương lai — ghi nhận là "future", không làm bây giờ.

## Cấu hình chốt

- registry trên `ci-net`, publish `127.0.0.1:5000` (không lộ ra ngoài).
- Tag `registry:5000/<app>:<tag>`: DinD resolve qua DNS ci-net; host qua `/etc/hosts` `127.0.0.1 registry`.
- insecure-registries: host qua `systemctl reload docker` (reloadable); DinD qua mounted daemon.json + recreate.
- Controller build trong DinD: cần docker CLI (Dockerfile.controller) + DinD alias `docker` (khớp cert SAN) để TLS verify sạch.

## Consequences

- Phase 6 phải thêm cron `registry garbage-collect` (REGISTRY_STORAGE_DELETE_ENABLED đã bật sẵn).
- Mỗi app deploy là 2 chỗ tay: Jenkins build (hoặc thủ công) + host compose up. Chấp nhận được cho quy mô homelab 1 người.
