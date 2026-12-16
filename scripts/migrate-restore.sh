#!/usr/bin/env bash
# ============================================================
# migrate-restore.sh — restore config server (jalankan di VPS BARU)
# Download ZIP config dari R2/B2 → taruh tiap bagian ke folder target.
# Prasyarat di VPS baru: rclone terpasang & remote sudah dikonfigurasi via modul 07.
# ============================================================
set -u

# Load config (created by module 07 on new VPS after setup)
[ -f /etc/vipies.conf ] && source /etc/vipies.conf
REMOTE_NAME="${R2_REMOTE_NAME:-r2}"
BUCKET_NAME="${R2_BUCKET:-hermes}"
R2="${REMOTE_NAME}:${BUCKET_NAME}/server-config"

STAGE="/root/.migrate-restore"
ZIP="$STAGE/config.zip"
LOG="/root/migrate-restore.log"

# --- argumen: tanggal backup (format YYYY-MM-DD), default: paling baru ---
DATE="${1:-}"
mkdir -p "$STAGE"
echo "== migrate-restore $(date +%F) ==" > "$LOG"

# cari zip terbaru kalau tanggal tidak dikasih
if [ -z "$DATE" ]; then
  DATE=$(rclone lsf "$R2" --files-only 2>/dev/null | grep -oE 'migrate-config-[0-9-]+' | sort | tail -1 | sed 's/migrate-config-//')
fi
[ -z "$DATE" ] && { echo "❌ Tidak ada backup config di $REMOTE_NAME:$BUCKET_NAME."; exit 1; }

echo ">> Download migrate-config-${DATE}.zip ..." | tee -a "$LOG"
rclone copyto "$R2/migrate-config-${DATE}.zip" "$ZIP" >> "$LOG" 2>&1 || { echo "❌ Download gagal."; exit 1; }
cd "$STAGE" && unzip -oq "$ZIP" && echo ">> Extract OK" | tee -a "$LOG"

restore() { # $1=src(rel) $2=dest
  [ -e "$STAGE/$1" ] && { mkdir -p "$2"; cp -a "$STAGE/$1" "$2/"; echo "   ✔ $1 → $2" | tee -a "$LOG"; }
}

# Salin ISI folder, bukan foldernya. restore() biasa membuat folder bersarang
# bila dest sudah ada (kasus ~/.9router/9router dan ~/.hermes/.env terlewat,
# 2026-12-14: API key Hermes ditolak 401, token Telegram kosong).
restore_contents() { # $1=src(rel) $2=dest-dir
  [ -d "$STAGE/$1" ] && { mkdir -p "$2"; cp -a "$STAGE/$1/." "$2/"; echo "   ✔ $1/* → $2/" | tee -a "$LOG"; }
}

echo "== Restore config ==" | tee -a "$LOG"

# ---------- Hermes ----------
# Seluruh isi ~/.hermes termasuk .env (token Telegram, API key). Daftar item
# lama melewatkan .env sehingga template kosong tetap dipakai.
[ -f "$HOME/.hermes/.env" ] && cp -a "$HOME/.hermes/.env" "$HOME/.hermes/.env.sebelum-restore"
restore_contents "hermes" "$HOME/.hermes"
[ -f "$HOME/.hermes/.env" ] && chmod 600 "$HOME/.hermes/.env"

# ---------- 9router ----------
# Isi folder, bukan foldernya: data lama harus langsung di ~/.9router,
# bukan bersarang ~/.9router/9router (kasus 401, 2026-12-14).
restore_contents "9router" "$HOME/.9router"

# ---------- Nginx ----------
restore "nginx/nginx.conf" "/etc/nginx"
restore "nginx/sites-available" "/etc/nginx"
restore "nginx/sites-enabled" "/etc/nginx"
restore "nginx/conf.d" "/etc/nginx"
restore "nginx/snippets" "/etc/nginx"
restore_contents "nginx/ssl" "/etc/nginx/ssl"
for hp in "$STAGE"/nginx/.htpasswd*; do
  [ -f "$hp" ] && { cp -a "$hp" /etc/nginx/; echo "   ✔ nginx/$(basename "$hp")" | tee -a "$LOG"; }
