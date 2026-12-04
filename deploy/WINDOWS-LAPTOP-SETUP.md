# Banana POS sync server - Windows laptop (DEPLOYED & LIVE 2026-12-04)

**Production URL: `https://shifu.tailf94438.ts.net`** (tailnet-only; real
Let's Encrypt certificate provisioned and renewed automatically by Tailscale).

The sync server runs on the user's Windows 11 laptop ("shifu", the same
machine used for development), reusing the Laragon stack. This file is the
**as-built record**: what was installed, where, and how to maintain it.
Total cost: P0. Server verified end-to-end over HTTPS: register / push /
pull / image upload+download, then test data wiped (has_users: false - the
owner's real registration is the first account).

## Architecture on this machine

```
Phone (Tailscale app, always-on VPN)
  -> tailnet HTTPS  https://banana-pos.<tailnet>.ts.net   (auto cert, by Tailscale)
  -> tailscale serve on the laptop        (TLS termination, no cert files)
  -> Caddy http://127.0.0.1:8080          (Windows service BananaPos-Caddy)
  -> php-cgi x3 (127.0.0.1:9000-9002)     (services BananaPos-Php9000..9002)
  -> Laravel app at C:\banana-pos-api
  -> MySQL 8.4 (Laragon, service MySQL84, 127.0.0.1:3306, db `banana_pos`)
```

- TLS: handled entirely by `tailscale serve` (real Let's Encrypt certificate
  for the ts.net name, renewed automatically - no cert files, no cron).
- The site binds **127.0.0.1:8080 only** - nothing is exposed on the LAN or
  the internet except through the tailnet.
- Dev environment (`D:\Projects\POS`, SQLite) is completely separate from the
  deployed server (`C:\banana-pos-api`, MySQL).

## Installed locations

| What | Where |
| --- | --- |
| Laravel app (server copy) | `C:\banana-pos-api` (+ `.env` with MySQL creds, invite code) |
| Caddy | `C:\caddy\caddy.exe` + `C:\caddy\Caddyfile` |
| WinSW service wrappers | `C:\caddy\services\<service-id>\` (exe + xml per service) |
| Service logs | `C:\caddy\logs\` |
| Maintenance scripts | `C:\banana-pos-api\scripts\` |
| Tailscale | `C:\Program Files\Tailscale\` (service `Tailscale`, auto start) |

## Windows services (auto-start at boot, restart after 10s on failure)

| Service | Runs | Purpose |
| --- | --- | --- |
| `BananaPos-Php9000..9002` | php-cgi workers | FastCGI upstreams (3 = concurrent phone syncs) |
| `BananaPos-Caddy` | caddy | Serves Laravel on 127.0.0.1:8080 |
| `Tailscale` | tailscaled | Tailnet connectivity + TLS termination |
| `MySQL84` | mysqld | Laragon MySQL (pre-existing) |

Restart everything after a Caddyfile/config change:

```powershell
# elevated
C:\banana-pos-api\scripts\restart-server-services.ps1
```

## Caddyfile notes (C:\caddy\Caddyfile)

- `{ admin off }` - **required on this machine**: the default admin port 2019
  sits inside a Hyper-V reserved port range (1962-2061), which kills Caddy at
  startup with "socket access forbidden". Config changes are applied by
  restarting the `BananaPos-Caddy` service instead of `caddy reload`.
- Site address is **`:8080` (host-agnostic)** - requests arrive with either
  `Host: 127.0.0.1` (local checks) or `Host: shifu.tailf94438.ts.net` (via
  `tailscale serve`). A host-keyed site block silently returns Caddy's empty
  200 default for the tailnet hostname - the bug that cost an hour. The site
  binds loopback only, so matching any host is safe.
- 3 php_fastcgi upstreams (round_robin), 13 MB body cap, dotfile 404 guard,
  security headers, `Cache-Control: no-store` on `/api/*`, JSON access log
  with rotation at `C:\caddy\access.log`.

## Tailscale Serve

- Enabled once via the tailnet opt-in link (`/f/serve?node=...`), then:
  `tailscale serve --bg 8080` (persists across reboots; status via
  `tailscale serve status`; disable with `tailscale serve --https=443 off`).
- MagicDNS was already active: machine FQDN = `shifu.tailf94438.ts.net`.
- The first HTTPS request triggers Let's Encrypt issuance and can take
  30-60s - subsequent requests are instant.

## How the phone reaches the server

1. Laptop: `tailscale serve --bg 8080` (persists across reboots; re-run after
   changing the Caddy port).
2. Phones: Tailscale app connected (Always-on VPN), then app base URL =
   `https://banana-pos.<tailnet>.ts.net` (never add `/api/v1`).

## Maintenance cheat-sheet

```powershell
# health of the whole stack
curl http://127.0.0.1:8080/api/v1/health

# service states
Get-Service BananaPos-*, Tailscale, MySQL84

# watch Caddy access log
Get-Content C:\caddy\access.log -Tail 20 -Wait
```

## Update the deployed app

After changing backend code:

```powershell
# 1. copy changed source (never .env / vendor / storage)
robocopy D:\Projects\POS\backend C:\banana-pos-api /E /NFL /NDL /NJH `
  /XD vendor node_modules product-images /XF .env database.sqlite
# 2. re-run migrations if any + restart PHP workers (config caches)
cd C:\banana-pos-api; php artisan config:cache; php artisan route:cache
# elevated: restart PHP services
```

## Secrets on this machine (never commit)

- `C:\banana-pos-api\.env`: DB password, `APP_KEY`, `REGISTRATION_INVITE_CODE`
- Laragon MySQL root password (user's own record)
