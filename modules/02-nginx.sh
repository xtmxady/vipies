#!/bin/bash
# ============================================================
#  vipies — 02-nginx.sh
#  Install Nginx + template WordPress & Custom site
#  Membuat helper script: /usr/local/bin/vipies-add-site
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
source modules/lib.sh

step "Menginstall Nginx..."
ensure nginx
systemctl enable nginx >/dev/null 2>&1
ok "Nginx $(nginx -v 2>&1 | grep -oE '[0-9.]+') terinstall"

# --- Salin template ke /etc/nginx/templates ---
step "Memasang template site ke /etc/nginx/templates..."
mkdir -p /etc/nginx/templates
cat > /etc/nginx/templates/wordpress.conf <<'TMPL'
# vipies template — WordPress site
# Nama file: /etc/nginx/sites-available/<domain>
# Struktur: satu blok server. Saat belum ada cert → HTTP-only (blok 443 dihapus dari output).
# Certbot --nginx menambah blok 443 + redirect ke blok serve yang benar (tanpa duplikat redirect).
server {
    listen 80;
    server_name __DOMAIN__;
    root /var/www/__DOMAIN__;
    index index.php index.html;

    client_max_body_size 128M;

    # Let's Encrypt challenge — harus serve file, bukan ke WP
    location ^~ /.well-known/acme-challenge/ {
        root /var/www/__DOMAIN__;
        default_type text/plain;
    }

    # Proteksi WP: xmlrpc 403 (DDoS amplification + brute force). REST API tetap jalan.
    location = /xmlrpc.php { return 403; }

    # Proteksi WP: rate limit wp-login (zone=wp-login didefinisikan di nginx.conf)
    location = /wp-login.php {
        limit_req zone=wp-login burst=5 nodelay;
        limit_req_status 429;
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/__PHP_SOCK__;
    }

    # Blokir bot AI crawler + bot SEO (Googlebot/bingbot/Hetrix/user asli tetap dilayani)
    include snippets/block-ai-bots.conf;
    # Bot SEO per-network (UA mereka dipalsukan jadi Android/Chrome)
    include snippets/block-bot-ips.conf;
    # Scanner dotfile /.git /.env → 404 tanpa boot PHP
    include snippets/block-scanners.conf;

    # WP Fastest Cache: sajikan cache di disk, jangan boot PHP untuk halaman statis
    set $cache_uri $request_uri;
    if ($request_method = POST) { set $cache_uri "null cache"; }
    if ($query_string != "") { set $cache_uri "null cache"; }
    if ($request_uri ~* "(/wp-admin/|/xmlrpc.php|/wp-|.*\.php|sitemap(_index)?\.xml)") { set $cache_uri "null cache"; }
    if ($http_cookie ~* "comment_author|wordpress_[a-f0-9]+|wp-postpass|wordpress_logged_in") { set $cache_uri "null cache"; }

    location / {
        try_files /wp-content/cache/all/${cache_uri}index.html $uri $uri/ /index.php?$args;
    }

    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/__PHP_SOCK__;
    }

    location ~* \.(css|js|jpg|jpeg|png|gif|ico|webp|svg|woff2?)$ {
        expires 30d;
        add_header Cache-Control "public, immutable";
    }

    location ^~ /wp-content/uploads/ {
        try_files $uri /wp-content/uploads/placeholder.png;
    }
}
TMPL

cat > /etc/nginx/templates/custom.conf <<'TMPL'
# vipies template — Custom site (Express/Node/PHP)
# Nama file: /etc/nginx/sites-available/<domain>
server {
    listen 80;
    server_name __DOMAIN__ www.__DOMAIN__;
    return 301 https://www.__DOMAIN__$request_uri;
}

