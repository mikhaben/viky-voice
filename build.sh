#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

# ── Load .env if it exists (signing/notarization config — not committed) ──────
if [[ -f .env ]]; then
  set -a
  # shellcheck source=/dev/null
  source .env
  set +a
fi

VERSION="$(cat VERSION)"
BUILD="$(scripts/build-number.sh)"

APP_NAME="Viky-voice"        # .app bundle filename (no space — keeps the install path stable)
DISPLAY_NAME="Viky Voice"    # name shown under the icon (Dock, Finder, Launchpad, Spotlight)
EXECUTABLE="VikyVoice"
BUNDLE_ID="com.mikeben.vikyvoice"
OUT="build/${APP_NAME}.app"

# Ad-hoc by default (personal use, no keychain prompt). Set SIGN_IDENTITY in .env
# to a real cert (e.g. "Apple Development: …") for stable mic/paste TCC grants
# across rebuilds and for distribution.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

# Build configuration — `release` by default; `CONFIG=debug ./build.sh` (or `CONFIG=debug make
# develop`) produces a debug bundle for QA, so #if DEBUG surfaces (e.g. the Diagnostics/Debug-mode
# toggle) are present.
CONFIG="${CONFIG:-release}"

# Override for QA to point a build at a localhost feed.
SPARKLE_FEED_URL="${SPARKLE_FEED_URL:-https://mikhaben.github.io/viky-voice-releases/appcast.xml}"
SPARKLE_PUBLIC_ED_KEY="2ItfnglGqCK4r1VTHi5v3q73qFDi9siCUgwNuU8VtHg="   # EdDSA public key (public by definition; private key lives in the login Keychain)

BRIDGE_SCRIPT="../viky-engine/scripts/build-rust-bridge.sh"
if [[ ! -f "$BRIDGE_SCRIPT" ]]; then
  echo "error: ${BRIDGE_SCRIPT} not found; check out a viky-engine branch that carries the Rust bridge beside Voice" >&2
  exit 1
fi
echo "==> rust bridge"
bash "$BRIDGE_SCRIPT"

# ── Build (arm64) ──────────────────────────────────────────────────────────────
echo "==> ${CONFIG} build (arm64, ${VERSION})"
swift build -c "$CONFIG"

BIN=".build/${CONFIG}/${EXECUTABLE}"

# ── Assemble .app bundle ───────────────────────────────────────────────────────
echo "==> assemble ${OUT}"
rm -rf "$OUT"
mkdir -p "${OUT}/Contents/MacOS" "${OUT}/Contents/Resources"

cp "$BIN" "${OUT}/Contents/MacOS/${EXECUTABLE}"
# SPM resource bundles (Bundle.module — the in-app brand icon, KeyboardShortcuts' localizations).
# They go in Contents/Resources: the generated Bundle.module accessor checks
# Bundle.main.resourceURL first, and codesign seals them as resources there (in Contents/MacOS
# they'd count as unsigned nested code and fail the app signature).
# Trailing slash: .build/${CONFIG} is a symlink and find won't traverse it bare.
find ".build/${CONFIG}/" -maxdepth 1 -name '*.bundle' -exec cp -R {} "${OUT}/Contents/Resources/" \;

# SPM links Sparkle but never embeds it; the framework ships ad-hoc-signed, so re-signing
# below is mandatory.
SPARKLE_SRC=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
mkdir -p "${OUT}/Contents/Frameworks"
ditto "$SPARKLE_SRC" "${OUT}/Contents/Frameworks/Sparkle.framework"
# Non-sandboxed app: the XPC services are dead weight (they exist for sandboxed hosts).
rm -rf "${OUT}/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
# The llama.cpp release framework is linked dynamically (@rpath) like Sparkle and ships
# linker-signed ad-hoc, so it is embedded and re-signed the same way.
PACKAGE_ID="$(basename "$PWD" | tr '[:upper:]' '[:lower:]')"
LLAMA_SRC=".build/artifacts/${PACKAGE_ID}/llama/llama.xcframework/macos-arm64_x86_64/llama.framework"
ditto "$LLAMA_SRC" "${OUT}/Contents/Frameworks/llama.framework"

