#!/bin/bash
# 第五轮补拉（修正 IFS 分词与魔数校验）：
#   A. 多候选 mono 图标：正确按 | 拆分逐个尝试；
#   B. 官网 favicon.ico 直取（多路径），PNG 内容直接用、真 ICO 转 PNG。
set -u
cd "$(dirname "$0")/../assets/brands" || exit 1
rm -f *.raw

si() { echo "https://cdn.jsdelivr.net/npm/simple-icons@$1/icons/$2.svg"; }
fa() { echo "https://cdn.jsdelivr.net/npm/@fortawesome/free-brands-svg-icons/svgs/$1.svg"; }
bi() { echo "https://cdn.jsdelivr.net/npm/bootstrap-icons/icons/$1.svg"; }

# slug|候选1|候选2|...
MONO="chatgpt|$(si 15 chatgpt)|$(si 14 chatgpt)|$(si 13 chatgpt)|$(si 13 openai)|$(si 12 openai)
linkedin|$(bi linkedin)|$(fa linkedin)|$(si 12 linkedin)|$(si 11 linkedin)
douyin|$(si 15 douyin)|$(si 14 douyin)
amazon|$(fa amazon)|$(bi amazon)|$(si 12 amazon)|$(si 10 amazon)
unionpay|$(si 12 unionpay)|$(si 11 unionpay)
nintendoswitch|$(si 13 nintendoswitch)|$(si 12 nintendoswitch)|$(si 11 nintendoswitch)|$(si 10 nintendoswitch)
xbox|$(fa xbox)|$(bi xbox)|$(si 10 xbox)|$(si 9 xbox)
microsoft|$(fa microsoft)|$(bi microsoft)"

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
  sleep 0.3
done

# favicon.ico / 补充路径：slug|完整URL列表
ICO="jingdong|https://www.jd.com/favicon.ico|https://img11.360buyimg.com/jdshop/jshop/logo.png
pinduoduo|https://www.pinduoduo.com/favicon.ico|https://mobile.yangkeduo.com/favicon.ico
tmall|https://www.tmall.com/favicon.ico
unionpay|https://www.95516.com/favicon.ico
doubao|https://www.doubao.com/favicon.ico
eleme|https://www.ele.me/favicon.ico|https://h5.ele.me/favicon.ico
didi|https://www.didiglobal.com/favicon.ico
rail12306|https://www.12306.cn/index/favicon.ico|https://www.12306.cn/favicon.ico
baidunetdisk|https://pan.baidu.com/favicon.ico|https://pan.baidu.com/mop/static/images/favicon.ico"

printf '%s\n' "$ICO" | while IFS='|' read -r slug urls; do
  [ -f "$slug.svg" ] && continue
  [ -f "$slug.png" ] && continue
  ok=0
  for u in $(printf '%s' "$urls" | tr '|' ' '); do
    [ -z "$u" ] && continue
    if curl -fsSL --ssl-no-revoke --max-time 15 "$u" -o "$slug.tmp" 2>/dev/null; then
      sz=$(stat -c%s "$slug.tmp" 2>/dev/null || echo 0)
      magic=$(head -c 8 "$slug.tmp" | od -An -tx1 | tr -d ' \n')
      if [ "$sz" -gt 500 ] && { echo "$magic" | grep -q '^89504e47' || echo "$magic" | grep -q '^00000100'; }; then
        mv "$slug.tmp" "$slug.raw"; ok=1; echo "ICO_OK $slug <- $u ($sz bytes, $magic)"; break
      fi
    fi
    rm -f "$slug.tmp"
  done
  [ "$ok" = 0 ] && echo "ICO_MISS $slug"
done

# .raw → .png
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
                im.size = max(im.ico.sizes())
                im.save(png_path)
            except Exception:
                im.save(png_path)
            im.close()
            del im
            print('ICO_CONVERTED', slug, os.path.getsize(png_path))
        else:
            print('UNSUPPORTED', slug, data[:8].hex())
        os.remove(raw)
    except Exception as e:
        print('FAIL', slug, e)
PYEOF
echo DONE
