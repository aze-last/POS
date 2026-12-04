# Deploying the Banana POS sync API (Laravel + MySQL + Caddy)

This runbook covers the server side of the Step 9 cloud sync contract in
`spec.md` §7.3: a self-hosted Laravel REST API backed by MySQL, served over
HTTPS. Two hosting paths are supported:

- **Public domain** (this runbook): `https://pos-api.yourdomain.com`, with
  Caddy obtaining and renewing the certificate automatically.
- **Tailscale** (Appendix A): `https://banana-pos.tail1234.ts.net`, with a
  Let's Encrypt certificate issued by `tailscale cert`. No public IP, port
  forwarding, or purchased domain is required.

> **Chosen path (2026-12-04): Tailscale.** Personal-use app, no domain budget.
> Use **Appendix A** as the primary runbook and `deploy/Caddyfile.tailscale`
> as the production Caddy config. The public-domain sections below remain
> valid as a fallback if a domain is ever purchased.

The Laravel backend **lives in this repository at `backend/`** (Laravel 13 +
Sanctum; see `backend/AGENTS.md` for its architecture and wire contract). The
examples below assume it is deployed to `/var/www/banana-pos-api`; adjust paths
if yours differs.

Files in this directory:

| File | Purpose |
| --- | --- |
| `Caddyfile` | Public-domain Caddy site block (fallback path). |
| `Caddyfile.tailscale` | **Production** Caddy config for the chosen Tailscale path. |
| `OLD-PC-SETUP.md` | Ordered setup checklist: old PC + Ubuntu Server + Tailscale. |
| `server.env.example` | Server-side Laravel `.env` template (no secrets). |
| `PROGRESS.md` | Deployment decisions, client contract, and handoff notes. |

> **Secrets rule:** the real `.env`, `APP_KEY`, and database password exist
> only on the server and are never committed. On the phone, only the runtime
> API base URL and the signed-in user's Sanctum Bearer token are stored. See
> `AGENTS.md` §4 and §11.

---

## 1. Prerequisites

- A Linux server (Debian/Ubuntu commands below). The public-domain path needs a
  public IPv4 address; the Tailscale path does not (Appendix A).
- A DNS record for the public-domain path:
  `pos-api.yourdomain.com` → server IPv4 (and AAAA if IPv6). Skip it for
  Tailscale; MagicDNS provides the name.
- Ports **80** and **443** open for the public-domain path. Caddy uses port 80
  for the ACME challenge and the HTTPS redirect. Tailscale needs no inbound
  port; see Appendix A.4 for its firewall rules.
- Caddy **2.7 or newer recommended** (`caddy version`). `request_body`
  exists in older 2.x releases, but 2.7 fixed oversized uploads returning
  `502` instead of `413`.
- PHP **8.3** with the FPM SAPI, MySQL 8.x, Composer 2, Git.

On Ubuntu 22.04, PHP 8.3 comes from the `ondrej/php` PPA:

```bash
sudo apt install -y software-properties-common
sudo add-apt-repository -y ppa:ondrej/php
```

Ubuntu 24.04 ships PHP 8.3 in its own repositories.

Update package lists and install:

```bash
sudo apt update
sudo apt install -y \
  caddy composer curl git jq unzip mysql-server \
  php8.3-fpm php8.3-cli php8.3-mysql php8.3-mbstring php8.3-xml \
  php8.3-curl php8.3-zip php8.3-bcmath php8.3-gd php8.3-intl
```

If `apt` installs an old Caddy, use the official repository:
<https://caddyserver.com/docs/install#debian-ubuntu-raspbian>.

Firewall (if enabled):

```bash
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw allow 443/udp   # optional: HTTP/3 (QUIC); TCP 443 is the fallback
sudo ufw enable
```

Do **not** expose MySQL: the next section binds it to loopback.

These firewall rules are for the public-domain path. For Tailscale, use the
interface-scoped rules in Appendix A.4 instead.

---

## 2. Create the MySQL database and user

```bash
sudo mysql
```

