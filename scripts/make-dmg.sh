#!/usr/bin/env bash
# Builds the distributable drag-to-install DMG from build/Viky-voice.app.
# Plain hdiutil + Finder scripting — no third-party tooling. Run via `make dmg`
# (which builds the .app first). Signing identity and notarization profile come
# from .env (SIGN_IDENTITY / NOTARY_PROFILE), same as build.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

# shellcheck source=/dev/null
[ -f .env ] && source .env

APP="build/Viky-voice.app"
VOLUME_NAME="Viky Voice"
# Guard before the defaults read — a missing app must fail with the friendly message, not a
# cryptic defaults error.
[ -d "$APP" ] || { echo "error: ${APP} not found — run 'make app' first" >&2; exit 1; }
VERSION="$(defaults read "$(pwd)/${APP}/Contents/Info" CFBundleShortVersionString)"
DMG="build/Viky-voice-${VERSION}.dmg"
STAGING="build/dmg-staging"
RW_DMG="build/viky-voice-rw.dmg"
BACKGROUND="assets/dmg-background.png"  # optional; layout works without it

echo "==> stage ${VOLUME_NAME} ${VERSION}"
rm -rf "$STAGING" "$RW_DMG" "$DMG"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
if [ -f "$BACKGROUND" ]; then
  mkdir "$STAGING/.background"
  cp "$BACKGROUND" "$STAGING/.background/background.png"
fi
# Volume icon: reuse the app icon; SetFile flags the volume as having a custom icon (skipped
# gracefully where the Xcode tools' SetFile isn't installed).
if [ -f assets/AppIcon.icns ] && command -v SetFile >/dev/null; then
  cp assets/AppIcon.icns "$STAGING/.VolumeIcon.icns"
  VOLUME_ICON=1
fi

echo "==> create writable image"
# Size with headroom so the Finder metadata (.DS_Store) fits alongside the app.
SIZE_MB=$(( $(du -sm "$STAGING" | cut -f1) + 20 ))
hdiutil create -srcfolder "$STAGING" -volname "$VOLUME_NAME" -fs APFS \
  -format UDRW -size "${SIZE_MB}m" "$RW_DMG" -quiet

echo "==> mount + arrange Finder layout"
# A private mountpoint (not /Volumes/<name>): a stale mount from an aborted run — or the user's
# own mounted release DMG — can then never be rearranged or detached by mistake. Finder names a
# disk mounted at a custom mountpoint after the mountpoint's folder, not its volume label, so the
# script below addresses it by that path instead of by "${VOLUME_NAME}".
MOUNT_DIR="$(pwd)/build/dmg-mount"
rm -rf "$MOUNT_DIR" && mkdir -p "$MOUNT_DIR"
hdiutil attach "$RW_DMG" -mountpoint "$MOUNT_DIR" -noautoopen -quiet
[ "${VOLUME_ICON:-0}" = 1 ] && SetFile -a C "$MOUNT_DIR"

# Icon view, 600×400 window, 112pt icons: app on the left, Applications on the right,
# with the optional background carrying the drag arrow between them.
osascript <<APPLESCRIPT
tell application "Finder"
  tell disk (POSIX file "${MOUNT_DIR}" as alias)
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 140, 800, 540}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 112
    if exists file ".background:background.png" then
      set background picture of viewOptions to file ".background:background.png"
    end if
    set position of item "Viky-voice.app" of container window to {150, 190}
    set position of item "Applications" of container window to {450, 190}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT

sync
hdiutil detach "$MOUNT_DIR" -quiet

echo "==> compress + finalize"
hdiutil convert "$RW_DMG" -format ULFO -o "$DMG" -quiet
rm -rf "$RW_DMG" "$STAGING"

if [ -n "${SIGN_IDENTITY:-}" ] && [ "${SIGN_IDENTITY:-}" != "-" ]; then
  echo "==> sign DMG"
  codesign --force --sign "$SIGN_IDENTITY" "$DMG"
fi

if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "==> notarize DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler staple "$APP" || echo "    app staple skipped (ticket not yet propagated)"
else
  echo "    NOTARY_PROFILE not set in .env — skipping DMG notarization"
fi

echo "==> done: ${DMG}"
