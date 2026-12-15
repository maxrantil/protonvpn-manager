#!/bin/bash
# ABOUTME: Tests for the profile quarantine list (src/vpn-quarantine, #297): names, the list file, the one selection filter
# ABOUTME: Pure file operations in a temporary state dir; nothing connects or touches the network

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
LIB="$PROJECT_ROOT/src/vpn-quarantine"

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
declare -a FAILED_TESTS=()

T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_BLUE='\033[1;34m'
T_NC='\033[0m'

# check <name> <detail> <command...>: passes when the command succeeds
check() {
    local name=$1 detail=$2
    shift 2
    TESTS_RUN=$((TESTS_RUN + 1))
    if "$@"; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        echo -e "  ${T_GREEN}✓${T_NC} $name"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        FAILED_TESTS+=("$name")
        echo -e "  ${T_RED}✗${T_NC} $name"
        [[ -n $detail ]] && echo -e "    $detail"
    fi
}

if [[ ! -f $LIB ]]; then
    check "the library exists at src/vpn-quarantine" "" false
    echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
    exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
STATE="$WORK/state/vpn"
QFILE="$STATE/quarantine"

# Run a snippet with the library sourced, under set -euo pipefail
q() {
    env -i PATH=/usr/bin:/bin HOME="$WORK/home" XDG_STATE_HOME="$WORK/state" LIB="$LIB" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$LIB"
        '"$1" 2>&1
}

reset() {
    rm -rf "$WORK/state"
    mkdir -p "$STATE"
    chmod 700 "$STATE"
}

echo -e "${T_BLUE}Names${T_NC}"
reset
check "the name is the basename without .ovpn" "" test "$(q 'quarantine_name /x/locations/se-66.protonvpn.udp.ovpn')" = se-66.protonvpn.udp
check "the name is the basename without .conf, lowercased" "" test "$(q 'quarantine_name /x/wg-SE-374.conf')" = wg-se-374
check "the list file is under XDG_STATE_HOME/vpn" "" test "$(q 'echo "$QUARANTINE_FILE"')" = "$QFILE"

echo -e "${T_BLUE}Adding and removing${T_NC}"
reset
q 'quarantine_add se-66.protonvpn.udp DK-1' > /dev/null
check "add writes the names, lowercased, mode 600" "$(cat "$QFILE" 2> /dev/null)" \
    bash -c '[[ $(cat "$0") == $'"'"'se-66.protonvpn.udp\ndk-1'"'"' && $(stat -c %a "$0") == 600 ]]' "$QFILE"
q 'quarantine_add dk-1' > /dev/null
check "adding a name twice keeps one entry" "" test "$(grep -c '^dk-1$' "$QFILE")" -eq 1
out=$(q 'rc=0; quarantine_add "bad name" || rc=$?; echo rc=$rc')
check "an invalid name is refused (rc 1) and nothing changes" "$out" \
    bash -c '[[ $0 == *rc=1* ]] && ! grep -q "bad" "$1"' "$out" "$QFILE"
out=$(q 'rc=0; quarantine_add "../x" || rc=$?; echo rc=$rc')
check "a name with a path is refused" "$out" bash -c '[[ $0 == *rc=1* ]]' "$out"
q 'quarantine_remove DK-1' > /dev/null
check "remove takes a name out (any case)" "$(cat "$QFILE")" test "$(cat "$QFILE")" = se-66.protonvpn.udp
q 'quarantine_add a-1 b-2' > /dev/null
q 'quarantine_remove --all' > /dev/null
check "remove --all empties the list" "" test ! -s "$QFILE"
check "no temp or lock leftovers but the lock file" "$(ls -a "$STATE")" \
    test -z "$(find "$STATE" -name 'quarantine.*' ! -name quarantine.lock)"

echo -e "${T_BLUE}Untrusted files${T_NC}"
reset
echo "kept" > "$WORK/target"
ln -s "$WORK/target" "$QFILE"
out=$(q 'rc=0; quarantine_add x-1 || rc=$?; echo rc=$rc')
check "a symlinked list is never written through" "$out" \
    bash -c '[[ $(cat "$0") == kept && $1 == *rc=1* ]]' "$WORK/target" "$out"
