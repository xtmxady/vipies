#!/bin/bash
# ============================================================
#  Backup otomatis ke R2 (Cloudflare) - AUTO-SCAN + REPORT DETAIL
#  Auto-detect semua situs di /var/www/
#  - DB        : harian, retensi dari BACKUP_RETENTION_DAYS (default 14 hari)
#  - WordPress : zip PENUH wp-content (uploads+plugins+themes+mu-plugins,
#                minus cache/updraft/wflogs/sampah) harian, PLUS zip root
#                non-core (folder ekstra seperti /yda, .htaccess, wp-config.php
#                untuk salt) supaya tidak hilang saat restore (kasus 2026-12-14),
#                retensi dari BACKUP_RETENTION_DAYS
#  - Custom    : zip full harian (retensi dari BACKUP_RETENTION_DAYS)
#  DB creds dibaca dari /var/www/<site>/server/.env bila ada, fallback ke r2-sites.conf
#  Notif Telegram detail via curl (0 token Hermes)
# ============================================================
set -e

# ---------- KONFIGURASI ----------
# Baca credentials dari /etc/vipies.conf (ditulis setup.sh dari .env)
[ -f /etc/vipies.conf ] && source /etc/vipies.conf
R2_REMOTE="${R2_REMOTE_NAME:-r2}:${R2_BUCKET:-hermes}"
R2="$R2_REMOTE"
# Retensi diambil dari /etc/vipies.conf (ditulis modul 07 dari .env
# BACKUP_RETENTION_DAYS, default 14 hari). Sebelumnya hardcode 5/8.
DB_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-14}"
CODE_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-14}"
LOG="/var/log/r2-backup.log"
REPORT="${TMPDIR_REPORT:-/root/backup-report.txt}"
SITES_CONF="/root/r2-sites.conf"

TG_TOKEN="${TG_BOT_TOKEN:-}"
TG_CHAT="${TG_CHAT_ID:-}"

DATE=$(date +%F)
# Label siklus retensi X/Y: X posisi tanggal backup dalam siklus retensi,
# berputar 1..retensi lalu kembali 1 (bukan nomor urut salinan yang terus naik).
CYCLE_DB=$(( ( $(TZ=UTC date -d "$DATE" +%s) / 86400 % DB_RETENTION_DAYS ) + 1 ))
CYCLE_CODE=$(( ( $(TZ=UTC date -d "$DATE" +%s) / 86400 % CODE_RETENTION_DAYS ) + 1 ))
TMPDIR="/tmp/r2backup"
mkdir -p "$TMPDIR"

# PENTING: bersihkan temp kalau script mati/dibatalkan di tengah jalan.
# Tanpa trap ini, zip 6 GB yatim tinggal di /tmp (pernah terjadi 2026-09-20,
# disk naik ke 88% karena file tidak terhapus setelah proses mati).
# Pola file mengandung tanggal hari ini, jadi zip dari run lain tidak ikut terhapus.
cleanup_tmp() {
  find "$TMPDIR" -maxdepth 1 -type f \( -name "*-${DATE}.zip" -o -name "*-${DATE}.sql.gz" \) -delete 2>/dev/null || true
}
trap cleanup_tmp EXIT INT TERM

notify() {
  local msg="$1"
  echo "$(date '+%F %T') | $msg" >> "$REPORT"
  curl -s -o /dev/null "https://api.telegram.org/bot${TG_TOKEN}/sendMessage" \
    -d "chat_id=${TG_CHAT}" --data-urlencode "text=${msg}" 2>/dev/null || true
}

count_files() { # <subdir> <pattern>
  rclone lsf "${R2}/${SITE}/$1" --include "$2" --files-only 2>/dev/null | wc -l
}

# Upload satu file. Return 1 kalau GAGAL (jangan sampai set -e membatalkan
# seluruh backup karena satu situs gagal — situs berikutnya harus tetap dicoba).
upload() { # <local> <remote>
  if rclone copyto "$1" "$2" >> "$LOG" 2>&1; then
    return 0
  fi
  echo "===== $(date '+%F %T') UPLOAD GAGAL: $1 -> $2 =====" >> "$LOG"
  return 1
}

