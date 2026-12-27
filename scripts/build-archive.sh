#!/bin/bash
# ABOUTME: Builds the release archive and its checksum from the current commit, with the version written into a copy
# ABOUTME: Two builds of one commit give the same bytes; used by release.yml, test-release-workflow.sh and the tests

set -euo pipefail

usage() {
    echo "Usage: $0 <version> <output directory>"
    echo "Example: $0 1.2.3 release"
}

if [[ $# -ne 2 || -z $2 ]]; then
    usage >&2
    exit 1
fi
version=$1
if ! [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.]+)?$ ]]; then
    echo "Error: invalid version: $version (expected X.Y.Z or X.Y.Z-prerelease)" >&2
    exit 1
fi

# What the archive holds. packaging/ is there once it exists; the documents
# are the ones the README sends users to
REQUIRED=(
    src etc install.sh uninstall.sh
    README.md LICENSE SECURITY.md CHANGELOG.md
    docs/MACHINE-VALIDATION.md docs/TROUBLESHOOTING-KILL-SWITCH.md docs/USER_GUIDE.md
)
OPTIONAL=(packaging)

# cd would print the directory, or go to another one
unset CDPATH
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
name="protonvpn-manager-$version"
umask 022
export LC_ALL=C
# These would change what tar and gzip do
unset TAR_OPTIONS GZIP

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

paths=("${REQUIRED[@]}" CONTRIBUTING.md)
for path in "${OPTIONAL[@]}"; do
    if git -C "$root" cat-file -e "HEAD:$path" 2> /dev/null; then
        paths+=("$path")
    fi
done
if [[ -n $(git -C "$root" status --porcelain --untracked-files=no) ]]; then
    echo "Warning: changes that are not committed are not in this archive" >&2
fi
# A link could point anywhere on the machine that unpacks it
if links=$(git -C "$root" ls-tree -r HEAD -- "${paths[@]}" | grep -v '^100'); then
    echo "Error: not a plain file: $links" >&2
    exit 1
fi

# From the commit, never from the checkout's files, and without the builder's
# own git settings. A missing path fails here. The modes become 755 and 644
mkdir -p "$stage/$name" "$stage/tools"
git -C "$root" -c tar.umask=022 -c core.autocrlf=false -c core.eol=lf -c core.attributesFile=/dev/null \
    archive HEAD -- "${paths[@]}" | tar -x --no-same-permissions -C "$stage/$name"
mv "$stage/$name/CONTRIBUTING.md" "$stage/$name/docs/"
git -C "$root" cat-file blob HEAD:scripts/inject-version.sh > "$stage/tools/inject-version.sh"
(cd "$stage/$name" && bash "$stage/tools/inject-version.sh" "$version" > /dev/null)

mkdir -p "$2"
outdir=$(cd "$2" && pwd)
for file in "$name.tar.gz" "$name.tar.gz.sha256"; do
    if [[ -e $outdir/$file ]]; then
        echo "Error: $outdir/$file already exists; it is not replaced" >&2
        exit 1
    fi
done

# The same bytes every time: sorted names, the commit's time, owner root, and
# no name or time in the gzip header
epoch=$(git -C "$root" log -1 --format=%ct)
tar -C "$stage" --sort=name --format=gnu --mtime="@$epoch" --owner=0 --group=0 --numeric-owner \
    -cf "$stage/$name.tar" "$name"
gzip -n -9 "$stage/$name.tar"
(cd "$stage" && sha256sum "$name.tar.gz" > "$name.tar.gz.sha256")
install -m 644 "$stage/$name.tar.gz" "$stage/$name.tar.gz.sha256" "$outdir/"
echo "$outdir/$name.tar.gz"
