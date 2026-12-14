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
# Exits 99 if vpn-utils lacks a helper, so a missing function never passes
# a negative case. Prints the snippet's output; the status is the snippet's.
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
        declare -F is_ipv4 path_private is_root_private run_dir_private rate_times \
            rate_write rate_exceeded rate_prune rate_record root_log_append > /dev/null || exit 99
        '"$1"
}

# ok <snippet>: the snippet exits 0
ok() { run_utils "$1" > /dev/null 2>&1; }

# no <snippet>: the snippet exits exactly 1 (a helper said no; not a crash,
# a missing helper or an unbound variable, which exit with other codes)
no() {
    local rc=0
    run_utils "$1" > /dev/null 2>&1 || rc=$?
    [[ $rc -eq 1 ]]
}

echo -e "${T_BLUE}is_ipv4${T_NC}"
check "accepts a dotted quad" "" ok 'is_ipv4 91.90.123.50'
check "accepts leading zeros as base 10 (008 is 8)" "" ok 'is_ipv4 10.0.0.008'
check "rejects an octet over 255" "" no 'is_ipv4 1.2.3.256'
check "rejects a hostname" "" no 'is_ipv4 node.example.com'
check "rejects three octets" "" no 'is_ipv4 1.2.3'
check "rejects trailing text" "" no 'is_ipv4 "1.2.3.4;id"'
check "rejects an empty value" "" no 'is_ipv4 ""'

echo -e "${T_BLUE}path_private / is_root_private${T_NC}"
check "a root-owned 755 directory is private under mask 022" "" ok 'path_private / 022'
check "is_root_private is path_private with mask 022" "" ok 'is_root_private /'
FAKE_STAT="0 755" check "mode 755 fails mask 077" "" no 'path_private / 077'
FAKE_STAT="0 600" check "mode 600 passes mask 077" "" ok 'path_private / 077'
FAKE_STAT="0 640" check "mode 640 fails mask 077 (group may read)" "" no 'path_private / 077'
FAKE_STAT="0 775" check "mode 775 fails mask 022 (group may write)" "" no 'is_root_private /'
FAKE_STAT="1000 700" check "a path not owned by root fails" "" no 'path_private / 077'
FAKE_STAT="0 abc" check "a mode that is not octal fails" "" no 'path_private / 022'
FAKE_STAT="0 4755" check "a four-digit mode is parsed (4755 passes 022)" "" ok 'path_private / 022'
FAKE_STAT="0 44" check "a short mode fails, as is_root_private always did" "" no 'is_root_private /'
check "a missing path fails" "" no 'path_private "$WORK/missing" 022'
ln -s / "$WORK/link"
check "a symlink fails, even to a private target" "" no 'path_private "$WORK/link" 022'
check "a mask that is not octal is refused" "" no 'path_private / 0x22'

echo -e "${T_BLUE}run_dir_private${T_NC}"
check "creates a missing directory, mode 700" "" ok 'run_dir_private "$WORK/run" && [[ $(stat -c %a "$WORK/run") == 700 ]]'
check "accepts it again once it exists" "" ok 'run_dir_private "$WORK/run"'
mkdir -p "$WORK/short" && chmod 044 "$WORK/short"
check "accepts a mode stat prints short (044 as \"44\"), as the inline check did" "" \
    ok 'run_dir_private "$WORK/short"'
chmod 700 "$WORK/short"
mkdir -p "$WORK/open" && chmod 777 "$WORK/open"
check "refuses a directory others may write" "" no 'run_dir_private "$WORK/open"'
ln -s "$WORK/run" "$WORK/runlink"
check "refuses a symlink" "" no 'run_dir_private "$WORK/runlink"'
if [[ $EUID -ne 0 ]]; then
    check "refuses a directory owned by another user" "" no 'run_dir_private /usr'
else
    echo "  - skipped as root: a directory owned by another user"
fi
touch "$WORK/afile"
check "refuses a file" "" no 'run_dir_private "$WORK/afile"'
check "refuses a path it cannot create" "" no 'run_dir_private "$WORK/afile/run"'

