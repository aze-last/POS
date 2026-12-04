# Banana POS sync API - progress & handoff

**Last updated:** 2026-12-04
**Phase:** Step 9 backend IMPLEMENTED (`backend/`, 68 tests green) - **server LIVE at `https://shifu.tailf94438.ts.net`** (Windows laptop + Tailscale); remaining: phone setup + 2-device test
**Current decision:** hosting = **Tailscale on the user's Windows laptop** (chosen 2026-12-04: personal use, no domain budget)
**Repo state:** backend, deploy, and the v1.0.9 release bump are committed and pushed; GitHub Release `v1.0.9` published with APK + SHA-256.

> Read this first when picking up the conversation. It records what was built,
> what was decided, the exact client contract, and the Tailscale path currently
> under discussion. `spec.md` remains the source of truth.

## 1. Objective

Deploy the Step 9 Laravel + MySQL sync API for the offline-first Flutter app,
behind Caddy, so phones can sync when the server is reachable. The POS remains
fully usable offline; sync is optional and must tolerate nightly downtime and
full server replacement.

Status: the Laravel backend **now exists in this repository at `backend/`**
(standard Laravel 13 project, Sanctum token auth, SQLite in tests / MySQL in
production). All `/api/v1` routes from section 4 are implemented and covered by
68 passing tests (`cd backend && php artisan test`). The remaining work is
deployment: provision the server, install the Caddy variant, and smoke test.

## 2. What already exists

| File | Purpose | State |
| --- | --- | --- |
| `backend/` | The Laravel 13 sync API (routes, services, migrations, tests) | Implemented, 68 tests green |
| `backend/AGENTS.md` | Project-specific backend guide (wire contract, invariants) | Complete |
| `deploy/Caddyfile` | Production Caddy v2 site block for a public domain | Validated with Caddy v2.11.9 |
| `deploy/Caddyfile.tailscale` | Tailscale variant: `*.ts.net` site + `tailscale cert` files | Validated with Caddy v2.11.9 |
| `deploy/OLD-PC-SETUP.md` | Ordered checklist: old PC + Ubuntu Server + Tailscale deployment | Complete |
| `deploy/README.md` | Deployment runbook + Tailscale appendix (A) | Complete |
| `deploy/server.env.example` | Laravel production `.env` template, blank secrets | Complete |
| `deploy/PROGRESS.md` | This handoff document | Current |

### Backend layout (`backend/`)

- `app/Sync/EntitySchema.php` - strict per-entity payload contract (JSON-int
  centavos/grams, ISO-8601 UTC canonicalisation, business rules); locked by
  `tests/Unit/EntitySchemaTest.php`.
- `app/Sync/SyncPushService.php` - per-mutation processing in one transaction
  per batch: `(user_id, client_mutation_id)` idempotent replay of the stored
  ack, append-only union merge for `sale_edits`/`capital_history`, LWW with
  `device_id` tie-breaker, `conflict_stale` carries a full `server_record`.
- `app/Sync/LockedDayGuard.php` - server-side backstop: rejects modifications
  of settled records whose mutation timestamp is NEWER than the lock, so
  pre-lock offline work is never stranded; new inserts always pass.
- `app/Sync/SyncPullService.php` - change feed over `sync_changes.seq` (global
  auto-increment; per-user gaps are fine); `next_seq` = last returned row.
