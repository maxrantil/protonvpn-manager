#!/bin/bash
# ABOUTME: Tests for the pacman package's own files (#167, PDR-AUR-PACKAGE §5): PKGBUILD, .SRCINFO, scriptlet, pacman hook, dependencies and scripts/update-pkgbuild.sh
# ABOUTME: Runs without makepkg and pacman; scripts/test-package.sh and scripts/test-package-install.sh use the real ones in CI

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
AUR="$PROJECT_ROOT/packaging/aur"
TABLE="$PROJECT_ROOT/packaging/dependencies"
HOOK="$PROJECT_ROOT/packaging/protonvpn-manager-remove.hook"

TESTS_RUN=0
TESTS_FAILED=0
FAILED_TESTS=()

# check <name> <detail> <command...>: passes when the command succeeds
check() {
    local name=$1 detail=$2
    shift 2
    TESTS_RUN=$((TESTS_RUN + 1))
    if "$@"; then
        echo "  ✓ $name"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        FAILED_TESTS+=("$name")
        echo "  ✗ $name"
        [[ -n $detail ]] && echo "    ${detail//$'\n'/$'\n'    }"
    fi
}
has() { [[ $1 == *"$2"* ]]; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export LC_ALL=C
entries() { grep -vE '^[[:space:]]*(#|$)' "$TABLE" 2> /dev/null; }
# pkgbuild <array>: its elements, one per line
pkgbuild() { bash -c 'source "$1"; declare -n list=$2; printf "%s\n" "${list[@]}"' _ "$AUR/PKGBUILD" "$1" 2> /dev/null; }

echo "Dependencies"
bad=$(entries | awk 'NF != 3 || $3 !~ /^(required|optional)$/')
check "every entry has a program, a package and required or optional" "$bad" test -z "$bad" -a -n "$(entries)"
for need in "required depends" "optional optdepends"; do
    read -r word list <<< "$need"
    want=$(entries | awk -v n="$word" '$3 == n {print $2}' | sort -u)
    have=$(pkgbuild "$list" | sed 's/:.*//' | sort -u)
    check "the PKGBUILD's $list are the table's $word packages" "$(diff <(echo "$want") <(echo "$have"))" test "$want" = "$have"
done
bad=$(pkgbuild optdepends | grep -v ': .')
check "every optional one says what it is for" "$bad" test -z "$bad"
code=("$PROJECT_ROOT"/src/* "$PROJECT_ROOT"/etc/*/*/* "$PROJECT_ROOT/packaging/package-steps")
# used <program>: files that name it as a word outside a comment
used() { grep -hvE '^[[:space:]]*#' "${code[@]}" | grep -cE "(^|[^A-Za-z0-9_./-])$1([^A-Za-z0-9_.=-]|\$)"; }
bad=$(entries | while read -r program _; do (($(used "$program") > 0)) || echo "$program"; done)
check "every program in the table is used" "$bad" test -z "$bad"
# Programs that aren't in one of the packages above. Not sv, systemctl and
# service: vpn-manager runs the one the system has
bad=$(for program in host dig nslookup drill nc ncat ss lsof fuser killall jq perl python python3 ruby wget dialog fzf whiptail zenity tput column socat ethtool iw iwctl rfkill nft ufw dbus-send gdbus busctl journalctl; do
    grep -HnE "(^|[|;&(]|\\\$\(|then|do|if|!|sudo|timeout [^ ]+|command)[[:space:]]*$program( |\$)" "${code[@]}" | grep -vE ':[0-9]+:[[:space:]]*#|echo |printf |log_' | cut -c1-120
done)
check "no other program is called" "$bad" test -z "$bad"
bad=$(entries | while read -r program package _; do
    [[ $package != "$program" && $package != resolvconf ]] || continue
    have=$(bash -c 'source "$1" 2> /dev/null; package_for_program "$2"' _ "$PROJECT_ROOT/src/vpn-utils" "$program")
    [[ $have == "$package" ]] || echo "$program: $have, not $package"
done)
check "the messages' package names are the table's" "$bad" test -z "$bad"
mkdir "$WORK/bin"
for f in dirname basename awk sort tr cat grep sed realpath; do ln -s "$(command -v "$f")" "$WORK/bin/"; done
printf '#!/bin/bash\nexit 1\n' > "$WORK/bin/pacman"
chmod +x "$WORK/bin/pacman"
out=$(cd "$PROJECT_ROOT" && env -i PATH="$WORK/bin" HOME="$WORK" "$BASH" ./install.sh 2>&1)
check "install.sh names packages, not programs" "$out" grep -q "sudo pacman -S curl iproute2 openvpn util-linux" <<< "$out"

echo "The PKGBUILD and what goes with it"
srcinfo=$(sed -n 's/^\t*//p' "$AUR/.SRCINFO" 2> /dev/null)
bad=$(
    for list in depends optdepends sha256sums; do
        while IFS= read -r value; do grep -qxF "$list = $value" <<< "$srcinfo" || echo "$list = $value"; done < <(pkgbuild "$list")
        [[ $(pkgbuild "$list" | wc -l) == "$(grep -c "^$list = " <<< "$srcinfo")" ]] || echo "$list: another number of entries"
    done
    for name in pkgver pkgrel install url; do
        grep -qxF "$name = $(pkgbuild "$name")" <<< "$srcinfo" || echo "$name"
    done
)
check ".SRCINFO says the same" "$bad" test -z "$bad" -a -n "$srcinfo"
check "the source is the release's archive" "$(pkgbuild source)" has "$(pkgbuild source)" \
    "https://github.com/maxrantil/protonvpn-manager/releases/download/v$(pkgbuild pkgver)/protonvpn-manager-$(pkgbuild pkgver).tar.gz"
check "only the test version goes without a checksum" "" bash -c '[[ $0 == 0.0.0 || $1 =~ ^[0-9a-f]{64}$ ]]' "$(pkgbuild pkgver)" "$(pkgbuild sha256sums)"
script="$AUR/$(pkgbuild install)"
steps="$WORK/steps"
printf '#!/bin/bash\necho "$*" >> "%s/called"\nexit 3\n' "$WORK" > "$steps"
chmod +x "$steps"
sed "s#/usr/lib/protonvpn-manager/package-steps#$steps#g" "$script" > "$WORK/script" 2> /dev/null
for f in post_install pre_upgrade post_upgrade pre_remove; do
    : > "$WORK/called"
    bash -c 'source "$1"; "$2" 2 1' _ "$WORK/script" "$f" > /dev/null 2>&1
    rc=$?
    check "$f runs its step, and never fails pacman" "rc=$rc $(cat "$WORK/called")" test "$rc" -eq 0 -a "$(cat "$WORK/called")" = "${f/_/-}"
done
rm "$steps"
check "an update from a version without the script goes on" "" bash -c 'source "$1"; pre_upgrade 2 1' _ "$WORK/script"
want='Operation = Remove|Type = Package|Target = protonvpn-manager|When = PreTransaction|Exec = /usr/lib/protonvpn-manager/package-steps check-removal|AbortOnFail'
bad=$(tr '|' '\n' <<< "$want" | while IFS= read -r line; do grep -qxF "$line" "$HOOK" 2> /dev/null || echo "$line"; done)
check "the pacman hook stops the removal when the check says no" "$bad" test -z "$bad"
check "the hook is installed where pacman looks" "" grep -qE '^file +packaging/protonvpn-manager-remove.hook +644 +- +/usr/share/libalpm/hooks/protonvpn-manager-remove.hook +always$' "$PROJECT_ROOT/packaging/files"

echo "scripts/update-pkgbuild.sh"
REPO="$WORK/repo"
mkdir "$REPO"
# The checkout's files, committed or not, as a repository of its own
(cd "$PROJECT_ROOT" && git -c safe.directory="*" ls-files -z -- src etc packaging scripts docs install.sh uninstall.sh '*.md' LICENSE | tar --null -T - -c) | tar -x -C "$REPO"
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.org GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.org
(cd "$REPO" && git init -q -b master && git add -A -f && git commit -q -m one && git tag v9.8.7) > /dev/null 2>&1
"$REPO/scripts/build-archive.sh" 9.8.7 "$WORK/release" > /dev/null 2>&1
echo later > "$REPO/later" && (cd "$REPO" && git add later && git commit -q -m two)
printf '#!/bin/bash\n[[ $1 == --printsrcinfo ]] && sed -n "s/^pkgver=/pkgver = /p" PKGBUILD\n' > "$WORK/bin/makepkg"
chmod +x "$WORK/bin/makepkg"
update() { (cd "$REPO" && PATH="$WORK/bin:/usr/bin:/bin" ./scripts/update-pkgbuild.sh "$@" 2>&1); }
unchanged() { [[ -z $(git -C "$REPO" status --porcelain) ]]; }
archive="$WORK/release/protonvpn-manager-9.8.7.tar.gz"
cp "$archive" "$WORK/changed.tar.gz"
mkdir "$WORK/x" && tar -xzf "$archive" -C "$WORK/x" && echo "echo more" >> "$WORK/x/protonvpn-manager-9.8.7/src/vpn"
tar -C "$WORK/x" -czf "$WORK/changed.tar.gz" protonvpn-manager-9.8.7
while IFS='|' read -r name version file text; do
    out=$(update "$version" "$file")
    rc=$?
    check "refused, with nothing changed: $name" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *"$2"* && -z $3 ]]' "$rc" "$out" "$text" "$(git -C "$REPO" status --porcelain)"
done << F
a prerelease|9.8.7-rc.1|$archive|X.Y.Z
a version without a tag|9.9.9|$archive|v9.9.9
an archive that isn't what the tag gives|9.8.7|$WORK/changed.tar.gz|not what
F
out=$(update 9.8.7 "$archive")
rc=$?
sum=$(sha256sum < "$archive")
check "the version, release number and checksum are set" "rc=$rc $out" bash -c 'grep -qx "pkgver=9.8.7" "$0" && grep -qx "pkgrel=1" "$0" && grep -qx "sha256sums=(.$1.)" "$0"' "$REPO/packaging/aur/PKGBUILD" "${sum%% *}"
check ".SRCINFO is written anew" "" grep -qx "pkgver = 9.8.7" "$REPO/packaging/aur/.SRCINFO"
check "nothing else is changed" "$(git -C "$REPO" status --porcelain)" test "$(git -C "$REPO" status --porcelain | sort | tr -d '\n')" = " M packaging/aur/.SRCINFO M packaging/aur/PKGBUILD"

echo ""
echo "Results: $((TESTS_RUN - TESTS_FAILED))/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  - %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
