#!/bin/bash
# ABOUTME: Prints the hand-written release notes of a version, docs/releases/vX.Y.Z.md, with a link to its changelog
# ABOUTME: Fails when they are missing or empty, or CHANGELOG.md has no dated heading for a stable version; used by release.yml and create-release.sh

set -euo pipefail

version=${1:-}
if ! [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.]+)?$ ]]; then
    echo "Error: invalid version: $version (expected X.Y.Z or X.Y.Z-prerelease)" >&2
    exit 1
fi

root=$(unset CDPATH && cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# A prerelease has the notes of the release it leads to
notes="docs/releases/v${version%%-*}.md"
if ! grep -q '[^[:space:]]' "$root/$notes" 2> /dev/null; then
    echo "Error: no release notes: write a short summary in $notes" >&2
    exit 1
fi
if [[ $version != *-* ]] && ! grep -qE "^## \[${version//./\\.}\] - [0-9]{4}-[0-9]{2}-[0-9]{2}\$" "$root/CHANGELOG.md"; then
    echo "Error: CHANGELOG.md has no heading '## [$version] - YYYY-MM-DD'" >&2
    exit 1
fi

cat "$root/$notes"
echo
echo "All changes: [CHANGELOG.md](https://github.com/maxrantil/protonvpn-manager/blob/v$version/CHANGELOG.md)"
