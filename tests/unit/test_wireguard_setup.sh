#!/bin/bash
# ABOUTME: Tests for wg_setup, wg_teardown and their rollback (#357, PDR-WIREGUARD D3/D4) against fake ip, wg, sudo, ping
# ABOUTME: Every command is logged by the fakes; nothing touches a real interface (the namespace lab does that)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC="$PROJECT_ROOT/src"

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
declare -a FAILED_TESTS=()
T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_BLUE='\033[1;34m'
T_NC='\033[0m'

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

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
FAKES="$WORK/fakes"
STATE="$WORK/state"
LOG="$STATE/calls"
mkdir -p "$FAKES"
PRIV="cHJpdmF0ZS1rZXktZm9yLXRlc3RzLW9ubHktMDAwMDA="

# sudo: runs the command (drops -n), logging nothing itself
printf '#!/bin/bash\n[[ $1 == -n ]] && shift\nexec "$@"\n' > "$FAKES/sudo"
# ping: always answers (the handshake is what the fakes control)
printf '#!/bin/bash\nexit 0\n' > "$FAKES/ping"
# ip: a small stateful fake. $STATE/link = wgproton0 exists; $STATE/routes
# holds the /1 and endpoint routes; $STATE/fail_<word> makes the call that
# contains <word> fail; $STATE/no_default hides the default route;
# $STATE/prev_route is an existing route to the endpoint; $STATE/dns_outside
# makes the DNS route through wlan0
cat > "$FAKES/ip" << 'EOF'
#!/bin/bash
args="$*"
echo "ip $args" >> "$LOG"
for f in "$STATE"/fail_*; do
    [[ -e $f ]] || continue
    w=${f##*/fail_}
    [[ $args == *"${w//_/ }"* ]] && exit 2
done
case "$args" in
    "link add wgproton0 type wireguard")
        [[ -e $STATE/link ]] && exit 2
        touch "$STATE/link"
        ;;
    "link show wgproton0" | "link show dev wgproton0")
        [[ -e $STATE/link ]]
        exit
        ;;
    "link del wgproton0" | "link delete wgproton0")
        [[ -e $STATE/link ]] || exit 1
        rm -f "$STATE/link"
        ;;
    "-4 route show default" | "-4 -o route show default")
        [[ -e $STATE/no_default ]] || echo "default via 192.0.2.1 dev wlan0 proto dhcp metric 600"
        ;;
    "-4 route show "*/32 | "-4 -o route show "*/32)
        [[ -e $STATE/prev_route ]] && cat "$STATE/prev_route"
        ;;
    "-4 route replace "* | "-4 route add "*)
        echo "${args#-4 route * }" >> "$STATE/routes"
        ;;
    "-4 route del "*)
        r=${args#-4 route del }
        grep -vF -- "${r%% *}" "$STATE/routes" > "$STATE/routes.new" 2> /dev/null
        mv -f "$STATE/routes.new" "$STATE/routes"
        ;;
    "-4 -o route get "*)
        if [[ -e $STATE/dns_outside ]]; then
            echo "${args##* } via 192.0.2.1 dev wlan0 src 192.0.2.5"
        else
            echo "${args##* } dev wgproton0 src 10.2.0.2"
        fi
        ;;
esac
exit 0
EOF
# wg: setconf logs its arguments and whether the file still exists;
# latest-handshakes answers a recent epoch while $STATE/handshake exists
cat > "$FAKES/wg" << 'EOF'
#!/bin/bash
echo "wg $*" >> "$LOG"
[[ -e $STATE/fail_wg ]] && exit 2
case "$1" in
    setconf) [[ -s $3 ]] && cp "$3" "$STATE/seen_conf" ;;
    show) [[ -e $STATE/handshake ]] && printf 'PUBKEY\t%s\n' "$(date +%s)" || printf 'PUBKEY\t0\n' ;;
