#!/bin/bash
# 第三轮补拉（GFW 友好）：全部走国内可达的 jsDelivr。
#   - Simple Icons v13 现行集 / v11 历史集（微软系图标后被移除，取旧版）；
#   - Font Awesome free-brands / bootstrap-icons 兜底；
#   - 仍缺失的国内服务抓官网 touch-icon（彩色 PNG，渲染置浅色底）。
set -u
cd "$(dirname "$0")/../assets/brands" || exit 1

si() { echo "https://cdn.jsdelivr.net/npm/simple-icons@$1/icons/$2.svg"; }
fa() { echo "https://cdn.jsdelivr.net/npm/@fortawesome/free-brands-svg-icons/svgs/$1.svg"; }
bi() { echo "https://cdn.jsdelivr.net/npm/bootstrap-icons/icons/$1.svg"; }

# slug|候选URL列表（|分隔）
MONO="chatgpt|$(si 13 chatgpt)
github|$(si 13 github)
pypi|$(si 13 pypi)
jetbrains|$(si 13 jetbrains)
leetcode|$(si 13 leetcode)
vercel|$(si 13 vercel)
juejin|$(si 13 juejin)
douyin|$(si 13 douyin)|$(si 15 douyin)
linkedin|$(si 13 linkedin)|$(si 11 linkedin)|$(bi linkedin)
tmall|$(si 13 tmall)
jingdong|$(si 13 jingdong)
pinduoduo|$(si 13 pinduoduo)
amazon|$(si 13 amazon)|$(si 11 amazon)|$(fa amazon)
unionpay|$(si 13 unionpay)|$(si 11 unionpay)
nintendoswitch|$(si 13 nintendoswitch)|$(si 11 nintendoswitch)
iqiyi|$(si 13 iqiyi)
doubao|$(si 15 doubao)
chinamobile|$(si 13 chinamobile)|$(si 11 chinamobile)
chinaunicom|$(si 11 chinaunicom)
chinatelecom|$(si 11 chinatelecom)
meituan|$(si 13 meituan)
eleme|$(si 13 eleme)
outlook|$(si 11 microsoftoutlook)
onedrive|$(si 11 microsoftonedrive)
xbox|$(si 11 xbox)|$(fa xbox)
microsoft|$(si 11 microsoft)|$(bi microsoft)"

printf '%s\n' "$MONO" | while IFS='|' read -r slug urls; do
  [ -f "$slug.svg" ] && continue
  ok=0
  for u in $urls; do
    if curl -fsSL --max-time 20 "$u" -o "$slug.svg" 2>/dev/null && grep -q '<path' "$slug.svg"; then
      ok=1
      echo "MONO_OK $slug <- $u"
      break
    fi
    rm -f "$slug.svg"
  done
  [ "$ok" = 0 ] && echo "MONO_MISS $slug"
  sleep 0.4
done

# 彩色 touch-icon：slug|host|fallbackColor
TOUCH="qqmail|mail.qq.com|#12B7F5
mail163|mail.163.com|#DC1E32
qqmusic|y.qq.com|#FFC33D
youku|www.youku.com|#09AAFF
tencentvideo|v.qq.com|#F0743C
baidunetdisk|pan.baidu.com|#2932E1
aliyundrive|www.alipan.com|#6367F1
csdn|www.csdn.net|#FC5531
rail12306|www.12306.cn|#2E5B9F
ctrip|www.ctrip.com|#2B5A9E
didi|www.didiglobal.com|#FF7E33
meituan|www.meituan.com|#FFD100
eleme|www.ele.me|#0091FF
doubao|www.doubao.com|#3B7BFF
chinamobile|www.10086.cn|#0085D0
chinaunicom|www.10010.com|#E60012
chinatelecom|www.189.cn|#0066B3
unionpay|www.95516.com|#E21836
iqiyi|www.iqiyi.com|#00BE06
tmall|www.tmall.com|#FF0036
jingdong|www.jd.com|#E1251B
pinduoduo|www.pinduoduo.com|#E02E24"

printf '%s\n' "$TOUCH" | while IFS='|' read -r slug host color; do
  [ -f "$slug.png" ] || [ -f "$slug.svg" ] && continue
  ok=0
  for path in apple-touch-icon.png apple-touch-icon-precomposed.png favicon.ico; do
    if curl -fsSL --max-time 15 "https://$host/$path" -o "$slug.tmp" 2>/dev/null; then
      if head -c 8 "$slug.tmp" | od -An -tx1 | grep -q '89 50 4e 47' && [ "$(stat -c%s "$slug.tmp")" -gt 500 ]; then
        mv "$slug.tmp" "$slug.png"
        echo "$slug|PNG|$color" >> _colors.txt
        ok=1
        echo "TOUCH_OK $slug <- $host/$path"
        break
      fi
      rm -f "$slug.tmp"
    fi
  done
  [ "$ok" = 0 ] && echo "TOUCH_MISS $slug"
done
echo DONE