cat > "${OUT}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>${DISPLAY_NAME}</string>
  <!-- Finder/Dock/Spotlight show the on-disk filename, not this key; the pretty name comes from
       the localized-display-name path (LSHasLocalizedDisplayName + InfoPlist.strings below).
       Finder only consults it when this key matches the on-disk name — its rename guard. -->
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>LSHasLocalizedDisplayName</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleExecutable</key><string>${EXECUTABLE}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>NSMicrophoneUsageDescription</key><string>${DISPLAY_NAME} records your voice while you hold the dictation hotkey or record a meeting, to transcribe it into text.</string>
  <key>NSAudioCaptureUsageDescription</key><string>${DISPLAY_NAME} captures audio from other Mac apps during a meeting for transcription.</string>
  <key>NSScreenCaptureUsageDescription</key><string>${DISPLAY_NAME} uses Screen and System Audio Recording as a fallback to capture meeting audio for transcription.</string>
  <key>SUFeedURL</key><string>${SPARKLE_FEED_URL}</string>
  <key>SUEnableAutomaticChecks</key><true/>
</dict></plist>
PLIST

# SUPublicEDKey is emitted only once a key exists — until then Sparkle has nothing to verify
# signatures against and rejects any update as unsigned (fail closed).
[[ -n "$SPARKLE_PUBLIC_ED_KEY" ]] && /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string ${SPARKLE_PUBLIC_ED_KEY}" "${OUT}/Contents/Info.plist"

cp assets/AppIcon.icns assets/Assets.car "${OUT}/Contents/Resources/"

# The localized display name Finder/Dock/Spotlight actually show (see CFBundleDisplayName above).
mkdir -p "${OUT}/Contents/Resources/en.lproj"
cat > "${OUT}/Contents/Resources/en.lproj/InfoPlist.strings" <<STRINGS
CFBundleDisplayName = "${DISPLAY_NAME}";
CFBundleName = "${DISPLAY_NAME}";
STRINGS

# ── Code signing ────────────────────────────────────────────────────────────────
echo "==> codesign"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "    ad-hoc sign (personal use; set SIGN_IDENTITY in .env for stable TCC grants)"
  # No hardened runtime and no --timestamp: timestamps need a real cert, and hardened
  # runtime + an ad-hoc identity makes dyld abort loading the embedded ad-hoc-resigned
  # Sparkle framework (library validation rejects it — no Team ID to match against).
elif identities="$(security find-identity -p codesigning -v 2>/dev/null)" &&
     grep -F -- "$SIGN_IDENTITY" <<<"$identities" >/dev/null; then
  echo "    signing with: $SIGN_IDENTITY"
else
  echo "    WARNING: '$SIGN_IDENTITY' not found in Keychain — falling back to ad-hoc sign"
  SIGN_IDENTITY="-"
fi

# Sign inside-out: Sparkle's helpers first, the framework bundles, then the app itself last.
# No --deep anywhere, and no entitlements on Sparkle's helpers — only the app executable
# and the app bundle need them.
SPARKLE_FW="${OUT}/Contents/Frameworks/Sparkle.framework"
sign() {
  if [[ "$SIGN_IDENTITY" != "-" ]]; then
    set -- --options runtime --timestamp "$@"
  fi
  codesign --force --sign "$SIGN_IDENTITY" "$@"
}
sign "${SPARKLE_FW}/Versions/B/Autoupdate"
sign "${SPARKLE_FW}/Versions/B/Updater.app"
sign "${SPARKLE_FW}"
sign "${OUT}/Contents/Frameworks/llama.framework"
sign --entitlements entitlements.plist "${OUT}/Contents/MacOS/${EXECUTABLE}"
sign --entitlements entitlements.plist "$OUT"

# Notarization happens in scripts/make-dmg.sh — notarytool takes a dmg/zip/pkg, not a bare .app.

echo "==> done: $OUT (version $VERSION, build $BUILD)"
