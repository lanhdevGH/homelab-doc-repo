# ADR-007: Password Manager - Bitwarden

> **Status:** Accepted
> **Date:** 2026-05-12

## Context

Homelab setup sinh ra nhiều credentials: master.env (4-5 password), Cloudflare API token, Jenkins admin, Postgres per-app user, Redis ACL, app-level secrets. Cần password manager để lưu trữ an toàn và truy cập từ nhiều thiết bị.

## Options đã xét

| Option | Pros | Cons | Verdict |
|--------|------|------|---------|
| **Bitwarden cloud (free)** | Free, CLI, cross-device, zero-knowledge | Phụ thuộc Bitwarden Inc | ✅ Chọn |
| Bitwarden self-host (Vaultwarden) | Full control, không cần Bitwarden Inc | Bootstrap problem (host trên server cần secrets để setup) | ⏸ Future |
| KeePassXC | Offline, file local, 100% control | Phải tự sync, không CLI native | ❌ |
| 1Password | UX tốt nhất, family plan | $36/năm, closed source | ❌ |
| Apple Keychain / Chrome | Built-in, free | Chỉ trong ecosystem, không CLI tốt | ❌ |
| pass (Unix password manager) | Git-based, GPG, hacker-friendly | UX kém, mobile khó | ❌ |

## Decision

**Bitwarden cloud (free tier)** cho MVP.

Future: migrate sang Vaultwarden self-host khi homelab đã ổn định và muốn không phụ thuộc Bitwarden Inc.

## Rationale

### Tại sao Bitwarden thay vì KeePassXC

KeePassXC là local-only, file `.kdbx` phải tự sync qua Dropbox/Nextcloud. Workflow phức tạp:
- Sync conflict khi edit từ 2 device cùng lúc
- Mobile app cồng kềnh hơn
- Không có CLI tốt cho automation

Bitwarden cloud handle sync tự động + có CLI mature (`bw`).

### Tại sao không Vaultwarden self-host ngay

**Bootstrap problem:** Vaultwarden host trên homelab → cần secrets để setup Vaultwarden → secrets lưu ở đâu trước khi có Vaultwarden?

Migration path khả thi:
1. MVP: dùng Bitwarden cloud
2. Setup Vaultwarden trên homelab (Phase 4+)
3. Export vault từ Bitwarden cloud → import vào Vaultwarden
4. Migrate

### Tại sao không 1Password

$36/năm × N năm cộng dồn lên. Bitwarden free đủ cho 1 user. Family plan cũng có ($10/năm) nếu share.

### Tại sao không pass

UX cho beginner kém. Mobile app (`pass` trên Android/iOS) limited. Cần GPG key management - thêm bootstrap problem.

## Implementation

### Setup

→ Xem [`../runbooks/setup-bitwarden.md`](../runbooks/setup-bitwarden.md)

### Cấu trúc vault đề xuất

```
Folders:
├── Infrastructure/
│   ├── Homelab Master Secrets (secure note)
│   ├── Cloudflare API Token
│   ├── Cloudflare Tunnel Token
│   ├── Jenkins Admin
│   └── Portainer Admin
├── Apps/
│   ├── <app1> - DB Credentials
│   ├── <app2> - DB Credentials
│   └── ...
└── Personal/
    └── (các credentials khác)
```

### Naming convention

- **Infrastructure secrets:** `<Service> - <Role>` (vd "Postgres - Superuser", "Jenkins - Admin")
- **App secrets:** `<app-name> - <type>` (vd "my-api - DB Credentials")
- **API tokens:** `<service> - API Token - <scope>` (vd "Cloudflare - API Token - Zone:Edit")

### CLI usage cho automation (Phase 3+)

Inject secrets vào scripts:

```bash
# In login script
bw login --apikey  # Dùng API key thay vì master password để automation
export BW_SESSION=$(bw unlock --raw)

# Trong deploy script
JENKINS_PWD=$(bw get item "Homelab Master Secrets" \
    | jq -r '.fields[] | select(.name=="JENKINS_ADMIN_PASSWORD") | .value')
```

## Consequences

### Tích cực

- ✅ Cross-device access (desktop server + mobile + Firefox extension)
- ✅ CLI hỗ trợ automation
- ✅ Backup tự động (cloud sync)
- ✅ Zero-knowledge encryption - Bitwarden không đọc được content
- ✅ Open source - audit được code
- ✅ Migration path sang self-host rõ ràng

### Tiêu cực

- ❌ Phụ thuộc Bitwarden Inc availability (~99.9% uptime, hiếm khi down)
- ❌ Nếu Bitwarden hack → encrypted vault leak, attacker cần master password để decrypt
- ❌ Master password forgot = vault mất vĩnh viễn → mitigation: ghi giấy backup

### Risk mitigation

| Risk | Mitigation |
|------|-----------|
| Bitwarden hack | Master password mạnh + 2FA → attacker không decrypt được |
| Bitwarden shutdown | Export vault định kỳ (mỗi 3 tháng) ra file `.json` encrypted |
| Master password mất | Ghi giấy, cất 2 nơi khác nhau |
| Account hijack | Bật 2FA (TOTP qua Authy/Aegis), không dùng SMS |

### Backup strategy

Định kỳ export vault:

```bash
# Login CLI
bw login

# Export encrypted (cần password để decrypt sau)
bw export --format encrypted_json --password "<export password>" \
    --output ~/bitwarden-backup-$(date +%Y%m).json

# Lưu file này vào:
# - USB drive (offline backup)
# - Encrypted external HDD
```

## Revisit conditions

Migrate sang Vaultwarden self-host khi:
- Đã có >50 entries
- Muốn không phụ thuộc Bitwarden Inc
- Homelab uptime đã chứng minh ổn định (>1 năm)
- Có nhu cầu compliance (GDPR, HIPAA) - data local mới đáp ứng

## References

- Bitwarden security whitepaper: https://bitwarden.com/help/bitwarden-security-white-paper/
- Vaultwarden (community fork): https://github.com/dani-garcia/vaultwarden
- Comparison: https://www.privacyguides.org/passwords/
