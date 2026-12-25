#!/usr/bin/env bash
set -euo pipefail

SITE="site/web/dist"
BRANCH="gh-pages"

cd "$(dirname "$0")/.."

[ -f "$SITE/index.html" ] || { echo "error: $SITE/index.html is missing. Run make site first" >&2; exit 1; }

cp site/appcast.xml "$SITE/"
downloads="$(grep -Eho 'https://github.com/[^"]*\.(dmg|delta)' "$SITE/index.html" "$SITE/appcast.xml" | sort -u || true)"
[ -n "$downloads" ] || { echo "error: $SITE/index.html has no download link" >&2; exit 1; }
while IFS= read -r download; do
  if ! curl -fsSIL -o /dev/null "$download"; then
    echo "error: a download in the site or the update feed does not work yet: $download. Run make release first" >&2
    exit 1
  fi
done <<<"$downloads"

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
