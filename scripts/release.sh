#!/usr/bin/env bash
# Drives a full release: preflight -> DMG -> appcast -> GitHub Releases -> GitHub Pages.
set -euo pipefail

GENERATE_APPCAST=".build/artifacts/sparkle/Sparkle/bin/generate_appcast"
GENERATE_KEYS=".build/artifacts/sparkle/Sparkle/bin/generate_keys"
RELEASES_REPO="mikhaben/viky-voice-releases"
PRODUCTION_FEED_URL="https://mikhaben.github.io/viky-voice-releases/appcast.xml"
FEED_LIVE_TIMEOUT_SECONDS=900

# Reads an appcast XML document from stdin and prints the highest <sparkle:version>, or 0 if
# the feed has no items. Kept as a standalone function so it can be exercised without running
# the rest of the script: `bash -c 'source scripts/release.sh; max_sparkle_version <file'`.
max_sparkle_version() {
  local max
  # `|| true`: an itemless feed makes every grep in the pipe return "no match" (exit 1), which
  # pipefail would otherwise turn into a hard failure of this assignment under set -e.
  max="$(grep -o '<sparkle:version>[0-9]*</sparkle:version>' | grep -o '[0-9]*' | sort -n | tail -1 || true)"
  printf '%s' "${max:-0}"
}

publish_feed() {
  local published local_sha
  local_sha="$(git hash-object site/appcast.xml)"
  published="$(gh api "repos/$RELEASES_REPO/contents/appcast.xml" --jq .sha)"
  if [ "$published" = "$local_sha" ]; then
    echo "    feed is already in $RELEASES_REPO"
    return 0
  fi
  base64 -i site/appcast.xml |
    jq -Rs --arg sha "$published" \
      '{message: "chore: publish the update feed", sha: $sha, content: gsub("\n"; "")}' |
    gh api -X PUT "repos/$RELEASES_REPO/contents/appcast.xml" --input - --silent
}

wait_for_live_feed() {
  local deadline=$((SECONDS + FEED_LIVE_TIMEOUT_SECONDS))
  until curl -fsS "$PRODUCTION_FEED_URL" 2>/dev/null | cmp -s - site/appcast.xml; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "error: $PRODUCTION_FEED_URL still serves an older feed after ${FEED_LIVE_TIMEOUT_SECONDS}s. The feed is in $RELEASES_REPO; check its Pages deployment, then rerun make release" >&2
      return 1
    fi
    sleep 10
  done
}

FAILURES=()
fail() { FAILURES+=("$1"); }

