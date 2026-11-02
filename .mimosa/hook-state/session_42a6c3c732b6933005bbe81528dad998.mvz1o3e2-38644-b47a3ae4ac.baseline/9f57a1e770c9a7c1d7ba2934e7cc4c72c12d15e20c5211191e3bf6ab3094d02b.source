#!/bin/bash
# 第二轮补拉：
#   A. 重试第一轮 Simple Icons 失败项（疑似 CDN 限流），间隔 1.5s；
#   B. Simple Icons 确认缺失的品牌改用 Iconify 单色图标集（MIT，可整体转白）；
#   C. 其余国内服务抓官网 apple-touch-icon.png（彩色 PNG，渲染时置于浅色底）。
set -u
cd "$(dirname "$0")/../assets/brands" || exit 1

# A. 重试
RETRY="chatgpt github pypi jetbrains leetcode vercel juejin linkedin douyin tmall jingdong
pinduoduo amazon unionpay nintendoswitch nintendo iqiyi doubao chinamobile chinaunicom
chinatelecom meituan eleme"
for slug in $RETRY; do
  [ -f "$slug.svg" ] && continue
  if curl -fsSL --max-time 15 "https://cdn.simpleicons.org/$slug" -o "$slug.svg" 2>/dev/null; then
    hex=$(grep -o 'fill="#[0-9A-Fa-f]\{6\}"' "$slug.svg" | head -1 | grep -o '#[0-9A-Fa-f]\{6\}')
    echo "$slug|$hex" >> _colors.txt
    echo "RETRY_OK $slug"
  else
    rm -f "$slug.svg"
    echo "RETRY_MISS $slug"
  fi
  sleep 1.5
done

# B. Iconify 单色图标（slug|iconify id）
ICONIFY="linkedin|ri:linkedin-fill
amazon|ri:amazon-fill
xbox|ri:xbox-fill
microsoft|bi:microsoft
onedrive|tabler:brand-onedrive
douyin|ri:douyin-fill
nintendoswitch|ri:nintendo-switch-fill"
printf '%s\n' "$ICONIFY" | while IFS='|' read -r slug icon; do
  [ -f "$slug.svg" ] && continue
  if curl -fsSL --max-time 15 "https://api.iconify.design/$icon.svg" -o "$slug.svg" 2>/dev/null; then
    if grep -q '<path' "$slug.svg"; then
      echo "$slug|MONO" >> _colors.txt
      echo "ICONIFY_OK $slug ($icon)"
    else
      rm -f "$slug.svg"; echo "ICONIFY_EMPTY $slug"
    fi
  else
    rm -f "$slug.svg"; echo "ICONIFY_MISS $slug"
  fi
  sleep 0.5
done

# C. 官网 apple-touch-icon（slug|url|fallbackColor）
TOUCH="qqmail|https://mail.qq.com/apple-touch-icon.png|#12B7F5
mail163|https://mail.163.com/apple-touch-icon.png|#DC1E32
qqmusic|https://y.qq.com/apple-touch-icon.png|#FFC33D
youku|https://www.youku.com/apple-touch-icon.png|#09AAFF
tencentvideo|https://v.qq.com/apple-touch-icon.png|#F0743C
baidunetdisk|https://pan.baidu.com/apple-touch-icon.png|#2932E1
aliyundrive|https://www.alipan.com/apple-touch-icon.png|#6367F1
csdn|https://www.csdn.net/apple-touch-icon.png|#FC5531
rail12306|https://www.12306.cn/apple-touch-icon.png|#2E5B9F
ctrip|https://www.ctrip.com/apple-touch-icon.png|#2B5A9E
didi|https://www.didiglobal.com/apple-touch-icon.png|#FF7E33
meituan|https://www.meituan.com/apple-touch-icon.png|#FFD100
eleme|https://www.ele.me/apple-touch-icon.png|#0091FF
doubao|https://www.doubao.com/apple-touch-icon.png|#3B7BFF
chinamobile|https://www.10086.cn/apple-touch-icon.png|#0085D0
chinaunicom|https://www.10010.com/apple-touch-icon.png|#E60012
chinatelecom|https://www.189.cn/apple-touch-icon.png|#0066B3
unionpay|https://www.95516.com/apple-touch-icon.png|#E21836
iqiyi|https://www.iqiyi.com/apple-touch-icon.png|#00BE06
tmall|https://www.tmall.com/apple-touch-icon.png|#FF0036
jingdong|https://www.jd.com/apple-touch-icon.png|#E1251B
pinduoduo|https://www.pinduoduo.com/apple-touch-icon.png|#E02E24
outlook|https://outlook.live.com/apple-touch-icon.png|#0F6CBD
xbox|https://www.xbox.com/apple-touch-icon.png|#107C10
microsoft|https://www.microsoft.com/apple-touch-icon.png|#0078D4
onedrive|https://onedrive.com/apple-touch-icon.png|#0078D4
amazon|https://www.amazon.cn/apple-touch-icon.png|#FF9900"
printf '%s\n' "$TOUCH" | while IFS='|' read -r slug url color; do
  [ -f "$slug.png" ] || [ -f "$slug.svg" ] && continue
  if curl -fsSL --max-time 15 "$url" -o "$slug.png" 2>/dev/null; then
    if head -c 8 "$slug.png" | od -An -tx1 | grep -q '89 50 4e 47' && [ "$(stat -c%s "$slug.png")" -gt 500 ]; then
      echo "$slug|PNG|$color" >> _colors.txt
      echo "TOUCH_OK $slug"
    else
      rm -f "$slug.png"; echo "TOUCH_NOT_PNG $slug"
    fi
  else
    rm -f "$slug.png"; echo "TOUCH_MISS $slug"
  fi
done
echo DONE
