# Banana POS sync server on an old PC/laptop - Tailscale setup checklist

**Chosen path:** Tailscale (free) + old PC/laptop running **Ubuntu Server 24.04
LTS** (free). Total cost: P0.

This is the *execution order*. Full details live in `README.md` and Appendix A;
this file tells you what to do, in what order, and what to type. Work through
the phases in order and check the boxes.

You will need: the old PC/laptop, a USB stick (4 GB+), and a way to read this
file while the server reboots (your phone or this Windows PC).

> The sync app is offline-first: if the server is off or the internet is down,
> the POS keeps selling normally and syncs later. You never lose data.

---

## Phase 1 - Install Ubuntu Server on the old PC

- [ ] On Windows: download **Ubuntu Server 24.04 LTS** ISO from
      <https://ubuntu.com/download/server>.
- [ ] Flash it to the USB stick with **Rufus** (<https://rufus.ie>) - "Write in
      DD mode" if asked.
- [ ] Plug the old PC into the router with a network cable if possible (Wi-Fi
      works too, but cable is more reliable for a store).
- [ ] Boot the old PC from the USB (tap F12 / F2 / Esc during startup).
- [ ] In the installer choose:
      - **Try or install Ubuntu Server** (defaults are fine throughout)
      - Hostname: `banana-pos`
      - A username + strong password (write them down)
      - **Install OpenSSH server** - CHECK THIS BOX (required to copy files)
      - Featured snaps: select none
- [ ] **WARNING:** installing erases that disk. Do not use a drive with data
      you care about.
- [ ] After the first reboot, log in and update:

```bash
sudo apt update && sudo apt upgrade -y
```

### Laptop-only settings (skip if it is a desktop)

Keep the server alive with the lid closed and after power cuts:

```bash
# Ignore lid close (otherwise the laptop suspends and sync stops)
sudo sed -i 's/^#\?HandleLidSwitch=.*/HandleLidSwitch=ignore/' /etc/systemd/logind.conf
sudo sed -i 's/^#\?HandleLidSwitchExternalPower=.*/HandleLidSwitchExternalPower=ignore/' /etc/systemd/logind.conf
sudo systemctl restart systemd-logind
```

- [ ] In the BIOS/UEFI settings, enable **"Restore on AC Power Loss" /
      "Power On After Power Failure"** so it boots again after an outage.
- [ ] Keep it plugged in; remove the battery is NOT needed.

---

## Phase 2 - Tailscale (server + your account + phones)

- [ ] On your phone or this PC, create a free account at
      <https://login.tailscale.com> (sign in with Google/GitHub/Microsoft).
- [ ] On the server:

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up --hostname=banana-pos
```

      Open the printed login URL in your browser and approve the device.

- [ ] In the Tailscale admin console -> **DNS**:
      - Enable **MagicDNS**
      - Under **HTTPS Certificates**, click **Enable HTTPS** (accept the note
        about the public ledger)
- [ ] Find your server's permanent address (looks like
      `banana-pos.tail1234.ts.net`):

```bash
tailscale status --json | jq -r '.Self.DNSName' | sed 's/\.$//'
```

      **Write this FQDN down - it is the URL every phone will use.**

- [ ] On every POS phone: install **Tailscale** from the Play Store, sign in
      with the same account, turn the VPN on, then in Android settings enable
      **Always-on VPN** for Tailscale and disable battery optimization for it.

---

## Phase 3 - Server stack (PHP 8.3, MySQL, Composer)

Ubuntu 24.04 ships PHP 8.3, so no PPA is needed. Run README **section 1**
(apt install block) and **section 2** (create MySQL database + user, bind
MySQL to loopback). Quick copy for section 1:

```bash
sudo apt update
sudo apt install -y \
  caddy composer curl git jq unzip mysql-server \
  php8.3-fpm php8.3-cli php8.3-mysql php8.3-mbstring php8.3-xml \
  php8.3-curl php8.3-zip php8.3-bcmath php8.3-gd php8.3-intl
```

For section 2, generate a strong DB password first and store it somewhere
safe (password manager / paper):

```bash
openssl rand -base64 24
```

- [ ] MySQL database + users created, `bind-address = 127.0.0.1` confirmed
      with `sudo ss -lntp | grep 3306`.
- [ ] PHP-FPM socket + upload limits configured (README **section 4**).

---

## Phase 4 - Copy the backend from Windows to the server

The backend source is `D:\Projects\POS\backend`. We ship source only - no
`vendor/`, no `.env`, no dev database (those stay on Windows).

- [ ] Find the server's local IP (needed only for the first SSH connection):

```bash
ip a    # on the server; look for the 192.168.x.x address
```

- [ ] On Windows (PowerShell), pack + copy using the built-in tools:

```powershell
tar -czf "$env:TEMP\backend.tar.gz" `
  --exclude backend/vendor `
  --exclude backend/.env `
  --exclude backend/database/database.sqlite `
  --exclude backend/storage/app/private/product-images `
  -C D:\Projects\POS backend

scp "$env:TEMP\backend.tar.gz" <user>@192.168.x.x:/tmp/
```

- [ ] On the server, unpack into place and run README **section 3** (ownership,
      permissions, composer install, .env, migrate, caches):

```bash
sudo mkdir -p /var/www && sudo chown "$USER":www-data /var/www
tar -xzf /tmp/backend.tar.gz -C /tmp
sudo rsync -a /tmp/backend/ /var/www/banana-pos-api/
cd /var/www/banana-pos-api
```

- [ ] Create `.env` from the template:

```bash
cp /path/to/POS/deploy/server.env.example .env   # or hand-write from the keys below
```

      Set at minimum:
      - `APP_URL=https://banana-pos.<your-tailnet>.ts.net`
      - `DB_PASSWORD=<the password from Phase 3>`
      - `REGISTRATION_INVITE_CODE=` - generate one on the server with
        `openssl rand -hex 16` and write it down (you type it in the app once)
      - `SYNC_TIMEZONE=Asia/Manila`
      - `server_instance_id`: nothing to set - the app creates it in the DB.

- [ ] Then (as in README 3.2/3.3): permissions, `composer install --no-dev`,
      `php artisan key:generate --force`, `php artisan migrate --force`,
      `config:cache`, `route:cache`, `view:cache`.

---

## Phase 5 - HTTPS certificate + Caddy

Run README **Appendix A** steps A.3 (issue certificate), A.4 (firewall), and
install `deploy/Caddyfile.tailscale`:

```bash
sudo install -d -o caddy -g caddy -m 750 /etc/caddy/tls

FQDN="banana-pos.tail1234.ts.net"        # <-- your real FQDN
sudo tailscale cert \
  --cert-file /etc/caddy/tls/pos.crt \
  --key-file  /etc/caddy/tls/pos.key \
  --min-validity=720h "$FQDN"
sudo chown caddy:caddy /etc/caddy/tls/pos.*
sudo chmod 600 /etc/caddy/tls/pos.key
```

- [ ] Copy `deploy/Caddyfile.tailscale` to `/etc/caddy/Caddyfile` and replace
      the placeholder FQDN (both in the site address and the renewal script).
- [ ] `sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile`
- [ ] `sudo systemctl enable --now caddy && sudo systemctl reload caddy`
- [ ] Install the **weekly renewal cron** from Appendix A.5 (script is in the
      appendix; replace the FQDN there too).

---

## Phase 6 - Verify, then connect the app

From the server itself (or any tailnet device):

```bash
curl -fsS https://banana-pos.tail1234.ts.net/api/v1/health
# {"status":"ok","server_instance_id":"...","api_version":"1","has_users":false}
```

- [ ] Health returns JSON like above.
- [ ] On a phone (Tailscale ON), open the same health URL in the browser.
- [ ] In the app: **Settings -> Cloud Sync**:
      - API Base URL: `https://banana-pos.tail1234.ts.net`
        (no trailing slash, **never** add `/api/v1`)
      - Test URL -> save
      - Register: your email, a password, and the `REGISTRATION_INVITE_CODE`
        from Phase 4.
- [ ] Make a sale on phone A, let it sync, and open phone B - the sale and
      product photos should appear after pull.
- [ ] Reboot the server once; confirm health still answers (all services are
      systemd-enabled by this point).

---

## Phase 7 - Housekeeping

- [ ] MySQL + image backups: README **section 8**
      (`/var/backups/banana-pos`) - and copy a backup off the server monthly.
- [ ] Never run `migrate:fresh` on the server: it wipes all synced data AND
      rotates `server_instance_id` (phones would need to re-upload).
- [ ] If you reinstall/replace the server later, the new empty database gets a
      new instance ID automatically - phones will prompt to re-sign-in and
      "Upload All Local Data to Server". That flow is by design and safe.
- [ ] Commit `backend/` + `deploy/` when ready (nothing is committed yet).

---

## Troubleshooting quick table

| Symptom | Check |
| --- | --- |
| Health URL times out on phone | Tailscale VPN is ON on the phone; `tailscale status` shows the server |
| Health returns 502 | PHP-FPM socket path/permissions (README section 4) |
| Health returns 500 | `.env` DB password; `sudo -u www-data php artisan migrate --force` ran; `storage/` writable by www-data |
| Certificate error in browser | MagicDNS + HTTPS not enabled in the Tailscale console, or cert files missing (Phase 5) |
| App says "server replaced" | Expected only after a DB wipe/reinstall - sign in again and use Upload All Local Data |
| Sync pauses at night | Fine by design; it retries with backoff when the server is back |