done
# Vhost lama bisa merujuk default-selfsigned yang tidak ada di backup lama.
# Buat ulang supaya nginx -t tidak gagal setelah restore.
if grep -rqs "default-selfsigned" /etc/nginx/sites-available/ 2>/dev/null \
   && [ ! -f /etc/nginx/ssl/default-selfsigned.crt ] \
   && command -v openssl >/dev/null 2>&1; then
  mkdir -p /etc/nginx/ssl
  openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
    -keyout /etc/nginx/ssl/default-selfsigned.key \
    -out /etc/nginx/ssl/default-selfsigned.crt \
    -subj "/CN=default" >/dev/null 2>&1 \
    && echo "   ✔ default-selfsigned dibuat ulang" | tee -a "$LOG"
fi

# ---------- LetsEncrypt certs ----------
restore_contents "letsencrypt" "/etc/letsencrypt"
if [ -d "/etc/letsencrypt/live" ]; then
  for ldir in /etc/letsencrypt/live/*/; do
    [ -d "$ldir" ] || continue
    dname=$(basename "$ldir")
    for f in cert chain fullchain privkey; do
      if [ -f "$ldir/${f}.pem" ] && [ ! -L "$ldir/${f}.pem" ]; then
        target_name=$(ls -1 "/etc/letsencrypt/archive/$dname/${f}"*.pem 2>/dev/null | sort -V | tail -1 | xargs -r basename)
        if [ -n "$target_name" ]; then
          ln -sf "../../archive/$dname/$target_name" "$ldir/${f}.pem"
          echo "   ✔ fix symlink ${dname}/${f}.pem → archive" | tee -a "$LOG"
        fi
      fi
    done
  done
fi

# ---------- cron ----------
# Crontab lama menimpa utuh: simpan yang sekarang dulu, dan TAHAN baris
# backup (01.00/03.00) supaya tidak dobel dengan server lama yang mungkin
# masih hidup. User melepas tanda #DITAHAN-RESTORE manual setelah yakin
# server ini jadi utama (kasus 2026-12-14).
if [ -f "$STAGE/crontab.txt" ]; then
  crontab -l > "/root/crontab.sebelum-restore-$(date +%F-%H%M%S)" 2>/dev/null || true
  sed -E 's#^([0-9*][^#]*(r2-backup|migrate-backup)\.sh.*)#\#DITAHAN-RESTORE \1#' \
    "$STAGE/crontab.txt" | crontab - 2>/dev/null
  echo "   ✔ crontab (baris backup ditahan #DITAHAN-RESTORE, lepas manual bila server ini utama)" | tee -a "$LOG"
fi

# ---------- fail2ban ----------
# Paketnya wajib ada dulu: restore config saja pernah membuat fail2ban
# tidak terpasang dan brute-force bebas tanpa ban (vps tencent 2026-12-16).
if ! dpkg -s fail2ban >/dev/null 2>&1; then
  echo "   fail2ban belum terpasang, menginstall..." | tee -a "$LOG"
  DEBIAN_FRONTEND=noninteractive apt-get install -y fail2ban >/dev/null 2>&1 \
    || echo "   ⚠️ Install fail2ban GAGAL, pasang manual: apt-get install -y fail2ban" | tee -a "$LOG"
fi
restore "fail2ban/jail.local" "/etc/fail2ban"
restore "fail2ban/filter.d" "/etc/fail2ban"
restore "fail2ban/action.d" "/etc/fail2ban"

# ---------- script root (monitor.js, auto-cert.sh, dll) ----------
if [ -d "$STAGE/root-scripts" ]; then
  [ -f "$STAGE/root-scripts/monitor.js" ] && cp -a "$STAGE/root-scripts/monitor.js" /var/www/monitor.js
  [ -f "$STAGE/root-scripts/auto-cert.sh" ] && { cp -a "$STAGE/root-scripts/auto-cert.sh" /root/auto-cert.sh; chmod +x /root/auto-cert.sh; }
  [ -f "$STAGE/root-scripts/r2-sites.conf" ] && cp -a "$STAGE/root-scripts/r2-sites.conf" /root/r2-sites.conf
  echo "   ✔ root-scripts (monitor.js/auto-cert.sh/r2-sites.conf bila ada)" | tee -a "$LOG"
fi

# ---------- envs (taruh ke path asli?) — tidak, biar user pilih manual ----------
mkdir -p /root/migrate-envs
[ -d "$STAGE/envs" ] && cp -a "$STAGE/envs/." /root/migrate-envs/ && echo "   ✔ envs → /root/migrate-envs/ (periksa & salin manual ke situs)" | tee -a "$LOG"
[ -d "$STAGE/rclone" ] && { mkdir -p "$HOME/.config/rclone"; cp -a "$STAGE/rclone/." "$HOME/.config/rclone/"; echo "   ✔ rclone.conf" | tee -a "$LOG"; }

# ---------- MySQL root + vipies creds ----------
[ -f "$STAGE/mysql-root.cnf" ] && { cp -a "$STAGE/mysql-root.cnf" "$HOME/.my.cnf"; chmod 600 "$HOME/.my.cnf"; echo "   ✔ mysql-root.cnf → ~/.my.cnf (chmod 600)" | tee -a "$LOG"; }
[ -f "$STAGE/vipies.conf" ] && { cp -a "$STAGE/vipies.conf" /etc/vipies.conf; echo "   ✔ vipies.conf" | tee -a "$LOG"; }
# .my.cnf berisi password root server LAMA, MySQL di server baru bisa beda.
if [ -f "$HOME/.my.cnf" ] && command -v mysql >/dev/null 2>&1 \
   && ! mysql -e 'SELECT 1' >/dev/null 2>&1; then
  echo "   ⚠️ Login MySQL root via ~/.my.cnf GAGAL: password root server baru beda dari backup." | tee -a "$LOG"
  echo "      Samakan salah satu: ubah password root MySQL ke nilai di ~/.my.cnf," | tee -a "$LOG"
  echo "      atau perbarui ~/.my.cnf dengan password root server ini." | tee -a "$LOG"
fi

# ---------- PM2 restore ----------
if [ -f "$STAGE/pm2/dump.pm2" ]; then
  mkdir -p "$HOME/.pm2"
  cp -a "$STAGE/pm2/dump.pm2" "$HOME/.pm2/"
  # JANGAN resurrect sekarang: folder aplikasi biasanya belum direstore,
  # aplikasi tampil online 0b dan crash loop (2026-12-14). User menjalankan
  # pm2 resurrect manual setelah folder situs lengkap.
  echo "   ✔ pm2 dump tersimpan (resurrect manual setelah folder aplikasi lengkap: pm2 resurrect)" | tee -a "$LOG"
fi

echo ""
echo "✅ Selesai. Catatan:" | tee -a "$LOG"
echo "   - Hermes/9router/Nginx/cron/fail2ban/certs sudah dipulihkan" | tee -a "$LOG"
echo "   - PM2: aplikasi perlu path folder yang sama di VPS baru (mis. /var/www/seribukafetrk.com)" | tee -a "$LOG"
echo "   - envs di /root/migrate-envs/ — salin manual ke masing-masing situs setelah folder situs ada" | tee -a "$LOG"
echo "   - Restart service: systemctl restart nginx fail2ban; pm2 resurrect (setelah folder aplikasi lengkap)" | tee -a "$LOG"