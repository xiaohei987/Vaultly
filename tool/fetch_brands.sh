#!/bin/bash
# 品牌资产拉取脚本（开发期一次性工具，产物 assets/brands/* 随应用打包）。
#
# 来源与优先级：
#   1. Simple Icons CDN（CC0 单色 SVG，响应自带官方品牌色 fill）；
#   2. Google favicon 服务（sz=128 PNG），用于 Simple Icons 缺失的品牌
#      （如微软系、部分国内服务），渲染时统一转白保持风格一致。
#
# 用法：bash tool/fetch_brands.sh   （需联网；结果清单见 assets/brands/_colors.txt）
set -u
cd "$(dirname "$0")/../assets/brands" || exit 1

SI_LIST="chatgpt claude googlegemini deepseek kimi qwen githubcopilot perplexity doubao
wechat qq sinaweibo douyin tiktok xiaohongshu zhihu x instagram facebook telegram discord reddit linkedin
gmail protonmail taobao tmall jingdong pinduoduo amazon ebay
alipay unionpay paypal
steam epicgames playstation nintendoswitch mihoyo riotgames
bilibili youtube netflix spotify neteasecloudmusic iqiyi
apple icloud googledrive dropbox
github gitlab stackoverflow docker npm pypi jetbrains leetcode vercel juejin
chinamobile chinaunicom chinatelecom meituan eleme"

: > _colors.txt
for slug in $SI_LIST; do
  if curl -fsSL --max-time 15 "https://cdn.simpleicons.org/$slug" -o "$slug.svg" 2>/dev/null; then
    hex=$(grep -o 'fill="#[0-9A-Fa-f]\{6\}"' "$slug.svg" | head -1 | grep -o '#[0-9A-Fa-f]\{6\}')
    echo "$slug|$hex" >> _colors.txt
  else
    rm -f "$slug.svg"
    echo "MISS_SI $slug"
  fi
done

# favicon 回退清单：slug|domain|fallbackColor
FAV_LIST="outlook|outlook.com|#0F6CBD
qqmail|mail.qq.com|#12B7F5
mail163|mail.163.com|#DC1E32
xbox|xbox.com|#107C10
qqmusic|y.qq.com|#FFC33D
youku|youku.com|#09AAFF
tencentvideo|v.qq.com|#F0743C
onedrive|onedrive.com|#0078D4
microsoft|account.microsoft.com|#0078D4
baidunetdisk|pan.baidu.com|#2932E1
aliyundrive|www.alipan.com|#6367F1
csdn|www.csdn.net|#FC5531
rail12306|www.12306.cn|#2E5B9F
ctrip|www.ctrip.com|#2B5A9E
didi|www.didiglobal.com|#FF7E33"

printf '%s\n' "$FAV_LIST" | while IFS='|' read -r slug domain color; do
  if curl -fsSL --max-time 15 "https://www.google.com/s2/favicons?sz=128&domain=$domain" -o "$slug.png" 2>/dev/null; then
    sz=$(stat -c%s "$slug.png" 2>/dev/null || echo 0)
    if [ "$sz" -gt 300 ]; then
      echo "$slug|$color" >> _colors.txt
    else
      rm -f "$slug.png"
      echo "MISS_FAV_SMALL $slug ($sz bytes)"
    fi
  else
    rm -f "$slug.png"
    echo "MISS_FAV $slug"
  fi
done
echo DONE
