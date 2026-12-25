#!/usr/bin/env bash
set -euo pipefail

SITE="site/web/dist"
BRANCH="gh-pages"

cd "$(dirname "$0")/.."

[ -f "$SITE/index.html" ] || { echo "error: $SITE/index.html is missing. Run make site first" >&2; exit 1; }

download="$(grep -o 'https://github.com/[^"]*\.dmg' "$SITE/index.html" | head -1 || true)"
if [ -z "$download" ] || ! curl -fsSIL -o /dev/null "$download"; then
  echo "error: the site's download link does not work yet: ${download:-no link found}. Run make release first" >&2
  exit 1
fi

parent=()
if git ls-remote --exit-code --heads origin "$BRANCH" >/dev/null; then
  git fetch -q origin "$BRANCH"
  parent=(-p "$(git rev-parse FETCH_HEAD)")
fi

index="$(mktemp -d)"
trap 'rm -rf "$index"' EXIT
export GIT_INDEX_FILE="$index/index"
git --work-tree="$SITE" add --all --force .
tree="$(git write-tree)"

if [ "${#parent[@]}" -gt 0 ] && [ "$tree" = "$(git rev-parse "${parent[1]}^{tree}")" ]; then
  echo "==> the site is already published"
  exit 0
fi
commit="$(git commit-tree "$tree" "${parent[@]+"${parent[@]}"}" -m "Publish the site from $(git rev-parse --short HEAD)")"
git push origin "$commit:refs/heads/$BRANCH"
echo "==> published to https://mikhaben.github.io/viky-voice/ (GitHub Pages can take a few minutes)"
