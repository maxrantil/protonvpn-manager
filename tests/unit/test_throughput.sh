#!/bin/bash
# ABOUTME: Tests for the throughput history and the quarantine proposal rule (src/vpn-throughput, #297)
# ABOUTME: Fixed epochs and time zones (SPEEDTEST_NOW, TZ); pure file and arithmetic, no network

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
LIB="$PROJECT_ROOT/src/vpn-throughput"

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
    check "the library exists at src/vpn-throughput" "" false
    echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
    exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
STATE="$WORK/state/vpn"
HIST="$STATE/throughput.tsv"
NOW=1765800000 # 2025-12-15 12:00 UTC
DAY=86400

# Run a snippet with the library sourced; TZ and SPEEDTEST_NOW are fixed
t() {
    env -i PATH=/usr/bin:/bin HOME="$WORK/home" XDG_STATE_HOME="$WORK/state" LIB="$LIB" \
        TZ="${TZ_OVERRIDE:-UTC}" SPEEDTEST_NOW="$NOW" "$BASH" -c '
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

# add <epoch> <name> <down> [up]
add() { t "throughput_append $1 $2 $3 ${4:-''} ''" > /dev/null; }
# The checks below run some of these in child shells
export -f t add
export WORK LIB NOW

echo -e "${T_BLUE}History${T_NC}"
reset
add $NOW se-1 95.3 20.1
check "a measurement is one tab-separated line, mode 600" "$(cat "$HIST" 2> /dev/null)" \
    bash -c '[[ $(cat "$0") == $'"'"'1765800000\tse-1\t95.3\t20.1\t'"'"' && $(stat -c %a "$0") == 600 ]]' "$HIST"
out=$(t 'rc=0; throughput_append 1765800000 "x;id" 10 "" "" || rc=$?; echo rc=$rc')
check "an invalid name is refused" "$out" bash -c '[[ $0 == *rc=1* ]] && [[ $(wc -l < "$1") -eq 1 ]]' "$out" "$HIST"
out=$(t 'rc=0; throughput_append 1765800000 se-1 "1e9" "" "" || rc=$?; echo rc=$rc')
check "a speed that is not a plain number is refused" "$out" bash -c '[[ $0 == *rc=1* ]]' "$out"
printf 'junk\n1\tse-1\tabc\t\t\n%s\tse-2\t50.0\t\t12\n' $NOW >> "$HIST"
check "reading keeps only valid lines" "$(t throughput_lines)" test "$(t throughput_lines | wc -l)" -eq 2
reset
seq 1 5010 | sed "s/.*/$NOW\tp-&\t10.0\t\t/" > "$HIST"
chmod 600 "$HIST"
add $NOW last-1 10.0
check "the history keeps its last 5000 lines" "$(wc -l < "$HIST")" \
    bash -c '[[ $(wc -l < "$0") -eq 5000 && $(tail -1 "$0") == *last-1* ]]' "$HIST"
reset
echo kept > "$WORK/target"
ln -s "$WORK/target" "$HIST"
out=$(t 'rc=0; throughput_append 1765800000 se-1 10 "" "" || rc=$?; echo rc=$rc')
check "a symlinked history is never written through" "$out" bash -c '[[ $(cat "$0") == kept && $1 == *rc=1* ]]' "$WORK/target" "$out"

reset
t "throughput_append $NOW e-1 50.0 '' 12" > /dev/null
check "an empty upload with an RTT keeps its fields (tabs don't collapse)" "$(cat "$HIST")" \
    bash -c '[[ $(t throughput_lines) == $'"'"'1765800000\te-1\t50.0\t\t12'"'"' && $(t throughput_report | cut -f5) == "" ]]'

echo -e "${T_BLUE}Report: medians of the last 3 samples within 30 days${T_NC}"
reset
add $((NOW - 2 * DAY)) se-1 100
add $((NOW - DAY)) se-1 10
add $NOW se-1 50
add $((NOW - 5 * DAY)) se-1 1 # older than the last 3: ignored
add $((NOW - 31 * DAY)) dk-1 80
report=$(t throughput_report)
check "se-1: median of its last 3 downloads is 50.0, on 3 days" "$report" \
    grep -qP '^se-1\t3\t3\t50\.0\t$' <<< "$report"
check "a profile only measured more than 30 days ago is not reported" "$report" bash -c '! grep -q "^dk-1" <<< "$0"' "$report"

echo -e "${T_BLUE}Distinct local days (time zones)${T_NC}"
reset
# 23:30 and 00:30 local in Auckland (UTC+13): two days there, one in UTC
a1=$((1765794600)) # 2025-12-15 10:30 UTC = 23:30 NZDT
a2=$((a1 + 3600))  # 00:30 NZDT next day
add $a1 se-1 10
add $a2 se-1 10
check "UTC: two samples one hour apart are one day" "" bash -c '[[ $(t throughput_report | cut -f3) == 1 ]]'
TZ_OVERRIDE=Pacific/Auckland
check "Auckland: the same samples straddle local midnight: two days" "" bash -c '[[ $(TZ_OVERRIDE=Pacific/Auckland t throughput_report | cut -f3) == 2 ]]'
unset TZ_OVERRIDE

echo -e "${T_BLUE}Proposals${T_NC}"
reset
for p in a b c d e f; do
    add $((NOW - DAY)) $p 100
    add $NOW $p 100
done
add $((NOW - DAY)) slow-1 20
add $NOW slow-1 20
check "a profile below 30% of the median of all, on 2 days, is proposed" "$(t throughput_proposals)" \
    test "$(t throughput_proposals | cut -f1)" = slow-1
reset
for p in a b c; do
    add $((NOW - DAY)) $p 100
    add $NOW $p 100
done
add $((NOW - DAY)) edge-1 30
add $NOW edge-1 30
check "exactly 30% is not below 30%: not proposed" "" test -z "$(t throughput_proposals)"
reset
for p in a b c; do
    add $((NOW - DAY)) $p 100
    add $NOW $p 100
done
add $NOW slow-1 5
check "one sample (one day) is not enough to propose" "" test -z "$(t throughput_proposals)"
reset
for p in a b; do
    add $((NOW - DAY)) $p 100
    add $NOW $p 100
done
for p in s1 s2 s3; do
    add $((NOW - DAY)) $p 10
    add $NOW $p 10
done
# Relative to the median, a slow line slows every profile alike: nothing
# falls below 30% of it, so nothing is proposed by itself
check "a uniformly slow line: the relative rule proposes nothing" "" test -z "$(t throughput_proposals)"
# With an absolute floor most profiles can qualify: the guard stops it
check "more than half below a floor (a slow line, not slow servers): nothing proposed, and it says why" \
    "$(t 'MIN_DOWNLOAD_MBPS=50; throughput_proposals' 2>&1)" \
    bash -c '[[ -z $(t "MIN_DOWNLOAD_MBPS=50; throughput_proposals 2> /dev/null") && $(t "MIN_DOWNLOAD_MBPS=50; throughput_proposals 2>&1 >/dev/null") == *"line itself"* ]]'
reset
for p in a b c; do
    add $((NOW - DAY)) $p 100 50
    add $NOW $p 100 50
done
add $((NOW - DAY)) up-1 100 5
add $NOW up-1 100 5
check "a slow upload (where measured) is proposed too" "" test "$(t throughput_proposals | cut -f1)" = up-1
reset
for p in a b c; do
    add $((NOW - DAY)) $p 100
    add $NOW $p 100
done
add $((NOW - DAY)) floor-1 40
add $NOW floor-1 40
check "the optional floor MIN_DOWNLOAD_MBPS adds to the rule" "" \
    bash -c '[[ $(t "MIN_DOWNLOAD_MBPS=50; throughput_proposals" | cut -f1) == floor-1 && -z $(t throughput_proposals) ]]'
reset
check "no history: no proposals, no error" "" bash -c '[[ $(t "throughput_proposals; echo rc=\$?") == rc=0 ]]'

echo
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
