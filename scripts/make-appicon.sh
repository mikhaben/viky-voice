#!/usr/bin/env bash
# Rebuilds assets/AppIcon.icns from assets/icon-source.png and assets/Assets.car from
# assets/AppIcon.icon.
# icon-source.png is a finished 1024×1024 app icon — the art already sits inside the macOS
# squircle with transparent corners — so we resize straight into the iconset with no masking.
# Rerun after changing either source.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="assets/icon-source.png"
ICNS="assets/AppIcon.icns"
ICON="$PWD/assets/AppIcon.icon"
CATALOG="assets/Assets.car"
WORK="$PWD/build/appicon"
[ -f "$SRC" ] || { echo "error: ${SRC} not found" >&2; exit 1; }

rm -rf "$WORK"
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"

echo "==> emit iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$SRC" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$SRC" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$ICNS"

echo "==> compile icon catalog"
mkdir -p "$WORK/catalog"
xcrun actool "$ICON" --compile "$WORK/catalog" --app-icon AppIcon --platform macosx \
  --target-device mac --minimum-deployment-target 15.0 \
  --output-partial-info-plist "$WORK/partial.plist" --errors --warnings >/dev/null
cp "$WORK/catalog/Assets.car" "$CATALOG"
rm -rf "$WORK"
echo "==> done: ${ICNS} ${CATALOG}"
