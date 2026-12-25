#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
voice=${VIKY_VOICE:-$here/../..}
engine=${VIKY_ENGINE:-$voice/../viky-engine}
mode=open
if [[ ${1:-} == --check-only ]]; then mode=check; fi

fail() {
  printf 'run.sh: %s\n' "$1" >&2
  exit 1
}

[[ -d $voice/Sources/VikyVoice/Support ]] || fail "no Viky Voice sources in '$voice'. Set VIKY_VOICE to the viky-voice folder."
[[ -d $engine/Sources/VikyEngineCore ]] || fail "no Viky Engine sources in '$engine'. Set VIKY_ENGINE to the viky-engine folder."
voice=$(cd "$voice" && pwd)
engine=$(cd "$engine" && pwd)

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
  "$voice/Sources/VikyVoice/UI/Kit/WidgetChrome.swift"
  "$voice/Sources/VikyVoice/UI/Kit/WindowChrome.swift"
  "$voice/Sources/VikyVoice/UI/Pane.swift"
  "$voice/Sources/VikyVoice/UI/Theme/AppearanceMode.swift"
  "$voice/Sources/VikyVoice/UI/Theme/AppTheme.swift"
  "$voice/Sources/VikyVoice/UI/Theme/Theme.swift"
  "$voice/Sources/VikyVoice/UI/Theme/ThemeColors.swift"
  "$voice/Sources/VikyVoice/UI/Theme/ThemeGrain.swift"
  "$voice/Sources/VikyVoice/UI/Theme/ThemeMetrics.swift"
  "$voice/Sources/VikyVoice/UI/Theme/ThemeMotion.swift"
  "$voice/Sources/VikyVoice/UI/Theme/ThemePalette.swift"
  "$voice/Sources/VikyVoice/UI/Theme/ThemePaletteFolio.swift"
  "$voice/Sources/VikyVoice/UI/Theme/ThemePalettePrism.swift"
  "$voice/Sources/VikyVoice/UI/Theme/ThemeType.swift"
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
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$here/Info.plist" \
  "${renderers[@]}" "${studio[@]}" -o VikyWidgetStudio

snapshots=${VIKY_SNAPSHOTS:-$work/snapshots}
./VikyWidgetStudio --check "$snapshots"

if [[ $mode == check ]]; then
  exit 0
fi

printf 'Opening Viky Widget Studio. Quit it to remove the temporary build.\n'
./VikyWidgetStudio