# Streaming zip langsung ke storage tanpa file sementara di disk (rclone rcat,
# jalan di B2 maupun R2). Dicoba 2x dengan jeda 60 detik; return 1 kalau
# dua-duanya gagal, pemanggil lalu fallback ke cara lama (zip ke /tmp).
# Alasan: zip sementara situs besar (6,8 GB) bikin sisa disk turun drastis
# waktu backup jalan. Terbukti di production 2026-12-13: 16 situs streaming
# semua berhasil percobaan pertama, total run 26 menit lebih cepat.
stream_zip() { # <dir> <remote> <exclude...>
  local DIR="$1" REMOTE="$2"; shift 2
  local attempt size
  for attempt in 1 2; do
    echo "===== $(date '+%F %T') STREAMING percobaan $attempt: $DIR -> $REMOTE =====" >> "$LOG"
    if ( set -o pipefail; cd "$DIR" && zip -rq - . "$@" 2>>"$LOG" | rclone rcat "$REMOTE" >> "$LOG" 2>&1 ); then
      size=$(rclone lsl "$REMOTE" 2>/dev/null | awk '{print $1}')
      if [ -n "$size" ] && [ "$size" -gt 0 ] 2>/dev/null; then
        echo "===== $(date '+%F %T') STREAMING OK: $REMOTE ($size byte) =====" >> "$LOG"
        return 0
      fi
      echo "===== $(date '+%F %T') STREAMING verifikasi gagal: $REMOTE =====" >> "$LOG"
    else
      echo "===== $(date '+%F %T') STREAMING GAGAL percobaan $attempt: $REMOTE =====" >> "$LOG"
    fi
    # Bersihkan objek parsial sebelum percobaan berikutnya / fallback.
    # Catatan B2 Object Lock: delete di sini = hide, bukan hapus permanen.
    # Versi tersembunyi dibersihkan lifecycle bucket setelah masa kunci lewat.
    rclone deletefile "$REMOTE" >> "$LOG" 2>&1 || true
    [ "$attempt" = "1" ] && sleep 60
  done
  return 1
}

# Resolve DB creds: prioritas .env di /var/www/<site>/server/, lalu conf
resolve_db() {
  local site="$1"
  local ENVFILE="/var/www/${site}/server/.env"
  if [ -f "$ENVFILE" ] && grep -q '^DB_NAME=' "$ENVFILE" 2>/dev/null; then
    local dn du dp
    dn=$(grep '^DB_NAME=' "$ENVFILE" | cut -d= -f2)
    du=$(grep '^DB_USER=' "$ENVFILE" | cut -d= -f2 | tr -d '"')
    dp=$(grep -E '^DB_PASS(WORD)?=' "$ENVFILE" | head -1 | cut -d= -f2 | tr -d '"')
    echo "$dn|$du|$dp"
  else
    grep "^${site}|" "$SITES_CONF" 2>/dev/null | head -1 | cut -d'|' -f2- || true
  fi
}

# ---------- BACKUP DB ----------
backup_db() {
  local SITE="$1"; shift
  local dbinfo="$1"
  local db du dp
  if [ -z "$dbinfo" ] || [ "$dbinfo" = "|" ]; then
    echo "$(date '+%F %T') |    db: skips (no DB config)" >> "$REPORT"
    return
  fi
  db="${dbinfo%%|*}"; rest="${dbinfo#*|}"
  du="${rest%%|*}"; dp="${rest#*|}"
  if [ -z "$db" ] || [ -z "$du" ]; then
    echo "$(date '+%F %T') |    db: skipped (no DB name/user)" >> "$REPORT"
    return
  fi
  mysqldump --single-transaction -u "$du" -p"$dp" "$db" 2>/dev/null \
    | gzip > "$TMPDIR/${db}-${DATE}.sql.gz"
  local dump_rc=${PIPESTATUS[0]}
  local dump_size=$(stat -c%s "$TMPDIR/${db}-${DATE}.sql.gz" 2>/dev/null || echo 0)
  # Gzip kosong tetap sekitar 20 byte, jadi cek ukuran saja tidak cukup.
  # Dump dianggap gagal bila mysqldump error atau hasil di bawah 512 byte.
  if [ "$dump_rc" -ne 0 ] || [ "$dump_size" -lt 512 ]; then
    echo "$(date '+%F %T') |    db: ❌ dump GAGAL (mysqldump rc=$dump_rc, ukuran ${dump_size} byte)" >> "$REPORT"
    rm -f "$TMPDIR/${db}-${DATE}.sql.gz"
    return
  fi
  if upload "$TMPDIR/${db}-${DATE}.sql.gz" "${R2}/${SITE}/db/${db}-${DATE}.sql.gz"; then
    local n=$(count_files "db" "${db}-*.sql.gz")
    echo "$(date '+%F %T') |    ✅ DB \`${db}-${DATE}.sql.gz\` ($CYCLE_DB/${DB_RETENTION_DAYS})" >> "$REPORT"
  else
    echo "$(date '+%F %T') |    ❌ DB \`${db}-${DATE}.sql.gz\` GAGAL upload" >> "$REPORT"
  fi
  rm -f "$TMPDIR/${db}-${DATE}.sql.gz"
  rclone delete "${R2}/${SITE}/db" --min-age "$((DB_RETENTION_DAYS+1))d" >> "$LOG" 2>&1 || true
}

