#!/bin/bash
# ABOUTME: Tests for the session record readers in src/vpn-utils (#223 PR 2, #356; PDR-WIREGUARD D1)
# ABOUTME: Record files in a temp dir, a fake stat reports them root-owned; nothing touches the real session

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
SESSION="$WORK/session"
FAKES="$WORK/fakes"
mkdir -p "$FAKES"
# stat: the session directory and its files read as owned by uid 0 unless
# $WORK/user_owned exists (an unprivileged test cannot create root files)
cat > "$FAKES/stat" << EOF
#!/bin/bash
out=\$(command -p stat "\$@") || exit
[[ -e "$WORK/user_owned" ]] && { printf '%s\n' "\$out"; exit; }
for a in "\$@"; do
    [[ \$a == "$SESSION" || \$a == "$SESSION"/* ]] && out=\$(sed -E 's/^[0-9]+/0/' <<< "\$out")
done
printf '%s\n' "\$out"
EOF
chmod +x "$FAKES/stat"
# ip: "link show wgproton0" succeeds only while $WORK/wglink exists
cat > "$FAKES/ip" << EOF
#!/bin/bash
[[ "\$*" == *"link show wgproton0"* ]] && { [[ -e "$WORK/wglink" ]]; exit; }
exit 1
EOF
chmod +x "$FAKES/ip"

# fresh <record lines...>: a session dir (700) with vpn.state (640)
fresh() {
    rm -rf "$SESSION" "$WORK/user_owned"
    mkdir -p "$SESSION"
    chmod 700 "$SESSION"
    printf '%s\n' "$@" > "$SESSION/vpn.state"
    chmod 640 "$SESSION/vpn.state"
}

# get <shell code>: run with vpn-utils loaded and the record read
get() {
    PATH="$FAKES:$PATH" bash -c 'source "$0/vpn-utils"; session_record_load "$1"; '"$1" "$SRC" "$SESSION" 2> /dev/null
}

OPENVPN=(version=1 protocol=openvpn interface=tun0 started=1797400000 state=up)
WIREGUARD=(version=1 protocol=wireguard interface=wgproton0 started=1797400000 state=up
    endpoint=149.50.216.205 port=51820 address=10.2.0.2/32 dns=10.2.0.1)

echo -e "${T_BLUE}A valid record${T_NC}"
fresh "${OPENVPN[@]}"
check "an OpenVPN record loads; protocol, interface and token read back" "$(get 'echo "${SESSION_RECORD[protocol]} $(session_interface) $(session_token)"')" \
    test "$(get 'echo "${SESSION_RECORD[protocol]} $(session_interface) $(session_token)"')" = "openvpn tun0 1797400000"
fresh "${WIREGUARD[@]}"
touch "$WORK/wglink"
check "a WireGuard record loads with its endpoint and DNS" "" \
    test "$(get 'echo "$(session_interface) ${SESSION_RECORD[endpoint]}:${SESSION_RECORD[port]} ${SESSION_RECORD[dns]}"')" = "wgproton0 149.50.216.205:51820 10.2.0.1"
fresh "${WIREGUARD[@]}"
rm -f "$WORK/wglink"
check "a WireGuard record whose wgproton0 is gone is void (a leftover next to OpenVPN)" "" \
    test "$(get 'echo "${SESSION_RECORD[protocol]:-none} $(session_interface)"')" = "none tun0"
fresh version=1 protocol=openvpn interface=tun3 started=1797400000 state=pending
check "the interface comes from the record (tun3)" "" test "$(get 'session_interface')" = tun3

echo -e "${T_BLUE}Falling back to OpenVPN on tun0 (no trusted record)${T_NC}"
# fallback <name>: the record did not load; the interface is tun0
fallback() {
    check "$1" "$(get 'echo "rc=$? if=$(session_interface)"')" \
        bash -c '[[ $(PATH="$0:$PATH" bash -c "source \"\$0/vpn-utils\"; session_record_load \"\$1\" && echo loaded; session_interface" "$1" "$2" 2>/dev/null | tr "\n" " ") == "tun0 " ]]' "$FAKES" "$SRC" "$SESSION"
}
rm -rf "$SESSION"
fallback "no session directory: no record, tun0"
fresh "${OPENVPN[@]}"
rm -f "$SESSION/vpn.state"
fallback "no record file: tun0"
fresh "${OPENVPN[@]}"
touch "$WORK/user_owned"
fallback "a record the user owns is not trusted"
fresh "${OPENVPN[@]}"
chmod 770 "$SESSION"
fallback "a group-writable session directory is not trusted"
fresh "${OPENVPN[@]}"
chmod 660 "$SESSION/vpn.state"
fallback "a group-writable record is not trusted"
fresh "${OPENVPN[@]}"
mv "$SESSION/vpn.state" "$SESSION/real"
ln -s "$SESSION/real" "$SESSION/vpn.state"
fallback "a symlinked record is not trusted"
fresh version=1 protocol=openvpn interface=eth0 started=1797400000 state=up
fallback "an interface other than tunN or wgproton0 voids the record"
fresh version=1 protocol=openvpn 'interface=tun0;id' started=1797400000 state=up
fallback "an interface with tricks voids the record"
fresh version=2 protocol=openvpn interface=tun0 started=1797400000 state=up
fallback "an unknown version voids the record"
fresh version=1 protocol=ipsec interface=tun0 started=1797400000 state=up
fallback "an unknown protocol voids the record"
fresh version=1 protocol=openvpn interface=tun0 started=soon state=up
fallback "a bad start time voids the record"
fresh version=1 protocol=wireguard interface=wgproton0 started=1797400000 state=up endpoint=192.168.1.5 port=51820 address=10.2.0.2/32 dns=10.2.0.1
fallback "a WireGuard record with a private endpoint is void"
fresh version=1 protocol=wireguard interface=wgproton0 started=1797400000 state=up endpoint=149.50.216.205 port=518200 address=10.2.0.2/32 dns=10.2.0.1
fallback "a WireGuard record with a bad port is void"
fresh version=1 protocol=wireguard interface=wgproton0 started=1797400000 state=up endpoint=149.50.216.205 port=51820 address=10.2.0.2/32
fallback "a WireGuard record without DNS is void"
fresh version=1 protocol=openvpn interface=tun0 started=1797400000 state=up protocol=wireguard
fallback "a key set twice voids the record"
fresh "${OPENVPN[@]}" "unknown=1"
fallback "an unknown key voids the record"
fresh "${OPENVPN[@]}"
head -c 5000 /dev/zero | tr '\0' '#' >> "$SESSION/vpn.state"
fallback "a record over 4 KiB is not read"

echo -e "${T_BLUE}vpn_is_ours and the token${T_NC}"
fresh "${OPENVPN[@]}"
check "OpenVPN record: vpn_is_ours is openvpn_is_ours" "" \
    test "$(get 'openvpn_is_ours() { return 0; }; vpn_is_ours && echo yes; openvpn_is_ours() { return 1; }; vpn_is_ours || echo no')" = $'yes\nno'
fresh "${WIREGUARD[@]}"
touch "$WORK/wglink"
check "WireGuard record without the WireGuard checks loaded: not ours (fails closed)" "" \
    test "$(get 'openvpn_is_ours() { return 0; }; vpn_is_ours && echo yes || echo no')" = no
rm -rf "$SESSION"
check "no record: the token is the OpenVPN PID (old sessions keep their grace)" "" \
    test "$(get 'openvpn_pid_read() { echo 4242; }; session_token')" = 4242

echo -e "${T_BLUE}vpn status: the tunnel it reports${T_NC}"
# get_vpn_interface from vpn-manager, with a fake ip that shows tun0 and tun4
iface_of() {
    bash -c 'source "$0/vpn-utils"
        source <(sed -n "/^get_vpn_interface() {/,/^}/p" "$0/vpn-manager")
        ip() { case "$*" in "link show") printf "5: tun0: <UP>\n6: tun4: <UP>\n" ;; "link show tun4"|"link show tun0") return 0 ;; *) return 1 ;; esac; }
        '"$1"'
        get_vpn_interface' "$SRC" 2> /dev/null
}
check "with a record naming tun4, status reports tun4 (not the first tun)" "" \
    test "$(iface_of 'session_record_load() { SESSION_RECORD=([interface]=tun4); }')" = tun4
check "with a record naming a link that is gone, the first tun as before" "" \
    test "$(iface_of 'session_record_load() { SESSION_RECORD=([interface]=tun9); }')" = tun0
check "with no record, the first tun as before" "" \
    test "$(iface_of 'session_record_load() { return 1; }')" = tun0

echo ""
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo "  ✗ $t"; done
    exit 1
fi
exit 0
