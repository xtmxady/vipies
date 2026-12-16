#!/bin/bash
# ============================================================
#  vipies — 20-cloudflare-cache.sh
#  Helper 'vipies-cf-cache' — pasang Cache Rules Cloudflare
#  standar vipies ke zona domain baru lewat API:
#    1) robots.txt cache 24 jam   (edge_ttl 86400)
#    2) feed cache 30 menit       (edge_ttl 1800)
#    3) wp html cache 2 jam       (edge_ttl 7200, kecuali
#       wp-admin/wp-login/wp-json/xmlrpc/cookie login)
#    4) browser_cache_ttl zona = 0 (hormati header origin,
#       jangan paksa browser menyimpan HTML berbulan-bulan)
#  Aturan ini sama dengan yang terverifikasi jalan di situs
#  produksi (rajawalikaltara, kalpress, kilaskaltara, dst).
#
#  Cara pakai:
#    bash modules/20-cloudflare-cache.sh              # pasang helper
#    bash modules/20-cloudflare-cache.sh <domain> [--dry-run]
#    vipies-cf-cache <domain> [--dry-run]
#
#  Token: CF_API_TOKEN dari environment, atau .env vipies,
#  atau /etc/vipies.conf. Token tidak pernah dicetak.
#  Scope token yang dibutuhkan: Zone:Read, Cache Rules:Edit,
#  Zone Settings:Edit (untuk browser_cache_ttl).
# ============================================================
set -euo pipefail
cd "$(dirname "$0")/.."
source modules/lib.sh

ensure jq
ensure curl

step "Memasang helper 'vipies-cf-cache'..."
cat > /usr/local/bin/vipies-cf-cache << 'HELPER'
#!/bin/bash
# vipies-cf-cache — pasang Cache Rules Cloudflare standar vipies.
# Usage: vipies-cf-cache <domain> [--dry-run]
#   --dry-run  hanya tampilkan rencana (GET read-only), tidak mengubah apa pun
# Idempoten: rule dengan deskripsi yang sama diganti, rule lain yang
# tidak dikenal dipertahankan dan diperingatkan, tidak dihapus diam-diam.
set -euo pipefail

DOMAIN=""
DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    -h|--help)
      echo "Usage: vipies-cf-cache <domain> [--dry-run]"
      echo "  Pasang 3 Cache Rules standar vipies + browser_cache_ttl 0"
      echo "  ke zona Cloudflare <domain>. Token dari CF_API_TOKEN"
      echo "  (environment, .env vipies, atau /etc/vipies.conf)."
      exit 0 ;;
    --dry-run) DRY_RUN=1 ;;
    -*) echo "✗ Opsi tidak dikenal: $arg"; exit 1 ;;
    *) DOMAIN="$arg" ;;
  esac
done

if [ -z "$DOMAIN" ]; then
  echo "Usage: vipies-cf-cache <domain> [--dry-run]"
  exit 1
fi
# Normalisasi: buang www. di depan, zona Cloudflare adalah domain apex.
DOMAIN="${DOMAIN#www.}"
if ! echo "$DOMAIN" | grep -qE '^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)+$'; then
  echo "✗ Domain tidak valid: $DOMAIN"
  exit 1
fi

# --- Token: environment > .env vipies > /etc/vipies.conf ---
read_token_from() { # read_token_from <file>
  [ -f "$1" ] || return 0
  grep -E '^CF_API_TOKEN=' "$1" 2>/dev/null | head -1 | cut -d= -f2- \
    | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//" || true
}
TOKEN="${CF_API_TOKEN:-}"
[ -z "$TOKEN" ] && TOKEN="$(read_token_from "${VIPIES_ENV:-/root/vipies/.env}")"
[ -z "$TOKEN" ] && TOKEN="$(read_token_from "./.env")"
[ -z "$TOKEN" ] && TOKEN="$(read_token_from /etc/vipies.conf)"
if [ -z "$TOKEN" ]; then
  echo "✗ CF_API_TOKEN tidak ditemukan."
  echo "  Isi CF_API_TOKEN di .env vipies (jangan kirim token lewat chat)."
  echo "  Scope yang dibutuhkan: Zone:Read, Cache Rules:Edit, Zone Settings:Edit."
  exit 1
fi

API="https://api.cloudflare.com/client/v4"
cf_get() { # cf_get <path>
  curl -s -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" "$API$1"
}
cf_send() { # cf_send <method> <path> <json-body>
  curl -s -X "$1" -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" --data "$3" "$API$2"
}
cf_check() { # cf_check <json> <label> ; gagal dengan pesan jelas bila success != true
  if [ "$(echo "$1" | jq -r '.success // false')" != "true" ]; then
    echo "✗ Cloudflare API gagal: $2"
    echo "$1" | jq -r '.errors[]? | "  [\(.code)] \(.message)"' 2>/dev/null || true
    echo "  Periksa scope token: Zone:Read, Cache Rules:Edit, Zone Settings:Edit,"
    echo "  dan pastikan zona $DOMAIN ada di akun token tersebut."
    exit 1
  fi
}

command -v jq >/dev/null 2>&1 || { echo "✗ jq belum terinstall: apt-get install -y jq"; exit 1; }

# --- Cari zone id ---
ZONE_JSON="$(cf_get "/zones?name=$DOMAIN")"
cf_check "$ZONE_JSON" "mencari zona $DOMAIN"
ZONE_ID="$(echo "$ZONE_JSON" | jq -r '.result[0].id // empty')"
if [ -z "$ZONE_ID" ]; then
  echo "✗ Zona Cloudflare untuk $DOMAIN tidak ditemukan di akun token ini."
  echo "  Tambahkan domain ke Cloudflare dulu, atau periksa tokennya."
  exit 1