# Every check below runs regardless of earlier failures — one run should surface everything
# that needs fixing instead of stopping at the first problem.
preflight() {
  local identities
  echo "==> preflight"

  if [ -n "$(git status --porcelain -- . ':!site/appcast.xml')" ]; then
    fail "tree is dirty (outside site/appcast.xml) — commit or stash: git status --porcelain -- . ':!site/appcast.xml'"
  fi

  # .env is sourced before the feed-URL guard (not at the identity check below) so an override
  # smuggled in via .env is visible to it too; build.sh sources .env itself either way.
  # shellcheck source=/dev/null
  [ -f .env ] && source .env
  if [ -n "${SPARKLE_FEED_URL:-}" ]; then
    fail "SPARKLE_FEED_URL is set (environment or .env) — remove it before releasing (a stray override must never bake a localhost feed into a release)"
  fi

  if ! gh auth status >/dev/null 2>&1; then
    fail "gh is not authenticated — run: gh auth login"
  fi

  if repo_json="$(gh repo view "$RELEASES_REPO" --json visibility,defaultBranchRef 2>/dev/null)"; then
    visibility="$(printf '%s' "$repo_json" | jq -r '.visibility')"
    default_branch="$(printf '%s' "$repo_json" | jq -r '.defaultBranchRef.name // empty')"
    if [ "$visibility" != "PUBLIC" ] || [ -z "$default_branch" ]; then
      fail "$RELEASES_REPO exists but isn't a public repo with a commit — recreate it: gh repo create $RELEASES_REPO --public --add-readme"
    fi
  else
    fail "$RELEASES_REPO not found — create it: gh repo create $RELEASES_REPO --public --add-readme"
  fi

  if [ ! -f .env ]; then
    fail ".env not found — create it (see .env.example) with SIGN_IDENTITY set to a Developer ID Application identity"
  elif [[ "${SIGN_IDENTITY:-}" != *"Developer ID Application"* ]]; then
    fail "SIGN_IDENTITY in .env ('${SIGN_IDENTITY:-<unset>}') is not a Developer ID Application identity — an Apple Development identity builds but can't notarize; create a Developer ID Application certificate and put its identity in .env"
  elif ! identities="$(security find-identity -p codesigning -v)" ||
       ! grep -F -- "$SIGN_IDENTITY" <<<"$identities" >/dev/null; then
    fail "SIGN_IDENTITY '$SIGN_IDENTITY' not found by: security find-identity -p codesigning -v"
  fi

  if [ -z "${NOTARY_PROFILE:-}" ]; then
    fail "NOTARY_PROFILE not set in .env — run: xcrun notarytool store-credentials"
  elif ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    fail "xcrun notarytool history --keychain-profile '$NOTARY_PROFILE' failed — run: xcrun notarytool store-credentials"
  fi

  app_key="$(sed -n 's/^SPARKLE_PUBLIC_ED_KEY="\([^"]*\)".*/\1/p' build.sh)"
  if ! keychain_key="$("$GENERATE_KEYS" -p 2>/dev/null)"; then
    fail "$GENERATE_KEYS -p failed — the update signing key is not in this Keychain; import the backup: $GENERATE_KEYS -f <file>"
  elif [ "$keychain_key" != "$app_key" ]; then
    fail "the update signing key in this Keychain ($keychain_key) is not the one build.sh puts in the app ($app_key) — installed apps would reject the update; import the matching backup: $GENERATE_KEYS -f <file>"
  fi

  mkdir -p releases
  if [ ! -f "releases/Viky-voice-${VERSION}.html" ]; then
    fail "release notes file missing — write releases/Viky-voice-${VERSION}.html"
  fi

  if live_feed="$(curl -fsS "$PRODUCTION_FEED_URL" 2>/dev/null)"; then
    live_max="$(printf '%s' "$live_feed" | max_sparkle_version)"
    build="$(scripts/build-number.sh)"
    if [ "$build" -lt "$live_max" ]; then
      fail "build number regression: scripts/build-number.sh ($build) is below the live feed's max sparkle:version ($live_max) — CFBundleVersion follows the commit count, so this means history was rewritten or VERSION/commits weren't advanced since the last release"
    elif [ "$build" -eq "$live_max" ]; then
      # Equal is legal in exactly one case: a re-run that already deployed this build's feed
      # but died before the release commit. The local appcast then carries the same max.
      local_max="$(max_sparkle_version < site/appcast.xml)"
      if [ "$local_max" -eq "$build" ]; then
        echo "    note: live feed already carries build $build and the local appcast matches — resuming an interrupted release"
      else
        fail "build number regression: scripts/build-number.sh ($build) equals the live feed's max sparkle:version but the local site/appcast.xml doesn't carry it — commit a change (or restore the rewritten history) so the build number advances"
      fi
    fi
  else
    fail "curl -fsS $PRODUCTION_FEED_URL failed — check network connectivity and that GitHub Pages is on for $RELEASES_REPO"
  fi

  if [ "${#FAILURES[@]}" -gt 0 ]; then
    echo "==> preflight: ${#FAILURES[@]} check(s) failed" >&2
    for f in "${FAILURES[@]}"; do
      echo "  - $f" >&2
    done
    exit 1
  fi
  echo "==> preflight: all checks passed"
}

main() {
  cd "$(dirname "$0")/.."
  VERSION="$(cat VERSION)"

  preflight

  # Defensive: preflight already fails on a set SPARKLE_FEED_URL, but the build stage
  # must never inherit it even from a shell that skipped preflight.
  unset SPARKLE_FEED_URL

  echo "==> build dmg"
  make dmg
  cp "build/Viky-voice-${VERSION}.dmg" releases/

  actual_feed_url="$(defaults read "$(pwd)/build/Viky-voice.app/Contents/Info" SUFeedURL)"
  if [ "$actual_feed_url" != "$PRODUCTION_FEED_URL" ]; then
    echo "error: built app's SUFeedURL ('$actual_feed_url') is not the production feed ('$PRODUCTION_FEED_URL')" >&2
    exit 1
  fi

  echo "==> generate appcast"
  "$GENERATE_APPCAST" releases/ -o site/appcast.xml \
    --download-url-prefix "https://github.com/${RELEASES_REPO}/releases/download/updates/" \
    --embed-release-notes \
    --maximum-versions 5 \
    --maximum-deltas 2 \
    --full-release-notes-url "https://github.com/${RELEASES_REPO}/releases"
  xmllint --noout site/appcast.xml
  # Fail closed if any enclosure is unsigned: clients bake SUPublicEDKey in and silently reject
  # unsigned updates, so an unsigned feed would publish as a no-op "success". A denied Keychain
  # ACL prompt produces exactly this — generate_appcast warns but still exits 0.
  enclosures="$(grep -c '<enclosure ' site/appcast.xml || true)"
  signatures="$(grep -c 'sparkle:edSignature=' site/appcast.xml || true)"
  if [ "$enclosures" -eq 0 ] || [ "$enclosures" -ne "$signatures" ]; then
    echo "error: appcast has $enclosures enclosure(s) but $signatures EdDSA signature(s) — signing failed (Keychain ACL denied?); run from an interactive Terminal and click 'Always Allow' on the keychain prompt" >&2
    exit 1
  fi

  echo "==> upload rolling updates release"
  if ! gh release view updates --repo "$RELEASES_REPO" >/dev/null 2>&1; then
    gh release create updates --repo "$RELEASES_REPO" \
      --title "Viky Voice updates" \
      --notes "Update-feed assets consumed by the in-app updater. Install the latest version from the release tagged with its version number."
  fi
  gh release upload updates --repo "$RELEASES_REPO" --clobber "releases/Viky-voice-${VERSION}.dmg"
  cp "build/Viky-voice-${VERSION}.dmg" build/Viky-voice.dmg
  gh release upload updates --repo "$RELEASES_REPO" --clobber build/Viky-voice.dmg
  shopt -s nullglob
  deltas=(releases/*.delta)
  shopt -u nullglob
  if [ "${#deltas[@]}" -gt 0 ]; then
    gh release upload updates --repo "$RELEASES_REPO" --clobber "${deltas[@]}"
  fi

  echo "==> upload human-facing release"
  if gh release view "v${VERSION}" --repo "$RELEASES_REPO" >/dev/null 2>&1; then
    gh release upload "v${VERSION}" --repo "$RELEASES_REPO" --clobber "releases/Viky-voice-${VERSION}.dmg"
  else
    gh release create "v${VERSION}" --repo "$RELEASES_REPO" \
      --title "Viky Voice ${VERSION}" \
      --notes-file "releases/Viky-voice-${VERSION}.html" \
      "releases/Viky-voice-${VERSION}.dmg"
  fi

  echo "==> publish the feed"
  publish_feed
  wait_for_live_feed

  echo "==> commit appcast + tag"
  git diff --quiet -- site/appcast.xml || { git add site/appcast.xml && git commit -m "release: v${VERSION}"; }
  git rev-parse -q --verify "refs/tags/v${VERSION}" >/dev/null || git tag "v${VERSION}"

  echo "==> done: v${VERSION}"
}

# Guarded so the functions above (notably max_sparkle_version) can be sourced and unit-tested
# without running the release itself.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