```sql
CREATE DATABASE banana_pos
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;

-- Laravel connects over TCP (DB_HOST=127.0.0.1); the CLI and mysqldump use
-- the Unix socket (host "localhost"). Create both so either path works, even
-- when MySQL runs with skip_name_resolve.
CREATE USER 'banana_pos'@'localhost'
  IDENTIFIED BY '<STRONG_RANDOM_PASSWORD>';
CREATE USER 'banana_pos'@'127.0.0.1'
  IDENTIFIED BY '<STRONG_RANDOM_PASSWORD>';   -- same password as above

-- REFERENCES is required for foreign keys. DROP is only needed for rollbacks
-- and migrate:fresh; omit it if you prefer a stricter production grant.
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX, DROP, REFERENCES
  ON banana_pos.* TO 'banana_pos'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX, DROP, REFERENCES
  ON banana_pos.* TO 'banana_pos'@'127.0.0.1';

FLUSH PRIVILEGES;
EXIT;
```

Confirm MySQL listens on loopback only:

```bash
sudo sed -i -E 's/^[#[:space:]]*bind-address.*/bind-address = 127.0.0.1/' \
  /etc/mysql/mysql.conf.d/mysqld.cnf
sudo systemctl restart mysql

sudo ss -lntp | grep 3306
# Expected: 127.0.0.1:3306 (or [::1]:3306), NOT 0.0.0.0:3306 or [::]:3306
```

---

## 3. Deploy the Laravel application

The application source is the `backend/` directory of this repository. Upload
it (rsync, or git clone once `backend/` is committed):

```bash
sudo mkdir -p /var/www
sudo chown "$USER":www-data /var/www

# Option A: rsync from a workstation checkout of D:\Projects\POS
#   rsync -a --delete --exclude '.env' --exclude 'vendor/' \
#     --exclude 'node_modules/' --exclude 'storage/app/private/product-images/' \
#     backend/ <user>@<server>:/var/www/banana-pos-api/
# Option B: git clone (after backend/ has been committed)
cd /var/www
git clone <REPO_URL> banana-pos-api
cd banana-pos-api
```

### 3.1 Configure the environment

```bash
cp .env.example .env                  # backend's own template
# or: cp /path/to/POS/deploy/server.env.example .env
```

Edit `.env` and set at minimum:

- `APP_ENV=production`, `APP_DEBUG=false`
- `APP_URL=https://pos-api.yourdomain.com`
- `DB_HOST=127.0.0.1`, `DB_PORT=3306`
- `DB_DATABASE=banana_pos`, `DB_USERNAME=banana_pos`,
  `DB_PASSWORD=<the password from step 2>`
- `REGISTRATION_INVITE_CODE=<random string>` (recommended; when left empty,
  registration closes permanently after the first account)
- `SYNC_TIMEZONE=Asia/Manila` (must match the phones' timezone: locked-payout
  day math depends on it)
- `LOG_LEVEL=warning`

`server_instance_id` needs **no configuration**: the backend generates it once
and stores it in the `server_meta` database table on first use. It stays
stable for the life of the installation; a wiped/re-migrated database gets a
new value by design, which is how phones detect a replaced server and offer
"Upload All Local Data to Server".

### 3.2 Set ownership and permissions

The deploy user owns the code; PHP-FPM (`www-data`) gets read access. Only
`storage/` and `bootstrap/cache/` are writable at runtime. Adding the deploy
user to `www-data` lets `composer install` refresh Laravel's package cache
without becoming `www-data`.

```bash
sudo usermod -aG www-data "$USER"
newgrp www-data        # starts a subshell with the new group; continue there

sudo chown -R "$USER":www-data /var/www/banana-pos-api
sudo find /var/www/banana-pos-api -type d -exec chmod 750 {} \;
sudo find /var/www/banana-pos-api -type f -exec chmod 640 {} \;
sudo chmod 640 /var/www/banana-pos-api/.env

# Setgid keeps new files in the www-data group.
sudo chown -R www-data:www-data \
  /var/www/banana-pos-api/storage \
  /var/www/banana-pos-api/bootstrap/cache
sudo find /var/www/banana-pos-api/storage \
  /var/www/banana-pos-api/bootstrap/cache -type d -exec chmod 2775 {} \;
sudo find /var/www/banana-pos-api/storage \
  /var/www/banana-pos-api/bootstrap/cache -type f -exec chmod 664 {} \;
```

### 3.3 Install dependencies, migrate, and cache