check "a symlinked list is not read" "" test -z "$(q 'quarantine_list')"
rm -f "$QFILE"
reset
chmod 777 "$STATE"
out=$(q 'rc=0; quarantine_add x-1 || rc=$?; echo rc=$rc')
check "a state dir others may write is refused" "$out" bash -c '[[ $0 == *rc=1* && ! -e $1 ]]' "$out" "$QFILE"
reset
printf 'good-1\n../etc/passwd\n\n$(id)\nGOOD-2\ngood-1\n' > "$QFILE"
chmod 600 "$QFILE"
check "the list keeps only valid names, lowercased, once" "$(q 'quarantine_list')" \
    test "$(q 'quarantine_list')" = $'good-1\ngood-2'

echo -e "${T_BLUE}The selection filter${T_NC}"
reset
printf 'se-66.protonvpn.udp\nwg-se-374\n' > "$QFILE"
chmod 600 "$QFILE"
paths=$'/l/se-66.protonvpn.udp.ovpn\n/l/se-67.protonvpn.udp.ovpn\n/l/WG-SE-374.conf\n/l/dk-1.ovpn'
out=$(q 'quarantine_filter' <<< "$paths")
check "the filter drops listed profiles (any case, .ovpn or .conf), keeps order" "$out" \
    test "$out" = $'/l/se-67.protonvpn.udp.ovpn\n/l/dk-1.ovpn'
listed=$(q 'quarantine_is_listed /l/se-66.protonvpn.udp.ovpn && echo y || true')
unlisted=$(q 'quarantine_is_listed /l/dk-1.ovpn && echo y || true')
check "quarantine_is_listed answers per path" "listed=$listed unlisted=$unlisted" \
    test "$listed" = y -a -z "$unlisted"
rm -f "$QFILE"
out=$(q 'quarantine_filter; echo rc=$?' <<< "$paths")
check "no list: everything passes, rc 0" "$out" test "$out" = "$paths"$'\nrc=0'
ln -s "$WORK/target" "$QFILE"
out=$(q 'quarantine_filter; echo rc=$?' <<< "$paths")
check "an untrusted list: no filtering, rc 0 (never breaks selection)" "$out" test "$out" = "$paths"$'\nrc=0'
rm -f "$QFILE"
out=$(q 'quarantine_filter; echo rc=$?' < /dev/null)
check "empty input: rc 0" "$out" test "$out" = rc=0

echo -e "${T_BLUE}Review follow-up${T_NC}"
reset
printf 'se-1\r\nDK-2\r\n' > "$QFILE"
chmod 600 "$QFILE"
check "CRLF lines are read (not dropped)" "$(q 'quarantine_list')" test "$(q 'quarantine_list')" = $'se-1\ndk-2'
q 'quarantine_add x-3' > /dev/null
check "a later add keeps the CRLF entries" "$(cat "$QFILE")" test "$(cat "$QFILE")" = $'se-1\ndk-2\nx-3'
check "the lock file is mode 600" "$(stat -c %a "$QFILE.lock" 2> /dev/null)" test "$(stat -c %a "$QFILE.lock")" = 600
check "a .conf profile matches its name" "" test "$(q 'quarantine_is_listed /l/se-1.conf && echo y || true')" = y
reset
for i in $(seq 1 8); do q "quarantine_add c-$i" > /dev/null & done
wait
check "eight concurrent adds: all eight kept (the lock)" "$(cat "$QFILE")" test "$(wc -l < "$QFILE")" -eq 8
chmod 000 "$QFILE"
out=$(q 'rc=0; quarantine_add z-9 || rc=$?; echo rc=$rc')
chmod 600 "$QFILE"
check "an unreadable list is not overwritten" "$out" \
    bash -c '[[ $0 == *rc=1* && $(wc -l < "$1") -eq 8 ]]' "$out" "$QFILE"
reset
printf 'p-2500\n' > "$QFILE"
chmod 600 "$QFILE"
seq 1 5000 | sed 's|^|/l/p-|; s|$|.ovpn|' > "$WORK/many"
start=$(date +%s%N)
out=$(q 'quarantine_filter' < "$WORK/many")
ms=$((($(date +%s%N) - start) / 1000000))
check "filtering 5000 profiles is quick (${ms} ms < 1500) and drops the one listed" "" \
    bash -c '[[ $0 -lt 1500 && $(wc -l <<< "$1") -eq 4999 && $1 != *p-2500.ovpn* ]]' "$ms" "$out"

