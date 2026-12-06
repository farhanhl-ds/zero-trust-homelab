---
id: svc-zone4-uptime-kuma-141
title: Zone 4 — Uptime Kuma Monitoring (CT 141)
tier: "zone4"
ctid: "141"
ip: 192.168.100.41
status: active
last_verified: 2026-12-03
tags: [uptime-kuma, monitoring, observability, zone4, docker]
retrievable: true
---

# Zone 4 — Uptime Kuma Monitoring (CT 141)

## 1. Purpose

Self-hosted uptime monitoring and alerting for all homelab services, DNS resolution, HTTPS endpoints, certificate expiry, and host reachability.

## 2. Spec

| Field | Value |
|---|---|
| CTID / IP | `141` / `192.168.100.41` (see `../reference/ip-ctid-matrix.md`) |
| Zone / Pool | Zone 4 Ephemeral Apps & Ops / `homelab-ephemeral` |
| Resources | 1 core / 384 MB RAM / 512 MB swap / 8 GB disk |
| Base | Ubuntu 24.04 LXC + Docker (`roles/docker`), `louislam/uptime-kuma:2.5.6` |
| Port | `3001` |
| DB | Embedded SQLite (`/opt/uptime-kuma/data/kuma.db`) |

## 3. Provisioning

- Terraform: `module.zone4["uptime_kuma"]` (`terraform/locals.tf`).
- Ansible: `ops-ansible-apply zone4_apps.yml` → `roles/uptime_kuma` (depends on `roles/docker`).

## 4. Configuration

- **First run:** Open `https://uptime.haytham.internal`, choose **SQLite** on `/setup-database`, and create the admin account (stored in SQLite, not Infisical).
- **Container DNS:** Compose sets `dns: [192.168.100.30, 1.1.1.1]` so Uptime Kuma resolves `*.haytham.internal` via Pi-hole while `CT 141` itself keeps Terraform's public resolvers for `apt`/Docker bootstrap.
- **NPM Proxy Host:** `uptime.haytham.internal → 192.168.100.41:3001`, wildcard cert, Force SSL + HTTP/2, **Websockets Support ON** (required by Uptime Kuma's Socket.IO UI).
- **Recommended monitors (10 core checks, grouped):**
  - **Apps & Protected Data:**
    - HTTP(s): `https://immich.haytham.internal/api/server/ping` (Ignore TLS ON)
    - HTTP(s): `https://vaultwarden.haytham.internal/alive` (Ignore TLS ON)
    - HTTP(s): `https://infisical.haytham.internal/api/status` (Ignore TLS ON)
    - HTTP(s): `http://192.168.100.10:8080/api/status` (Direct API path used by `homelab-ops`)
  - **Core Infrastructure:**
    - HTTP(s): `https://pve.haytham.internal` (Ignore TLS ON)
    - DNS: `haytham.internal` against resolver `192.168.100.30` (Type `A`)
    - HTTP(s): `https://pihole.haytham.internal/admin/` (Ignore TLS ON)
    - HTTP(s): `https://npm.haytham.internal` (Ignore TLS ON, Certificate Expiry Notification ON for shared `*.haytham.internal` wildcard cert)
    - Ping: `192.168.100.32` (Tailscale subnet router)
  - **Dashboard & Ops:**
    - HTTP(s): `https://haytham.internal` (Ignore TLS ON)
- **Homepage widget integration:** Create a Status Page (e.g., slug `homelab`) containing the active monitors so `CT 140` Homepage can display live status counts via `http://192.168.100.41:3001`.
- **Backup:** Online SQLite hot backup of `kuma.db` + data dir runs daily in Track 1 (`roles/backup`).

## 5. Verification

```bash
ssh root@192.168.100.41 "docker ps"
# Expect: uptime_kuma Up
```

Browser: `https://uptime.haytham.internal` loads without Socket.IO reconnect errors.

## 6. Known gotchas

- **Infinite loading / WebSocket disconnect:** Websockets Support was left OFF in the NPM Proxy Host.
- **False SSL alerts on internal monitors:** Enable "Ignore TLS/SSL error for HTTPS websites" per monitor because internal services use the self-signed `*.haytham.internal` certificate.

## 7. FAQ

**Q: Does Uptime Kuma need shared Postgres?**
A: No — embedded SQLite is fast, self-contained, and backed up daily via Track 1 `restic`.
