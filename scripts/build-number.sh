#!/usr/bin/env bash
set -euo pipefail

BUILDS_BEFORE_PUBLIC_HISTORY=914

cd "$(dirname "$0")/.."
if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
  echo "error: this is a shallow clone, so its commit count gives a wrong build number. Run: git fetch --unshallow" >&2
  exit 1
fi
echo $((BUILDS_BEFORE_PUBLIC_HISTORY + $(git rev-list --count HEAD)))
