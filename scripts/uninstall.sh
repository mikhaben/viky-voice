#!/usr/bin/env bash
# Removes Viky Voice and everything it wrote. Dragging the app to the Trash takes the bundle and
# nothing else — the models alone can be several gigabytes.
#
# Dry run by default: prints what would go and how big it is. Pass --yes to actually remove.
#
# Files go to the Trash by default so a misclick is recoverable; the space is only reclaimed once
# the Trash is emptied. Pass --purge to delete outright instead.
#
#   ./scripts/uninstall.sh                    # show what would be removed
#   ./scripts/uninstall.sh --yes              # move it all to the Trash
#   ./scripts/uninstall.sh --yes --purge      # delete permanently, reclaiming space now
#   ./scripts/uninstall.sh --yes --keep-app   # remove the data, leave the .app in place
#
# Keep this list in step with Sources/VikyVoice/Support/AppDataLocations.swift — the in-app
# "Remove all data" button and this script are meant to do the same thing.
set -euo pipefail

BUNDLE_ID="com.mikeben.vikyvoice"
APP="/Applications/Viky-voice.app"

APPLY=false
KEEP_APP=false
PURGE=false
for arg in "$@"; do
  case "$arg" in
    --yes|-y) APPLY=true ;;
    --keep-app) KEEP_APP=true ;;
    --purge) PURGE=true ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

# name|path pairs. Everything the app downloads lives under its own Application Support folder —
# see AppDataLocations.swift, which this list must stay in step with.
TARGETS=(
  "App data, models, history, voices|$HOME/Library/Application Support/$BUNDLE_ID"
  "Preferences|$HOME/Library/Preferences/$BUNDLE_ID.plist"
  "Saved application state|$HOME/Library/Saved Application State/$BUNDLE_ID.savedState"
  "Notification/launch caches|$HOME/Library/Caches/$BUNDLE_ID"
)
$KEEP_APP || TARGETS+=("Application|$APP")

echo "Viky Voice uninstall"
$APPLY || echo "(dry run — nothing will be removed; pass --yes to apply)"
echo

total=0
present=()
for entry in "${TARGETS[@]}"; do
  name="${entry%%|*}"
  path="${entry#*|}"
  if [ -e "$path" ]; then
    # `du -sk` so the arithmetic stays in shell-safe integers; -k is portable where -b is not.
    kb=$(du -sk "$path" 2>/dev/null | cut -f1 || echo 0)
    total=$((total + kb))
    printf '  %-42s %8s  %s\n' "$name" "$(echo "$kb" | awk '{printf "%.1f MB", $1/1024}')" "$path"
    present+=("$path")
  else
    printf '  %-42s %8s  %s\n' "$name" "--" "$path (absent)"
  fi
done
echo
printf '  %-42s %8s\n' "TOTAL" "$(echo "$total" | awk '{printf "%.1f MB", $1/1024}')"
echo

# Keychain: matched on the service (the bundle id), so this clears every provider key plus the MCP
# token without needing a list of accounts that drifts as providers are added.
echo "  Keychain items with service \"$BUNDLE_ID\" (API keys, MCP token) will be deleted."
echo "  The login item, if registered, will be unregistered."
echo

if ! $APPLY; then
  echo "Nothing removed. Re-run with --yes to apply."
  exit 0
fi

if pgrep -x VikyVoice >/dev/null; then
  echo "==> quitting VikyVoice"
  # Ask politely first so a dictation in flight is finished and flushed rather than lost.
  osascript -e 'quit app "Viky Voice"' 2>/dev/null || true
  for _ in $(seq 1 20); do pgrep -x VikyVoice >/dev/null || break; sleep 0.25; done
  pgrep -x VikyVoice >/dev/null && pkill -x VikyVoice || true
fi

echo "==> unregistering login item"
# No CLI for SMAppService; this is the legacy list it also lands in. Harmless when absent.
osascript -e 'tell application "System Events" to delete every login item whose name is "Viky Voice"' 2>/dev/null || true

echo "==> deleting keychain items"
# One call per item; SecItemDelete removes a single generic password per invocation.
while security delete-generic-password -s "$BUNDLE_ID" >/dev/null 2>&1; do :; done

if $PURGE; then
  echo "==> deleting files permanently"
  for path in "${present[@]}"; do
    rm -rf "$path"
    echo "    deleted $path"
  done
else
  echo "==> moving files to the Trash"
  for path in "${present[@]}"; do
    # Finder owns the Trash, and asking it to do the move is what makes the items restorable
    # ("Put Back") rather than just files sitting in ~/.Trash.
    if osascript -e "tell application \"Finder\" to delete POSIX file \"$path\"" >/dev/null 2>&1; then
      echo "    trashed $path"
    else
      echo "    could not trash $path — leaving it in place; re-run with --purge to delete it" >&2
    fi
  done
fi

echo "==> clearing the preferences cache"
# The plist is gone, but cfprefsd keeps its own copy and will write it back on quit.
defaults delete "$BUNDLE_ID" 2>/dev/null || true
killall cfprefsd 2>/dev/null || true

echo
echo "Done."
$PURGE || echo "Files are in the Trash — empty it to reclaim the space."
echo "Microphone and Accessibility grants are managed by macOS —"
echo "remove them in System Settings › Privacy & Security if you want them gone too."