server {
    listen 443 ssl http2;
    server_name www.__DOMAIN__;

    ssl_certificate     /etc/letsencrypt/live/__DOMAIN__/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/__DOMAIN__/privkey.pem;

    root /var/www/__DOMAIN__;
    index index.html;

    client_max_body_size 128M;

    # Static langsung, sisanya proxy ke Node/backend di PORT
    location / {
        try_files $uri $uri.html $uri/ @backend;
    }
    location @backend {
        proxy_pass http://127.0.0.1:__PORT__;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
TMPL

cat > /etc/nginx/templates/static.conf <<'TMPL'
# vipies template — Static site (HTML/CSS/JS)
# Nama file: /etc/nginx/sites-available/<domain>
# Struktur: satu blok server. HTTP-only saat belum ada cert,
# certbot menambah 443 + redirect.
server {
    listen 80;
    server_name __DOMAIN__;
    root /var/www/__DOMAIN__;
    index index.html;

    client_max_body_size 128M;

    # Let's Encrypt challenge — serve file langsung
    location ^~ /.well-known/acme-challenge/ {
        root /var/www/__DOMAIN__;
        default_type text/plain;
    }

    location / {
        try_files $uri $uri.html $uri/ =404;
    }

    location ~* \.(css|js|jpg|jpeg|png|gif|ico|webp|svg|woff2?)$ {
        expires 30d;
        add_header Cache-Control "public, immutable";
    }
}
TMPL

# --- Substitusi socket PHP (mendukung multi-versi: 8.1, 8.3, dll) ---
# Deteksi versi PHP-FPM yang terinstal/direpo; fallback php8.3-fpm
PHP_SOCK=$(ls /run/php/php*-fpm.sock 2>/dev/null | head -1 | xargs -n1 basename 2>/dev/null || echo php8.3-fpm.sock)
# Kalau belum ada socket (PHP belum install disini), cek paket tersedia di apt
if [ "$PHP_SOCK" = "php8.3-fpm.sock" ] && ! ls /run/php/php*-fpm.sock >/dev/null 2>&1; then
  DETECTED=$(apt-cache search '^php[0-9.]+-fpm$' 2>/dev/null | head -1 | grep -oE '[0-9.]+')
  [ -n "$DETECTED" ] && PHP_SOCK="php${DETECTED}-fpm.sock"
fi
sed -i "s/__PHP_SOCK__/$PHP_SOCK/g" /etc/nginx/templates/wordpress.conf
ok "Socket PHP-FPM template: $PHP_SOCK"

# --- Snippet: blokir bot AI crawler (bot SEO TIDAK diblokir) ---
# TIDAK diblokir: Googlebot, bingbot, PetalBot, HetrixTools, user asli
# TIDAK diblokir: Ahrefs, Semrush, SERanking
#   2026-09-29: sempat diblok, tapi setelah wp-cron diperbaiki (load 0.5)
#   dampaknya kecil → dikembalikan agar monitoring backlink tetap jalan.
mkdir -p /etc/nginx/snippets
cat > /etc/nginx/snippets/block-ai-bots.conf <<'SNIP'
# Blokir bot AI crawler (training AI)
# TIDAK diblokir: Googlebot, bingbot, PetalBot, HetrixTools, user asli
# TIDAK diblokir sejak 2026-09-29: Ahrefs, Semrush, SERanking
#   -> diuji: tidak berdampak besar setelah wp-cron diperbaiki (load 0.5).
#   -> bot tetap boleh crawl, cron tidak lagi dipaksa 6x/jam.
if ($http_user_agent ~* "(GPTBot|ChatGPT-User|OAI-SearchBot|ClaudeBot|Claude-Web|anthropic-ai|Amazonbot|Bytespider|CCBot|PerplexityBot|Applebot-Extended|meta-externalagent|AI2Bot|Diffbot|Google-Extended|cohere-ai|ImagesiftBot|FriendlyCrawler|ExaSearchBot|exa\.ai|Reflectionbot|jscrawler)") {
    return 403;
}
SNIP
ok "Snippet block-ai-bots.conf terpasang"

# --- Snippet: bot SEO per-network (default NONAKTIF, comment untuk aktivasi) ---
# 2026-09-29: Ahrefs rotasi 249 IP (168.100.149.0/24) + menyamar jadi
# "Mozilla/5.0 (Linux; Android 13)" sehingga GAGAL di-filter User-Agent.
# Untuk aktifkan: hapus '#' di depan 3 baris deny, lalu nginx -t && reload.
# JANGAN tambah 47.128/52.167/40.77/195.234.109 = AWS/Azure/Automattic, user sah.
cat > /etc/nginx/snippets/block-bot-ips.conf <<'SNIP'
# Bot SEO per-network — DINONAKTIFKAN 2026-09-29 (user: "biarkan Semrush & Ahrefs")
#
# Ketemu 2026-09-29 sore: Ahrefs rotasi 249 IP di 168.100.149.0/24 dan menyamar
# jadi "Mozilla/5.0 (Linux; Android 13)" sehingga lolos filter User-Agent.
# Disimpan (tidak dihapus) supaya mudah diaktifkan lagi kalau perlu.
#
# CARA AKTIFKAN LAGI: hapus "#" di depan 3 baris "deny" di bawah, lalu
#   nginx -t && systemctl reload nginx
#
# JANGAN menambah 47.128.x / 52.167.x / 40.77.x / 195.234.109.x
#   -> itu AWS / Azure / Automattic (Jetpack), user asli.
#
#deny 168.100.149.0/24;      # Ahrefs  (AS140577)
#deny 185.191.171.0/24;     # Semrush (AS209366)
#deny 85.208.96.0/24;       # Semrush (AS209366)
SNIP
ok "Snippet block-bot-ips.conf terpasang (default nonaktif)"

# --- Snippet: scanner dotfile -> 404 tanpa boot PHP ---
# Tanpa ini: /.git/config, /.env, /.aws/credentials jatuh ke try_files
# → /index.php → WordPress boot penuh + MySQL → 504 saat worker jenuh.
# .well-known dikecualikan (dipakai acme-challenge + certbot).
cat > /etc/nginx/snippets/block-scanners.conf <<'SNIP'
# Scanner path → 404 instan, TANPA boot PHP.
# Tanpa ini: /.git/config.save, /.env, /.aws/credentials dll jatuh ke
# try_files → /index.php → WordPress boot penuh → 504 saat worker jenuh.
# .well-known dikecualikan (dipakai acme-challenge + certbot).
location ~ /\.(?!well-known) {
    access_log off;
    return 404;
}
SNIP
ok "Snippet block-scanners.conf terpasang"

# --- Snippet: Cloudflare real IP ---
# WAJIB ada real_ip_header. Tanpa itu $remote_addr = IP Cloudflare sehingga
# limit_req_zone wp-login (per-IP) tidak pernah kena dan log tidak bisa dipakai
# identifikasi penyerang. Bug nyata 2026-09-26 di /etc/nginx/snippets/cloudflare-realip.conf.
CF_RANGES="173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18 108.162.192.0/18 190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17 162.158.0.0/15 104.16.0.0/13 104.24.0.0/14 172.64.0.0/13 131.0.72.0/22"
if [ ! -f /etc/nginx/snippets/cloudflare-realip.conf ] || ! grep -q "real_ip_header" /etc/nginx/snippets/cloudflare-realip.conf; then
  { echo "# Cloudflare real IP - agar \$remote_addr = IP asli penyerang"
    for r in $CF_RANGES; do echo "set_real_ip_from $r;"; done
    echo "real_ip_header CF-Connecting-IP;"
    echo "real_ip_recursive on;"
  } > /etc/nginx/snippets/cloudflare-realip.conf
  ok "Snippet cloudflare-realip.conf diperbaiki (real_ip_header ditambahkan)"
else
  ok "Snippet cloudflare-realip.conf sudah benar"
fi
# snippet ini harus di-include di dalam http block
if ! grep -q "cloudflare-realip" /etc/nginx/nginx.conf; then
  sed -i '/^http {/a\    include /etc/nginx/snippets/cloudflare-realip.conf;' /etc/nginx/nginx.conf
  ok "include cloudflare-realip.conf ditambahkan ke nginx.conf"
fi
echo "  → jalankan 'nginx -t && systemctl reload nginx' setelah modul ini"

# --- zone rate-limit wp-login (dipakai template WordPress) ---
if ! grep -q "limit_req_zone.*wp-login" /etc/nginx/nginx.conf; then
  sed -i '/^http {/a\    limit_req_zone $remote_addr zone=wp-login:10m rate=1r/s;' /etc/nginx/nginx.conf
  ok "limit_req_zone wp-login ditambahkan ke nginx.conf"
else
  ok "limit_req_zone wp-login sudah ada"
fi

# --- Helper: vipies-add-site ---
cat > /usr/local/bin/vipies-add-site <<'HELPER'
#!/bin/bash
# vipies — tambah website baru (config nginx saja)
# Usage: vipies-add-site <domain> <wp|static> [nonwww]
#
#   Mode (opsional, default www + non-www):
#     nonwww = non-www only (tidak ada www block) — untuk subdomain
#              atau domain yang tidak mau www
#
#   wp     = WordPress (PHP-FPM)
#   static = HTML/CSS/JS statis
#   SSL: otomatis via auto-cert (cron 5 menit) atau manual vipies-cert
set -euo pipefail

DOMAIN="${1:-}"
TYPE="${2:-static}"
MODE="${3:-}"

case "$DOMAIN" in
  -h|--help|"")
    echo "Usage: vipies-add-site <domain> <wp|static> [nonwww]"
    [ -z "$DOMAIN" ] && exit 1 || exit 0 ;;
esac
if ! echo "$DOMAIN" | grep -qE '^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)+$'; then
  echo "✗ Domain tidak valid: $DOMAIN"
  exit 1
fi
# Jangan timpa vhost lama hasil restore yang sudah punya SSL: dulu new-site
# menimpa vhost ber-443 menjadi listen 80 saja (2026-12-14).
if [ -f "/etc/nginx/sites-available/$DOMAIN" ] && grep -q "listen 443" "/etc/nginx/sites-available/$DOMAIN"; then
  echo "✓ Vhost $DOMAIN sudah ada dan punya SSL (443) — tidak ditimpa."
  ln -sfn "/etc/nginx/sites-available/$DOMAIN" "/etc/nginx/sites-enabled/$DOMAIN"
  nginx -t >/dev/null 2>&1 && systemctl reload nginx
  exit 0
fi

# Pilih template
case "$TYPE" in
  wp) TMPL="/etc/nginx/templates/wordpress.conf" ;;
  static) TMPL="/etc/nginx/templates/static.conf" ;;
  *) echo "Type '$TYPE' tidak valid (wp|static)"; exit 1 ;;
