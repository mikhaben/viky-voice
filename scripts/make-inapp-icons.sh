#!/usr/bin/env bash
# Rerun after changing assets/icon-inapp.png.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="assets/icon-inapp.png"
OUT="Sources/VikyVoice/Resources"
[ -f "$SRC" ] || { echo "error: ${SRC} not found" >&2; exit 1; }
command -v magick >/dev/null || { echo "error: ImageMagick (magick) not installed" >&2; exit 1; }

magick "$SRC" -filter Lanczos -resize 60x60 "$OUT/icon-inapp-60.png"
magick "$SRC" -filter Lanczos -resize 116x116 "$OUT/icon-inapp-116.png"
echo "==> done: ${OUT}/icon-inapp-{60,116}.png"
