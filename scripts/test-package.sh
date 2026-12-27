#!/bin/bash
# ABOUTME: Builds the pacman package from the current commit and compares its files with packaging/files
# ABOUTME: Needs makepkg (Arch or Artix) and a normal user; builds in a temp folder, installs nothing, and keeps the packages only in a folder given to it

set -euo pipefail

root=$(unset CDPATH && cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export LC_ALL=C
# Never a real version: the archive is this commit's, not the release's
version=0.0.0
keep=${1:-}
if [[ -n $keep && ! -d $keep ]]; then
    echo "Usage: $0 [existing folder to keep the packages in]" >&2
    exit 1
fi

"$root/scripts/build-archive.sh" "$version" "$work"
cp "$root/packaging/aur/protonvpn-manager.install" "$work/"
sed -e "s/^pkgver=.*/pkgver=$version/" -e 's/^pkgrel=.*/pkgrel=1/' -e "s/^sha256sums=.*/sha256sums=('SKIP')/" \
    "$root/packaging/aur/PKGBUILD" > "$work/PKGBUILD"
# Built and kept in the temp folder, whatever the user's makepkg.conf says.
# Without its dependencies: only the installed package needs them
build() {
    (cd "$work" && env -u BUILDDIR -u SRCDEST PKGDEST="$work" BUILDDIR="$work/build" SRCDEST="$work" PKGEXT=.pkg.tar makepkg --nocolor --nodeps "$@")
}
build
package="$work/protonvpn-manager-$version-1-any.pkg.tar"

# shellcheck source=packaging/file-list.sh
source "$root/packaging/file-list.sh"
read_file_list "$root/packaging/files"
for i in "${!FILE_PACKAGE[@]}"; do
    [[ ${FILE_PACKAGE[i]} != - ]] || continue
    case "${FILE_TYPE[i]} ${FILE_MODE[i]}" in
        link*) mode=lrwxrwxrwx ;;
        *755) mode=-rwxr-xr-x ;;
        *) mode=-rw-r--r-- ;;
    esac
    target=""
    if [[ ${FILE_TYPE[i]} == link ]]; then
        target=" -> $(realpath -m --relative-to="$(dirname "${FILE_PACKAGE[i]}")" "${FILE_SOURCE[i]}")"
    fi
    echo "$mode root root ${FILE_PACKAGE[i]#/}$target"
done | sort > "$work/expected"
# Directories, and pacman's own files (.PKGINFO, .MTREE, .BUILDINFO, .INSTALL), left out
bsdtar -tvf "$package" | awk '$1 !~ /^d/ && $9 !~ /^\.(PKGINFO|MTREE|BUILDINFO|INSTALL)$/ {print $1, $3, $4, $9 ($10 == "->" ? " -> " $11 : "")}' | sort > "$work/actual"
if ! diff -u "$work/expected" "$work/actual"; then
    echo "Error: the package's files are not those of packaging/files" >&2
    exit 1
fi
bad=$(bsdtar -tvf "$package" | awk '$1 ~ /^d/ && ($1 != "drwxr-xr-x" || $3 != "root" || $4 != "root")')
if [[ -n $bad ]]; then
    echo "Error: directories root alone can't change are expected: $bad" >&2
    exit 1
fi
echo "The package has the $(wc -l < "$work/expected") files of packaging/files, owned by root"

if [[ -n $keep ]]; then
    # The same files as release 2, for an update
    sed -i 's/^pkgrel=.*/pkgrel=2/' "$work/PKGBUILD"
    build --force > /dev/null 2>&1
    cp "$work"/protonvpn-manager-"$version"-[12]-any.pkg.tar "$keep/"
fi
