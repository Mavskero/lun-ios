#!/bin/bash
# Builds the ad blocking data Lun ships in its bundle (Sources/Blocklists, Sources/PageShield), the way Sailfish
# Browser does (its iOS/scripts/update-blocklists.sh + update-page-shield.sh): the filter lists are converted with
# AdGuard SafariConverterLib into WebKit content rule lists, and the rules WebKit can't express (extended CSS,
# procedural selectors, scriptlets) into per-domain PageShield data.
#
# On top of Sailfish's four lists, the Chinese ones: EasyList China, CJX's Annoyance List, AdGuard Chinese and
# AdGuard Mobile Ads, which carry the floating ads (飘窗) and app-download bars of Chinese mobile sites.
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="v4.3.1"
TOOLS=".tools"
CONVERTER_DIR="$TOOLS/SafariConverterLib"
CONVERTER="$CONVERTER_DIR/.build/release/ConverterTool"
OUT="Sources/Blocklists"
SHIELD_OUT="Sources/PageShield"
LIMIT=150000

NAMES=(easylist annoyances easylist-china cjx-annoyance adguard-chinese adguard-mobile easyprivacy easylist-cookie)
CATEGORIES=(ads ads ads ads ads ads trackers cookieBanners)
URLS=(
  "https://easylist.to/easylist/easylist.txt"
  "https://secure.fanboy.co.nz/fanboy-annoyance.txt"
  "https://easylist-downloads.adblockplus.org/easylistchina.txt"
  "https://raw.githubusercontent.com/cjx82630/cjxlist/master/cjx-annoyance.txt"
  "https://filters.adtidy.org/extension/safari/filters/224.txt"
  "https://filters.adtidy.org/extension/safari/filters/11.txt"
  "https://easylist.to/easylist/easyprivacy.txt"
  "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt"
)

if [ ! -x "$CONVERTER" ]; then
  [ -d "$CONVERTER_DIR" ] || git clone --depth 1 --branch "$TAG" https://github.com/AdguardTeam/SafariConverterLib.git "$CONVERTER_DIR"
  swift build -c release --product ConverterTool --package-path "$CONVERTER_DIR"
fi

mkdir -p "$TOOLS/lists" "$TOOLS/advanced" "$OUT" "$SHIELD_OUT"
for i in "${!NAMES[@]}"; do
  curl -fsSL "${URLS[$i]}" -o "$TOOLS/lists/${NAMES[$i]}.txt"
done

# Fanboy Annoyances embeds the whole cookie list. Its rules come out here, so cookie banners follow their own switch.
python3 -I - "$TOOLS/lists/annoyances.txt" "$TOOLS/lists/easylist-cookie.txt" <<'PY'
import sys
cookie = {line for line in open(sys.argv[2]) if not line.startswith(("!", "["))}
kept = [line for line in open(sys.argv[1]) if line not in cookie]
open(sys.argv[1], "w").writelines(kept)
PY

rm -f "$OUT"/*.json
entries=()
for i in "${!NAMES[@]}"; do
  name="${NAMES[$i]}"
  "$CONVERTER" convert --safari-version 18 --advanced-blocking false \
    --input-path "$TOOLS/lists/$name.txt" --safari-rules-json-path "$OUT/block-$name.json" \
    --advanced-blocking-rules-path "$TOOLS/$name.advanced.txt" > /dev/null
  count=$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$OUT/block-$name.json")
  echo "$name: $count rules"
  if [ "$count" -ge "$LIMIT" ]; then
    echo "$name has $count rules, at or over the WebKit limit of $LIMIT" >&2
    exit 1
  fi
  entries+=("{\"name\":\"block-$name\",\"category\":\"${CATEGORIES[$i]}\"}")
done
printf '{"version":"%s","lists":[%s]}\n' "$(date +%Y.%m.%d)" "$(IFS=,; echo "${entries[*]}")" > "$OUT/block-manifest.json"
cat "$OUT/block-manifest.json"

# PageShield: the converter again with advanced blocking on, per category.
cat > "$TOOLS/advanced/youtube.txt" <<'RULES'
youtube.com,youtubekids.com,youtube-nocookie.com#%#//scriptlet('json-prune', 'playerResponse.adPlacements playerResponse.playerAds playerResponse.adSlots adPlacements playerAds adSlots')
youtube.com,youtubekids.com,youtube-nocookie.com#%#//scriptlet('set-constant', 'ytInitialPlayerResponse.adPlacements', 'undefined')
youtube.com,youtubekids.com,youtube-nocookie.com#%#//scriptlet('set-constant', 'ytInitialPlayerResponse.adSlots', 'undefined')
youtube.com,youtubekids.com,youtube-nocookie.com#%#//scriptlet('set-constant', 'ytInitialPlayerResponse.playerAds', 'undefined')
RULES
pairs=()
for category in ads trackers cookieBanners; do
  : > "$TOOLS/advanced/$category.txt"
  for i in "${!NAMES[@]}"; do
    [ "${CATEGORIES[$i]}" = "$category" ] || continue
    name="${NAMES[$i]}"
    "$CONVERTER" convert --safari-version 18 --advanced-blocking true --input-path "$TOOLS/lists/$name.txt" \
      --safari-rules-json-path "$TOOLS/advanced/$name.json" --advanced-blocking-rules-path "$TOOLS/advanced/$name.txt" > /dev/null
    # The converter ends its file without a newline, so awk adds one before the next list joins it.
    awk 1 "$TOOLS/advanced/$name.txt" >> "$TOOLS/advanced/$category.txt"
  done
  pairs+=("$category=$TOOLS/advanced/$category.txt")
done
cat "$TOOLS/advanced/youtube.txt" >> "$TOOLS/advanced/ads.txt"
python3 -I scripts/page-shield.py "$SHIELD_OUT" "${pairs[@]}"
