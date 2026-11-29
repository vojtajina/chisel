#!/bin/sh
# Builds Resources/AppIcon.icns from the 1024px master (Resources/Chisel-final.png).
# The master's rounded square nearly fills the canvas; macOS icons sit in an ~824px body
# with ~100px margins, so it's scaled into that grid first.
set -e
cd "$(dirname "$0")/.."
SRC=Resources/Chisel-final.png
TMP=$(mktemp -d)
python3 - "$SRC" "$TMP/master.png" <<'PY'
import sys
from PIL import Image
src = Image.open(sys.argv[1]).convert("RGBA")
bbox = src.getchannel("A").point(lambda a: 255 if a > 128 else 0).getbbox()
body = src.crop(bbox)
side = 824
scale = side / max(body.size)
body = body.resize((round(body.width * scale), round(body.height * scale)), Image.LANCZOS)
out = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
out.paste(body, ((1024 - body.width) // 2, (1024 - body.height) // 2), body)
out.save(sys.argv[2])
PY
SET="$TMP/AppIcon.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/master.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d "$TMP/master.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o Resources/AppIcon.icns
rm -rf "$TMP"
echo "Wrote Resources/AppIcon.icns"