echo -e "${T_BLUE}rate_exceeded / rate_record / rate_prune${T_NC}"
# Windows are 1000 s, so a slow machine can't age entries out mid-test
T="$WORK/times"
now=$(date +%s)
check "no times file: not exceeded" "" no 'rate_exceeded "$WORK/times" 3 1000'
check "rate_record writes the first entry" "" ok 'rate_record "$WORK/times" 3'
check "rate_record writes the second entry" "" ok 'rate_record "$WORK/times" 3'
check "2 records: not exceeded" "" no 'rate_exceeded "$WORK/times" 3 1000'
check "rate_record writes the third entry" "" ok 'rate_record "$WORK/times" 3'
check "3 records within the window: exceeded" "" ok 'rate_exceeded "$WORK/times" 3 1000'
cp "$T" "$WORK/times.before"
ok 'rate_exceeded "$WORK/times" 3 1000' || true
check "rate_exceeded never writes the times file" "" cmp -s "$WORK/times.before" "$T"
check "the times file is mode 600" "$(stat -c %a "$T")" test "$(stat -c %a "$T")" = 600
printf '%s\n' $((now - 1000)) $((now - 1)) $((now - 1)) > "$T"
check "an entry exactly <window> s old doesn't count" "" no 'rate_exceeded "$WORK/times" 3 1000'
printf '%s\n' $((now - 990)) $((now - 1)) $((now - 1)) > "$T"
check "an entry just inside the window counts" "" ok 'rate_exceeded "$WORK/times" 3 1000'
printf '%s\n' $((now - 1)) $((now - 2)) $((now - 3)) $((now - 5000)) > "$T"
check "only the last <max> entries count (an out-of-order file, as before)" "" \
    no 'rate_exceeded "$WORK/times" 3 1000'
printf '%s\n' $((now - 500)) $((now - 400)) $((now - 300)) $((now - 200)) $((now - 100)) > "$T"
check "rate_record succeeds on a long file" "" ok 'rate_record "$WORK/times" 3'
check "rate_record keeps the last <max> entries, newest last" "$(cat "$T")" \
    test "$(cat "$T")" = "$(printf '%s\n' $((now - 200)) $((now - 100)))"$'\n'"$(tail -1 "$T")" -a "$(tail -1 "$T")" -ge "$now"
printf '%s\n' abc '1;id' '$(id)' '' ' 12' 0012 -5 12345678901234 > "$T"
check "a corrupt times file is not exceeded" "" no 'rate_exceeded "$WORK/times" 1 1000'
check "rate_record succeeds on a corrupt file" "" ok 'rate_record "$WORK/times" 3'
check "rate_record drops corrupt lines and 13-digit numbers" "$(cat "$T")" \
    test "$(wc -l < "$T")" -eq 1 -a "$(grep -cvE '^[1-9][0-9]*$' "$T")" -eq 0
printf '%s\n' $((now + 100)) $((now + 200)) $((now + 300)) > "$T"
check "future timestamps (clock moved back) don't count" "" no 'rate_exceeded "$WORK/times" 3 1000'
printf '%s\n' abc $((now - 500)) $((now - 3)) '$(id)' $((now - 2)) $((now - 1)) > "$T"
check "rate_prune succeeds" "" ok 'rate_prune "$WORK/times" 3'
check "rate_prune keeps the last <max> valid entries and adds none" "$(cat "$T")" \
    test "$(cat "$T")" = "$(printf '%s\n' $((now - 3)) $((now - 2)) $((now - 1)))"
check "rate_record with max 1 keeps only this run" "" ok 'rate_record "$WORK/times" 1 && [[ $(wc -l < "$WORK/times") -eq 1 ]]'
rm -f "$T"
ln -s "$WORK/times.before" "$T"
check "a symlinked times file is ignored by rate_exceeded" "" no 'rate_exceeded "$WORK/times" 1 1000'
check "rate_record succeeds over a symlink" "" ok 'rate_record "$WORK/times" 3'
check "rate_record replaces a symlink instead of writing through it" "" \
    test ! -L "$T" -a "$(wc -l < "$WORK/times.before")" -eq 3
check "rate_record fails where it cannot write" "" no 'rate_record "$WORK/afile/times" 3'
check "no temp file is left behind" "$(ls "$WORK")" \
    test -z "$(find "$WORK" -maxdepth 1 -name 'times.*' ! -name times.before)"
check "rate_record refuses a max that is not a number" "" no 'rate_record "$WORK/times" x'
check "rate_prune refuses a max that is not a number" "" no 'rate_prune "$WORK/times" "1;id"'
check "rate_exceeded fails closed on a bad window (counts as limited)" "" ok 'rate_exceeded "$WORK/times" 3 "1;id"'
check "rate_exceeded fails closed on a bad max (counts as limited)" "" ok 'rate_exceeded "$WORK/times" 0 1000'

echo -e "${T_BLUE}root_log_append (#300)${T_NC}"
L="$WORK/hook.log"
check "creates the log, mode 600, with the line" "" \
    ok 'root_log_append "$WORK/hook.log" 5 "first line" && [[ $(stat -c %a "$WORK/hook.log") == 600 && $(cat "$WORK/hook.log") == "first line" ]]'
