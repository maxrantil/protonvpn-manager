#!/bin/bash
# ABOUTME: Puts the files of the package layout into a directory, with the paths in them changed from install.sh's to the package's
# ABOUTME: Used by the PKGBUILD's package() and the tests; fails when anything still names /usr/local

set -euo pipefail

# The destination is never the running system
if [[ $# -ne 2 || -z $1 || -z $2 || $(realpath -m -- "$2") == / ]]; then
    echo "Usage: $0 <source directory> <destination directory, not />" >&2
    exit 1
fi
source_dir=$1
dest=$(realpath -m -- "$2")
umask 022
export LC_ALL=C

# shellcheck source=packaging/file-list.sh
source "$source_dir/packaging/file-list.sh"
read_file_list "$source_dir/packaging/files"

for i in "${!FILE_SOURCE[@]}"; do
    from=${FILE_SOURCE[i]}
    to=${FILE_PACKAGE[i]}
    [[ $to != - ]] || continue
    if [[ ${FILE_TYPE[i]} == link ]]; then
        mkdir -p "$dest${to%/*}"
        ln -sr "$dest$from" "$dest$to"
        continue
    fi
    if [[ ! -f $source_dir/$from || -L $source_dir/$from ]]; then
        echo "Error: missing, or not a plain file: $from" >&2
        exit 1
    fi
    install -D -m "${FILE_MODE[i]}" "$source_dir/$from" "$dest$to"
    # The entries of a PATH first: the package's directory doesn't belong there
    sed -i -E -e 's#/usr/local/sbin:/usr/local/bin:##g' \
        -e 's#/usr/local/(lib/protonvpn-manager|bin)([^A-Za-z0-9_.-]|$)#/usr/lib/protonvpn-manager\2#g' "$dest$to"
    if grep -Hn '/usr/local' "$dest$to" >&2; then
        echo "Error: $from still names /usr/local" >&2
        exit 1
    fi
done
