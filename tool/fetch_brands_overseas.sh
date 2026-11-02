#!/bin/bash
# 海外品牌扩充批（X 旗下 Grok + 未收录的海外常用服务）。
# 来源：jsDelivr 上 simple-icons v13 优先，v15/v14（新品牌）/ v11（微软系旧版）探测，
#       Font Awesome / bootstrap-icons 兜底。
set -u
cd "$(dirname "$0")/../assets/brands" || exit 1

si() { echo "https://cdn.jsdelivr.net/npm/simple-icons@$1/icons/$2.svg"; }
fa() { echo "https://cdn.jsdelivr.net/npm/@fortawesome/free-brands-svg-icons/svgs/$1.svg"; }
bi() { echo "https://cdn.jsdelivr.net/npm/bootstrap-icons/icons/$1.svg"; }

# slug|候选URL（|分隔，注意运行时按 | 拆分）
MONO="grok|$(si 16 grok)|$(si 15 grok)|$(si 14 grok)|$(si 13 grok)
mistralai|$(si 13 mistralai)|$(si 15 mistralai)
huggingface|$(si 13 huggingface)
cursor|$(si 15 cursor)|$(si 14 cursor)|$(si 13 cursor)
midjourney|$(si 15 midjourney)|$(si 14 midjourney)|$(si 13 midjourney)
replit|$(si 13 replit)
whatsapp|$(si 13 whatsapp)
threads|$(si 13 threads)
signal|$(si 13 signal)
line|$(si 13 line)
snapchat|$(si 13 snapchat)
pinterest|$(si 13 pinterest)
mastodon|$(si 13 mastodon)
bluesky|$(si 13 bluesky)
yahoo|$(si 13 yahoo)
aliexpress|$(si 13 aliexpress)
temu|$(si 15 temu)|$(si 14 temu)|$(si 13 temu)
shein|$(si 15 shein)|$(si 14 shein)|$(si 13 shein)
shopee|$(si 13 shopee)
etsy|$(si 13 etsy)
visa|$(si 13 visa)
mastercard|$(si 13 mastercard)
wise|$(si 13 wise)
revolut|$(si 13 revolut)
binance|$(si 13 binance)
coinbase|$(si 13 coinbase)
stripe|$(si 13 stripe)
roblox|$(si 13 roblox)
battledotnet|$(si 13 battledotnet)
eaapp|$(si 13 ea)
ubisoft|$(si 13 ubisoft)
gogcom|$(si 13 gogcom)|$(si 13 gog)
disneyplus|$(si 13 disneyplus)
primevideo|$(si 13 primevideo)
hulu|$(si 13 hulu)
hbo|$(si 13 hbo)
applemusic|$(si 13 applemusic)
appletv|$(si 13 appletv)
youtubemusic|$(si 13 youtubemusic)
soundcloud|$(si 13 soundcloud)
vimeo|$(si 13 vimeo)
crunchyroll|$(si 13 crunchyroll)
twitch|$(si 13 twitch)
mega|$(si 13 mega)
box|$(si 13 box)
googlephotos|$(si 13 googlephotos)
aws|$(si 13 amazonaws)|$(si 12 amazonaws)|$(si 11 amazonaws)|$(fa aws)
azure|$(si 11 microsoftazure)|$(bi microsoft)
googlecloud|$(si 13 googlecloud)
cloudflare|$(si 13 cloudflare)
bitbucket|$(si 13 bitbucket)
firebase|$(si 13 firebase)
supabase|$(si 13 supabase)
postman|$(si 13 postman)
figma|$(si 13 figma)
hackerrank|$(si 13 hackerrank)
adobe|$(si 13 adobe)
canva|$(si 13 canva)
notion|$(si 13 notion)
slack|$(si 13 slack)
zoom|$(si 13 zoom)
bitwarden|$(si 13 bitwarden)
1password|$(si 13 1password)
uber|$(si 13 uber)
airbnb|$(si 13 airbnb)
bookingdotcom|$(si 13 bookingdotcom)
tripdotcom|$(si 13 tripdotcom)|$(si 15 tripdotcom)
starbucks|$(si 13 starbucks)
ubereats|$(si 13 ubereats)
duolingo|$(si 13 duolingo)
coursera|$(si 13 coursera)"

printf '%s\n' "$MONO" | while IFS='|' read -r slug urls; do
  [ -f "$slug.svg" ] && continue
  ok=0
  for u in $(printf '%s' "$urls" | tr '|' ' '); do
    [ -z "$u" ] && continue
    if curl -fsSL --ssl-no-revoke --max-time 20 "$u" -o "$slug.svg" 2>/dev/null && grep -q '<path' "$slug.svg"; then
      ok=1; echo "MONO_OK $slug <- $u"; break
    fi
    rm -f "$slug.svg"
  done
  [ "$ok" = 0 ] && echo "MONO_MISS $slug"
  sleep 0.25
done
echo DONE
