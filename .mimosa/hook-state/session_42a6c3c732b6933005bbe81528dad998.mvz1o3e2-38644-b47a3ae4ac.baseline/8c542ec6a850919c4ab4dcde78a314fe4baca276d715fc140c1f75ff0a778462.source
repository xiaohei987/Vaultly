#!/bin/bash
# 海外批缺失项重试：simple-icons 全版本范围（v16→v9）探测。
set -u
cd "$(dirname "$0")/../assets/brands" || exit 1
si() { echo "https://cdn.jsdelivr.net/npm/simple-icons@$1/icons/$2.svg"; }

MONO="grok|$(si 16 grok)|$(si 15 grok)|$(si 14 grok)|$(si 13 grok)|$(si 12 grok)|$(si 16 xai)|$(si 15 xai)|$(si 14 xai)|$(si 13 xai)
midjourney|$(si 16 midjourney)|$(si 15 midjourney)|$(si 14 midjourney)|$(si 13 midjourney)|$(si 12 midjourney)|$(si 11 midjourney)|$(si 10 midjourney)
yahoo|$(si 16 yahoo)|$(si 15 yahoo)|$(si 14 yahoo)|$(si 13 yahoo)|$(si 12 yahoo)|$(si 11 yahoo)|$(si 10 yahoo)
temu|$(si 16 temu)|$(si 15 temu)|$(si 14 temu)|$(si 12 temu)
shein|$(si 16 shein)|$(si 15 shein)|$(si 14 shein)|$(si 12 shein)
gogcom|$(si 16 gogcom)|$(si 15 gogcom)|$(si 14 gogcom)|$(si 12 gogcom)|$(si 11 gogcom)|$(si 10 gogcom)|$(si 16 gog)|$(si 15 gog)|$(si 12 gog)
disneyplus|$(si 16 disneyplus)|$(si 15 disneyplus)|$(si 14 disneyplus)|$(si 12 disneyplus)|$(si 11 disneyplus)|$(si 10 disneyplus)
hulu|$(si 16 hulu)|$(si 15 hulu)|$(si 14 hulu)|$(si 12 hulu)|$(si 11 hulu)|$(si 10 hulu)
bookingdotcom|$(si 16 bookingdotcom)|$(si 15 bookingdotcom)|$(si 14 bookingdotcom)|$(si 12 bookingdotcom)|$(si 11 bookingdotcom)|$(si 10 bookingdotcom)|$(si 13 booking)|$(si 12 booking)"

printf '%s\n' "$MONO" | while IFS='|' read -r slug urls; do
  [ -f "$slug.svg" ] && continue
  ok=0
  for u in $(printf '%s' "$urls" | tr '|' ' '); do
    [ -z "$u" ] && continue
    if curl -fsSL --ssl-no-revoke --max-time 20 "$u" -o "$slug.svg" 2>/dev/null && grep -q '<path' "$slug.svg"; then
      ok=1; echo "RETRY_OK $slug <- $u"; break
    fi
    rm -f "$slug.svg"
  done
  [ "$ok" = 0 ] && echo "RETRY_MISS $slug"
  sleep 0.25
done
echo DONE
