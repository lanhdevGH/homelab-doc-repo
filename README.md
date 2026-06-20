# Homelab Server - Documentation

> Tài liệu vận hành cho homelab server Ubuntu 22.04 sau CGNAT, kiến trúc Cloudflare Tunnel + Nginx + Docker.
>
> **Version:** 1.0
> **Last updated:** 2026-05-12
> **Status:** Active

## Mục đích

Build một self-hosted platform cho phép:
- Vượt CGNAT để expose service ra Internet (không cần IP public)
- Deploy app mới trong **3 bước, ~5 phút**
- Isolation: app này không "thấy" được DB của app khác
- Auto rollback nếu deploy fail
- Backup/restore disaster recovery

## Quy trình deploy app mới (mục tiêu cuối)

```bash
# Bước 1: Provision (server)
sudo /srv/scripts/new-app.sh <app-name> --type dotnet-web --subdomain api

# Bước 2: Add hostname trong Cloudflare dashboard (manual, 1 phút)

# Bước 3: Git push (Jenkins auto-deploy)
git push origin main
```

## Cấu trúc tài liệu

```
homelab-docs/
├── README.md                       ← Bạn đang ở đây
├── ARCHITECTURE.md                 # Kiến trúc tổng + flow diagrams
├── OPERATIONS.md                   # Daily ops cheat sheet
├── DISASTER-RECOVERY.md            # DR playbook
│
├── phases/                         # Build từ đầu, theo thứ tự
│   ├── PHASE-00-foundation.md      # Bootstrap /srv, secrets, firewall
│   ├── PHASE-01-network.md         # Cloudflare Tunnel + Nginx
│   ├── PHASE-02-databases.md       # Postgres + Redis shared
│   ├── PHASE-03-cicd.md            # Jenkins + Portainer
│   ├── PHASE-04-templates.md       # Service templates + generator
│   ├── PHASE-05-sample-app.md      # Deploy app mẫu E2E
│   └── PHASE-06-operations.md      # Backup, monitoring, DR
│
├── runbooks/                       # Quy trình lặp lại
│   ├── deploy-new-app.md
│   ├── add-postgres-database.md
│   ├── rotate-secrets.md
│   ├── restore-from-backup.md
│   └── troubleshoot-tunnel.md
│
└── decisions/                      # Architecture Decision Records
    ├── 001-why-cloudflare-tunnel.md
    ├── 002-shared-vs-isolated-databases.md
    ├── 003-docker-network-segmentation.md
    └── ...
```

## Tracking tiến độ

| Phase | Trạng thái | Hoàn thành | Thời gian thực tế |
|-------|-----------|------------|-------------------|
| Phase 0 - Foundation | ✅ Done | 2026-05-12 | ~30 phút |
| Phase 1 - Network | ✅ Done | 2026-05-13 | ~50 phút |
| Phase 2 - Databases | ✅ Done | 2026-05-25 | ~120 phút |
| Phase 3 - CI/CD | 🟡 In progress | - | - |
| Phase 4 - Templates | ⚪ Pending | - | - |
| Phase 5 - Sample App | ⚪ Pending | - | - |
| Phase 6 - Operations | ⚪ Pending | - | - |

Legend: ⚪ Pending | 🟡 In progress | ✅ Done | ❌ Blocked

## Conventions trong tài liệu

- **Code blocks** dùng cho lệnh copy-paste được
- **Placeholder:** `<app-name>`, `example.com` - thay bằng giá trị thật khi chạy
- **Cảnh báo:** ⚠️ - đọc kỹ trước khi chạy
- **Verify:** ✅ - check bắt buộc trước khi sang step tiếp
- **Quyết định kiến trúc** được link sang `decisions/NNN-*.md` để biết tại sao chọn cách đó

## Maintenance

Khi update doc:
1. Tăng `Version:` ở header file đó (semver: major.minor)
2. Update `Last updated:` ngày
3. Note vào `Changelog` cuối file nếu có thay đổi đáng kể
4. Commit với message `docs(phase-N): <thay đổi>`

## License

Internal use only - không share public vì có thể chứa thông tin nhạy cảm (kiến trúc, security model).
