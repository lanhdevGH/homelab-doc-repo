# Architecture Overview

> **Version:** 1.0 | **Updated:** 2026-05-12

## High-level architecture

```mermaid
flowchart TB
    user[👤 User Browser]

    subgraph cf["Cloudflare Edge"]
        cfdns[DNS]
        cfwaf[WAF + DDoS]
        cfaccess[Access<br/>Zero Trust]
        cftunnel[Tunnel<br/>Endpoint]
    end

    subgraph server["🖥️ Homelab Server (Ubuntu 22.04, sau CGNAT)"]
        direction TB

        subgraph edge_net["Network: edge-net"]
            cloudflared[cloudflared<br/>daemon]
            nginx[nginx<br/>reverse proxy]
        end

        subgraph proxy_net["Network: proxy-net"]
            nginx2[nginx]
            app1[app1<br/>container]
            app2[app2<br/>container]
            jenkins[jenkins]
            portainer[portainer]
        end

        subgraph data_net["Network: data-net"]
            app1b[app1]
            app2b[app2]
            postgres[(postgres-shared<br/>multi-tenant)]
            redis[(redis-shared)]
        end

        subgraph ci_net["Network: ci-net"]
            jenkins2[jenkins]
            docker_sock[/var/run/docker.sock]
        end
    end

    user -->|HTTPS| cfdns
    cfdns --> cfwaf
    cfwaf --> cfaccess
    cfaccess --> cftunnel
    cftunnel -.->|Outbound HTTP/2<br/>từ server| cloudflared
    cloudflared --> nginx
    nginx --> app1
    nginx --> app2
    nginx --> jenkins
    nginx --> portainer
    app1b --> postgres
    app2b --> postgres
    app1b --> redis
    app2b --> redis
    jenkins2 --> docker_sock

    style server fill:#f9f9f9,stroke:#333
    style cf fill:#fef3c7,stroke:#f59e0b
    style edge_net fill:#dbeafe,stroke:#3b82f6
    style proxy_net fill:#d1fae5,stroke:#10b981
    style data_net fill:#fee2e2,stroke:#ef4444
    style ci_net fill:#e9d5ff,stroke:#a855f7
```

## Tại sao kiến trúc này?

### Vấn đề ban đầu

| Vấn đề | Giải pháp |
|--------|-----------|
| CGNAT - không có IP public, không port forward được | Cloudflare Tunnel (outbound connection) |
| Không có firewall hardware tại nhà | Cloudflare WAF + Access + UFW |
| Quản lý nhiều app cùng server | Docker + Nginx vhost theo subdomain |
| Database riêng cho từng app tốn RAM | Shared Postgres cluster, isolation bằng user/database |
| Deploy thủ công chậm, dễ sai | Jenkins + service templates |
| Mất server = mất hết | Backup tự động + DR playbook |

→ Chi tiết tại [`decisions/001-why-cloudflare-tunnel.md`](decisions/001-why-cloudflare-tunnel.md)

## Network segmentation (4 Docker networks)

```mermaid
flowchart LR
    subgraph edge["🟦 edge-net (172.20.x)"]
        E1[cloudflared]
        E2[nginx]
    end

    subgraph proxy["🟩 proxy-net (172.21.x)"]
        P1[nginx]
        P2[app containers]
        P3[jenkins UI]
        P4[portainer UI]
    end

    subgraph data["🟥 data-net (172.22.x)"]
        D1[app containers]
        D2[(postgres-shared)]
        D3[(redis-shared)]
    end

    subgraph ci["🟪 ci-net (172.23.x)"]
        C1[jenkins agent]
        C2[docker.sock]
    end

    E1 -.HTTP.-> E2
    E2 -.HTTP.-> P2
    E2 -.HTTP.-> P3
    E2 -.HTTP.-> P4
    P2 -.TCP 5432.-> D2
    P2 -.TCP 6379.-> D3
    C1 -.docker API.-> C2
```

