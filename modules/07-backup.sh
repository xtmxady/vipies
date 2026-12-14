#!/bin/bash
# ============================================================
#  vipies — 07-backup.sh
#  Install rclone + pasang script backup (R2/B2)
#  + cron harian tengah malam
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
source modules/lib.sh

if [ "${BACKUP_ENABLED:-0}" != "1" ]; then
  warn "BACKUP_ENABLED != 1 — lewati. Set .env BACKUP_ENABLED=1 untuk aktifkan."
  return 0 2>/dev/null || exit 0
fi

# Determine storage provider (r2 or b2)
PROVIDER="${BACKUP_PROVIDER:-r2}"
if [ "$PROVIDER" = "b2" ]; then
  DEFAULT_REMOTE="b2"
  DEFAULT_BUCKET="hermesyda"
else
  DEFAULT_REMOTE="r2"
  DEFAULT_BUCKET="hermes"
fi
REMOTE_NAME="${BACKUP_REMOTE_NAME:-$DEFAULT_REMOTE}"
BUCKET_NAME="${BACKUP_BUCKET:-$DEFAULT_BUCKET}"

step "Menginstall rclone..."
if ! command -v rclone >/dev/null 2>&1; then
  curl -fsSL https://rclone.org/install.sh | bash >/dev/null 2>&1
fi
ok "rclone $(rclone --version | head -1 | grep -oE '[0-9.]+') terinstall"

step "Memeriksa konfigurasi remote rclone ($REMOTE_NAME -> $BUCKET_NAME)..."
# Auto-create remote rclone dari .env bila credentials tersedia
if ! rclone lsd "${REMOTE_NAME}:" >/dev/null 2>&1; then
  if [ "$PROVIDER" = "b2" ]; then
    if [ -n "${B2_KEY_ID:-}" ] && [ -n "${B2_APPLICATION_KEY:-}" ]; then
      ok "Membuat remote rclone '$REMOTE_NAME' (B2) dari .env..."
      rclone config create "$REMOTE_NAME" b2 \
        account "${B2_KEY_ID}" \
        key "${B2_APPLICATION_KEY}" \
        >/dev/null 2>&1
      rclone lsd "${REMOTE_NAME}:" >/dev/null 2>&1 \
        && ok "Remote '$REMOTE_NAME' (B2) dibuat & terhubung" \
        || warn "Remote dibuat tapi belum terhubung — cek credentials B2"
    else
      warn "Remote '$REMOTE_NAME' belum dikonfigurasi & B2 credentials kosong di .env."
      warn "Isi .env: B2_KEY_ID, B2_APPLICATION_KEY, lalu jalankan ulang modul 07."
    fi
  else
    if [ -n "${R2_ACCOUNT_ID:-}" ] && [ -n "${R2_ACCESS_KEY_ID:-}" ] && [ -n "${R2_SECRET_ACCESS_KEY:-}" ]; then
      ok "Membuat remote rclone '$REMOTE_NAME' (R2) dari .env..."
      rclone config create "$REMOTE_NAME" s3 \
        provider "Cloudflare" \
        access_key_id "${R2_ACCESS_KEY_ID}" \
        secret_access_key "${R2_SECRET_ACCESS_KEY}" \
        endpoint "https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com" \
        >/dev/null 2>&1
      rclone lsd "${REMOTE_NAME}:" >/dev/null 2>&1 \
        && ok "Remote '$REMOTE_NAME' (R2) dibuat & terhubung" \
        || warn "Remote dibuat tapi belum terhubung — cek credentials R2"
    else
      warn "Remote '$REMOTE_NAME' belum dikonfigurasi & R2 credentials kosong di .env."
      warn "Isi .env: R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY, lalu jalankan ulang modul 07."
    fi
  fi
fi