```bash
cd /var/www/banana-pos-api

composer install --no-dev --optimize-autoloader --no-interaction

php artisan key:generate --force       # writes APP_KEY into .env

# Composer may have created root/deploy-owned cache files; hand them back.
sudo chown -R www-data:www-data storage bootstrap/cache

sudo -u www-data php artisan migrate --force
sudo -u www-data php artisan config:cache
sudo -u www-data php artisan route:cache       # routes are closure-free, so this works
sudo -u www-data php artisan view:cache
```

---

## 4. Configure PHP 8.3-FPM

Check that the pool matches the socket used by Caddy
(`/etc/php/8.3/fpm/pool.d/www.conf`):

```ini
listen = /run/php/php8.3-fpm.sock
listen.owner = www-data
listen.group = www-data
listen.mode = 0660
user = www-data
group = www-data
```

PHP must accept the same upload size Caddy allows. Edit
`/etc/php/8.3/fpm/php.ini` (and `/etc/php/8.3/cli/php.ini` so artisan behaves
the same) and set:

```ini
upload_max_filesize = 12M
post_max_size = 13M
memory_limit = 256M
max_execution_time = 60
```

Keep `post_max_size` at least as large as Caddy's `max_size` and
`upload_max_filesize` a little smaller, so multipart overhead does not trip the
limit. The app compresses photos to 512×512 JPEG before upload, so real
requests are far below these caps.

Validate and restart:

```bash
sudo php-fpm8.3 -t
sudo systemctl restart php8.3-fpm
ls -l /run/php/php8.3-fpm.sock
# Expected: srw-rw---- www-data www-data
```

Caddy runs as the `caddy` user and must be able to connect to the socket.
Add it to the `www-data` group once:

```bash
sudo usermod -aG www-data caddy
sudo systemctl restart caddy
sudo -u caddy test -w /run/php/php8.3-fpm.sock && echo "socket OK"
```

The `caddy` user also needs traverse (`x`) permission on the app directory
to stat `public/index.php`; membership in `www-data` covers both the socket
and the `750` app tree. Do not make the socket world-writable (`0666`).

---

## 5. Install the Caddy configuration

This section is for the public-domain path. For Tailscale, skip to Appendix A.3
and install `deploy/Caddyfile.tailscale`.

From a checkout of this repository on your workstation, copy the file over
first (or create it directly on the server):

```bash
scp deploy/Caddyfile <user>@<server>:/tmp/Caddyfile
```

Then, on the server:

```bash
sudo install -d -o caddy -g caddy -m 0755 /var/log/caddy

sudo cp /tmp/Caddyfile /etc/caddy/Caddyfile
# Replace the placeholder hostname and email before validating:
sudoedit /etc/caddy/Caddyfile

sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
sudo systemctl enable --now caddy
sudo systemctl reload caddy
```

Check that Caddy obtained a certificate:

```bash
sudo journalctl -u caddy -n 100 --no-pager
curl -sS -o /dev/null -w '%{http_code}\n' \
  https://pos-api.yourdomain.com/api/v1/health
# Expected: 200
```

If the hostname is behind Cloudflare, set the DNS record to **DNS only**
(grey cloud) until the certificate is issued, then optionally proxy it and
enable the `servers { ... }` block in `Caddyfile`.

---

## 6. Verify the API contract

The Flutter client (`lib/data/services/laravel_api_client.dart`) requires
exactly these routes:

| Method | Path | Auth | Required response / behavior |
| --- | --- | --- | --- |
| `GET` | `/api/v1/health` | none | `status`, `server_instance_id`, `api_version`, `has_users` |
| `POST` | `/api/v1/auth/register` | none | `token`, `user` (`uuid`/`id`, `email`, `name`), `server_instance_id`; accepts `name`, `email`, `password`, `device_id`, `device_name`, optional `invite_code` |
| `POST` | `/api/v1/auth/login` | none | Same shape as register; token scoped to `device_id` |
| `POST` | `/api/v1/auth/logout` | Bearer | Revokes the current token |
| `POST` | `/api/v1/sync/push` | Bearer | Body: `device_id`, optional `server_instance_id`, `mutations[]`; returns `server_instance_id`, `server_seq`, `results[]` with `client_mutation_id`, `entity_type`, `entity_id`, `status` (`applied` / `duplicate_ignored` / `conflict_stale` / `validation_error`), optional `server_seq`, `server_record`, `error` |
| `GET` | `/api/v1/sync/pull?since_seq=&limit=200` | Bearer | Returns `server_instance_id`, `next_seq`, `has_more`, `changes[]` with `server_seq`, `entity_type`, `entity_id`, `updated_at`, `deleted_at`, `payload` |
| `POST` | `/api/v1/products/{uuid}/image` | Bearer | Multipart `image` + `image_hash`; JPEG; owner-scoped |
| `GET` | `/api/v1/products/{uuid}/image` | Bearer | JPEG bytes or `404`; owner-scoped |