**Nguyên tắc:**
- 1 container chỉ join các network cần thiết
- App container join: `proxy-net` (nhận traffic từ nginx) + `data-net` (kết nối DB)
- App KHÔNG join `edge-net` → không thể spoof traffic giả như từ cloudflared
- App KHÔNG join `ci-net` → không thể access Docker socket → không thể escape container

→ Chi tiết tại [`decisions/003-docker-network-segmentation.md`](decisions/003-docker-network-segmentation.md)

## Request flow: User → App

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant CF as Cloudflare Edge
    participant CFT as Cloudflare Tunnel
    participant CFD as cloudflared (server)
    participant NGX as nginx
    participant APP as app container
    participant PG as postgres-shared

    User->>CF: GET https://api.example.com/users
    CF->>CF: WAF check, rate limit
    CF->>CFT: Forward to tunnel
    CFT->>CFD: HTTP/2 (outbound conn từ server)
    Note over CFD: cloudflared trong<br/>edge-net network
    CFD->>NGX: GET / (Host: api.example.com)
    Note over NGX: nginx match vhost<br/>api.example.com.conf
    NGX->>APP: proxy_pass http://app1:8080
    APP->>PG: SELECT * FROM users (qua data-net)
    PG-->>APP: rows
    APP-->>NGX: 200 OK + JSON
    NGX-->>CFD: 200 OK
    CFD-->>CFT: 200 OK
    CFT-->>CF: 200 OK
    CF-->>User: 200 OK (cached if eligible)
```

## File system layout

```
/srv/
├── infrastructure/     # Core stack - ít thay đổi
├── databases/          # Shared DB tier
├── service-templates/  # Templates cho app mới
├── apps/               # Mỗi app 1 thư mục
├── scripts/            # CLI tools
├── secrets/            # chmod 700 - sensitive
├── backups/            # Local rotation
└── logs/               # Aggregated logs
```

Chi tiết về từng thư mục: xem [`phases/PHASE-XX-*.md`](phases/) tương ứng.

## Security model

**Threat model:** giả định attacker có quyền:
- ✅ Truy cập Internet (gửi traffic vào Cloudflare)
- ✅ Compromise 1 app container (chain qua app bug)
- ❌ KHÔNG có physical access vào server
- ❌ KHÔNG có credentials Cloudflare/SSH

**Defense layers:**

| Layer | Cơ chế |
|-------|--------|
| L1 - Internet edge | Cloudflare WAF, DDoS, rate limit |
| L2 - Authentication | Cloudflare Access (SSO) cho admin URLs |
| L3 - Network | UFW deny inbound, no port forward |
| L4 - Container | Network isolation (4 networks), non-root user, RO filesystem |
| L5 - Database | Per-app user/DB, không có shared schema |
| L6 - Secrets | `/srv/secrets` chmod 700, master.env chmod 600 |
| L7 - Host | fail2ban, unattended-upgrades |

→ Chi tiết threat model + mitigation: [`decisions/004-security-model.md`](decisions/004-security-model.md)

## Resource budget

Target khi idle (không có traffic):

| Component | RAM | CPU |
|-----------|-----|-----|
| cloudflared | ~50MB | <1% |
| nginx | ~20MB | <1% |
| postgres-shared | ~200MB | <2% |
| redis-shared | ~30MB | <1% |
| jenkins | ~500MB | <5% |
| portainer | ~50MB | <1% |
| Per app (.NET) | ~80MB | <1% |
| **Total core** | **~850MB** | - |

Server 16GB RAM → host được ~100 apps lý thuyết, thực tế ~20-30 apps tùy workload.

## Roadmap mở rộng (future)

- [ ] Monitoring: Grafana + Prometheus + Loki
- [ ] Blue-green deployment cho zero-downtime
- [ ] Multi-environment (dev/staging/prod)
- [ ] Object storage local: MinIO
- [ ] Backup remote: rclone → B2/R2
- [ ] Secrets rotation tự động: Vault hoặc SOPS

Chưa nằm trong scope MVP. Add sau khi 6 phase chính ổn định.
