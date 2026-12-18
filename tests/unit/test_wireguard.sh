#!/bin/bash
# ABOUTME: Tests for src/vpn-wireguard (#223 PR 1, #355): the allowlist parser for WireGuard profiles
# ABOUTME: Pure parsing on temporary files with made-up keys; nothing touches the network or a real interface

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

if [[ ! -f $SRC/vpn-wireguard ]]; then
    check "the library exists at src/vpn-wireguard" "" false
    echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
    exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Made-up keys of the right shape (44 characters of base64): never real
PRIV="cHJpdmF0ZS1rZXktZm9yLXRlc3RzLW9ubHktMDAwMDA="
PUB="cHVibGljLWtleS1mb3ItdGVzdHMtb25seS0wMDAwMDA="
PSK="cHJlc2hhcmVkLWtleS1mb3ItdGVzdHMtMDAwMDAwMDA="

# A profile like Proton's current downloads (IPv4 and IPv6 entries)
proton_profile() {
    cat << EOF
[Interface]
# Bouncing = 28
# NetShield = 1
PrivateKey = $PRIV
Address = 10.2.0.2/32, 2a07:b944::2:2/128
DNS = 10.2.0.1, 2a07:b944::2:1

[Peer]
# SE#67
PublicKey = $PUB
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = 149.50.216.205:51820
PersistentKeepalive = 25
EOF
}

# parse <file>: runs wg_profile_parse in a clean shell. Writes the record
# to $WORK/rec, the setconf text to $WORK/conf, messages to $WORK/err;
# prints the exit status
parse() {
    rm -f "$WORK/rec" "$WORK/conf" "$WORK/err"
    bash -c 'source "$0/vpn-utils" && source "$0/vpn-wireguard" && wg_profile_parse "$1" 3> "$2"' \
        "$SRC" "$1" "$WORK/conf" > "$WORK/rec" 2> "$WORK/err"
    echo $?
}

# A profile file from text; Args: $1 = name, stdin = content
profile() { cat > "$WORK/$1"; }

rec() { grep -E "^$1=" "$WORK/rec" | cut -d= -f2-; }

echo -e "${T_BLUE}A valid Proton profile${T_NC}"
proton_profile | profile good.conf
rc=$(parse "$WORK/good.conf")
check "a current Proton profile is accepted" "rc=$rc $(cat "$WORK/err")" test "$rc" = 0
check "the record holds endpoint, port, address, dns and mtu" "$(cat "$WORK/rec")" \
    bash -c '[[ $(grep -E "^(endpoint|port|address|dns|mtu)=" "$0" | sort | tr "\n" " ") == "address=10.2.0.2/32 dns=10.2.0.1 endpoint=149.50.216.205 mtu=1420 port=51820 " ]]' "$WORK/rec"
check "the IPv6 parts of Address and DNS are dropped, with a note" "$(cat "$WORK/err")" grep -qi "ipv6" "$WORK/err"
check "the private key never appears in the record or the messages" "" \
    bash -c '! grep -qF "$0" "$1" "$2"' "$PRIV" "$WORK/rec" "$WORK/err"
check "the setconf text holds the keys, endpoint, IPv4 AllowedIPs and keepalive only" "$(sed 's/= .*/= .../' "$WORK/conf")" \
    bash -c 'diff <(printf "[Interface]\nPrivateKey = %s\n\n[Peer]\nPublicKey = %s\nEndpoint = 149.50.216.205:51820\nAllowedIPs = 0.0.0.0/0\nPersistentKeepalive = 25\n" "$0" "$1") "$2" > /dev/null' "$PRIV" "$PUB" "$WORK/conf"

printf '%s\n' "[Interface]" "PrivateKey = $PRIV" "Address = 10.2.0.2/32" "DNS = 10.2.0.1" "MTU = 1500" "" \
    "[Peer]" "PublicKey = $PUB" "PresharedKey = $PSK" "AllowedIPs = 0.0.0.0/0" "Endpoint = 185.159.156.90:51820" | profile psk.conf
rc=$(parse "$WORK/psk.conf")
check "a preshared key is carried into the setconf text" "rc=$rc" grep -q "^PresharedKey = $PSK$" "$WORK/conf"
check "an MTU above 1420 is clamped to 1420" "$(rec mtu)" test "$(rec mtu)" = 1420
printf '[Interface]\r\nPrivateKey = %s\r\nAddress = 10.2.0.2/32\r\nDNS = 10.2.0.1\r\n[Peer]\r\nPublicKey = %s\r\nAllowedIPs = 0.0.0.0/0\r\nEndpoint = 185.159.156.90:51820\r\n' "$PRIV" "$PUB" | profile crlf.conf
rc=$(parse "$WORK/crlf.conf")
check "a CRLF profile is accepted, with no CR in the values" "rc=$rc $(cat -A "$WORK/rec" | head -3)" \
    bash -c '[[ $0 == 0 ]] && ! grep -q $'"'"'\r'"'"' "$1" "$2"' "$rc" "$WORK/rec" "$WORK/conf"

