#!/bin/bash
# ABOUTME: Tests for the helpers root hooks and the kill switch share through vpn-utils (#307)
# ABOUTME: is_ipv4, path_private/is_root_private, run_dir_private, rate_exceeded/rate_record; no root needed

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
VPN_UTILS="$PROJECT_ROOT/src/vpn-utils"
KILL_SWITCH="$PROJECT_ROOT/src/vpn-kill-switch"
DNS_HOOK="$PROJECT_ROOT/etc/NetworkManager/dispatcher.d/40-vpn-dns-repair"

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
declare -a FAILED_TESTS=()

T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_BLUE='\033[1;34m'
T_NC='\033[0m'

test_pass() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_PASSED=$((TESTS_PASSED + 1))
    echo -e "  ${T_GREEN}✓${T_NC} $1"
}

test_fail() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_FAILED=$((TESTS_FAILED + 1))
    FAILED_TESTS+=("$1")
    echo -e "  ${T_RED}✗${T_NC} $1"
    [[ -n "${2:-}" ]] && echo -e "    $2"
}

# check <name> <detail> <command...>: passes when the command succeeds
check() {
    local name=$1 detail=$2
    shift 2
    if "$@"; then
        test_pass "$name"
    else
        test_fail "$name" "$detail"
    fi
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Run a snippet with vpn-utils sourced, under set -euo pipefail as the hooks
# run. FAKE_STAT (optional): "<uid> <mode>" reported by a fake stat.
# Prints the snippet's output; the exit status is the snippet's.
run_utils() {
    local path="/usr/bin:/bin"
    if [[ -n ${FAKE_STAT:-} ]]; then
        mkdir -p "$WORK/fakestat"
        printf '#!/bin/bash\necho "%s"\n' "$FAKE_STAT" > "$WORK/fakestat/stat"
        chmod +x "$WORK/fakestat/stat"
        path="$WORK/fakestat:$path"
    fi
    env -i PATH="$path" VPN_UTILS="$VPN_UTILS" WORK="$WORK" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$VPN_UTILS"
        '"$1"
}

# True when the snippet exits 0
ok() { run_utils "$1" > /dev/null 2>&1; }

echo -e "${T_BLUE}is_ipv4${T_NC}"
check "accepts a dotted quad" "" ok 'is_ipv4 91.90.123.50'
check "accepts leading zeros as base 10 (008 is 8)" "" ok 'is_ipv4 10.0.0.008'
check "rejects an octet over 255" "" eval '! ok "is_ipv4 1.2.3.256"'
check "rejects a hostname" "" eval '! ok "is_ipv4 node.example.com"'
check "rejects three octets" "" eval '! ok "is_ipv4 1.2.3"'
check "rejects trailing text" "" eval '! ok "is_ipv4 \"1.2.3.4;id\""'
check "rejects an empty value" "" eval '! ok "is_ipv4 \"\""'

echo -e "${T_BLUE}path_private / is_root_private${T_NC}"
check "a root-owned 755 directory is private under mask 022" "" ok 'path_private / 022'
check "is_root_private is path_private with mask 022" "" ok 'is_root_private /'
FAKE_STAT="0 755" check "mode 755 fails mask 077" "" eval '! ok "path_private / 077"'
FAKE_STAT="0 600" check "mode 600 passes mask 077" "" ok 'path_private / 077'
FAKE_STAT="0 640" check "mode 640 fails mask 077 (group may read)" "" eval '! ok "path_private / 077"'
FAKE_STAT="0 775" check "mode 775 fails mask 022 (group may write)" "" eval '! ok "is_root_private /"'
FAKE_STAT="1000 700" check "a path not owned by root fails" "" eval '! ok "path_private / 077"'
FAKE_STAT="0 abc" check "a mode that is not octal fails" "" eval '! ok "path_private / 022"'
FAKE_STAT="0 4755" check "a four-digit mode is read (setuid 4755 passes 022)" "" ok 'path_private / 022'
check "a missing path fails" "" eval '! ok "path_private \"\$WORK/missing\" 022"'
ln -s / "$WORK/link"
check "a symlink fails, even to a private target" "" eval '! ok "path_private \"\$WORK/link\" 022"'
check "a mask that is not octal is refused" "" eval '! ok "path_private / 0x22"'

echo -e "${T_BLUE}run_dir_private${T_NC}"
check "creates a missing directory, mode 700" "" ok 'run_dir_private "$WORK/run" && [[ $(stat -c %a "$WORK/run") == 700 ]]'
check "accepts it again once it exists" "" ok 'run_dir_private "$WORK/run"'
mkdir -p "$WORK/open" && chmod 777 "$WORK/open"
check "refuses a directory others may write" "" eval '! ok "run_dir_private \"\$WORK/open\""'
ln -s "$WORK/run" "$WORK/runlink"
check "refuses a symlink" "" eval '! ok "run_dir_private \"\$WORK/runlink\""'
check "refuses a directory owned by another user" "" eval '! ok "run_dir_private /usr"'
touch "$WORK/afile"
check "refuses a file" "" eval '! ok "run_dir_private \"\$WORK/afile\""'
check "refuses a path it cannot create" "" eval '! ok "run_dir_private \"\$WORK/afile/run\""'

echo -e "${T_BLUE}rate_exceeded / rate_record${T_NC}"
T="$WORK/times"
now=$(date +%s)
check "no times file: not exceeded" "" eval '! ok "rate_exceeded \"\$WORK/times\" 3 10"'
ok 'rate_record "$WORK/times" 3 10'
ok 'rate_record "$WORK/times" 3 10'
check "2 records: not exceeded" "" eval '! ok "rate_exceeded \"\$WORK/times\" 3 10"'
ok 'rate_record "$WORK/times" 3 10'
check "3 records within the window: exceeded" "" ok 'rate_exceeded "$WORK/times" 3 10'
cp "$T" "$WORK/times.before"
ok 'rate_exceeded "$WORK/times" 3 10' || true
check "rate_exceeded never writes the times file" "" cmp -s "$WORK/times.before" "$T"
check "the times file is mode 600" "$(stat -c %a "$T")" test "$(stat -c %a "$T")" = 600
printf '%s\n' $((now - 30)) $((now - 20)) $((now - 11)) > "$T"
check "records outside the window don't count" "" eval '! ok "rate_exceeded \"\$WORK/times\" 3 10"'
printf '%s\n' $((now - 500)) $((now - 400)) $((now - 300)) $((now - 200)) $((now - 100)) > "$T"
ok 'rate_record "$WORK/times" 3 10'
check "rate_record keeps the last <max> entries, newest last" "$(cat "$T")" \
    test "$(wc -l < "$T")" -eq 3 -a "$(tail -1 "$T")" -ge "$now"
printf '%s\n' abc '1;id' '$(id)' '' ' 12' 0012 -5 > "$T"
check "a corrupt times file is not exceeded" "" eval '! ok "rate_exceeded \"\$WORK/times\" 3 10"'
ok 'rate_record "$WORK/times" 3 10'
check "rate_record drops corrupt lines" "$(cat "$T")" \
    test "$(wc -l < "$T")" -eq 1 -a "$(grep -cvE '^[1-9][0-9]*$' "$T")" -eq 0
printf '%s\n' $((now + 100)) $((now + 200)) $((now + 300)) > "$T"
check "future timestamps (clock moved back) don't count" "" eval '! ok "rate_exceeded \"\$WORK/times\" 3 10"'
rm -f "$T"
ln -s "$WORK/times.before" "$T"
check "a symlinked times file is ignored by rate_exceeded" "" eval '! ok "rate_exceeded \"\$WORK/times\" 1 10"'
ok 'rate_record "$WORK/times" 3 10'
check "rate_record replaces a symlink instead of writing through it" "" \
    test ! -L "$T" -a "$(wc -l < "$WORK/times.before")" -eq 3
check "non-numeric max or window is refused" "" eval '! ok "rate_record \"\$WORK/times\" x 10" && ! ok "rate_exceeded \"\$WORK/times\" 3 \"1;id\""'

echo -e "${T_BLUE}One definition each${T_NC}"
for fn in is_ipv4 is_root_private path_private run_dir_private rate_exceeded rate_record; do
    check "$fn is defined in vpn-utils" "" grep -q "^$fn() {" "$VPN_UTILS"
    check "$fn is exported" "" grep -q "^export -f $fn\$" "$VPN_UTILS"
done
for fn in is_ipv4 is_root_private; do
    check "vpn-kill-switch no longer defines $fn" "" bash -c '! grep -q "^$0() {" "$1"' "$fn" "$KILL_SWITCH"
done
check "40-vpn-dns-repair no longer defines write_times" "" bash -c '! grep -q "^write_times() {" "$0"' "$DNS_HOOK"
check "40-vpn-dns-repair's rate_limited only delegates to the shared helpers" "" \
    bash -c '[[ $(sed -n "/^rate_limited() {\$/,/^}\$/p" "$0" | grep -cE "rate_(exceeded|record)") -eq 2 && $(sed -n "/^rate_limited() {\$/,/^}\$/p" "$0" | wc -l) -le 5 ]]' "$DNS_HOOK"
check "40-vpn-dns-repair uses the shared rate limiter" "" grep -q 'rate_exceeded' "$DNS_HOOK"
check "40-vpn-dns-repair uses run_dir_private" "" grep -q 'run_dir_private' "$DNS_HOOK"
check "40-vpn-dns-repair keeps root_owned_safe inline (runs before sourcing)" "" grep -q '^root_owned_safe() {' "$DNS_HOOK"
check "40-vpn-dns-repair exits quietly with an older vpn-utils (version-skew guard)" "" \
    grep -qE '^declare -F run_dir_private rate_exceeded rate_record > /dev/null \|\| exit 0$' "$DNS_HOOK"
check "the version-skew guard comes right after sourcing vpn-utils" "" \
    bash -c 'src=$(grep -n "^source " "$0" | head -1 | cut -d: -f1); g=$(grep -n "^declare -F " "$0" | head -1 | cut -d: -f1); [[ -n $src && -n $g && $g -gt $src && $g -le $((src + 3)) ]]' "$DNS_HOOK"

echo
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
