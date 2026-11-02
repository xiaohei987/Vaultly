#!/bin/bash
# 第四轮补拉：
#   A. 缺失品牌对 jsDelivr 上 simple-icons 多版本（v15→v9）探测 + FA/bootstrap 兜底；
#   B. 仍缺失的国内服务抓官网 favicon.ico / touch-icon；
#   C. ICO 一律用 Pillow 转 PNG（Flutter 不支持 ICO 解码）。
set -u
cd "$(dirname "$0")/../assets/brands" || exit 1

si() { echo "https://cdn.jsdelivr.net/npm/simple-icons@$1/icons/$2.svg"; }
fa() { echo "https://cdn.jsdelivr.net/npm/@fortawesome/free-brands-svg-icons/svgs/$1.svg"; }
bi() { echo "https://cdn.jsdelivr.net/npm/bootstrap-icons/icons/$1.svg"; }

gen() { # 生成 slug 与候选 URL 列表（|分隔）
  for v in 15 14 13 12 11 10 9; do echo "si$v|$v"; done > /dev/null
}
candidates() { # $1=slug $2=fa名 $3=bi名，输出按优先级的 URL 列表
  local slug="$1" fan="$2" bin="$3"
  local out=""
  case "$slug" in
    chatgpt) out="$(si 15 chatgpt)|$(si 14 chatgpt)|$(si 13 openai)|$(si 12 openai)" ;;
    linkedin) out="$(bi linkedin)|$(fa linkedin)|$(si 12 linkedin)|$(si 11 linkedin)|$(si 10 linkedin)" ;;
    douyin) out="$(si 15 douyin)|$(si 14 douyin)" ;;
    tmall) out="$(si 11 tmall)|$(si 10 tmall)|$(si 9 tmall)" ;;
    jingdong) out="$(si 11 jingdong)|$(si 10 jingdong)|$(si 9 jingdong)" ;;
    pinduoduo) out="$(si 11 pinduoduo)|$(si 10 pinduoduo)" ;;
    amazon) out="$(fa amazon)|$(bi amazon)|$(si 12 amazon)|$(si 10 amazon)" ;;
    unionpay) out="$(si 12 unionpay)|$(si 11 unionpay)|$(si 10 unionpay)" ;;
    nintendoswitch) out="$(si 13 nintendoswitch)|$(si 12 nintendoswitch)|$(si 11 nintendoswitch)|$(si 10 nintendoswitch)" ;;
    eleme) out="$(si 12 eleme)|$(si 11 eleme)|$(si 10 eleme)" ;;
    chinamobile) out="$(si 12 chinamobile)|$(si 11 chinamobile)|$(si 10 chinamobile)" ;;
    chinaunicom) out="$(si 12 chinaunicom)|$(si 11 chinaunicom)|$(si 10 chinaunicom)" ;;
    chinatelecom) out="$(si 12 chinatelecom)|$(si 11 chinatelecom)|$(si 10 chinatelecom)" ;;
    xbox) out="$(fa xbox)|$(bi xbox)|$(si 10 xbox)|$(si 9 xbox)" ;;
    microsoft) out="$(fa microsoft)|$(bi microsoft)" ;;
    qqmail) out="" ;;
    *) out="" ;;
  esac
  echo "$out"
}

MONO_SLUGS="chatgpt linkedin douyin tmall jingdong pinduoduo amazon unionpay
nintendoswitch eleme chinamobile chinaunicom chinatelecom xbox microsoft"
for slug in $MONO_SLUGS; do
  [ -f "$slug.svg" ] && continue
  fan="$slug"; bin="$slug"
  urls=$(candidates "$slug" "$fan" "$bin")
  ok=0
  for u in $urls; do
    if curl -fsSL --ssl-no-revoke --max-time 20 "$u" -o "$slug.svg" 2>/dev/null && grep -q '<path' "$slug.svg"; then
      ok=1; echo "MONO_OK $slug <- $u"; break
    fi
    rm -f "$slug.svg"
  done
  [ "$ok" = 0 ] && echo "MONO_MISS $slug"
  sleep 0.3
done

# B. touch / favicon.ico 抓取（slug|host），暂存 .raw 再判定格式
RAW="qqmail|mail.qq.com
mail163|mail.163.com
qqmusic|y.qq.com
youku|www.youku.com
baidunetdisk|pan.baidu.com
aliyundrive|www.alipan.com
csdn|www.csdn.net
rail12306|www.12306.cn
ctrip|www.ctrip.com
didi|www.didiglobal.com
eleme|www.ele.me
doubao|www.doubao.com
chinamobile|www.10086.cn
chinaunicom|www.10010.com
chinatelecom|www.189.cn
unionpay|www.95516.com
tmall|www.tmall.com
jingdong|www.jd.com
pinduoduo|www.pinduoduo.com"
printf '%s\n' "$RAW" | while IFS='|' read -r slug host; do
  [ -f "$slug.svg" ] && continue
  [ -f "$slug.png" ] && continue
  ok=0
  for path in apple-touch-icon.png apple-touch-icon-precomposed.png favicon.ico; do
    if curl -fsSL --ssl-no-revoke --max-time 15 "https://$host/$path" -o "$slug.raw" 2>/dev/null; then
      sz=$(stat -c%s "$slug.raw" 2>/dev/null || echo 0)
      if [ "$sz" -gt 500 ]; then mv "$slug.tmp" "$slug.raw" 2>/dev/null; ok=1; echo "RAW_OK $slug <- $host/$path ($sz bytes)"; break; fi
    fi
    rm -f "$slug.raw"
  done
  [ "$ok" = 0 ] && echo "RAW_MISS $slug"
done

# C. .raw → .png：PNG 内容直接改名；真 ICO 用 Pillow 取最大尺寸转存
python - << 'PYEOF'
import glob, os
from PIL import Image

for raw in glob.glob('*.raw'):
    slug = raw[:-4]
    data = open(raw, 'rb').read()
    png_path = slug + '.png'
    try:
        if data[:8] == b'\x89PNG\r\n\x1a\n':
            open(png_path, 'wb').write(data)
            print('PNG_DIRECT', slug, len(data))
        elif data[:4] == b'\x00\x00\x01\x00':
            im = Image.open(raw)
            try:
                biggest = max(im.ico.sizes())
                im.size = biggest
                im.save(png_path)
            except Exception:
                im.save(png_path)
            print('ICO_CONVERTED', slug, os.path.getsize(png_path))
        else:
            print('UNSUPPORTED', slug, data[:8].hex())
            os.remove(raw)
            continue
        os.remove(raw)
    except Exception as e:
        print('FAIL', slug, e)
PYEOF
echo DONE
