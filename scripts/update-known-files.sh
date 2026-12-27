#!/bin/bash
# ABOUTME: Lists every version of the hooks, the DNS settings and the commands' headers in the git history, so the package can recognise old copies
# ABOUTME: Adds to packaging/known-files.sha256 and packaging/known-headers; with --check it changes nothing and fails when one is missing

set -euo pipefail
export LC_ALL=C

root=$(unset CDPATH && cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
check=0
case "$#:${1:-}" in
    0:) ;;
    1:--check) check=1 ;;
    *)
        echo "Usage: $0 [--check]" >&2
        exit 1
        ;;
esac
if [[ $(git rev-parse --is-shallow-repository) == true ]]; then
    echo "Error: this needs the full git history" >&2
    exit 1
fi
# shellcheck source=packaging/file-list.sh
source packaging/file-list.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Each version of a file, the one in the checkout included, as $work/version.
# Args: $1 = path, $2... = what to run for it
each_version() {
    local path=$1 commit
    shift
    for commit in $(git rev-list HEAD -- "$path"); do
        git show "$commit:$path" > "$work/version" 2> /dev/null || continue
        "$@"
    done
    if [[ -f $path ]]; then
        cp "$path" "$work/version"
        "$@"
    fi
}
# As in the repository, and as in the package. Args: $1 = file name
add_sums() {
    local sum
    sum=$(sha256sum < "$work/version")
    echo "${sum%% *}  $1"
    package_paths "$work/version"
    sum=$(sha256sum < "$work/version")
    echo "${sum%% *}  $1"
}
add_header() {
    local header
    header=$(sed -n '1,4{/^# ABOUTME: /{p;q}}' "$work/version")
    [[ -z $header ]] || echo "$1|$header"
}

for path in etc/*/*/*; do
    each_version "$path" add_sums "${path##*/}"
done | sort -u > "$work/known-files.sha256"
# The last one was a command of an older installer
for path in src/* src/fix-ovpn-configs; do
    each_version "$path" add_header "${path##*/}"
done | sort -u > "$work/known-headers"

rc=0
for list in known-files.sha256 known-headers; do
    # What is listed already stays: a version from a branch isn't in master's
    # history after a squash
    missing=$(comm -23 "$work/$list" <(sort -u "packaging/$list" 2> /dev/null))
    [[ -n $missing ]] || continue
    if ((check)); then
        echo "Not in packaging/$list (run $0):" >&2
        echo "$missing" >&2
        rc=1
    else
        sort -u "$work/$list" <(cat "packaging/$list" 2> /dev/null) > "$work/all"
        cp "$work/all" "packaging/$list"
        echo "Updated: packaging/$list"
    fi
done
exit "$rc"