check "appends" "" ok 'root_log_append "$WORK/hook.log" 5 "second line" && [[ $(wc -l < "$WORK/hook.log") -eq 2 ]]'
seq 1 9 > "$L"
check "trims to the last <max> lines" "$(cat "$L")" \
    ok 'root_log_append "$WORK/hook.log" 5 "new" && [[ $(wc -l < "$WORK/hook.log") -eq 5 && $(head -1 "$WORK/hook.log") == 6 && $(tail -1 "$WORK/hook.log") == new ]]'
check "no temp file is left after trimming" "$(ls "$WORK")" \
    test -z "$(find "$WORK" -maxdepth 1 -name 'hook.log.*')"
rm -f "$L"
echo kept > "$WORK/target"
ln -s "$WORK/target" "$L"
check "never writes through a symlink" "" no 'root_log_append "$WORK/hook.log" 5 "x"'
check "the symlink's target is untouched" "" test "$(cat "$WORK/target")" = kept
rm -f "$L"
mkdir "$L"
check "refuses a directory" "" no 'root_log_append "$WORK/hook.log" 5 "x"'
rmdir "$L"
check "refuses a max that is not a number" "" no 'root_log_append "$WORK/hook.log" "1;id" "x"'
check "a control character in the message is dropped" "" \
    ok 'root_log_append "$WORK/hook.log" 5 "$(printf "a\033[31mb\nc")" && [[ $(cat "$WORK/hook.log") == "a[31mbc" ]]'
rm -f "$L"
check "DEL is dropped too" "" \
    ok 'root_log_append "$WORK/hook.log" 5 "$(printf "x\177y")" && [[ $(cat "$WORK/hook.log") == "xy" ]]'
rm -f "$L"
echo old > "$L"
chmod 644 "$L"
check "an existing log others may read is made mode 600" "" \
    ok 'root_log_append "$WORK/hook.log" 5 "x" && [[ $(stat -c %a "$WORK/hook.log") == 600 ]]'
rm -f "$L"
ln -s "$WORK/nowhere" "$L"
check "never writes through a dangling symlink" "" \
    bash -c '! ok "root_log_append \"\$WORK/hook.log\" 5 x" 2> /dev/null; [[ ! -e $0 ]]' "$WORK/nowhere"

echo -e "${T_BLUE}The kill switch still uses them${T_NC}"
# Source the kill switch's functions over vpn-utils, as the script does
cp "$KILL_SWITCH" "$WORK/ks"
check "vpn-kill-switch's callers still find is_ipv4 and is_root_private" "" \
    ok 'source <(sed -n "/^[a-z_]*() {\$/,/^}\$/p" "$WORK/ks") && is_ipv4 1.2.3.4 && is_root_private / && ! is_ipv4 1.2.3'

echo -e "${T_BLUE}One definition each${T_NC}"
for fn in is_ipv4 is_root_private path_private run_dir_private rate_times rate_write rate_exceeded rate_prune rate_record root_log_append; do
    check "$fn is defined in vpn-utils" "" grep -q "^$fn() {" "$VPN_UTILS"
    check "$fn is exported, like every vpn-utils function" "" grep -q "^export -f $fn\$" "$VPN_UTILS"
done
for fn in is_ipv4 is_root_private; do
    check "vpn-kill-switch no longer defines $fn" "" bash -c '! grep -q "^$0() {" "$1"' "$fn" "$KILL_SWITCH"
done
check "40-vpn-dns-repair no longer defines write_times" "" bash -c '! grep -q "^write_times() {" "$0"' "$DNS_HOOK"
check "40-vpn-dns-repair uses run_dir_private" "" grep -q 'run_dir_private' "$DNS_HOOK"
check "40-vpn-dns-repair keeps root_owned_safe inline (runs before sourcing)" "" grep -q '^root_owned_safe() {' "$DNS_HOOK"
# Static: the hook only sources the fixed root-owned /usr/local/bin/vpn-utils,
# so a stub vpn-utils can't be swapped in to test the guard by running it
check "40-vpn-dns-repair exits quietly with an older vpn-utils (version-skew guard)" "" \
    grep -qE '^declare -F run_dir_private rate_exceeded rate_prune rate_record root_log_append > /dev/null \|\| exit 0$' "$DNS_HOOK"
check "the version-skew guard comes right after sourcing vpn-utils" "" \
    bash -c 'src=$(grep -n "^source " "$0" | head -1 | cut -d: -f1); g=$(grep -n "^declare -F " "$0" | head -1 | cut -d: -f1); [[ -n $src && -n $g && $g -gt $src && $g -le $((src + 4)) ]]' "$DNS_HOOK"

echo
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