fi
echo "Zona: $DOMAIN ($ZONE_ID)"

# --- Rule standar vipies ---
HOSTS="(http.host eq \"$DOMAIN\" or http.host eq \"www.$DOMAIN\")"
NEW_RULES="$(jq -n --arg hosts "$HOSTS" '[
  {action:"set_cache_settings",
   action_parameters:{cache:true, edge_ttl:{default:86400, mode:"override_origin"}},
   description:"robots.txt cache 24h", enabled:true,
   expression:($hosts + " and http.request.uri.path eq \"/robots.txt\"")},
  {action:"set_cache_settings",
   action_parameters:{cache:true, edge_ttl:{default:1800, mode:"override_origin"}},
   description:"feed cache 30m", enabled:true,
   expression:($hosts + " and starts_with(http.request.uri, \"/feed\")")},
  {action:"set_cache_settings",
   action_parameters:{cache:true,
     cache_key:{cache_deception_armor:true,
                custom_key:{query_string:{exclude:{all:true}}}},
     edge_ttl:{default:7200, mode:"override_origin"}},
   description:"wp html cache", enabled:true,
   expression:($hosts + " and not starts_with(http.request.uri, \"/wp-admin\") and not starts_with(http.request.uri, \"/wp-login\") and not starts_with(http.request.uri, \"/wp-json\") and not starts_with(http.request.uri, \"/xmlrpc\") and not http.cookie contains \"wordpress_logged_in\"")}
]')"

# --- Rule yang sudah ada di phase cache ---
EXISTING_JSON="$(cf_get "/zones/$ZONE_ID/rulesets/phases/http_request_cache_settings/entrypoint")"
if [ "$(echo "$EXISTING_JSON" | jq -r '.success // false')" = "true" ]; then
  EXISTING_RULES="$(echo "$EXISTING_JSON" | jq -c '.result.rules // []')"
else
  # Belum ada entrypoint sama sekali adalah kondisi normal zona baru.
  EXISTING_RULES="[]"
fi

# Rule tidak dikenal dipertahankan apa adanya, hanya diberi peringatan.
KNOWN='["robots.txt cache 24h","feed cache 30m","wp html cache"]'
UNKNOWN="$(echo "$EXISTING_RULES" | jq -c --argjson known "$KNOWN" \
  '[.[] | select(.description as $d | $known | index($d) | not)]')"
UNKNOWN_COUNT="$(echo "$UNKNOWN" | jq 'length')"
if [ "$UNKNOWN_COUNT" -gt 0 ]; then
  echo "⚠ Ada $UNKNOWN_COUNT cache rule lain yang tidak dikenal, dipertahankan:"
  echo "$UNKNOWN" | jq -r '.[] | "    - \(.description // "(tanpa deskripsi)")"'
fi

# Gabungan idempoten: rule dikenal diganti versi standar, sisanya utuh.
# Field id/ref/version/last_updated dibuang agar PUT bersih.
MERGED_RULES="$(jq -n --argjson unknown "$UNKNOWN" --argjson new "$NEW_RULES" \
  '($unknown | map(del(.id, .ref, .version, .last_updated))) + $new')"

TTL_JSON="$(cf_get "/zones/$ZONE_ID/settings/browser_cache_ttl")"
cf_check "$TTL_JSON" "membaca browser_cache_ttl"
TTL_NOW="$(echo "$TTL_JSON" | jq -r '.result.value')"

echo "Rencana untuk $DOMAIN:"
echo "  1) robots.txt cache 24h  (edge_ttl 86400)"
echo "  2) feed cache 30m        (edge_ttl 1800)"
echo "  3) wp html cache         (edge_ttl 7200, kecuali admin/login/json/xmlrpc/cookie login)"
echo "  4) browser_cache_ttl     $TTL_NOW -> 0"

if [ "$DRY_RUN" = "1" ]; then
  echo "Dry-run: tidak ada yang diubah."
  exit 0
fi

# --- Tulis ruleset phase cache ---
PUT_BODY="$(jq -n --argjson rules "$MERGED_RULES" \
  '{name:"WP Cloudflare Super Page Cache Plugin",
    description:"Cache rules standar vipies (modul 20-cloudflare-cache)",
    rules:$rules}')"
PUT_JSON="$(cf_send PUT "/zones/$ZONE_ID/rulesets/phases/http_request_cache_settings/entrypoint" "$PUT_BODY")"
cf_check "$PUT_JSON" "memasang cache rules"
echo "✓ 3 cache rule terpasang (total rule di phase: $(echo "$PUT_JSON" | jq '.result.rules | length'))"

# --- browser_cache_ttl = 0 ---
if [ "$TTL_NOW" != "0" ]; then
  PATCH_JSON="$(cf_send PATCH "/zones/$ZONE_ID/settings/browser_cache_ttl" '{"value":0}')"
  cf_check "$PATCH_JSON" "mengubah browser_cache_ttl"
  echo "✓ browser_cache_ttl $TTL_NOW -> 0"
else
  echo "✓ browser_cache_ttl sudah 0"
fi

echo "Selesai. Verifikasi: curl -sI https://www.$DOMAIN/ | grep -i cf-cache-status"
echo "Status berubah DYNAMIC -> MISS lalu HIT berarti rule aktif."
HELPER
chmod +x /usr/local/bin/vipies-cf-cache
ok "Helper 'vipies-cf-cache' terpasang di /usr/local/bin/"

# Bila dipanggil dengan domain, langsung jalankan helper-nya.
if [ "$#" -gt 0 ]; then
  exec /usr/local/bin/vipies-cf-cache "$@"
fi
echo "  Cara pakai: vipies-cf-cache <domain> [--dry-run]"
