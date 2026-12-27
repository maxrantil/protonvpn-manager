#!/bin/bash
# ABOUTME: Sets the version and checksum of packaging/aur/PKGBUILD to a published release and writes .SRCINFO
# ABOUTME: Only for a tagged X.Y.Z whose archive has the same content as one built here from the tag; publishes nothing

set -euo pipefail

usage() {
    echo "Usage: $0 <version> <the release's archive, downloaded>"
    echo "Example: $0 1.2.3 ~/Downloads/protonvpn-manager-1.2.3.tar.gz"
}

if [[ $# -ne 2 ]]; then
    usage >&2
    exit 1
fi
version=$1
archive=$2
# pacman allows no hyphen in a version, and prereleases aren't for the AUR
if ! [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Error: invalid version: $version (expected X.Y.Z)" >&2
    exit 1
fi
if [[ ! -f $archive ]]; then
    echo "Error: no such file: $archive" >&2
    exit 1
fi

root=$(unset CDPATH && cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if ! git -C "$root" rev-parse -q --verify "refs/tags/v$version^{commit}" > /dev/null; then
    echo "Error: there is no tag v$version here" >&2
    exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export LC_ALL=C

git clone -q --shared --branch "v$version" -c advice.detachedHead=false "$root" "$work/tag"
"$work/tag/scripts/build-archive.sh" "$version" "$work/built" > /dev/null
# The unpacked data: another version of gzip may compress it differently
if ! cmp -s <(zcat < "$archive") <(zcat < "$work/built/protonvpn-manager-$version.tar.gz"); then
    echo "Error: $archive is not what the tag v$version gives. Don't publish it" >&2
    exit 1
fi

sum=$(sha256sum < "$archive")
mkdir "$work/aur"
cp "$root/packaging/aur/protonvpn-manager.install" "$work/aur/"
sed -e "s/^pkgver=.*/pkgver=$version/" -e 's/^pkgrel=.*/pkgrel=1/' \
    -e "s/^sha256sums=.*/sha256sums=('${sum%% *}')/" "$root/packaging/aur/PKGBUILD" > "$work/aur/PKGBUILD"
(cd "$work/aur" && makepkg --printsrcinfo > .SRCINFO)
# Both or neither: nothing is written before this line
cat "$work/aur/PKGBUILD" > "$root/packaging/aur/PKGBUILD"
cat "$work/aur/.SRCINFO" > "$root/packaging/aur/.SRCINFO"
echo "packaging/aur is set to $version. Review it with: git diff packaging/aur"
