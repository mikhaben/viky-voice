#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
voice=${VIKY_VOICE:-$here/../..}
engine=${VIKY_ENGINE:-$voice/../viky-engine}
output=${VIKY_STUDIO_OUTPUT:-$here/build}
bundle_id=com.mikeben.viky-widget-studio
app_name="Viky Widget Studio.app"

fail() {
  printf 'build.sh: %s\n' "$1" >&2
  exit 1
}

[[ -d $voice/Sources/VikyVoice/Support ]] || fail "no Viky Voice sources in '$voice'. Set VIKY_VOICE to the viky-voice folder."
[[ -d $engine/Sources/VikyEngineCore ]] || fail "no Viky Engine sources in '$engine'. Set VIKY_ENGINE to the viky-engine folder."
voice=$(cd "$voice" && pwd)
engine=$(cd "$engine" && pwd)
mkdir -p "$output"
output=$(cd "$output" && pwd)
app="$output/$app_name"

if [[ -e $app || -L $app ]]; then
  [[ -d $app && ! -L $app ]] || fail "'$app' is not an app folder, so it was left alone."
  found=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null || true)
  [[ $found == "$bundle_id" ]] || fail "'$app' belongs to '${found:-unknown}', so it was left alone."
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/viky-widget-studio.XXXXXX")
trap 'rm -rf "$work"' EXIT

list_swift() {
  find "$@" -print0 | sort -z
}

core=()
while IFS= read -r -d '' file; do core+=("$file"); done < <(list_swift "$engine/Sources/VikyEngineCore" -name '*.swift')

support="$voice/Sources/VikyVoice/Support"
renderers=(
  "$support/AudioLevelMath.swift"
  "$support/EmberCaptionView.swift"
  "$support/HoverCursor.swift"
  "$support/LiveTranscriptCenter.swift"
  "$support/ObservationTracking.swift"
  "$support/SpectrumMotion.swift"
  "$support/StatusWidgetContent.swift"
  "$support/TimedTake.swift"
  "$support/TranscriptEdit.swift"
  "$support/TranscriptScroller.swift"
  "$voice/Sources/VikyVoice/Engine/EngineFailureMessages.swift"
  "$voice/Sources/VikyVoice/UI/GlassKit.swift"
  "$voice/Sources/VikyVoice/UI/Pane.swift"
)
while IFS= read -r -d '' file; do renderers+=("$file"); done < <(
  list_swift "$support" -maxdepth 1 \( -name 'Widget*.swift' -o -name '*WidgetView.swift' \) \
    ! -name WidgetCommand.swift ! -name WidgetErrors.swift ! -name WidgetFullScreenVisibility.swift
)

studio=()
while IFS= read -r -d '' file; do studio+=("$file"); done < <(list_swift "$here/Sources" -name '*.swift')

compile() {
  xcrun swiftc -swift-version 6 -O -wmo -parse-as-library -warnings-as-errors \
    -target "$(uname -m)-apple-macosx15.0" "$@"
}

printf 'Compiling %s widget files from %s\n' "${#renderers[@]}" "$voice"
cd "$work"
compile -package-name viky-engine -module-name VikyEngineCore -emit-module -emit-library -static \
  "${core[@]}" -o libVikyEngineCore.a
compile -module-name VikyWidgetStudio -I "$work" -L "$work" -lVikyEngineCore \
  "${renderers[@]}" "${studio[@]}" -o VikyWidgetStudio

snapshots=${VIKY_SNAPSHOTS:-$work/snapshots}
./VikyWidgetStudio --check "$snapshots"

mkdir AppIcon.iconset
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$snapshots/icon.png" --out "AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$snapshots/icon.png" --out "AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done

bundle="$work/$app_name"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp "$here/Info.plist" "$bundle/Contents/Info.plist"
cp VikyWidgetStudio "$bundle/Contents/MacOS/"
iconutil -c icns AppIcon.iconset -o "$bundle/Contents/Resources/AppIcon.icns"
codesign --force --sign - --options runtime --entitlements "$here/Studio.entitlements" "$bundle" 2>/dev/null
codesign --verify --strict "$bundle"

rm -rf "$app"
mv "$bundle" "$app"
printf 'Built %s\n' "$app"