esac

[ -f "$TMPL" ] || { echo "Template tidak ditemukan: $TMPL"; exit 1; }
[ -d "/var/www/$DOMAIN" ] || mkdir -p "/var/www/$DOMAIN"

# Kompatibilitas: subdomain lama = nonwww
[ "$MODE" = "subdomain" ] && MODE="nonwww"
IS_SUBDOMAIN=0
[ "$MODE" = "nonwww" ] && IS_SUBDOMAIN=1

# Generate config nginx dari template
sed -e "s/__DOMAIN__/$DOMAIN/g" "$TMPL" > "/etc/nginx/sites-available/$DOMAIN"

if [ "$IS_SUBDOMAIN" = "0" ]; then
  # Domain utama: server_name cover www + non-www.
  # Blok serve tetap satu; certbot --nginx yang menambah redirect
  # (non-www → www) otomatis saat request cert.
  echo "  → Mode domain utama (www + non-www)"
  sed -i "s/server_name $DOMAIN;/server_name www.$DOMAIN $DOMAIN;/" "/etc/nginx/sites-available/$DOMAIN"
else
  echo "  → Mode non-www (tanpa www)"
fi

ln -sfn "/etc/nginx/sites-available/$DOMAIN" "/etc/nginx/sites-enabled/$DOMAIN"

