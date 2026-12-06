---
id: svc-zone4-homepage-140
title: Zone 4 — Homepage Dashboard (CT 140)
tier: "zone4"
ctid: "140"
ip: 192.168.100.40
status: active
last_verified: 2026-12-03
tags: [homepage, dashboard, zone4, docker]
retrievable: true
---

# Zone 4 — Homepage Dashboard (CT 140)

## 1. Purpose

Lightweight application dashboard served at the root domain `https://haytham.internal`. Single landing page linking all active homelab services with optional live telemetry widgets.

## 2. Spec

| Field | Value |
|---|---|
| CTID / IP | `140` / `192.168.100.40` (see `../reference/ip-ctid-matrix.md`) |
| Zone / Pool | Zone 4 Ephemeral Apps & Ops / `homelab-ephemeral` |
| Resources | 1 core / 384 MB RAM / 512 MB swap / 4 GB disk |
| Base | Ubuntu 24.04 LXC + Docker (`roles/docker`), `ghcr.io/gethomepage/homepage:v2.8.0` |
| Port | `3000` |

## 3. Provisioning

- Terraform: `module.zone4["homepage"]` (`terraform/locals.tf`).
- Ansible: `ops-ansible-apply zone4_apps.yml` → `roles/homepage` (depends on `roles/docker`), deploys compose + `/opt/homepage/.env` (`0600`, `no_log: true`), manages `settings.yaml` and `services.yaml` declaratively, and seeds `bookmarks.yaml` and `widgets.yaml` (`force: false` so personal edits are preserved).

## 4. Configuration

- **`HOMEPAGE_ALLOWED_HOSTS` (mandatory since v1.0):** Set to `haytham.internal,192.168.100.40:3000` in compose. Missing this triggers `Host validation failed` when accessed through NPM.
- **Optional Live Widgets (Zero-Trust via Zone 1 Infisical `/zone4`):** Widgets stay hidden when their keys are unset and activate automatically when populated in Infisical `/zone4` + applied via `ops-ansible-apply zone4_apps.yml`. Secrets are injected into `/opt/homepage/.env` (`HOMEPAGE_VAR_*`) and never written into `services.yaml`:
  - **Immich (`v2`):** `vault_homepage_immich_api_key` — least-privilege Immich API key with `server.statistics` permission only.
  - **Proxmox VE:** `vault_homepage_proxmox_username` (e.g., `homepage@pve!ro`) + `vault_homepage_proxmox_password` (API token UUID) with `PVEAuditor` read-only role on `/`.
  - **Pi-hole (`v6`):** `vault_homepage_pihole_api_key` — Pi-hole v6 App Password.
  - **Uptime Kuma:** `vault_homepage_uptimekuma_slug` (e.g., `homelab`) — public Status Page slug on `CT 141` (no API key needed).
- **NPM Proxy Host:** `haytham.internal → 192.168.100.40:3000`, wildcard cert `haytham-internal`, Force SSL + HTTP/2.
- **Pi-hole DNS note:** `/etc/dnsmasq.d/99-wildcard-haytham.conf` uses `address=/.haytham.internal/192.168.100.31`, which covers both `*.haytham.internal` and the apex `haytham.internal`.

## 5. Verification

```bash
ssh root@192.168.100.40 "docker ps"
# Expect: homepage Up

dig haytham.internal @192.168.100.30 +short
# Expect: 192.168.100.31

curl -kI https://haytham.internal
# Expect: HTTP/2 200
```

## 6. Known gotchas

- **`Host validation failed` in container logs:** Add the exact `Host` header (domain or `ip:port`) to `homepage_allowed_hosts` in `roles/homepage/defaults/main.yml` and re-run `ops-ansible-apply zone4_apps.yml`.
- **Widget env vars not picked up after updating `/zone4`:** `docker compose restart` does not reload `.env`; the role handler uses `recreate: always` so `ops-ansible-apply zone4_apps.yml` recreates the container automatically when `.env` changes.

## 7. FAQ

**Q: Will re-running `zone4_apps.yml` overwrite my custom `bookmarks.yaml` or `widgets.yaml`?**
A: No. `bookmarks.yaml` and `widgets.yaml` use `force: false`, while `settings.yaml` and `services.yaml` are managed declaratively by Ansible so service layout and widget changes roll out cleanly.