echo -e "${T_BLUE}vpn profiles and vpn list${T_NC}"
LOC="$WORK/home/.config/vpn/locations"
mkdir -p "$LOC"
for n in se-66.protonvpn.udp.ovpn dk-1.ovpn; do printf 'client\nremote 203.0.113.7 1194\n' > "$LOC/$n"; done
sha_before=$(cd "$LOC" && find . -type f -exec sha256sum {} + | sort)
vpn_cmd() {
    env -i PATH=/usr/bin:/bin HOME="$WORK/home" XDG_STATE_HOME="$WORK/state" XDG_RUNTIME_DIR="$WORK/run" \
        LOCATIONS_DIR="$LOC" NO_COLOR=1 "$BASH" "$PROJECT_ROOT/src/vpn" "$@" 2>&1
}
reset
out=$(vpn_cmd profiles quarantine se-66.protonvpn.udp; echo "rc=$?")
check "vpn profiles quarantine <name>: added" "$out" bash -c '[[ $0 == *rc=0* ]] && grep -qx se-66.protonvpn.udp "$1"' "$out" "$QFILE"
out=$(vpn_cmd profiles quarantine no-such-1; echo "rc=$?")
check "vpn profiles quarantine <unknown>: refused, nothing added" "$out" \
    bash -c '[[ $0 == *rc=1* && $0 == *"no-such-1"* ]] && ! grep -q no-such "$1"' "$out" "$QFILE"
out=$(vpn_cmd profiles quarantined)
check "vpn profiles quarantined lists it" "$out" grep -q 'se-66.protonvpn.udp' <<< "$out"
out=$(vpn_cmd list)
check "vpn list marks it [quarantined]" "$out" grep -q 'se-66.protonvpn.udp .*\[quarantined\]' <<< "$out"
check "vpn list is sorted by name" "$out" bash -c '[[ $(grep -v "Available" <<< "$0" | sed "s/ \[quarantined\]//") == $(printf "dk-1\nse-66.protonvpn.udp") ]]' "$out"
check "vpn list leaves others unmarked" "$out" bash -c 'grep -qx "dk-1" <<< "$0"' "$out"
printf 'gone-1\n' >> "$QFILE"
out=$(vpn_cmd profiles quarantined)
check "an entry without a profile is shown as such" "$out" grep -q 'gone-1 (no such profile)' <<< "$out"
out=$(vpn_cmd profiles restore se-66.protonvpn.udp; echo "rc=$?")
check "vpn profiles restore <name>: removed" "$out" bash -c '[[ $0 == *rc=0* ]] && ! grep -q se-66 "$1"' "$out" "$QFILE"
out=$(vpn_cmd profiles restore --all; echo "rc=$?")
check "vpn profiles restore --all: empty" "$out" test ! -s "$QFILE"
out=$(vpn_cmd profiles bogus; echo "rc=$?")
check "vpn profiles <unknown subcommand>: usage, rc 1" "$out" bash -c '[[ $0 == *rc=1* && $0 == *Usage* ]]' "$out"
sha_after=$(cd "$LOC" && find . -type f -exec sha256sum {} + | sort)
check "the profile files are byte-identical afterwards" "" test "$sha_before" = "$sha_after"

echo -e "${T_BLUE}Every consumer of the profile cache filters, marks, or is a named exception${T_NC}"
consumers=$(awk '/^[a-z_]+\(\) \{$/ {fn=$1} /get_cached_profiles/ && !/^[[:space:]]*#/ && fn != "get_cached_profiles()" {print fn}' "$PROJECT_ROOT/src/vpn-connector" | sort -u | tr '\n' ' ')
allowed="detect_secure_core_raw() find_profiles_raw() get_available_countries() interactive_profile_selection() list_profiles() "
check "consumers: $consumers" "a new consumer must filter (via find_profiles_by_country / detect_secure_core_profiles), mark, or be listed here" \
    test "$consumers" = "$allowed"

echo
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