Health check:

```bash
curl -sS https://pos-api.yourdomain.com/api/v1/health | jq .
```

Expected shape:

```json
{
  "status": "ok",
  "server_instance_id": "6f6f0f7a-...",
  "api_version": "1",
  "has_users": false
}
```

`has_users` should reflect whether any account exists on this server; it is
used as a first-run hint. `server_instance_id` must stay stable for the life
of the installation.

Register a smoke-test account (this creates a real user; skip it if you will
register from the app instead):

```bash
BASE=https://pos-api.yourdomain.com

curl -sS -X POST "$BASE/api/v1/auth/register" \
  -H 'Accept: application/json' \
  -H 'Content-Type: application/json' \
  -d '{
    "name": "Deploy Smoke Test",
    "email": "smoke@example.com",
    "password": "<STRONG_PASSWORD>",
    "device_id": "00000000-0000-4000-8000-000000000001",
    "device_name": "Deploy smoke test"
  }' | jq .
```

If the backend gates registration behind an invite code, add
`"invite_code": "<CODE>"` to the JSON body.

Then verify an empty push and a pull with the returned token:

```bash
TOKEN='<token from the response>'
DEVICE='00000000-0000-4000-8000-000000000001'
INSTANCE='<server_instance_id from the response>'

curl -sS -X POST "$BASE/api/v1/sync/push" \
  -H 'Accept: application/json' \
  -H 'Content-Type: application/json' \
  -H "Authorization: Bearer $TOKEN" \
  -d "{\"device_id\":\"$DEVICE\",\"server_instance_id\":\"$INSTANCE\",\"mutations\":[]}" | jq .

curl -sS "$BASE/api/v1/sync/pull?since_seq=0&limit=200" \
  -H 'Accept: application/json' \
  -H "Authorization: Bearer $TOKEN" | jq .
```

Server-side invariants the backend must enforce (spec §7.3):

- `user_id` comes only from the verified Sanctum token, never the request body.
- Push is idempotent per `(user_id, client_mutation_id)` via `sync_mutations`;
  retries must not duplicate sales, edits, or stock deductions.
- `server_seq` is assigned by the server and increases monotonically; pull is
  ordered by it, not by wall-clock time.
- `sale_edits` and `capital_history` are append-only; never update or delete
  rows on push.
- Mutable entities use soft-delete `deleted_at` tombstones.
- LWW conflicts use UTC `updated_at` plus `device_id` as tie-breaker.
- Integer-only centavos and grams, positive prices/capitals, valid UUIDs, and
  locked-payout-day constraints are validated server-side.

---

## 7. Connect the Flutter app

1. Open **Settings → Cloud Sync**.
2. Set **API Base URL** to `https://pos-api.yourdomain.com`, or to the
   `https://banana-pos.tail1234.ts.net` value from Appendix A.5 when using
   Tailscale (no `/api/v1` suffix and no trailing path — the client appends
   it).
3. Tap test/connect. The app calls `/api/v1/health` before saving the URL.
4. Register a new account, or log in if the server already has users.
5. Tap **Sync Now**. On a second device, log in with the same account and
   confirm products, sales, expenses, payouts, and photos appear.
6. If the server was wiped or replaced, the app detects the changed
   `server_instance_id`, keeps local data, and offers
   **Upload All Local Data to Server**. Sign in first, then run the re-upload.

The app refuses `http://` base URLs except loopback/emulator addresses, so
production must be HTTPS.

---

## 8. Backups

Back up three things on a schedule:

```bash
sudo install -d -o root -g root -m 700 /var/backups/banana-pos

# Database. Run as root over the local socket: the app user does not need
# global PROCESS/RELOAD privileges just to take backups. The redirect runs in
# the root shell so the dump stays root-only.
sudo sh -c 'mysqldump --single-transaction --routines --triggers \
  --no-tablespaces banana_pos \
  | gzip > /var/backups/banana-pos/banana-pos-$(date +%F).sql.gz'

# Laravel .env (contains APP_KEY and DB password)
sudo install -o root -g root -m 600 \
  /var/www/banana-pos-api/.env \
  /var/backups/banana-pos/banana-pos-api-$(date +%F).env

# Uploaded product photos, if stored on disk
sudo tar czf /var/backups/banana-pos/banana-pos-storage-$(date +%F).tar.gz \
  -C /var/www/banana-pos-api storage/app
```

If MySQL root uses a password instead of socket auth, add `-u root -p` inside
the quoted `mysqldump` command.

Store backups encrypted and off-server. Losing `APP_KEY` invalidates encrypted
data and sessions; losing the database loses every synced device's server copy
(local SQLite on the phones remains intact).

Restore order: database → `storage/app` → `.env` (same `APP_KEY`) → file
ownership/permissions from step 3.2 → `php artisan config:clear` and
`php artisan migrate --force`.

```bash
sudo gunzip -c /var/backups/banana-pos/banana-pos-YYYY-MM-DD.sql.gz \
  | sudo mysql banana_pos
sudo tar xzf /var/backups/banana-pos/banana-pos-storage-YYYY-MM-DD.tar.gz \
  -C /var/www/banana-pos-api
sudo chown -R www-data:www-data \
  /var/www/banana-pos-api/storage \
  /var/www/banana-pos-api/bootstrap/cache
sudo install -o "$USER" -g www-data -m 640 \
  /var/backups/banana-pos/banana-pos-api-YYYY-MM-DD.env \
  /var/www/banana-pos-api/.env
```

---

## 9. Updating the backend

```bash
cd /var/www/banana-pos-api
sudo -u www-data php artisan down --retry=60   # optional maintenance window

git pull --ff-only
composer install --no-dev --optimize-autoloader --no-interaction
sudo chown -R www-data:www-data storage bootstrap/cache

sudo -u www-data php artisan migrate --force
sudo -u www-data php artisan config:cache
sudo -u www-data php artisan route:cache
sudo -u www-data php artisan view:cache
sudo -u www-data php artisan up

sudo systemctl reload php8.3-fpm
sudo systemctl reload caddy
```

After every update, re-run the health check and one authenticated pull.

---

## 10. Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `502 Bad Gateway` | PHP-FPM down or wrong socket path | `systemctl status php8.3-fpm`; compare `listen` in the pool with `php_fastcgi` in `Caddyfile`; `ls -l /run/php/php8.3-fpm.sock` |
| `502` only from Caddy | `caddy` cannot access the socket | `usermod -aG www-data caddy`, restart Caddy, re-test with `sudo -u caddy test -w <socket>` |
| `500` on every route | Missing `APP_KEY`, bad DB credentials, or unwritable `storage/` | `tail storage/logs/laravel.log`; run `php artisan key:generate`; re-check ownership and `storage` permissions |
| `413 Request Entity Too Large` | Photo exceeds `request_body` cap | Raise `max_size` in `Caddyfile`, also check `upload_max_filesize` / `post_max_size` in `php.ini` |
| `404` on all API routes | Wrong document root or missing rewrite | Confirm `root` ends in `/public`; check `php artisan route:list`; clear route cache |
| `401` immediately after login | Token not persisted, or server DB was reset | Log in again; if the server was rebuilt, use the app's re-upload flow |
| App says "new or reset sync server" | `server_instance_id` changed | Expected after a wipe/replacement: sign in and **Upload All Local Data to Server** |
| TLS certificate not issued | DNS not pointing at the server, or ports 80/443 blocked | Check `dig +short pos-api.yourdomain.com`; open ports; `journalctl -u caddy` |
| `504` on push/pull | Large batch or slow DB | Check MySQL slow log; keep `limit=200`; add indexes on `server_seq` and `(user_id, updated_at)` |
| Mixed-content or HTTP redirects in responses | Wrong `APP_URL` or a second proxy in front | Set `APP_URL=https://...`; with Caddy + FastCGI, Caddy already sends `HTTPS=on` and the real client IP in `REMOTE_ADDR`, so do **not** trust all proxies in Laravel. If Cloudflare/another proxy sits in front, enable `trusted_proxies` in the `Caddyfile` instead |