if nginx -t > /dev/null 2>&1; then
  systemctl reload nginx
  echo "✓ Site $DOMAIN dibuat ($TYPE, mode: ${MODE:-www}) + nginx reload"
  echo "  SSL otomatis ~5 menit setelah DNS pointing (auto-cert)"
else
  nginx -t
  echo "⚠ Site $DOMAIN dibuat, TAPI nginx belum reload — cek: nginx -t"
fi
HELPER
chmod +x /usr/local/bin/vipies-add-site

# alias template: wp -> wordpress.conf (kinerja helper: vipies-add-site <d> wp)
ln -sf wordpress.conf /etc/nginx/templates/wp.conf

# Helper vipies-canonical-www (otomatis pisahkan blok 443 non-www -> 301 https://www.<domain>)
step "Memasang helper 'vipies-canonical-www'..."
cat > /usr/local/bin/vipies-canonical-www <<'CANONICAL'
#!/usr/bin/env python3
"""
vipies-canonical-www <domain>
Otomatis pisahkan blok non-www 443 -> 301 https://www.<domain> setelah SSL aktif.
Hanya berlaku untuk domain yang melayani www di Nginx.
"""
import sys, os, re, subprocess

if len(sys.argv) < 2:
    sys.exit(0)

domain = sys.argv[1].strip()
conf_path = f"/etc/nginx/sites-available/{domain}"
if not os.path.isfile(conf_path):
    alt_files = [f for f in os.listdir("/etc/nginx/sites-available") if domain in f]
    if alt_files:
        conf_path = f"/etc/nginx/sites-available/{alt_files[0]}"
    else:
        sys.exit(0)