# WordPress WP-CONTENT penuh (uploads+plugins+themes+mu-plugins, minus sampah) — harian
backup_wpcontent() {
  local SITE="$1" WEBROOT="$2"
  local ZIP="$TMPDIR/${SITE}-wpcontent-${DATE}.zip"
  local REMOTE="${R2}/${SITE}/files/${SITE}-wpcontent-${DATE}.zip"
  local EXCLUDES=(-x "cache/*" "w3tc-config/*" "upgrade/*" "upgrade-temp-backup/*"
                    "maintenance/*" "wflogs/*" "jetpack-waf/*" "imunify-security/*"
                    "updraft/*" "speedycache-config/*" "advanced-cache.php" "maintenance.php" "mysqlmon.sh")
  if stream_zip "$WEBROOT/wp-content" "$REMOTE" "${EXCLUDES[@]}"; then
    local n=$(count_files "files" "${SITE}-wpcontent-*.zip")
    echo "$(date '+%F %T') |    ✅ WPContent \`${SITE}-wpcontent-${DATE}.zip\` ($CYCLE_CODE/${CODE_RETENTION_DAYS})" >> "$REPORT"
  else
    echo "$(date '+%F %T') |    ⚠️ ${SITE} streaming gagal 2x, pakai cara lama (file sementara)" >> "$REPORT"
    ( cd "$WEBROOT/wp-content" && zip -rq "$ZIP" . "${EXCLUDES[@]}" 2>/dev/null || true )
    if [ -s "$ZIP" ]; then
      if upload "$ZIP" "$REMOTE"; then
        local n=$(count_files "files" "${SITE}-wpcontent-*.zip")
        echo "$(date '+%F %T') |    ✅ WPContent \`${SITE}-wpcontent-${DATE}.zip\` ($CYCLE_CODE/${CODE_RETENTION_DAYS}, cara lama)" >> "$REPORT"
      else
        echo "$(date '+%F %T') |    ❌ WPContent \`${SITE}-wpcontent-${DATE}.zip\` GAGAL upload" >> "$REPORT"
      fi
    else
      echo "$(date '+%F %T') |    ⚠️ wp-content zip kosong/gagal" >> "$REPORT"
    fi
    rm -f "$ZIP"
  fi
  rclone delete "${R2}/${SITE}/files" --include "${SITE}-wpcontent-*.zip" --min-age "${CODE_RETENTION_DAYS}d" >> "$LOG" 2>&1 || true
}

# WordPress ROOT non-core: semua isi webroot di luar core WP dan wp-content.
# Folder ekstra (mis. /yda script statis), .htaccess, file verifikasi, dan
# wp-config.php (salt-nya menentukan lisensi theme/plugin terenkripsi).
# Tanpa ini folder ekstra hilang saat restore karena backup lama hanya
# mengambil DB + wp-content (terbukti 2026-12-14 hannafatimatuzzahro.com/yda).
backup_wp_root() {
  local SITE="$1" WEBROOT="$2"
  local ZIP="$TMPDIR/${SITE}-wproot-${DATE}.zip"
  local REMOTE="${R2}/${SITE}/files/${SITE}-wproot-${DATE}.zip"
  local EXCLUDES=(-x "wp-content/*" "wp-content.bak-*/*" "wp-admin/*" "wp-includes/*"
                    "index.php" "wp-activate.php" "wp-blog-header.php" "wp-comments-post.php"
                    "wp-config-sample.php" "wp-cron.php" "wp-links-opml.php" "wp-load.php"
                    "wp-login.php" "wp-mail.php" "wp-settings.php" "wp-signup.php"
                    "wp-trackback.php" "xmlrpc.php" "license.txt" "readme.html")
  if stream_zip "$WEBROOT" "$REMOTE" "${EXCLUDES[@]}"; then
    local n=$(count_files "files" "${SITE}-wproot-*.zip")
    echo "$(date '+%F %T') |    ✅ WP-Root \`${SITE}-wproot-${DATE}.zip\` ($CYCLE_CODE/${CODE_RETENTION_DAYS})" >> "$REPORT"
  else
    echo "$(date '+%F %T') |    ⚠️ ${SITE} root streaming gagal 2x, pakai cara lama (file sementara)" >> "$REPORT"
    ( cd "$WEBROOT" && zip -rq "$ZIP" . "${EXCLUDES[@]}" 2>/dev/null || true )
    if [ -s "$ZIP" ]; then
      if upload "$ZIP" "$REMOTE"; then
        echo "$(date '+%F %T') |    ✅ WP-Root \`${SITE}-wproot-${DATE}.zip\` (cara lama)" >> "$REPORT"
      else
        echo "$(date '+%F %T') |    ❌ WP-Root \`${SITE}-wproot-${DATE}.zip\` GAGAL upload" >> "$REPORT"
      fi
    else
      echo "$(date '+%F %T') |    ⚠️ root zip kosong/gagal" >> "$REPORT"
    fi
    rm -f "$ZIP"
  fi
  rclone delete "${R2}/${SITE}/files" --include "${SITE}-wproot-*.zip" --min-age "${CODE_RETENTION_DAYS}d" >> "$LOG" 2>&1 || true
}

