# ADR-006: UFW Thay Vì iptables Raw / nftables / firewalld

> **Status:** Accepted
> **Date:** 2026-05-12

## Decision

Dùng **UFW** (Uncomplicated Firewall) làm firewall trên Ubuntu host.

## Rationale

| Tool | Pros | Cons | Verdict |
|------|------|------|---------|
| **UFW** | Default trên Ubuntu, syntax đơn giản, đủ tính năng | Chỉ wrapper iptables/nftables | ✅ Chọn |
| iptables raw | Quyền lực tối đa | Syntax khó nhớ, dễ lock chính mình | ❌ Quá thấp level |
| nftables raw | Modern, performance tốt | Syntax mới, ít docs hơn | ❌ Future-proof nhưng overkill |
| firewalld | Zones concept hay | Ecosystem RHEL/CentOS, ít dùng Ubuntu | ❌ Lạc quẻ |

UFW đủ tốt cho threat model của homelab:
- Deny inbound mặc định
- Allow SSH từ LAN
- Không expose public port (đã có Cloudflare Tunnel)

Docker tự manage iptables rules riêng cho container networking → UFW không can thiệp. **Lưu ý quan trọng:** Docker bypass UFW khi expose port - nhưng kiến trúc này không expose container port ra host (chỉ qua nginx internal), nên không ảnh hưởng.

## Implementation

```bash
ufw default deny incoming
ufw default allow outgoing
ufw allow from 192.168.1.0/24 to any port 22 proto tcp comment 'SSH LAN'
ufw enable
```

## Revisit khi

- Cần granular control hơn (port knocking, time-based rules)
- Docker bypass UFW thành vấn đề (vd expose port public bằng `-p` flag)
- Migrate Ubuntu → distro khác