- `app/Support/ServerMeta.php` - `server_instance_id` is stored in the
  `server_meta` **database table**, generated once per install; a wiped
  database intentionally gets a new ID (that IS the client's relink signal).
  There is deliberately no `SERVER_INSTANCE_ID` env var.
- `app/Support/DateTimes.php` - all datetimes bind as `Y-m-d H:i:s.u` strings
  so MySQL DATETIME(6) microseconds survive Laravel's grammar.
- `routes/api.php` - the eight `/api/v1` endpoints below; nothing else.
- Tests: `tests/Feature/` (health, auth, push, pull, images) + `tests/Unit/`.
  Known testing quirk: Sanctum's RequestGuard caches its user across requests
  within one test, so `SyncTestCase::call()` calls `auth()->forgetGuards()`.

### Caddyfile

- Automatic HTTPS (ACME) for the placeholder `pos-api.yourdomain.com`.
- Dotfile guard at any depth, with `/.well-known/acme-challenge/*` excluded.
  The regex was corrected to `(^|/)\.`; the earlier `/(^|/)\.` form never
  matched `/.env` or `/foo/.env` and was therefore inert. The Tailscale variant
  blocks every dotfile because it has no ACME challenge.
- `request_body max_size 13MB`, matching PHP `post_max_size=13M` and
  `upload_max_filesize=12M`.
- `encode zstd gzip`, security headers, `Cache-Control: no-store` on `/api/*`.
- `php_fastcgi unix//run/php/php8.3-fpm.sock` + `file_server`.
- JSON access log at `/var/log/caddy/pos-api.log`, 10 MiB x 5.
- Caddy 2.7+ recommended for correct oversized-body handling.
- Validated with `caddy validate`; result: **Valid configuration**.

### Caddyfile.tailscale

- Site address is the placeholder `banana-pos.tail1234.ts.net`.
- `tls` loads `/etc/caddy/tls/pos.crt` and `pos.key` issued by `tailscale cert`.
- No ACME email or HTTP-01 challenge; every dotfile is blocked.
- All other directives match the base Caddyfile.
- `caddy adapt` passes, and `caddy validate` passes once the certificate files
  exist (verified with Caddy v2.11.9).

### README

Covers: prerequisites, MySQL database/user, Laravel ownership and permissions,
Composer/migrations/caches, PHP-FPM, Caddy install, contract smoke tests,
Flutter connection, backups, updates, troubleshooting, security checklist.

### Environment template

`APP_ENV=production`, `APP_DEBUG=false`, MySQL on `127.0.0.1`, Sanctum
token-only auth, database-stored `server_instance_id` (no env var), optional
`REGISTRATION_INVITE_CODE`, `SYNC_TIMEZONE`. All secrets are blank.

## 3. Decisions already made

- MySQL binds to `127.0.0.1` only. Port 3306 is never exposed publicly.
  Remote DB work goes through SSH or a Tailscale connection.
- No `APP_KEY`, DB password, admin key, or service key in Flutter, APK,
  `--dart-define`, Git, or Caddy config.
- The app stores only the runtime API base URL and the user's Sanctum Bearer
  token (`flutter_secure_storage`).
- HTTPS is mandatory in the app. Only `localhost`, `127.0.0.1`, and `10.0.2.2`
  may use HTTP for emulator testing.
- `server_instance_id` must stay stable for the life of an installation. A new
  value tells the client the server was wiped and triggers relink / re-upload.
- Backend must preserve integer centavos and grams, UUID primary keys,
  idempotent `client_mutation_id` pushes, LWW `updated_at`, soft-delete
  tombstones, and append-only `sale_edits` / `capital_history` (spec §7.3).
- `server_instance_id` is database-stored (`server_meta` table), not an env
  var: a wiped/re-migrated DB gets a new ID by design, which triggers the
  client's relink + re-upload flow.
- Failed logins answer 422 (never 401): 401 means "server wiped, relink" on
  the client and must not fire on a typo.
- Locked-day guard is server-side but conservative: only mutations that would
  modify a settled record with a timestamp newer than the lock are rejected;
  new inserts and `sale_edits` always pass so legitimate offline work is
  never stranded in a permanently-failed outbox state.
- Product photo uploads re-broadcast the product on the change feed (new
  `sync_changes` row) so devices that already pulled the pre-image payload
  retry the download; the bumped timestamp nudges by 1µs if the stored
  timestamp is ahead (clock-skew safe).

## 4. Exact client contract

The client appends `/api/v1` itself. The user enters **scheme + host only**,
for example `https://pos-api.yourdomain.com` or
`https://banana-pos.example-tailnet.ts.net`. A trailing slash is normalized,
but a path is not rejected by validation - entering `.../api/v1` produces
`/api/v1/api/v1/...` and will fail.

| Method | Path | Auth | Purpose |
| --- | --- | --- | --- |
| `GET` | `/api/v1/health` | No | URL validation + instance identity |
| `POST` | `/api/v1/auth/register` | No | Create account, return token |
| `POST` | `/api/v1/auth/login` | No | Sign in, return token |
| `POST` | `/api/v1/auth/logout` | Bearer | Revoke current token |
| `POST` | `/api/v1/sync/push` | Bearer | Idempotent mutation batch |
| `GET` | `/api/v1/sync/pull?since_seq=N&limit=200` | Bearer | Incremental changes |
| `POST` | `/api/v1/products/{uuid}/image` | Bearer | Multipart photo upload |
| `GET` | `/api/v1/products/{uuid}/image` | Bearer | JPEG download or 404 |

### Health

```json
{
  "status": "ok",
  "server_instance_id": "stable-uuid",
  "api_version": "1",
  "has_users": false
}
```

`api_version` is parsed as a string. `has_users` is a first-run hint: on a fresh
server the first registrant becomes the owner, so register immediately or set
`REGISTRATION_INVITE_CODE`.

### Auth

Request fields: `name`, `email`, `password`, `device_id`, `device_name`, and
optional `invite_code` (register only). Login uses `email`, `password`,
`device_id`, `device_name`.

```json
{
  "token": "1|plain-text-sanctum-token",
  "user": {
    "uuid": "user-uuid",
    "email": "user@example.com",
    "name": "User Name"
  },
  "server_instance_id": "stable-uuid"
}
```

The client accepts `user.uuid` or falls back to `user.id`; new backends should
return `uuid`.

### Push

Batch size is **50 mutations**. Every mutation carries a client-generated UUID:

```json
{
  "device_id": "device-uuid",
  "server_instance_id": "stable-uuid",
  "mutations": [
    {
      "client_mutation_id": "uuid",
      "entity_type": "sales",
      "entity_id": "uuid",
      "op": "upsert",
      "updated_at": "2026-12-03T12:00:00.000Z",
      "payload": {}
    }
  ]
}
```

Response:

```json
{
  "server_instance_id": "stable-uuid",
  "server_seq": 123,
  "results": [
    {
      "client_mutation_id": "uuid",
      "entity_type": "sales",
      "entity_id": "uuid",
      "status": "applied",
      "server_seq": 123,
      "server_record": {},
      "error": null
    }
  ]
}
```

Statuses: `applied`, `duplicate_ignored`, `conflict_stale`,
`validation_error`. The client removes an outbox row only for `applied` and
`duplicate_ignored`.

Entity types in FK order: `products`, `restock_purchases`, `stock_batches`,
`capital_history`, `sales`, `sale_items`, `sale_edits`, `expenses`, `payouts`,
`settings`.

### Pull

Page size is **200**.

```json
{
  "server_instance_id": "stable-uuid",
  "next_seq": 456,
  "has_more": false,
  "changes": [
    {
      "server_seq": 456,
      "entity_type": "sales",
      "entity_id": "uuid",
      "updated_at": "2026-12-03T12:05:00.000Z",
      "deleted_at": null,
      "payload": {}
    }
  ]
}
```

`server_seq` must be a server-assigned monotonic cursor, never a phone clock.
The client must not let a pull overwrite a local row with newer unpushed
outbox work.

### Product images

`POST` is `multipart/form-data` with `image` (JPEG) and `image_hash`. `GET`
returns `image/jpeg` or 404. Both are owner-scoped via the Bearer token.
Photos are 512x512 JPEG quality 70; the 13 MB Caddy cap is ample.

### Error semantics

- `401` - token expired or server wiped. The client treats this as an auth
  reset; local data is never deleted.
- `5xx` / timeout / socket failure - server offline; outbox retries later.
- `server_instance_id` mismatch - relink required; user may run
  "Upload All Local Data to Server" after signing in on the new server.

## 5. Hosting options

**Decision 2026-12-04: Tailscale is the chosen path.** Personal-use app, no
domain budget; Tailscale is free at this scale, works behind CGNAT/residential
internet with no inbound ports, and keeps the API private to the owner's
devices. The public-domain runbook is retained below as a fallback.

| Option | Needs | Cost | Phone experience |
| --- | --- | --- | --- |
| **Tailscale (CHOSEN)** | Tailscale on server + every phone | Free for this scale | Phone must keep Tailscale connected |
| Real domain + public IP | domain, ports 80/443 | ~$10/year | Works anywhere, no extra app |
| DuckDNS subdomain | public IP, ports 80/443 | Free | Works anywhere, no extra app |
| nip.io / sslip.io | public IP | Free | Third-party DNS; less reliable |

A paid domain is **not required**. The domain only exists so a public CA can
issue a trusted TLS certificate. A self-signed `tls internal` certificate will
fail on the phone: the client has no `badCertificateCallback`.

Tailscale also works behind CGNAT, requires no inbound ports, and keeps the
API off the public internet.

## 6. Tailscale path

### 6.1 What changes

Only the network and TLS layer:

```text
Phone (Tailscale app)
  -> WireGuard-encrypted tailnet
  -> server tailscale0
  -> Caddy :443 (certificate for banana-pos.<tailnet>.ts.net)
  -> PHP 8.3-FPM
  -> Laravel
  -> MySQL 127.0.0.1:3306
```

No public 80/443, no port forwarding, no domain purchase, no MySQL exposure.
Caddy, Laravel, MySQL, backups, and the app's sync code are unchanged.

### 6.2 Prerequisites

1. A Tailscale account and the same tailnet on the server and phones.
2. In the Tailscale admin console -> **DNS**:
   - Enable **MagicDNS**.
   - Under **HTTPS Certificates**, select **Enable HTTPS** and acknowledge that
     machine names and the tailnet DNS name are published in a public ledger.
3. Choose the server's tailnet hostname **before** issuing the certificate:

   ```bash
   curl -fsSL https://tailscale.com/install.sh | sh
   sudo tailscale up --hostname=banana-pos
   tailscale status
   ```

4. Read the resulting FQDN from the admin console or:

   ```bash
   tailscale status --json | jq -r '.Self.DNSName' | sed 's/\.$//'
   ```

   Example: `banana-pos.tail1234.ts.net`.

Changing the hostname or tailnet name later changes the URL and requires a new
certificate.

### 6.3 Issue the certificate on the server

`tailscale cert` obtains a real Let's Encrypt certificate through Tailscale. It
does not need inbound ports.

```bash
sudo install -d -o caddy -g caddy -m 750 /etc/caddy/tls

FQDN="banana-pos.tail1234.ts.net"

sudo tailscale cert \
  --cert-file /etc/caddy/tls/pos.crt \
  --key-file  /etc/caddy/tls/pos.key \
  --min-validity=720h \
  "$FQDN"

sudo chown caddy:caddy /etc/caddy/tls/pos.crt /etc/caddy/tls/pos.key
sudo chmod 600 /etc/caddy/tls/pos.key
sudo chmod 644 /etc/caddy/tls/pos.crt
```

Check the subject and dates:

```bash
openssl x509 -in /etc/caddy/tls/pos.crt -noout -subject -dates
```

The certificate is a normal public-CA certificate, so Android trusts it without
installing anything.

### 6.4 Caddyfile variant

`deploy/Caddyfile.tailscale` is the ready-to-use variant. It differs from
`deploy/Caddyfile` only in the site address, the `tls` line, and the dotfile
guard (no ACME exception). Replace the placeholder FQDN in both the site
address and the certificate commands; every other directive is identical.

```caddyfile
https://banana-pos.tail1234.ts.net {
	tls /etc/caddy/tls/pos.crt /etc/caddy/tls/pos.key

	root * /var/www/banana-pos-api/public

	# ... remaining directives identical to deploy/Caddyfile ...
}
```

Do **not** use `tls internal`; the phone will reject it. No ACME email is
needed - the manual certificate files disable automatic HTTPS for the site.

Validate and reload:

```bash
sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
sudo systemctl reload caddy
sudo systemctl status caddy --no-pager
```

### 6.5 Renewal

`tailscale cert` writes files; Tailscale does not know where those files are, so
file-based certificates are **not renewed automatically**. They are 90-day
Let's Encrypt certificates.

Install a weekly root job that renews when less than 30 days remain and reloads
Caddy:

```bash
sudo tee /etc/cron.weekly/banana-pos-cert >/dev/null <<'EOF'
#!/bin/sh
set -eu
FQDN="banana-pos.tail1234.ts.net"
tailscale cert \
  --cert-file /etc/caddy/tls/pos.crt \
  --key-file  /etc/caddy/tls/pos.key \
  --min-validity=720h \
  "$FQDN"
chown caddy:caddy /etc/caddy/tls/pos.crt /etc/caddy/tls/pos.key
chmod 600 /etc/caddy/tls/pos.key
chmod 644 /etc/caddy/tls/pos.crt
systemctl reload caddy
EOF

sudo chmod 755 /etc/cron.weekly/banana-pos-cert
sudo /etc/cron.weekly/banana-pos-cert
```

`--min-validity=720h` forces a new certificate once the existing one has less
than 30 days left. A weekly check leaves roughly 27 days of margin. If renewal
fails, the old certificate remains in place and the next weekly run retries.

If cron is unavailable, use a systemd timer instead; the commands are the same.

Check expiry at any time:

```bash
openssl x509 -enddate -noout -in /etc/caddy/tls/pos.crt
```

### 6.6 Firewall and tailnet access

Caddy listens on `:443` on all interfaces. If the server has a public IP,
restrict 443 to the Tailscale interface so the API is tailnet-only:

```bash
sudo ufw allow in on tailscale0 to any port 443 proto tcp
sudo ufw deny 443/tcp
sudo ufw deny 80/tcp
sudo ufw reload
sudo ufw status verbose
```

Order matters in ufw: the interface-specific allow must come before the broad
deny. If ufw is inactive, either enable it carefully (allow SSH first) or rely
on the provider firewall / no public IP.

Verify listeners:

```bash
ss -lntp | grep -E ':(80|443|3306)\b'
```

Expected: 443 on Caddy, 3306 only on `127.0.0.1`. Port 80 is not needed by
Tailscale certificate issuance.

Tailscale's default ACL lets every device in the tailnet reach every port. If
the tailnet is shared with other people or devices, add a grant limited to the
POS phones, and set `REGISTRATION_INVITE_CODE` so a tailnet member cannot create
an account freely.

### 6.7 Phone setup

1. Install Tailscale from the Play Store and sign in with the same tailnet.
2. Turn the VPN on. For a stall phone, enable Android's **Always-on VPN** for
   Tailscale and disable battery optimization for it.
3. Open a browser on the phone and visit:

   ```text
   https://banana-pos.tail1234.ts.net/api/v1/health
   ```

   A JSON health response proves DNS, TLS, Caddy, PHP, and Laravel all work.
4. In the app: **Settings -> Cloud Sync -> API Base URL** =
   `https://banana-pos.tail1234.ts.net` (no trailing slash, no `/api/v1`).
5. Test the URL, save, then register the first user (or use the invite code).
6. On a second phone, install Tailscale, sign in, and log into the same POS
   account. Pull should populate the second device.

If Tailscale is disconnected, sync fails gracefully and the POS keeps working
offline. Reconnect Tailscale and the 30-second auto-sync / resume sync resumes.

### 6.8 Trade-offs and gotchas

**Pros**

- No domain purchase and no public 80/443 exposure.
- Works behind CGNAT and on residential connections without port forwarding.
- Real public-CA certificate; Android trusts it.
- MySQL remains loopback-only; the API is reachable only by tailnet devices.
- Tailscale traffic is WireGuard end-to-end encrypted.

**Cons / operational notes**

- Every phone must have Tailscale installed, signed in, and connected. This is
  the main usability cost for non-technical stall workers.
- Android may kill the VPN for battery; always-on VPN and battery
  optimization exemptions help.
- File-based certificates need the weekly renewal job in §6.5.
- Renaming the server or tailnet changes the FQDN and requires a new
  certificate and an app URL change.
- Tailscale's coordination service is required to establish connections. The
  app is offline-first, so an outage pauses sync but does not stop sales.
- Tailscale is an extra network layer, not a replacement for Sanctum. Keep the
  Bearer token, ownership scoping, and invite code.
- If the server also has a public IP, do not assume "Tailscale only" - Caddy
  still binds all interfaces. Use the firewall rules in §6.6.

### 6.9 Alternative: `tailscale serve`

If you do not want to manage certificate files, let Tailscale terminate TLS and
proxy to a loopback-only Caddy:

```bash
# Caddy listens on http://127.0.0.1:8080 instead of :443.
sudo tailscale serve --bg 8080
tailscale serve status
```

Caddyfile site address becomes `http://127.0.0.1:8080`; keep the same Laravel
root and PHP directives. Tailscale provisions and renews the certificate
automatically.

Trade-off: the backend sees the proxy (`127.0.0.1`) rather than the phone's
tailnet IP. Caddy and Laravel must trust the forwarded client IP, or IP-based
throttling (for example `throttle:5,1` on auth) will treat every phone as one
client and can lock users out together. Verify the forwarded headers and
configure trusted proxies before choosing this path. The direct-certificate
setup in §6.3-§6.5 keeps real client IPs and is the recommended default.

### 6.10 Not recommended: the `caddy-tailscale` plugin

`github.com/tailscale/caddy-tailscale` can embed a tailnet node in Caddy and
renew certificates automatically, but it is explicitly experimental and
requires a custom Caddy build (`xcaddy`). Do not put it in the production
runbook unless the user accepts that risk.

## 7. Recommended sequence

1. ~~Decide Tailscale vs public domain~~ **Decided 2026-12-04: Tailscale.**
2. Deploy `backend/` to `/var/www/banana-pos-api` (rsync or git clone of the
   backend directory), then `composer install --no-dev --optimize-autoloader`,
   `.env` from `deploy/server.env.example`, `php artisan key:generate`,
   `php artisan migrate --force`, config/route caches. The backend's own
   `AGENTS.md` documents the required PHP extensions and env keys.
3. Install the Tailscale path: Appendix A of `deploy/README.md` +
   `deploy/Caddyfile.tailscale` (issue the certificate with `tailscale cert`,
   weekly renewal cron from §6.5).
4. Set `REGISTRATION_INVITE_CODE` and `SYNC_TIMEZONE` in `.env` if the server
   is reachable by anyone other than the owners. `server_instance_id` needs no
   configuration - it is created in `server_meta` on first health check.
5. Run the health/auth/push/pull smoke tests from `deploy/README.md` section 6.
6. Configure the app URL, register, sync a sale, and verify a second device.
7. Install backups (`deploy/README.md` section 8) and the certificate renewal
   job (§6.5).
8. Reboot the server once and confirm `tailscaled`, Caddy, PHP-FPM, and MySQL
   all come back and health still returns 200.

## 8. Open decisions

- **Hosting: RESOLVED 2026-12-04 - Tailscale.** `deploy/Caddyfile.tailscale`
  is the production config; `deploy/Caddyfile` stays as a public-domain
  fallback. Follow README Appendix A end to end.
- **Server hardware/OS: RESOLVED 2026-12-04 - an old PC/laptop the user owns,
  running Ubuntu Server 24.04 LTS.** Follow `deploy/OLD-PC-SETUP.md` phase by
  phase (it wraps README + Appendix A in execution order and adds the
  Windows->server copy commands and laptop lid/power settings). The backend
  needs PHP >= 8.3 with `pdo_mysql`, `mbstring`, `openssl`, `gd`, `fileinfo`.
- **Invite code:** recommended if the tailnet is shared or the API is public
  (`REGISTRATION_INVITE_CODE` in `.env`; when empty, registration closes
  after the first account).
- **Photo storage:** local disk is sufficient for this scale; the API contract
  hides the storage choice from the app.
- **Backups:** destination and offsite copy. The README backs up to
  `/var/backups/banana-pos`; copy that off the server.
- **Tailscale cert renewal:** cron vs systemd timer. Either is fine; the cron
  example is in §6.5.
- **Committing `backend/` + `deploy/`:** both directories are untracked; commit
  only when the user asks.

## 9. Verification checklist

Run from a tailnet device (phone browser or a laptop joined to the tailnet):

```bash
curl -fsS https://banana-pos.tail1234.ts.net/api/v1/health | jq
```

Certificate check:

```bash
echo | openssl s_client \
  -connect banana-pos.tail1234.ts.net:443 \
  -servername banana-pos.tail1234.ts.net 2>/dev/null \
  | openssl x509 -noout -subject -dates
```

Tailnet reachability:

```bash
tailscale ping banana-pos
```

Listener and database exposure:

```bash
ss -lntp | grep -E ':(80|443|3306)\b'
```

App end-to-end:

- Save the URL in Settings; the health check passes.
- Register the first user; `has_users` becomes true.
- Create a sale on phone A and sync; phone B pulls it.
- Edit a sale, sync, and confirm the `sale_edits` audit row arrives.
- Upload a product photo; it appears on the other phone.
- Stop the server (or Tailscale) during a sale; the POS still works; sync
  recovers when it returns.
- Reboot the server; health returns without manual intervention.

## 10. Guardrails

- Never expose MySQL `3306` publicly; verify with `ss` and the provider firewall.
- Never commit `.env`, `APP_KEY`, DB passwords, Sanctum tokens, the Android
  keystore, or `key.properties`.
- Never use `tls internal` or a self-signed certificate for the phone-facing
  API; the client will reject it.
- Never change `server_instance_id` casually; it triggers the client's
  wiped-server relink flow. It lives in the `server_meta` table, so `migrate`
  is safe but wiping/re-creating the database intentionally rotates it.
- Never hard-delete synced rows; use `deleted_at` tombstones.
- Never put `/api/v1` in the app's base URL; the client appends it.
- Never run `migrate:fresh` or restore over a live server without a backup.
- Do not use Tailscale Funnel unless the user explicitly wants public internet
  exposure; Funnel is a different security model.
- Review `deploy/` before committing. It currently contains placeholders only,
  but confirm no real hostname, email, or secret was pasted in.

## 11. References

- `spec.md` section 7.3 - authoritative sync behavior and invariants.
- `lib/data/services/laravel_api_client.dart` - routes, JSON keys, statuses.
- `lib/data/services/sync_service.dart` - batching, outbox, pull, images.
- `lib/data/services/sync_config_service.dart` - URL validation rules.
- `backend/AGENTS.md` - backend wire contract, architecture, testing rules.
- `backend/tests/` - the executable contract (68 tests).
- `deploy/README.md` - full server runbook (public-domain path).
- `deploy/Caddyfile` - base Caddy configuration.
- `deploy/server.env.example` - Laravel `.env` template.
- Tailscale HTTPS: https://tailscale.com/kb/1153/enabling-https
- Tailscale CLI `cert`: https://tailscale.com/kb/1080/cli#cert
- Tailscale Serve: https://tailscale.com/kb/1312/serve
- Caddy `tls` directive: https://caddyserver.com/docs/caddyfile/directives/tls

## 12. Note for the next model

Read this file, then `spec.md` section 7.3, then `backend/AGENTS.md`, then
`deploy/OLD-PC-SETUP.md`. The Laravel backend is built and tested at
`backend/` (`php artisan test` = 68 passing); route/JSON shapes are locked by
tests and must not drift from `lib/data/services/laravel_api_client.dart`.
Hosting is decided: **Tailscale on an old PC/laptop running Ubuntu Server
24.04** - the remaining work is physical provisioning, which the user does
following `deploy/OLD-PC-SETUP.md` (they run the commands and can paste output
back for debugging; there is no SSH access from the dev machine in this
session). Keep this file updated with the final hostname, tailnet name, and
certificate-renewal choice (omit secrets).