step "Memastikan r2-sites.conf (fallback DB config)..."
# Auto-scan /var/www/ untuk situs WordPress (DB dari wp-config) & custom
# User bisa menambah baris manual: <site>|<db>|<user>|<pass> bila DB bukan dari .env
if [ ! -f /root/r2-sites.conf ]; then
  : > /root/r2-sites.conf
  for webdir in /var/www/*/; do
    site=$(basename "$webdir" | tr -d '/')
    [ -d "$webdir/wp-content" ] || continue
    # Skip adminer/html
    case "$site" in adminer|html) continue;; esac
    if [ -f "$webdir/wp-config.php" ]; then
      db=$(grep "DB_NAME" "$webdir/wp-config.php" | head -1 | cut -d"'" -f4)
      du=$(grep "DB_USER" "$webdir/wp-config.php" | head -1 | cut -d"'" -f4)
      dp=$(grep "DB_PASSWORD" "$webdir/wp-config.php" | head -1 | cut -d"'" -f4)
      [ -n "$db" ] && echo "${site}|${db}|${du}|${dp}" >> /root/r2-sites.conf
    fi
  done
  ok "r2-sites.conf dibuat (auto-scan dari wp-config.php)"
else
  ok "r2-sites.conf sudah ada"
fi

step "Memasang script backup + cron..."
# JIKA VPS BARU (tidak ada script existing), salin template dari repo.
# Di VPS ini kita pakai /root/r2-backup.sh yang sudah ada.
if [ -f /root/r2-backup.sh ]; then
  ok "Menggunakan /root/r2-backup.sh yang sudah ada"
else
  if [ -f templates/r2-backup.sh ]; then
    cp templates/r2-backup.sh /root/r2-backup.sh
    chmod +x /root/r2-backup.sh
    ok "Script backup dipasang dari template"
  else
    warn "r2-backup.sh tidak ada — install manual"
  fi
fi

# Cron backup situs 01.00 + config 03.00, sama dengan produksi lama.
# Dulu modul ini memasang 00.00 sehingga jadwal berubah diam-diam saat
# pindah server (2026-12-14).
if ! crontab -l 2>/dev/null | grep -q 'r2-backup.sh'; then
  ( crontab -l 2>/dev/null; echo "0 1 * * * bash /root/r2-backup.sh >> /var/log/r2-backup-cron.log 2>&1" ) | crontab -
  ok "Cron backup situs dipasang: 0 1 * * *"
else
  ok "Cron backup situs sudah ada"
fi
# Wrapper + cron backup config 03.00 (modul 14 juga memasang wrapper ini).
cat > /root/migrate-backup.sh <<WRAPPER
#!/bin/bash
# Wrapper backup config server (modul 14 vipies) — dibuat otomatis.
cd "$(pwd)" && bash modules/14-config-backup.sh backup
WRAPPER
chmod +x /root/migrate-backup.sh
if ! crontab -l 2>/dev/null | grep -q 'migrate-backup.sh'; then
  ( crontab -l 2>/dev/null; echo "0 3 * * * bash /root/migrate-backup.sh >> /root/migrate-backup.log 2>&1" ) | crontab -
  ok "Cron backup config dipasang: 0 3 * * *"
else
  ok "Cron backup config sudah ada"
fi

# Write config for backup script (used by cron)
cat > /etc/vipies.conf <<EOF
# vipies — credentials (dibaca oleh script yang jalan via cron)
# Di-generate otomatis oleh setup.sh dari .env. JANGAN edit manual.
TG_BOT_TOKEN=${TG_BOT_TOKEN}
TG_CHAT_ID=${TG_CHAT_ID}
R2_REMOTE_NAME=${REMOTE_NAME}
R2_BUCKET=${BUCKET_NAME}
BACKUP_RETENTION_DAYS=${BACKUP_RETENTION_DAYS:-14}
ADMINER_PASS=${ADMINER_PASS:-}
SITE_URL=${SITE_URL:-}
CF_API_TOKEN=${CF_API_TOKEN:-}
EOF
chmod 600 /etc/vipies.conf

ok "Module 07 selesai — Backup ${PROVIDER^^} + cron aktif."