with open(conf_path, "r") as f:
    content = f.read()

# Cek apakah domain ini memang serve www dan sudah punya SSL (listen 443)
if f"www.{domain}" not in content or "listen 443" not in content:
    sys.exit(0)

# Cek jika sudah terpasang redirect 443 non-www
if re.search(rf'server_name\s+{re.escape(domain)};', content) and re.search(rf'return 301 https://www\.{re.escape(domain)}', content):
    sys.exit(0)

# Parse semua blok server
blocks = []
i = 0
while i < len(content):
    m = re.search(r'\bserver\s*\{', content[i:])
    if not m:
        break
    start = i + m.start()
    depth = 0
    j = start
    end = -1
    while j < len(content):
        if content[j] == '{': depth += 1
        elif content[j] == '}':
            depth -= 1
            if depth == 0:
                end = j + 1
                break
        j += 1
    if end != -1:
        blocks.append(content[start:end])
        i = end
    else:
        break

serve_443_block = None
for b in blocks:
    if ('listen 443' in b or 'listen [::]:443' in b or 'ssl_certificate' in b) and ('root ' in b or 'proxy_pass' in b or 'try_files' in b):
        if not (re.search(rf'server_name\s+{re.escape(domain)};', b) and 'return 301' in b):
            serve_443_block = b
            break

if not serve_443_block:
    sys.exit(0)

ssl_cert = re.search(r'ssl_certificate\s+[^;]+;', serve_443_block)
ssl_key = re.search(r'ssl_certificate_key\s+[^;]+;', serve_443_block)
ssl_opts = re.search(r'include\s+/etc/letsencrypt/options-ssl-nginx\.conf;', serve_443_block)
ssl_dh = re.search(r'ssl_dhparam\s+[^;]+;', serve_443_block)

ssl_lines = []
if ssl_cert: ssl_lines.append("    " + ssl_cert.group(0))
if ssl_key: ssl_lines.append("    " + ssl_key.group(0))
if ssl_opts: ssl_lines.append("    " + ssl_opts.group(0))
if ssl_dh: ssl_lines.append("    " + ssl_dh.group(0))
ssl_str = "\n".join(ssl_lines)

block_80 = f"""server {{
    listen 80;
    server_name www.{domain} {domain};
    return 301 https://www.{domain}$request_uri;
}}"""

block_443_redirect = f"""# Redirect non-www HTTPS -> www HTTPS (canonical www)
server {{
    listen 443 ssl;
    server_name {domain};
{ssl_str}

    return 301 https://www.{domain}$request_uri;
}}"""

cleaned_serve_443 = serve_443_block
cleaned_serve_443 = re.sub(rf'server_name\s+www\.{re.escape(domain)}\s+{re.escape(domain)};', f'server_name www.{domain};', cleaned_serve_443)
cleaned_serve_443 = re.sub(rf'server_name\s+{re.escape(domain)}\s+www\.{re.escape(domain)};', f'server_name www.{domain};', cleaned_serve_443)

new_content = f"{block_80}\n\n{block_443_redirect}\n\n{cleaned_serve_443}\n"

backup_path = f"/tmp/{domain}.pre-canonical"
with open(backup_path, "w") as f:
    f.write(content)

with open(conf_path, "w") as f:
    f.write(new_content)

test = subprocess.run(["nginx", "-t"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
if test.returncode == 0:
    print(f"  ✓ Canonical www otomatis diterapkan untuk {domain}")
    if os.path.exists(backup_path):
        os.remove(backup_path)
else:
    print(f"  ⚠ Nginx test gagal untuk {domain}, rollback...")
    with open(backup_path, "r") as f:
        orig = f.read()
    with open(conf_path, "w") as f:
        f.write(orig)
    if os.path.exists(backup_path):
        os.remove(backup_path)

CANONICAL
chmod +x /usr/local/bin/vipies-canonical-www

step "Membuat placeholder.png (fallback gambar rusak)..."
mkdir -p /var/www/global-assets
printf '\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\nIDATx\x9cc\x00\x01\x00\x00\x05\x00\x01\r\n\x2d\xb4\x00\x00\x00\x00IEND\xaeB\x60\x82' > /var/www/global-assets/placeholder.png

ok "Module 02 selesai — Nginx + template + helper 'vipies-add-site'"