# CUSTOM full zip (harian)
backup_custom() {
  local SITE="$1" WEBROOT="$2"
  local ZIP="$TMPDIR/${SITE}-${DATE}.zip"
  local REMOTE="${R2}/${SITE}/files/${SITE}-${DATE}.zip"
  local EXCLUDES=(-x "*/node_modules/*" "*/cache/*")
  if stream_zip "$WEBROOT" "$REMOTE" "${EXCLUDES[@]}"; then
    local n=$(count_files "files" "${SITE}-*.zip")
    echo "$(date '+%F %T') |    ✅ Folder \`${SITE}-${DATE}.zip\` ($CYCLE_CODE/${CODE_RETENTION_DAYS})" >> "$REPORT"
  else
    echo "$(date '+%F %T') |    ⚠️ ${SITE} streaming gagal 2x, pakai cara lama (file sementara)" >> "$REPORT"
    ( cd "$WEBROOT" && zip -rq "$ZIP" . "${EXCLUDES[@]}" 2>/dev/null || true )
    if [ -s "$ZIP" ]; then
      if upload "$ZIP" "$REMOTE"; then
        local n=$(count_files "files" "${SITE}-*.zip")
        echo "$(date '+%F %T') |    ✅ Folder \`${SITE}-${DATE}.zip\` ($CYCLE_CODE/${CODE_RETENTION_DAYS}, cara lama)" >> "$REPORT"
      else
        echo "$(date '+%F %T') |    ❌ Folder \`${SITE}-${DATE}.zip\` GAGAL upload" >> "$REPORT"
      fi
    else
      echo "$(date '+%F %T') |    ⚠️ folder zip kosong/gagal" >> "$REPORT"
    fi
    rm -f "$ZIP"
  fi
  rclone delete "${R2}/${SITE}/files" --include "${SITE}-*.zip" --min-age "${CODE_RETENTION_DAYS}d" >> "$LOG" 2>&1 || true
}

# ============ MAIN ============
echo "===== Backup $DATE $(date +%T) =====" >> "$LOG"
: > "$REPORT"
echo "🛡️ **BACKUP ${DATE}**" >> "$REPORT"

for webdir in /var/www/*/; do
  site=$(basename "$webdir"); site=${site%/}
  [ "$site" = "adminer" ] && continue
  [ "$site" = "html" ] && continue

  # Skip folder kosong (mis. teststatis.com = 4 KB sisa).
  # zip tanpa file = "Nothing to do!" lalu gagal tulis = "No space left on device"
  # padahal disk masih 14 GB kosong. Noise yang menyesatkan.
  if [ -z "$(ls -A "$webdir" 2>/dev/null)" ]; then
    echo "$(date '+%F %T') | ⏭️ ${site}: folder kosong, skip" >> "$LOG"
    continue
  fi

  echo "" >> "$REPORT"
  echo "**📁 ${site}**" >> "$REPORT"

  dbinfo=$(resolve_db "$site")

  if [ -f "$webdir/wp-config.php" ] || [ -d "$webdir/wp-content" ]; then
    echo "   _(WordPress)_" >> "$REPORT"
    backup_db "$site" "$dbinfo"
    backup_wpcontent "$site" "$webdir"
    backup_wp_root "$site" "$webdir"
  else
    echo "   _(Custom site)_" >> "$REPORT"
    backup_db "$site" "$dbinfo"
    backup_custom "$site" "$webdir"
  fi
done

echo "" >> "$REPORT"
if grep -q '❌' "$REPORT"; then
  echo "⚠️ **Backup ${DATE} selesai DENGAN GAGAL**" >> "$REPORT"
else
  echo "✅ **Backup ${DATE} selesai**" >> "$REPORT"
fi

# Kirim report ke Telegram. Telegram limit 4096 karakter per pesan — potong kalau perlu
# (report 16 situs sudah ~2900 char, akan lewat kalau site bertambah).
send_report() { # <file> <offset> <len>
  curl -s -o /dev/null -X POST "https://api.telegram.org/bot${TG_TOKEN}/sendMessage" \
    -d "chat_id=${TG_CHAT}" --data-urlencode "text=$(head -c "$3" "$1" | tail -c +"$2")" 2>/dev/null || true
}
if [ "$(wc -m < "$REPORT")" -gt 4000 ]; then
  send_report "$REPORT" 1 3900
  send_report "$REPORT" 3901 2000
else
  send_report "$REPORT" 1 4096
fi

echo "===== Done $(date +%T) =====" >> "$LOG"