Useful logs:

```bash
sudo journalctl -u caddy -f
sudo tail -f /var/log/caddy/pos-api.log
sudo tail -f /var/www/banana-pos-api/storage/logs/laravel.log
sudo journalctl -u php8.3-fpm -f
```

---

## 11. Security checklist

- [ ] `APP_ENV=production`, `APP_DEBUG=false`.
- [ ] MySQL listens on `127.0.0.1` only; port 3306 blocked externally.
- [ ] Database user has grants on `banana_pos.*` only.
- [ ] `.env` is `640`, owned by the deploy user, group `www-data`; never in Git.
- [ ] `storage/` and `bootstrap/cache/` are the only writable app directories.
- [ ] Caddy serves only `/var/www/banana-pos-api/public`; dotfiles return `404`.
- [ ] Caddy access logs keep the default credential redaction (`Authorization`
      and `Cookie` are omitted); do not enable `should_log_credentials`.
- [ ] Valid HTTPS certificate; HSTS enabled by `Caddyfile`.
- [ ] Sanctum tokens are per-device; logout revokes the current token.
- [ ] Backups of the database, `.env` (with `APP_KEY`), and `storage/app` exist off-server.
- [ ] Server clock is synchronized (`timedatectl`); LWW compares UTC timestamps.
- [ ] Optional: fail2ban for SSH, automatic security updates, and a monitoring
      check on `GET /api/v1/health`.

---

## Appendix A. Tailscale (no public domain)

Use this path when the server has no public IP (CGNAT), when ports 80/443
cannot be forwarded, or when the API should be reachable only by your own
devices. Tailscale obtains a real Let's Encrypt certificate for the machine's
`*.ts.net` name, so the Flutter client accepts it with no certificate
workaround.

Trade-off: every phone must install the Tailscale app, sign in to the same
tailnet, and keep the VPN connected. The POS still works offline when Tailscale
is down; only sync pauses.

### A.1 Prerequisites

1. The server and every phone join the same tailnet.
2. In the Tailscale admin console, open **DNS**:
   - enable **MagicDNS**;
   - under **HTTPS Certificates**, click **Enable HTTPS** and accept the
     public-ledger notice.
3. Choose the server hostname before issuing the certificate:

   ```bash
   curl -fsSL https://tailscale.com/install.sh | sh
   sudo tailscale up --hostname=banana-pos
   tailscale status
   ```

4. Read the resulting FQDN:

   ```bash
   tailscale status --json | jq -r '.Self.DNSName' | sed 's/\.$//'
   # Example: banana-pos.tail1234.ts.net
   ```

Changing the hostname or the tailnet name later changes the URL, requires a
new certificate, and requires updating the app's API Base URL.

### A.2 Issue the certificate

`tailscale cert` obtains the certificate through Tailscale; no inbound port is
needed.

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

openssl x509 -in /etc/caddy/tls/pos.crt -noout -subject -dates
```

`--min-validity=720h` asks Tailscale to return a certificate valid for at least
30 days; the result is a normal 90-day Let's Encrypt certificate.

### A.3 Install the Caddyfile

`deploy/Caddyfile.tailscale` is the same configuration as `deploy/Caddyfile`
with two changes: the site address is the `*.ts.net` FQDN, and `tls` points at
the files issued above. Replace the placeholder hostname before validating.

```bash
scp deploy/Caddyfile.tailscale <user>@<server>:/tmp/Caddyfile.tailscale

# On the server:
sudo cp /tmp/Caddyfile.tailscale /etc/caddy/Caddyfile
sudoedit /etc/caddy/Caddyfile          # replace banana-pos.tail1234.ts.net

sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
sudo systemctl enable --now caddy
sudo systemctl reload caddy