echo -e "${T_BLUE}Refused profiles (nothing reaches root)${T_NC}"
# refused <name> <reason pattern> <sed edit of the good profile>
refused() {
    local name=$1 pattern=$2 edit=$3 rc
    proton_profile | sed -E "$edit" | profile bad.conf
    rc=$(parse "$WORK/bad.conf")
    check "$name" "rc=$rc $(cat "$WORK/err")" \
        bash -c '[[ $0 != 0 ]] && grep -qiE "$1" "$2" && [[ ! -s $3 ]]' "$rc" "$pattern" "$WORK/err" "$WORK/conf"
}
refused "an endpoint port above 65535 (518200)" "port" 's/:51820$/:518200/'
refused "endpoint port 0" "port" 's/:51820$/:0/'
refused "a hostname endpoint" "endpoint" 's/^Endpoint = .*/Endpoint = se-67.protonvpn.net:51820/'
refused "a loopback endpoint" "endpoint" 's/^Endpoint = .*/Endpoint = 127.0.0.1:51820/'
refused "a PostUp hook (any case)" "postup|hook" 's/^DNS = .*/&\npostUP = touch \/tmp\/owned/'
refused "a Table setting" "table" 's/^DNS = .*/&\nTable = off/'
refused "an FwMark setting" "fwmark" 's/^DNS = .*/&\nFwMark = 0xca6c/'
refused "an unknown key" "unknown|not allowed" 's/^DNS = .*/&\nListenPort = 51000/'
refused "two peers" "peer" '$a\[Peer]\nPublicKey = '"$PUB"'\nAllowedIPs = 0.0.0.0/0\nEndpoint = 1.2.3.4:51820'
refused "two [Interface] sections" "interface" '1i[Interface]\nPrivateKey = '"$PRIV"
refused "a private key of the wrong shape" "key" "s/^PrivateKey = .*/PrivateKey = short==/"
refused "a public key without padding" "key" "s/^PublicKey = (.{43}).*/PublicKey = \\1A/"
refused "no DNS" "dns" '/^DNS = /d'
refused "an IPv6-only DNS" "dns" 's/^DNS = .*/DNS = 2a07:b944::2:1/'
refused "an IPv6-only Address" "address" 's/^Address = .*/Address = 2a07:b944::2:2\/128/'
refused "an address that is not a /32" "address" 's/^Address = .*/Address = 10.2.0.2\/24/'
refused "a split tunnel (AllowedIPs without 0.0.0.0/0)" "allowedips|full tunnel" 's/^AllowedIPs = .*/AllowedIPs = 10.0.0.0\/8/'
refused "no endpoint" "endpoint" '/^Endpoint = /d'

refused "a leading zero in the endpoint (octal to some readers)" "leading zero|endpoint" 's/^Endpoint = .*/Endpoint = 149.050.216.205:51820/'
refused "a leading zero in the address" "leading zero|address" 's/^Address = .*/Address = 010.2.0.2\/32/'
refused "a leading zero in DNS" "leading zero|dns" 's/^DNS = .*/DNS = 010.2.0.1/'
refused "a private-network endpoint (RFC 1918)" "endpoint" 's/^Endpoint = .*/Endpoint = 192.168.1.5:51820/'
refused "a CGNAT endpoint (100.64.0.0/10)" "endpoint" 's/^Endpoint = .*/Endpoint = 100.64.1.1:51820/'
refused "a duplicate key (a second Endpoint)" "duplicate|twice" 's/^PersistentKeepalive = .*/&\nEndpoint = 1.2.3.4:51820/'
refused "a duplicate PrivateKey" "duplicate|twice" "s/^Address = .*/&\nPrivateKey = $PRIV/"
refused "a key outside any section" "section" '1i DNS = 10.2.0.9'
refused "an IPv6-looking entry that is not IPv6" "dns|ipv6" 's/^DNS = .*/DNS = 10.2.0.1, evil:x;id/'
proton_profile | sed -E "s/^PrivateKey = .*/&\n$PRIV/" | profile keyline.conf
rc=$(parse "$WORK/keyline.conf")
check "a bare key line is refused without echoing the key" "rc=$rc $(sed 's/[A-Za-z0-9+/]\{20,\}/[long]/g' "$WORK/err")" \
    bash -c '[[ $0 != 0 ]] && ! grep -qiF "${1%?}" "$2"' "$rc" "${PRIV,,}" "$WORK/err"
proton_profile | sed -E 's/^Endpoint = (.*)$/Endpoint = \1   # Proton SE#67/' | profile comment.conf
rc=$(parse "$WORK/comment.conf")
check "a comment after a value is ignored" "rc=$rc $(cat "$WORK/err")" test "$(rec port)" = 51820
rm -f "$WORK/trace"
bash -c 'set -x; source "$0/vpn-utils" && source "$0/vpn-wireguard" && wg_profile_parse "$1" 3> /dev/null' \
    "$SRC" "$WORK/good.conf" > /dev/null 2> "$WORK/trace"
