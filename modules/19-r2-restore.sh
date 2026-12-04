#!/bin/bash
# ============================================================
#  vipies — 19-r2-restore.sh
#  Pasang helper 'vipies-restore' — restore situs WordPress
#  dari backup R2/B2 (modul 07-backup).
#
#  Asumsi: WordPress SUDAH terinstall lewat vipies new-site.
#  Restore hanya menimpa isi DB dan/atau wp-content, tidak
#  membuat situs baru. Database target dibaca dari
#  wp-config.php situs itu. wp-config.php TIDAK PERNAH
#  ditimpa otomatis. Sebelum restore, DB sekarang di-dump
#  ke /root/restore-backups/ dan wp-content lama dipindah
#  ke wp-content.bak-<waktu> (tidak dihapus otomatis).
#
#  Menu interaktif: pilih domain → pilih tanggal → pilih aksi:
#    1 = restore DB saja
#    2 = restore wp-content saja
#    3 = restore keduanya
#    4 = download saja (tanpa restore)
#  Non-interaktif: vipies-restore --site example.com
#    --date YYYY-MM-DD --action both [--force] [--dry-run]
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
source modules/lib.sh

step "Memasang helper restore (vipies-restore)..."
if [ ! -f scripts/vipies-restore ]; then
  warn "scripts/vipies-restore tidak ada di repo — install manual."
  exit 1
fi
cp scripts/vipies-restore /usr/local/bin/vipies-restore
chmod +x /usr/local/bin/vipies-restore
ok "Helper 'vipies-restore' terpasang di /usr/local/bin/vipies-restore"

# Prasyarat: rclone + config backup (modul 07). Restore tidak
# jalan tanpa remote R2/B2 yang sudah terkonfigurasi.
if ! command -v rclone >/dev/null 2>&1; then
  warn "rclone belum terinstall — jalankan modul 07-backup dulu (menu 8)."
elif [ ! -f /etc/vipies.conf ]; then
  warn "/etc/vipies.conf belum ada — jalankan modul 07-backup dulu (menu 8)."
else
  ok "Remote backup dibaca dari /etc/vipies.conf (R2_REMOTE_NAME / R2_BUCKET)."
fi

echo ""
echo "Cara pakai:"
echo "  vipies-restore                                  # menu interaktif"
echo "  vipies-restore --site example.com --action both # restore DB + wp-content terbaru"
echo "  vipies-restore --site example.com --action download"
echo "  vipies-restore --site example.com --action db --dry-run"
ok "Module 19 selesai."