esac
exit 0
EOF
chmod +x "$FAKES"/*
# stat: owner 0 for every path not listed in $STATE/not_root (the key file
# must be root's alone)
ln -s "$PROJECT_ROOT/tests/fakes/fake-stat-root" "$FAKES/stat"

reset() {
    rm -rf "$STATE"
    mkdir -p "$STATE"
    : > "$LOG"
    : > "$STATE/routes"
    touch "$STATE/handshake"
    mkdir -p "$WORK/keys"
    chmod 700 "$WORK/keys"
    printf '[Interface]\nPrivateKey = %s\n' "$PRIV" > "$WORK/keys/wg.conf"
    chmod 600 "$WORK/keys/wg.conf"
}

# setup [extra shell]: wg_setup with the standard values; prints "rc=<n>"
setup() {
    PATH="$FAKES:$PATH" STATE="$STATE" LOG="$LOG" WG_HANDSHAKE_TIMEOUT=2 WG_ARGS="${WG_ARGS:-}" bash -c '
        source "$0/vpn-utils" && source "$0/vpn-wireguard"
        before() { echo "callback before_routes" >> "$LOG"; }
        after() { echo "callback after_routes" >> "$LOG"; }
        WG_BEFORE_ROUTES=before WG_AFTER_ROUTES=after
        '"${1:-}"'
        rc=0
        read -ra args <<< "${WG_ARGS:-149.50.216.205 51820 10.2.0.2/32 1420 10.2.0.1}"
        wg_setup "$1" "${args[@]}" || rc=$?
        echo "rc=$rc prev=${WG_PREV_VIA:-} ${WG_PREV_DEV:-}"
    ' "$SRC" "$WORK/keys/wg.conf" 2>&1
}

calls() { tr '\n' '|' < "$LOG"; }
no_leftovers() { [[ ! -e $STATE/link && ! -s $STATE/routes ]]; }

echo -e "${T_BLUE}A successful setup${T_NC}"
reset
out=$(setup)
check "setup succeeds" "$out" grep -q '^rc=0' <<< "$out"
order=$(grep -E '^(ip link add|wg setconf|ip -4 address add|ip link set|callback|ip -4 route replace|wg show)' "$LOG" | sed -E 's/ [^ ]*wg\.conf$/ <conf>/' | tr '\n' '|')
check "the steps run in order: link, setconf, address, up, kill switch hook, endpoint, tunnel routes, DNS hook, handshake" "$order" \
    test "$order" = "ip link add wgproton0 type wireguard|wg setconf wgproton0 <conf>|ip -4 address add 10.2.0.2/32 dev wgproton0|ip link set wgproton0 mtu 1420 up|callback before_routes|ip -4 route replace 149.50.216.205/32 via 192.0.2.1 dev wlan0|ip -4 route replace 0.0.0.0/1 dev wgproton0|ip -4 route replace 128.0.0.0/1 dev wgproton0|callback after_routes|wg show wgproton0 latest-handshakes|"
check "wg setconf read the key file" "" grep -qF "$PRIV" "$STATE/seen_conf"
check "the key file is deleted right after setconf" "" test ! -e "$WORK/keys/wg.conf"
check "the key never appears in a command line" "$(calls)" bash -c '! grep -qF "$0" "$1"' "$PRIV" "$LOG"

echo -e "${T_BLUE}Refusals before anything changes${T_NC}"
reset
touch "$STATE/link"
out=$(setup)
check "an existing wgproton0 is refused and left alone" "$out $(calls)" \
    bash -c '[[ $0 != rc=0* ]] && ! grep -q "link del" "$1" && [[ -e $2 ]]' "$out" "$LOG" "$STATE/link"
reset
out=$(WG_ARGS="149.50.216.205 518200 10.2.0.2/32 1420 10.2.0.1" setup)
check "an invalid port is refused before any command" "$out $(calls)" \
    bash -c '[[ $0 != rc=0* ]] && ! grep -q "^ip link add" "$1"' "$out" "$LOG"
reset
out=$(WG_ARGS="149.50.216.205 51820 10.2.0.2/32;id 1420 10.2.0.1" setup)
check "an invalid address is refused before any command" "$out" bash -c '[[ $0 != rc=0* ]] && ! grep -q "^ip link add" "$1"' "$out" "$LOG"

reset
touch "$STATE/link"
out=$(setup)
check "a refusal still removes the key file" "$out" test ! -e "$WORK/keys/wg.conf"
reset
out=$(setup 'WG_BEFORE_ROUTES=/bin/true')
check "a callback that is not a function is refused before any command" "$out $(calls)" \
    bash -c '[[ $0 != rc=0* ]] && ! grep -q "^ip link add" "$1"' "$out" "$LOG"
reset
echo "$WORK/keys/wg.conf" > "$STATE/not_root"
out=$(setup)
check "a key file that is not root's alone is refused, and left alone" "$out $(calls)" \
    bash -c '[[ $0 != rc=0* ]] && ! grep -q "^ip link add" "$1" && [[ -e $2 ]]' "$out" "$LOG" "$WORK/keys/wg.conf"
reset
echo "149.50.216.205 dev eth0 scope link" > "$STATE/prev_route"
out=$(setup)
check "an existing endpoint route that cannot be restored exactly: refused, untouched" "$out $(calls)" \
    bash -c '[[ $0 != rc=0* ]] && ! grep -q "route del 149.50.216.205" "$1" && [[ ! -e $2/link ]]' "$out" "$LOG" "$STATE"

echo -e "${T_BLUE}Rollback from every step${T_NC}"
# rollback_from <name> <fail marker>
rollback_from() {
    reset
    touch "$STATE/fail_$2"
    out=$(setup)
    check "$1: fails, and nothing is left (no link, no routes, no key file)" "$out | $(calls)" \
        bash -c '[[ $0 != rc=0* ]] && [[ ! -e $1/link && ! -s $1/routes && ! -e $2 ]]' "$out" "$STATE" "$WORK/keys/wg.conf"
}
rollback_from "creating the link fails" "link_add"
rollback_from "wg setconf fails" "wg"
rollback_from "address add fails" "address_add"
rollback_from "link up fails" "mtu"
rollback_from "the endpoint route fails" "replace_149"
rollback_from "the first tunnel route fails" "replace_0.0.0.0"
rollback_from "a tunnel route fails" "replace_128"
reset
out=$(setup 'before() { echo "callback before_routes" >> "$LOG"; return 1; }')
check "a failing kill switch hook: rolled back (no link, no routes, no key file)" "$out | $(calls)" \
    bash -c '[[ $0 != rc=0* ]] && [[ ! -e $1/link && ! -s $1/routes && ! -e $2 ]]' "$out" "$STATE" "$WORK/keys/wg.conf"
reset
touch "$STATE/no_default"
out=$(setup)
check "no default route: refused, rolled back" "$out" bash -c '[[ $0 != rc=0* ]] && [[ ! -e $1/link ]]' "$out" "$STATE"
reset
rm -f "$STATE/handshake"
out=$(setup)
check "no handshake within the timeout: rolled back (a bad or expired key)" "$out | $(calls)" \
    bash -c '[[ $0 != rc=0* && $0 == *andshake* ]] && [[ ! -e $1/link && ! -s $1/routes ]]' "$out" "$STATE"
reset
touch "$STATE/dns_outside"
out=$(setup)
check "DNS that would route outside the tunnel: rolled back" "$out" \
    bash -c '[[ $0 != rc=0* && $0 == *DNS* ]] && [[ ! -e $1/link ]]' "$out" "$STATE"
reset
echo "149.50.216.205 via 192.0.2.9 dev eth0" > "$STATE/prev_route"
rm -f "$STATE/handshake"
out=$(setup)
check "a previous route to the endpoint is restored on rollback" "$(calls)" \
    grep -q 'ip -4 route replace 149.50.216.205/32 via 192.0.2.9 dev eth0' "$LOG"
reset
chmod 500 "$WORK/keys"
out=$(setup)
chmod 700 "$WORK/keys"
check "a key file that cannot be deleted after setconf: rolled back" "$out" \
    bash -c '[[ $0 != rc=0* ]] && [[ ! -e $1/link && ! -s $1/routes ]]' "$out" "$STATE"
reset
rm -f "$STATE/handshake"
PATH="$FAKES:$PATH" STATE="$STATE" LOG="$LOG" WG_HANDSHAKE_TIMEOUT=30 bash -c '
    source "$0/vpn-utils" && source "$0/vpn-wireguard"
    echo $$ > "$1.pid"
    wg_setup "$1" 149.50.216.205 51820 10.2.0.2/32 1420 10.2.0.1
' "$SRC" "$WORK/keys/wg.conf" > "$WORK/term.out" 2>&1 &
runner=$!
for _ in $(seq 50); do
    grep -q 'route replace 128' "$LOG" 2> /dev/null && break
    sleep 0.1
done
kill -TERM "$(cat "$WORK/keys/wg.conf.pid" 2> /dev/null)" 2> /dev/null
for _ in $(seq 50); do
    kill -0 "$runner" 2> /dev/null || break
    sleep 0.1
done
check "TERM during setup rolls back (no link, no routes)" "$(cat "$WORK/term.out") $(cat "$STATE/routes")" \
    bash -c '[[ ! -e $0/link && ! -s $0/routes ]]' "$STATE"
reset
out=$(setup 'after() { echo "callback after_routes" >> "$LOG"; return 1; }')
check "a failing DNS hook rolls back the routes too" "$out" \
    bash -c '[[ $0 != rc=0* ]] && [[ ! -e $1/link && ! -s $1/routes ]]' "$out" "$STATE"

echo -e "${T_BLUE}Teardown${T_NC}"
reset
setup > /dev/null
: > "$LOG"
td() {
    PATH="$FAKES:$PATH" STATE="$STATE" LOG="$LOG" bash -c \
        'source "$0/vpn-utils" && source "$0/vpn-wireguard" && wg_teardown 149.50.216.205 "$1" "$2"; echo "rc=$?"' \
        "$SRC" "${1:-}" "${2:-}" 2>&1
}
out=$(td)
order=$(grep -E '^ip ' "$LOG" | tr '\n' '|')
check "teardown removes the tunnel routes, the link, then the endpoint route, and checks the link is gone" "$order" \
    test "$order" = "ip -4 route del 0.0.0.0/1 dev wgproton0|ip -4 route del 128.0.0.0/1 dev wgproton0|ip link del wgproton0|ip -4 route del 149.50.216.205/32|ip link show wgproton0|"
check "after teardown nothing is left" "$(cat "$STATE/routes")" no_leftovers
out=$(td)
check "a second teardown is harmless (rc 0)" "$out" grep -q '^rc=0' <<< "$out"
reset
setup > /dev/null
out=$(td 192.0.2.9 eth0)
check "teardown restores a previous endpoint route instead of deleting it" "$(calls)" \
    grep -q 'ip -4 route replace 149.50.216.205/32 via 192.0.2.9 dev eth0' "$LOG"

reset
setup > /dev/null
touch "$STATE/fail_link_del"
out=$(td)
check "teardown reports a link it could not remove (rc 1)" "$out" grep -q '^rc=1' <<< "$out"

echo ""
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo "  ✗ $t"; done
    exit 1
fi
exit 0