check "under set -x the key never reaches the trace" "" bash -c '! grep -qF "$0" "$1"' "$PRIV" "$WORK/trace"

refused "a reserved endpoint (TEST-NET-1, 192.0.2.0/24)" "endpoint" 's/^Endpoint = .*/Endpoint = 192.0.2.7:51820/'
refused "a reserved endpoint (benchmarking, 198.18.0.0/15)" "endpoint" 's/^Endpoint = .*/Endpoint = 198.19.1.1:51820/'
refused "a reserved endpoint (240.0.0.0/4)" "endpoint" 's/^Endpoint = .*/Endpoint = 240.1.1.1:51820/'
# A key pasted into the wrong field is refused without being echoed
for field in Address DNS Endpoint; do
    proton_profile | sed -E "s|^$field = .*|$field = $PRIV|" | profile pasted.conf
    rc=$(parse "$WORK/pasted.conf")
    check "a key pasted into $field is refused without echoing it" "rc=$rc" \
        bash -c '[[ $0 != 0 ]] && ! grep -qF "${1:8}" "$2"' "$rc" "$PRIV" "$WORK/err"
done

ln -s "$WORK/good.conf" "$WORK/link.conf"
rc=$(parse "$WORK/link.conf")
check "a symlinked profile is refused" "rc=$rc" bash -c '[[ $0 != 0 && ! -s $1 ]]' "$rc" "$WORK/conf"
{
    proton_profile
    head -c 70000 /dev/zero | tr '\0' '#'
    echo
} | profile big.conf
rc=$(parse "$WORK/big.conf")
check "a profile over 64 KiB is refused" "rc=$rc" bash -c '[[ $0 != 0 && ! -s $1 ]]' "$rc" "$WORK/conf"
rc=$(parse "$WORK/missing.conf")
check "a missing profile is refused" "rc=$rc" test "$rc" != 0

echo -e "${T_BLUE}The session record writer (vpn-utils)${T_NC}"
record() { bash -c 'source "$0/vpn-utils" && session_record_text "$@"' "$SRC" "$@" 2> /dev/null; }
out=$(record wireguard wgproton0 1797400000 pending endpoint=149.50.216.205 port=51820)
check "a valid record is printed in order" "$out" \
    test "$out" = $'version=1\nprotocol=wireguard\ninterface=wgproton0\nstarted=1797400000\nstate=pending\nendpoint=149.50.216.205\nport=51820'
# bad <name> <args...>: the writer prints nothing and fails
bad() {
    local name=$1 out rc=0
    shift
    out=$(record "$@") || rc=$?
    check "$name" "rc=$rc out=$out" bash -c '[[ $0 != 0 && -z $1 ]]' "$rc" "$out"
}
bad "an unknown protocol is refused" ipsec tun0 1797400000 up
bad "an interface other than tunN or wgproton0 is refused" openvpn eth0 1797400000 up
bad "an interface name with tricks is refused" openvpn 'tun0;id' 1797400000 up
bad "a non-numeric start is refused" openvpn tun0 soon up
bad "an unknown state is refused" openvpn tun0 1797400000 maybe
bad "an extra value with a newline is refused" openvpn tun0 1797400000 up $'dns=1.1.1.1\nstate=up'
bad "an extra value with spaces or shell characters is refused" openvpn tun0 1797400000 up 'dns=$(id)'

echo -e "${T_BLUE}Read as the user when root acts for one (#361)${T_NC}"
mkdir -p "$WORK/asbin"
printf '#!/bin/bash\necho "$*" >> "%s/runuser.log"\n[[ $1 == -u ]] || exit 9\nshift 3\nexec "$@"\n' "$WORK" > "$WORK/asbin/runuser"
chmod +x "$WORK/asbin/runuser"
rm -f "$WORK/runuser.log"
rc=$(PATH="$WORK/asbin:$PATH" WG_READ_AS_USER=alice parse "$WORK/good.conf")
check "with WG_READ_AS_USER the profile is read as that user (runuser), and parses" "rc $rc; $(cat "$WORK/runuser.log" 2> /dev/null)" \
    bash -c '[[ $0 == 0 ]] && grep -q "^-u alice -- head -c" "$1/runuser.log"' "$rc" "$WORK"
rc=$(PATH="$WORK/asbin:$PATH" WG_READ_AS_USER='root' parse "$WORK/good.conf")
check "reading 'as root' is refused" "rc $rc" test "$rc" -ne 0
rc=$(PATH="$WORK/asbin:$PATH" WG_READ_AS_USER='a;id' parse "$WORK/good.conf")
check "a user name with shell characters is refused" "rc $rc" test "$rc" -ne 0

echo ""
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo "  ✗ $t"; done
    exit 1
fi
exit 0
