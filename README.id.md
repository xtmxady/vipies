# vipies — Setup Server Ubuntu

> **vipies** = "VPS + IES" — skrip provisioning satu-perintah untuk setup server Ubuntu yang otomatis & modular (Nginx, Node, PHP, MySQL, WordPress, backup, monitoring). Open-source — kontribusi dipersilakan!

> **Bahasa:** [English](README.md) | [Bahasa Indonesia](README.id.md)

Dibuat khusus untuk **Ubuntu 24.04**. Juga jalan di **22.04 / 20.04** — versi PHP, Node, dan socket PHP-FPM terdeteksi otomatis. Modular — install semua sekaligus atau modul per modul.

## ✨ Fitur

- **Nginx** — reverse proxy dengan template siap pakai untuk **WordPress** dan **Custom site** (Node/Express/PHP)
- **Node.js + PM2** — pilih versi (default LTS 22), PM2 auto-start saat boot
- **PHP-FPM + OPcache** — ekstensi lengkap, OPcache 128MB / 10k file
- **MySQL** — setup password root, buat DB + user, ganti password (`vipies-db` helper)
- **WP-CLI + Certbot** — wp-cli global, SSL via snap certbot (tanpa konflik pyOpenSSL)
- **Backup ke R2/B2** — backup DB + file otomatis ke Cloudflare R2 atau Backblaze B2, retensi bisa diatur
- **Monitoring** — cron tiap 30 menit, notifikasi Telegram saat service down / RAM / disk / load tinggi
- **Auto-restart** — systemd `Restart=always` untuk nginx, mysql, php-fpm
- **Auto-fix permission** — daemon inotify, chown/chmod real-time di folder uploads WordPress
- **Security hardening** — fail2ban (brute-force SSH & wp-login), eksekusi PHP dikunci di uploads (anti-shell)
- **Migrasi VPS** — modul 13: install Hermes Agent + 9router + rclone + restore seluruh config server dari R2 (lihat [Migrasi VPS](#-migrasi-vps))

## 🚀 Quick Start

```bash
# 1. Clone & masuk
git clone https://github.com/xtmxady/vipies
cd vipies

# 2. Konfigurasi kredensial
cp .env.example .env
nano .env

# 3. Jalankan (menu interaktif)
sudo bash setup.sh
```

## 🧪 Fresh Install di VPS Baru

Alur lengkap dari Ubuntu polos sampai server production-ready:

```bash
# ---- 1. SSH ke VPS baru sebagai root ----
ssh root@<IP-VPS-BARU>

# ---- 2. Update & install git (syarat minimum) ----
apt update && apt install -y git

# ---- 3. Clone repo ----
git clone https://github.com/xtmxady/vipies
cd vipies

# ---- 4. Isi kredensial ----
cp .env.example .env
nano .env
#   → MYSQL_ROOT_PASSWORD=PasswordKuat123
#   → TG_BOT_TOKEN=123456:ABC...        (dari @BotFather)
#   → TG_CHAT_ID=123456789              (chat/group tujuan)
#   → R2_ENABLED=1                       (aktifkan backup R2)
#   → R2_ACCOUNT_ID / R2_ACCESS_KEY_ID / R2_SECRET_ACCESS_KEY
#   → NODE_VERSION=22, PHP_VERSION=8.3  (opsional)

# ---- 5. Jalankan setup ----
sudo bash setup.sh
# Pilih [1] Full install — semua modul jalan otomatis berurutan
```

### Yang dilakukan tiap modul:

| Modul | Fungsi |
|-------|--------|
| 01-system | Update sistem + paket inti + UFW (22/80/443) |
| 02-nginx | Install Nginx + template WP/Custom/Static |
| 03-node | Node.js (versi bisa dipilih) + PM2 + auto-start |
| 04-php | PHP-FPM + OPcache + ekstensi |
| 05-mysql | Install MySQL + password root + `/root/.my.cnf` |
| 06-wpcli | WP-CLI + Certbot (snap) — *modul paling lambat (download snap)* |
| 07-backup | rclone + remote Backup (R2/B2) (auto-konfigurasi dari .env) + cron backup |
| 08-monitoring | Script monitor + cron tiap 10 menit + `/etc/vipies.conf` |
| 09-autorestart | systemd Restart=always (nginx/mysql/php) |
| 10-permission | Daemon inotify auto chown/chmod di uploads |
| 11-newsite | Helper pembuat situs WordPress sekali jalan |
| 12-hardening | fail2ban + kunci eksekusi PHP di uploads (anti-shell) |
| 13-migrate | Install Hermes + 9router + restore config server dari R2 |
| 14-swap | Pastikan swap 2GB (default) + tuning swappiness |
| 19-r2-restore | Restore situs WP dari backup R2/B2 (`vipies-restore`) — DB dan/atau wp-content, atau download saja |
| 20-cloudflare-cache | Pasang Cache Rules Cloudflare standar (`vipies-cf-cache <domain> [--dry-run]`) — robots 24 jam, feed 30 menit, HTML 2 jam, browser_cache_ttl 0 |

### Verifikasi setelah setup

```bash
systemctl status nginx mysql php*-fpm    # semua aktif
pm2 status                                # PM2 berjalan
vipies-db create testdb testuser testpass # tes helper MySQL
vipies-new-site example.com wp            # tes helper situs
vipies-monitor                            # tes notifikasi Telegram
# Cek Telegram: harus muncul "MONITOR VIPIES — all healthy"
```

## 📦 Pilihan Install

Menu interaktif `setup.sh`:

| Opsi | Modul | Deskripsi |
|------|-------|-----------|
| 1 | Semua | Full install — semua modul |
| 2 | 01-system | Update sistem + dependensi + firewall |
| 3 | 02-nginx | Nginx + template WP/Custom |
| 4 | 03-node | Node.js + PM2 |
| 5 | 04-php | PHP-FPM + OPcache |
| 6 | 05-mysql | MySQL + manajemen DB |
| 7 | 06-wpcli | WP-CLI + Certbot |
| 8 | 07-backup | Backup R2 + cron |
| 9 | 08-monitoring | Monitoring + alert Telegram |
| 10 | 09-autorestart | Auto-restart service |
| 11 | 10-permission | Auto-fix permission |
| 12 | 11-newsite | Helper pembuat situs WordPress |
| 13 | 12-hardening | Security hardening (fail2ban + lock uploads) |
| 14 | 13-migrate | Install Core (9router + Hermes + system deps) — urutan: 9router DULU, lalu Hermes |
| 15 | 14-config-backup | Backup/Restore config server (terpisah, setelah core terinstall) |
| 16 | 15-swap | Swap 2GB default |
| 17 | 16-adminer | Adminer — DB manager web, akses http://IP/adminer (login user/pass MySQL) |
| 18 | 17-cert | SSL via vipies-cert — pasang HTTPS setelah DNS pointing |
| 19 | 18-delete-site | **DESTRUKTIF** — vipies-delete-site hapus situs lengkap: file, DB+user MySQL, config nginx, SSL cert, entry r2-sites.conf |
| 20 | 19-r2-restore | Restore situs dari backup R2/B2 (`vipies-restore`) — DB dan/atau wp-content, atau download saja |

## 🔁 Migrasi VPS

Pindah seluruh server (situs, config, Hermes, 9router, backup) ke VPS baru dengan sekali jalan:

```bash
# Di VPS LAMA (sudah jalan vipies) — backup config otomatis tiap hari (cron 03:00)
# → zip config terupload ke rclone:R2 → bucket hermes/server-config/

# Di VPS BARU — setelah modul 1-12 selesai:
sudo bash setup.sh        # pilih [14] Install Core (9router + Hermes)
sudo bash setup.sh        # lalu pilih [15] Backup/Restore config → restore
# atau manual:
bash /root/migrate-restore.sh   # download zip config terbaru dari R2, extract ke path asli otomatis
```

**Kenapa restore config terpisah?** Backup config hanya berisi data (config, state, sessions — `~/.hermes`, `~/.9router`), bukan binary program. Binary Hermes (`/usr/local/lib/hermes-agent/`) dan 9router (`/usr/lib/node_modules/9router`) harus terinstall DULU sebelum config di-restore — restore config ke binary yang belum ada = gagal/rusak. Urutan benar:

1. **Modul 14 (Install Core)**: apt → Node 20 → **9router** → UFW 20128 → **Hermes** → doctor/setup
2. **Modul 15 (Backup/Restore config)**: restore zip config dari R2 — barulah config Hermes/9router/Nginx/SSL dipulihkan

Yang di-restore otomatis: **Hermes** (`~/.hermes/` — config, memories, skills, riwayat chat, state.db, credentials), **9router** (`~/.9router/`), **Nginx**, **LetsEncrypt SSL**, **PM2 dump**, **crontab**, **fail2ban**, **.env situs**, **rclone.conf**, **MySQL root** (`~/.my.cnf`).

> ⚠️ Hermes diinstall via installer resmi (`curl ... install.sh | bash`) — **bukan** npm package. 9router & PM2 via `npm i -g`.

## 🔐 Auto-SSL (auto-cert)

Setelah modul 17, SSL otomatis — tidak perlu ketik `vipies-cert` manual.

**Cara kerja:**
- `/root/auto-cert.sh` jalan tiap 5 menit via cron
- Cek semua domain di nginx yang belum punya cert
- Kalau DNS sudah pointing ke server ini → auto-request certbot
- Auto-renew aktif (certbot timer)

**Flow baru:**
```bash
# 1. Buat situs baru
vipies-new-site example.com           # WordPress
vipies-new-site example.com static    # Static

# 2. Point DNS (A record → IP server)
# 3. Tunggu ~5 menit → SSL otomatis ✅
```

**Manual (opsional):** `vipies-cert example.com` — masih bisa dipakai kalau mau langsung.

## 🛠️ CLI Helpers (tersedia setelah install)

```bash
# Tambah situs baru:
# 1) WordPress (Nginx + DB + WP core + wp-config + permission + proteksi WP):
vipies-new-site example.com wp            # www + non-www (default)
vipies-new-site example.com wp nonwww    # non-www only / subdomain
# 2) Static (Nginx saja, HTML/CSS/JS):
vipies-new-site example.com static        # www + non-www (default)
vipies-new-site app.example.com static nonwww  # non-www only / subdomain

# Aktifkan proteksi WP di situs yang sudah ada (idempotent):
vipies-limit example.com                  # xmlrpc 403 + rate limit wp-login 429

# Kelola database MySQL
vipies-db create mydb myuser mypass        # buat DB + user
vipies-db drop mydb                        # hapus database
vipies-db pass myuser newpass              # ganti password user
vipies-db rootpass newrootpass             # ganti password root

# Fix permission file (chown www-data, 775 dir, 664 file, wp-config 660)
sudo vipies-chown example.com

# Hapus situs (destruktif — file + DB + nginx + SSL dihapus)
vipies-delete-site example.com

# Cek monitoring manual
vipies-monitor
```

## 📄 Konfigurasi (.env)

| Variabel | Deskripsi |
|----------|-----------|
| `MYSQL_ROOT_PASSWORD` | Password root MySQL |
| `TG_BOT_TOKEN` | Token bot Telegram (dari @BotFather) |
| `TG_CHAT_ID` | Chat/group tujuan notifikasi |
| `NODE_VERSION` | (opsional) Versi Node.js, default 22 |
| `PHP_VERSION` | (opsional) Versi PHP, default 8.3 |
| `BACKUP_PROVIDER` | Provider storage: `r2` (Cloudflare R2) atau `b2` (Backblaze B2), default `r2` |
| `BACKUP_ENABLED` | Set `1` untuk mengaktifkan backup |
| `BACKUP_REMOTE_NAME` | Nama remote rclone (default `r2` untuk R2, `b2` untuk B2) |
| `BACKUP_BUCKET` | Nama bucket (default `hermes` untuk R2, `hermesyda` untuk B2) |
| `BACKUP_RETENTION_DAYS` | Retensi backup dalam hari (default `14`) |
| `R2_ACCOUNT_ID` | Cloudflare R2 Account ID (untuk provider R2) |
| `R2_ACCESS_KEY_ID` | R2 API Token Access Key ID |
| `R2_SECRET_ACCESS_KEY` | R2 API Token Secret Access Key |
| `B2_KEY_ID` | Backblaze B2 Application Key ID (format: `004...`) |
| `B2_APPLICATION_KEY` | Backblaze B2 Application Key (format: `K004...`) |

> ⚠️ **JANGAN commit `.env`** — sudah ada di `.gitignore`. Kredensial aman di server.
> Kredensial lain (untuk script cron) otomatis disalin ke `/etc/vipies.conf` (chmod 600) saat setup.

## 🪣 Setup Backblaze B2

**Kenapa B2?** Alternatif R2. Backblaze B2 menawarkan API S3-kompatibel dengan biaya storage murah, tapi **egress/transfer keluar berbayar** (tidak seperti R2 yang gratis). Gunakan jika Anda suka B2 atau sudah di ekosistem mereka.

### 1. Buat Bucket & Application Key B2
1. Backblaze Console → **Buckets** → **Create Bucket** (nama: `hermesyda` atau bebas)
2. **App Keys** → **Add a New Application Key**
   - Name: `hermes-backup`
   - Bucket: pilih bucket Anda
   - Type: **Application Key** (bukan Master Key)
   - Klik **Create** → simpan:
     - **keyID** (format: `004275357d4bfbe0000000001`)
     - **applicationKey** (format: `K004oeluuf2BluuGAwferI8pC3I+95I`) — **hanya ditampilkan sekali**

### 2. Konfigurasi `.env`
```bash
BACKUP_PROVIDER=b2
BACKUP_ENABLED=1
BACKUP_REMOTE_NAME=b2
BACKUP_BUCKET=hermesyda
B2_KEY_ID=004275357d4bfbe0000000001
B2_APPLICATION_KEY=K004oeluuf2BluuGAwferI8pC3I+95I
```

### 3. Jalankan Modul 07
```bash
sudo bash setup.sh
# Pilih [8] Backup (R2/B2) + cron
```

Modul otomatis membuat remote rclone `b2` menggunakan tipe B2 native (tanpa butuh S3 endpoint). Script backup (`/root/r2-backup.sh`) membaca `/etc/vipies.conf` — bekerja dengan R2 dan B2 secara seamless.

> ⚠️ **Biaya egress:** B2 charge untuk transfer data keluar. Kalau pakai Cloudflare CDN, aktifkan **Bandwidth Alliance** (gratis egress via CF). Kalau tidak, hitung biaya egress di strategi backup Anda.

## ♻️ Restore Situs dari Backup

`vipies-restore` (modul 19, menu opsi 20) mengembalikan situs WordPress dari backup R2/B2 yang dibuat modul 07. Diasumsikan WordPress **sudah terinstall** di VPS ini lewat `vipies-new-site` — restore hanya menimpa isi, tidak membuat situs baru.

```bash
sudo bash setup.sh   # pilih [20] Restore situs dari backup R2/B2
vipies-restore                                    # menu interaktif
vipies-restore --site example.com --action both   # restore DB + wp-content terbaru
vipies-restore --site example.com --action download  # download saja, tanpa restore
vipies-restore --site example.com --action db --dry-run
```

Alur interaktif: pilih domain (dari bucket, dicocokkan dengan `/var/www/`) → pilih tanggal backup (terbaru = default) → pilih aksi: `1` DB saja, `2` wp-content saja, `3` keduanya, `4` download saja.

Aturan keamanan yang sudah dibangun:

- Database target dibaca dari `wp-config.php` situs itu sendiri. User root MySQL hanya sebagai aktor yang menjalankan import: `/root/.my.cnf` dipakai dulu, kalau tidak ada baru ditanya user + password root (input tersembunyi, tidak ditulis ke log); kalau login root gagal, fallback ke user DB situs dari `wp-config.php`.
- `wp-config.php` **tidak pernah** ditimpa otomatis.
- Sebelum langkah destruktif apa pun, DB sekarang di-dump ke `/root/restore-backups/` dan `wp-content` lama dipindah ke `wp-content.bak-<waktu>` — keduanya tidak dihapus otomatis. Kalau snapshot gagal, restore batal sebelum ada yang ditimpa.
- Restore wp-content cek disk dulu (butuh minimal 2x ukuran zip), unzip ke staging, baru ditukar.
- Setelah restore ada verifikasi: jumlah tabel di DB, `wp db check` / `siteurl` kalau WP-CLI tersedia, dan jumlah file di `wp-content`.

## 🔐 Keamanan

- Tanpa kredensial hardcoded — semua lewat `.env` (gitignored) → `/etc/vipies.conf` (chmod 600)
- Root MySQL di `/root/.my.cnf` (chmod 600)
- Certbot via snap (hindari konflik pyOpenSSL)
- UFW aktif otomatis (22/80/443)
- fail2ban melindungi SSH & wp-login dari brute-force
- Eksekusi PHP dikunci di folder uploads WordPress

## ⚡ Performa (WP-Cron)

WordPress bawaan menjalankan `wp-cron.php` SETIAP ada pengunjung — boros CPU.
`vipies-new-site` mematikan WP-Cron internal (`DISABLE_WP_CRON=true`) dan memindahkannya
ke cron sistem, **di-stagger per situs** supaya banyak situs tidak boot PHP di menit yang sama:

```bash
1,11,21,31,41,51 * * * * /usr/bin/php /var/www/<situs-1>/wp-cron.php >/dev/null 2>&1
2,12,22,32,42,52 * * * * /usr/bin/php /var/www/<situs-2>/wp-cron.php >/dev/null 2>&1
```

`vipies-new-site` otomatis memilih slot menit yang belum terpakai (1→9). Delapan situs
dengan `*/10` = 8 proses PHP jalan bersamaan tiap 10 menit (load spike, RAM sesak);
stagger = satu per satu (~1–7 detik masing-masing, jeda 60 detik).

> ⚠️ JANGAN pakai `1-9/10` — cron membacanya sebagai "range 1-9, step 10" = hanya menit 1,
> dan keluar warning `Step size 10 higher than possible maximum of 8`. Pakai daftar menit eksplisit.

Untuk situs yang sudah ada, terapkan manual:
```bash
# 1. Tambah di wp-config.php sebelum "That's all, stop editing!":
define('DISABLE_WP_CRON', true);
# 2. Tambah di crontab -e (pilih offset menit yang masih bebas per situs):
1,11,21,31,41,51 * * * * /usr/bin/php /var/www/<domain>/wp-cron.php >/dev/null 2>&1
```

## ☁️ Failover Otomatis Edge Cloudflare (Alternatif Argo Versi Free Plan)

Cloudflare Argo Smart Routing ($5/bln + $0.10/GB) mengalihkan rute traffic saat transit lokal mengalami gangguan/degradasi. Namun pada multi-site atau traffic tinggi, biaya ini terus bertambah.

`vipies` menyertakan failover cerdas bawaan langsung di `monitor.js`:
- **Pemantauan Edge Otomatis:** Memeriksa status edge lokal secara berkala lewat Cloudflare Status API (`https://www.cloudflarestatus.com/api/v2/summary.json`), khususnya PoP Jakarta (CGK).
- **Pencegahan Flapping (Hysteresis Asimetris):**
  - **Evakuasi Cepat (Orange ➔ Grey):** Cukup **2x deteksi berturut-turut** `degraded_performance` / gangguan, sistem langsung mengubah DNS ke **DNS-Only (Grey Cloud)** mengarah langsung ke IP origin VPS. Mencegah website timeout HTTP 520, 522, dan 524.
  - **Pemulihan Konservatif (Grey ➔ Orange):** Membutuhkan **3x deteksi berturut-turut** stabil `operational` sebelum mengembalikan DNS ke **Proxied (Orange Cloud)**. Menghindari jebakan *false recovery* dan caching error DNS TTL di perangkat pengunjung.
- **Notifikasi Telegram Real-Time:** Peringatan otomatis dikirim ke bot Telegram saat terjadi peralihan mode (Failover / Recovery), serta indikator edge disematkan pada laporan periodik server.
- **Tanpa Dependency Tambahan:** Murni menggunakan pustaka bawaan Node.js (`https`, `fs`, `child_process`).

### Cara Mengaktifkan:
1. **Buat Cloudflare API Token:**
   - Masuk ke Cloudflare Dashboard > **My Profile** > **API Tokens** > **Create Token**.
   - Pilih template **Create Custom Token**.
   - Atur **Permissions**:
     - `Zone` — `DNS` — `Edit`
     - `Zone` — `Zone` — `Read`
   - Atur **Zone Resources**:
     - `Include` — `All zones from an account` (atau pilih domain spesifik).
2. Masukkan token ke `.env` (atau `/etc/vipies.conf`):
   ```bash
   CF_API_TOKEN=token_cloudflare_anda
   ```
3. Jika dikosongkan, `monitor.js` tetap berjalan normal memantau resource & website tanpa mengubah record DNS.

## 🤝 Kontribusi

Repo ini open-source dan dibangun untuk komunitas. Silakan:
- Laporkan bug lewat [Issues](https://github.com/xtmxady/vipies/issues)
- Kirim perbaikan lewat Pull Request
- Tambah modul sesuai kebutuhan

### Struktur Repo
```
vipies/
├── setup.sh              ← entry point (menu interaktif)
├── .env.example          ← contoh konfigurasi
├── modules/              ← modul (01-system .. 13-migrate, lib.sh)
├── templates/
│   └── r2-backup.sh      ← template backup R2 generik (untuk VPS baru)
└── README.md
```

## 📝 Lisensi

MIT — bebas dipakai dan dimodifikasi.