ss -lntp | grep -E ':(80|443|3306)\b'
# Expected: Caddy on 443 (and maybe 80), MySQL on 127.0.0.1:3306 only
```

Do **not** replace `tls <cert> <key>` with `tls internal`; a self-signed
certificate is rejected by the app.

### A.4 Restrict the API to the tailnet

Caddy listens on `:443` on every interface. If the server also has a public IP,
allow 443 only on `tailscale0`. ufw evaluates rules in order, so the
interface-specific allow must come before the deny. Keep your SSH rule intact.

```bash
sudo ufw allow in on tailscale0 to any port 443 proto tcp
sudo ufw deny 443/tcp
sudo ufw deny 80/tcp
sudo ufw reload
sudo ufw status verbose
```

If ufw is not active, either enable it carefully (allow SSH first) or rely on
the provider firewall. MySQL must remain loopback-only either way:

```bash
ss -lntp | grep 3306
# Expected: 127.0.0.1:3306, never 0.0.0.0:3306
```

Tailscale's default ACL allows every tailnet device to reach every port. On a
shared tailnet, add a grant limited to the POS phones, and set
`REGISTRATION_INVITE_CODE` so a tailnet member cannot create an account freely.

### A.5 Connect the Flutter app

1. Install Tailscale on the phone and sign in to the same tailnet. For a stall
   phone, enable Android's **Always-on VPN** for Tailscale and disable battery
   optimization for it.
2. Open a phone browser and confirm end-to-end reachability:

   ```text
   https://banana-pos.tail1234.ts.net/api/v1/health
   ```

   A JSON health response proves DNS, TLS, Caddy, PHP-FPM, and Laravel work.
3. In the app: **Settings → Cloud Sync → API Base URL** =
   `https://banana-pos.tail1234.ts.net` (no trailing slash, no `/api/v1`).
4. Save, register the first user (or use the invite code), and run a sync.
5. On a second phone, join the tailnet and log in with the same account.

If Tailscale is disconnected, sync fails gracefully and the POS keeps working.
Reconnect it and the 30-second auto-sync or resume sync picks up again.

### A.6 Renewal

`tailscale cert` writes files; Tailscale does not know where they are, so these
certificates are **not renewed automatically**. Install a weekly root job that
renews when fewer than 30 days remain and reloads Caddy:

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
openssl x509 -enddate -noout -in /etc/caddy/tls/pos.crt
```

If cron is unavailable, use an equivalent systemd timer. Check the expiry after
any renewal failure; the old certificate remains valid until it expires.

### A.7 Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Phone cannot open the health URL | Tailscale off, wrong account, or MagicDNS disabled | Open the Tailscale app on the phone; `tailscale ping banana-pos`; check the admin console |
| `tailscale cert` fails | HTTPS Certificates not enabled, or MagicDNS/named node missing | Enable HTTPS in the admin console; `tailscale status --json`; retry |
| Browser shows a certificate error | Hostname mismatch, expired certificate, or file permissions | Re-run `tailscale cert` with the exact `*.ts.net` name; `openssl x509 -dates`; check the `tls` paths |
| `502 Bad Gateway` | PHP-FPM down or socket path mismatch | `systemctl status php8.3-fpm`; compare the pool `listen` with `php_fastcgi` |
| API unreachable from the LAN but fine on the server | Firewall blocks 443 on the physical interface | Expected: use the tailnet URL, or allow 443 on `tailscale0` only |
| Phones cannot sync after a reboot | `tailscaled` or Caddy did not start | `systemctl status tailscaled caddy php8.3-fpm mysql`; `systemctl enable` each service |

Full design notes and trade-offs are in `deploy/PROGRESS.md` section 6.

### A.8 Alternative: `tailscale serve`

Instead of managing certificate files, Tailscale can terminate TLS and proxy to
a loopback-only Caddy:

```bash
# Caddy site address becomes http://127.0.0.1:8080
sudo tailscale serve --bg 8080
tailscale serve status
```

Tailscale then provisions and renews the certificate. The caveat is that the
backend sees the proxy address (`127.0.0.1`) instead of the phone's tailnet IP;
configure Laravel's trusted proxies before relying on IP-based throttling,
otherwise every phone shares one rate-limit bucket. The direct-certificate
setup in A.2-A.3 keeps real client IPs and is the safer default.

