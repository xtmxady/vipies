# vipies — Ubuntu Server Setup

> **vipies** = "VPS + IES" — one-shot provisioning script for automated, modular Ubuntu server setup (Nginx, Node, PHP, MySQL, WordPress, backup, monitoring). Open-source — contributions welcome!

> **Languages:** [English](README.md) | [Bahasa Indonesia](README.id.md)

Built primarily for **Ubuntu 24.04**. Also works on **22.04 / 20.04** — PHP, Node, and PHP-FPM socket versions are auto-detected. Modular — install everything at once or one module at a time.

## ✨ Features

- **Nginx** — reverse proxy with ready-to-use templates for **WordPress** and **Custom sites** (Node/Express/PHP)
- **Node.js + PM2** — choose your version (default LTS 22), PM2 auto-starts on boot
- **PHP-FPM + OPcache** — all common extensions, OPcache 128MB / 10k files
- **MySQL** — root password setup, create DB + users, change passwords (`vipies-db` helper)
- **WP-CLI + Certbot** — global wp-cli, SSL via snap certbot (no pyOpenSSL conflicts)
- **Backup to R2/B2** — automated DB + file backups to Cloudflare R2 or Backblaze B2, configurable retention, streaming zip upload via `rclone rcat` (no full-size temp zip on disk), including WordPress root non-core files/folders and `wp-config.php` salts
- **Monitoring** — cron every 30 min, Telegram alerts when services go down / high RAM / disk / load
- **Auto-restart** — systemd `Restart=always` for nginx, mysql, php-fpm
- **Auto-fix permissions** — inotify daemon, real-time chown/chmod on WordPress uploads folders
- **Security hardening** — fail2ban (brute-force SSH & wp-login), PHP execution locked in uploads (anti-shell)
- **VPS migration** — module 13: install Hermes Agent + 9router + rclone + restore entire server config from R2 (see [VPS Migration](#-vps-migration))

## 🚀 Quick Start

```bash
# 1. Clone & enter
git clone https://github.com/xtmxady/vipies
cd vipies

# 2. Configure credentials
cp .env.example .env
nano .env

# 3. Run (interactive menu)
sudo bash setup.sh
```

## 🧪 Fresh Install on a New VPS

Complete flow from a bare Ubuntu install to a production-ready server:

```bash
# ---- 1. SSH into the new VPS as root ----
ssh root@<NEW-VPS-IP>

# ---- 2. Update & install git (minimum requirement) ----
apt update && apt install -y git

# ---- 3. Clone the repo ----
git clone https://github.com/xtmxady/vipies
cd vipies

# ---- 4. Fill in your credentials ----
cp .env.example .env
nano .env
#   → MYSQL_ROOT_PASSWORD=YourStrongPassword123
#   → TG_BOT_TOKEN=123456:ABC...        (from @BotFather)
#   → TG_CHAT_ID=123456789              (target chat/group)
#   → R2_ENABLED=1                       (enable R2 backup)
#   → R2_ACCOUNT_ID / R2_ACCESS_KEY_ID / R2_SECRET_ACCESS_KEY
#   → NODE_VERSION=22, PHP_VERSION=8.3  (optional)

# ---- 5. Run setup ----
sudo bash setup.sh
# Select [1] Full install — all modules run automatically in order
```

### What happens per module:

| Module | What it does |
|--------|-------------|
| 01-system | System update + core packages + UFW (22/80/443) |
| 02-nginx | Nginx install + WP/Custom/Static templates |
| 03-node | Node.js (selectable version) + PM2 + auto-start |
| 04-php | PHP-FPM + OPcache + extensions |
| 05-mysql | MySQL install + root password + `/root/.my.cnf` |
| 06-wpcli | WP-CLI + Certbot (snap) — *slowest module (snap download)* |
| 07-backup | rclone + R2 remote (auto-configured from .env) + backup cron |
| 08-monitoring | Monitor script + cron every 10 min + `/etc/vipies.conf` |
| 09-autorestart | systemd Restart=always (nginx/mysql/php) |
| 10-permission | inotify daemon auto chown/chmod on uploads |
| 11-newsite | Once-run WordPress site creator |
| 12-hardening | fail2ban + PHP exec lock in uploads |
| 13-migrate | Hermes + 9router install + restore server config from R2 |
| 14-swap | Ensure 2GB swap + swappiness=10 |
| 19-r2-restore | Restore a WP site from R2/B2 backup (`vipies-restore`) — DB and/or wp-content, or download-only |
| 20-cloudflare-cache | Install standard Cloudflare Cache Rules (`vipies-cf-cache <domain> [--dry-run]`) — robots 24h, feed 30m, HTML 2h, browser_cache_ttl 0 |

### Verify after setup

```bash
systemctl status nginx mysql php*-fpm    # all active
pm2 status                                # PM2 running
vipies-db create testdb testuser testpass # test MySQL helper
vipies-new-site example.com wp            # test site helper
vipies-monitor                            # test Telegram notification
# Check Telegram: you should see "MONITOR VIPIES — all healthy"
```

## 📦 Install Options

Interactive `setup.sh` menu:

| Option | Module | Description |
|--------|--------|-------------|
| 1 | All | Full install — every module |
| 2 | 01-system | System update + dependencies + firewall |
| 3 | 02-nginx | Nginx + WP/Custom templates |
| 4 | 03-node | Node.js + PM2 |
| 5 | 04-php | PHP-FPM + OPcache |
| 6 | 05-mysql | MySQL + DB management |
| 7 | 06-wpcli | WP-CLI + Certbot |
| 8 | 07-backup | Backup (R2/B2) + cron |
| 9 | 08-monitoring | Monitoring + Telegram alerts |
| 10 | 09-autorestart | Auto-restart services |
| 11 | 10-permission | Auto-fix permissions |
| 12 | 11-newsite | WordPress site creator helper |
| 13 | 12-hardening | Security hardening (fail2ban + upload lock) |
| 14 | 13-migrate | Install Core (9router FIRST, then Hermes) |
| 15 | 14-config-backup | Backup/Restore server config (separate, after core) |
| 16 | 15-swap | Ensure 2GB swap (default) + swappiness=10 |
| 17 | 16-adminer | Adminer — web DB manager at http://IP/adminer (MySQL login) |
| 18 | 17-cert | SSL via vipies-cert — enable HTTPS after DNS points |
| 19 | 18-delete-site | **DESTRUCTIVE** — vipies-delete-site removes a site completely: files, MySQL DB+user, nginx config, SSL cert, r2-sites.conf entry |
| 20 | 19-r2-restore | Restore site from R2/B2 backup (`vipies-restore`) — DB and/or wp-content, or download-only |

## 🔁 VPS Migration

Move your entire server (sites, config, Hermes, 9router, backups) to a new VPS in one go:

```bash
# On the OLD VPS (running vipies) — config is auto-backed up daily
# Module 07 default cron: site backup 01:00, config backup 03:00 (server local time).
# Production vps tencent runs site backup 00:05 and config backup 04:00 WITA (Asia/Makassar),
# verified 15 Dec 2026: 27 objects dated 2026-12-15 in B2 bucket hermesyda, all streaming zips OK on first attempt.
# → config zip uploaded to rclone:R2 → bucket hermes/server-config/

# On the NEW VPS — after modules 1-12 complete:
sudo bash setup.sh        # pick [14] Install Core (9router + Hermes)
sudo bash setup.sh        # then pick [15] Backup/Restore config → restore
# or manually:
bash /root/migrate-restore.sh   # download latest config zip from R2, extract to real paths automatically
```

Restore fixes from the 14 Dec 2026 vps tencent restore test landed in commit `2280871` (backup/restore of root non-core files, Hermes `.env`, 9router layout, nginx ssl/htpasswd, monitor.js, PHP memory 512 MB, newsite guards).

Restored automatically: **Hermes** (`~/.hermes/` — config, memories, skills, chat history, state.db), **9router** (`~/.9router/`), **Nginx**, **LetsEncrypt SSL**, **PM2 dump**, **crontab**, **fail2ban**, **site .env files**, **rclone.conf**, **MySQL root** (`~/.my.cnf`).

> ⚠️ Hermes is installed via the official installer (`curl ... install.sh | bash`) — **not** an npm package. 9router & PM2 via `npm i -g`.

## 🔐 Auto-SSL (auto-cert)

After module 17, SSL is automatic — no need to run `vipies-cert` manually.

**How it works:**
- `/root/auto-cert.sh` runs every 5 min via cron
- Checks all nginx domains without certs
- If DNS points to this server → auto-request certbot
- Auto-renew active (certbot timer)

**Workflow:**
```bash
# 1. Create site
vipies-new-site example.com           # WordPress
vipies-new-site example.com static    # Static

# 2. Point DNS (A record → server IP)
# 3. Wait ~5 min → SSL auto ✅
```

**Manual (optional):** `vipies-cert example.com` still works for instant cert.

## 🛠️ CLI Helpers (available after install)

```bash
# Add a new website:
# 1) WordPress (Nginx + DB + WP core + wp-config + permissions + proteksi WP):
vipies-new-site example.com wp            # www + non-www (default)
vipies-new-site example.com wp nonwww    # non-www only / subdomain
# 2) Static site (Nginx config only, HTML/CSS/JS):
vipies-new-site example.com static        # www + non-www (default)
vipies-new-site app.example.com static nonwww  # non-www only / subdomain

# Activate WP protection on an existing site (idempotent):
vipies-limit example.com                  # xmlrpc 403 + wp-login rate limit 429

# Manage MySQL databases
vipies-db create mydb myuser mypass        # create DB + user
vipies-db drop mydb                        # drop database
vipies-db pass myuser newpass              # change user password
vipies-db rootpass newrootpass             # change root password

# Fix file permissions (chown www-data, 775 dir, 664 file, wp-config 660)
sudo vipies-chown example.com

# Delete a site (destructive — files + DB + nginx + SSL removed)
vipies-delete-site example.com

# Manual monitoring check
vipies-monitor
```

## 📄 Configuration (.env)

| Variable | Description |
|----------|-------------|
| `MYSQL_ROOT_PASSWORD` | MySQL root password |
| `TG_BOT_TOKEN` | Telegram bot token (from @BotFather) |
| `TG_CHAT_ID` | Target chat/group ID for notifications |
| `NODE_VERSION` | (optional) Node.js version, default 22 |
| `PHP_VERSION` | (optional) PHP version, default 8.3 |
| `BACKUP_PROVIDER` | Storage provider: `r2` (Cloudflare R2) or `b2` (Backblaze B2), default `r2` |
| `BACKUP_ENABLED` | Set to `1` to enable backup |
| `BACKUP_REMOTE_NAME` | Rclone remote name (default `r2` for R2, `b2` for B2) |
| `BACKUP_BUCKET` | Bucket name (default `hermes` for R2, `hermesyda` for B2) |
| `BACKUP_RETENTION_DAYS` | Backup retention in days (default `14`) |
| `R2_ACCOUNT_ID` | Cloudflare R2 Account ID (for R2 provider) |
| `R2_ACCESS_KEY_ID` | R2 API Token Access Key ID |
| `R2_SECRET_ACCESS_KEY` | R2 API Token Secret Access Key |
| `B2_KEY_ID` | Backblaze B2 Application Key ID (format: `004...`) |
| `B2_APPLICATION_KEY` | Backblaze B2 Application Key (format: `K004...`) |

> ⚠️ **Do NOT commit `.env`** — it's already in `.gitignore`. Credentials stay safe on your server.
> Other credentials (for cron-based scripts) are automatically copied to `/etc/vipies.conf` (chmod 600) during setup.

## 🪣 Backblaze B2 Setup

**Why B2?** Alternative to R2. Backblaze B2 offers S3-compatible API with low storage cost, but **egress/transfer is paid** (unlike R2 free egress). Use if you prefer B2 or already in their ecosystem.

### 1. Create B2 Bucket & Application Key
1. Backblaze Console → **Buckets** → **Create Bucket** (name: `hermesyda` or your choice)
2. **App Keys** → **Add a New Application Key**
   - Name: `hermes-backup`
   - Bucket: select your bucket
   - Type: **Application Key** (not Master Key)
   - Click **Create** → save:
     - **keyID** (format: `004275357d4bfbe0000000001`)
     - **applicationKey** (format: `K004oeluuf2BluuGAwferI8pC3I+95I`) — **shown once only**

### 2. Configure `.env`
```bash
BACKUP_PROVIDER=b2
BACKUP_ENABLED=1
BACKUP_REMOTE_NAME=b2
BACKUP_BUCKET=hermesyda
B2_KEY_ID=004275357d4bfbe0000000001
B2_APPLICATION_KEY=K004oeluuf2BluuGAwferI8pC3I+95I
```

### 3. Run Module 07
```bash
sudo bash setup.sh
# Pick [8] Backup (R2/B2) + cron
```

Module auto-creates rclone remote `b2` using native B2 type (no S3 endpoint needed). Backup script (`/root/r2-backup.sh`) reads `/etc/vipies.conf` — works with both R2 and B2 seamlessly.

> ⚠️ **Egress cost:** B2 charges for data transfer out. If using Cloudflare CDN, enable **Bandwidth Alliance** (free egress via CF). Otherwise factor egress cost in your backup strategy.

## ♻️ Restore a Site from Backup

`vipies-restore` (module 19, menu option 20) restores a WordPress site from the R2/B2 backups made by module 07. It assumes WordPress is **already installed** on this VPS via `vipies-new-site` — restore only overwrites content, it does not create the site.

```bash
sudo bash setup.sh   # pick [20] Restore situs dari backup R2/B2
vipies-restore                                    # interactive menu
vipies-restore --site example.com --action both   # restore latest DB + wp-content
vipies-restore --site example.com --action download  # download only, no restore
vipies-restore --site example.com --action db --dry-run
```

Interactive flow: pick a domain (from the bucket, matched with `/var/www/`) → pick a backup date (latest is default) → pick an action: `1` DB only, `2` wp-content only, `3` both, `4` download only.

Safety rules built in:

- The target database is read from the site's own `wp-config.php`. MySQL root is only the actor running the import: `/root/.my.cnf` is used first, otherwise root user/password is prompted (hidden input, never logged); if root login fails it falls back to the site DB user from `wp-config.php`.
- `wp-config.php` is **never** overwritten automatically.
- Before any destructive step, the current DB is dumped to `/root/restore-backups/` and the old `wp-content` is renamed to `wp-content.bak-<timestamp>` — neither is auto-deleted. If the snapshot fails, restore aborts before anything is overwritten.
- wp-content restore checks free disk first (needs at least 2x the zip size), unzips to staging, then swaps.
- After restore it verifies: table count in the DB, `wp db check` / `siteurl` when WP-CLI is available, and the file count in `wp-content`.

## 🔐 Security

- No hardcoded credentials — everything goes through `.env` (gitignored) → `/etc/vipies.conf` (chmod 600)
- MySQL root stored in `/root/.my.cnf` (chmod 600)
- Certbot via snap (avoids pyOpenSSL conflict)
- UFW enabled automatically (22/80/443)
- fail2ban protects SSH & wp-login from brute-force
- PHP execution locked in WordPress uploads directories

## ⚡ Performance (WP-Cron)

WordPress default runs `wp-cron.php` on EVERY visitor request — wasteful CPU.
`vipies-new-site` disables internal WP-Cron (`DISABLE_WP_CRON=true`) and moves it to
system cron, **staggered per site** so multiple sites never boot PHP at the same minute:

```bash
1,11,21,31,41,51 * * * * /usr/bin/php /var/www/<site-1>/wp-cron.php >/dev/null 2>&1
2,12,22,32,42,52 * * * * /usr/bin/php /var/www/<site-2>/wp-cron.php >/dev/null 2>&1
```

`vipies-new-site` picks the first unused minute slot automatically (1→9). Eight sites
on `*/10` = 8 PHP processes spawning together every 10 min (load spikes, RAM squeeze);
staggered = one at a time (~1–7 s each, 60 s apart).

> ⚠️ Do NOT use `1-9/10` — cron reads it as "range 1-9, step 10" = minute 1 only, and
> warns `Step size 10 higher than possible maximum of 8`. Use an explicit minute list.

For existing sites, apply manually:
```bash
# 1. Add to wp-config.php before "That's all, stop editing!":
define('DISABLE_WP_CRON', true);
# 2. Add to crontab -e (pick a free minute offset per site):
1,11,21,31,41,51 * * * * /usr/bin/php /var/www/<domain>/wp-cron.php >/dev/null 2>&1
```

## ☁️ Cloudflare Dynamic Edge Failover (Free Argo Alternative)

Cloudflare Argo Smart Routing ($5/mo + $0.10/GB) reroutes traffic around degraded transit links dynamically, but gets expensive on multi-site or high-traffic fleets.

`vipies` provides an automated edge failover built directly into `monitor.js`:
- **Active Edge Health Check:** Polls Cloudflare Status API (`https://www.cloudflarestatus.com/api/v2/summary.json`) for local edge health (e.g. Jakarta CGK PoP).
- **Asymmetric Flapping Prevention (Hysteresis):**
  - **Evacuation (Orange ➔ Grey):** Fast trigger after **2 consecutive degraded checks** (switches DNS records to DNS-only / Grey Cloud pointing direct to origin). Prevents HTTP 520/522/524 timeouts.
  - **Restoration (Grey ➔ Orange):** Conservative trigger after **3 consecutive operational checks** before reenabling Cloudflare proxy (Orange Cloud). Avoids false recovery flapping and intermediate DNS TTL caching traps.
- **Telegram Alerting:** Instant push notifications when failover or recovery occurs, plus current edge state reporting in every periodic monitor report.
- **Zero Extra Dependencies:** Pure Node.js standard library (`https`, `fs`, `child_process`).

### Setup:
1. **Create Cloudflare API Token:**
   - Go to Cloudflare Dashboard > **My Profile** > **API Tokens** > **Create Token**.
   - Select **Create Custom Token**.
   - Configure **Permissions**:
     - `Zone` — `DNS` — `Edit`
     - `Zone` — `Zone` — `Read`
   - Configure **Zone Resources**:
     - `Include` — `All zones from an account` (or select specific domains).
2. Add `CF_API_TOKEN=your_token_here` in `.env` (or `/etc/vipies.conf`).
3. If left blank, `monitor.js` runs normal server monitoring without touching DNS.

## 🤝 Contributing

This repo is open-source and built for the community. Feel free to:
- Report bugs via [Issues](https://github.com/xtmxady/vipies/issues)
- Submit fixes via Pull Request
- Add modules as needed

### Repo Structure
```
vipies/
├── setup.sh              ← entry point (interactive menu)
├── .env.example          ← example configuration
├── modules/              ← modules (01-system .. 13-migrate, lib.sh)
├── templates/
│   └── r2-backup.sh      ← generic R2 backup template (for new VPS)
├── README.md             ← English
└── README.id.md          ← Bahasa Indonesia
```

## 📝 License

MIT — free to use and modify.
