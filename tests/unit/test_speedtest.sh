#!/bin/bash
# ABOUTME: Tests for vpn speedtest (src/vpn-speedtest, #297): the run, measuring through the tunnel, the restore trap
# ABOUTME: A copy of the script beside fake vpn-connector/vpn-manager; fake curl, ip, getent and pgrep; nothing connects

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

if [[ ! -f $SRC/vpn-speedtest ]]; then
    check "the command exists at src/vpn-speedtest" "" false
    echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
    exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
BIN="$WORK/bin"      # the script and its libraries, beside fake siblings
FAKES="$WORK/fakes"  # fake system tools, first on PATH
STATE="$WORK/fstate" # fake state (what is connected, call log)
LOC="$WORK/home/.config/vpn/locations"
VSTATE="$WORK/home/.local/state/vpn"
CALLS="$STATE/calls"

setup() {
    rm -rf "${BIN:?}" "${FAKES:?}" "${STATE:?}" "${WORK:?}/home" "${WORK:?}/run"
    mkdir -p "$BIN" "$FAKES" "$STATE" "$LOC" "$VSTATE" "$WORK/run"
    chmod 700 "$VSTATE" "$WORK/run"
    cp "$SRC/vpn-speedtest" "$SRC/vpn-throughput" "$SRC/vpn-quarantine" "$SRC/vpn-colors" "$BIN/"
    for n in se-1 se-2 dk-1; do printf 'client\nremote 203.0.113.7 1194\n' > "$LOC/$n.ovpn"; done
    : > "$CALLS"

    # vpn-connector custom <path>: "connects" (tun0 up), records last_profile
    # as the real connector does; fails for a path in $STATE/connect_fails
    cat > "$BIN/vpn-connector" << 'EOF'
#!/bin/bash
echo "connect $*" >> "$CALLS"
[[ $1 == custom ]] || exit 2
grep -qxF -- "$2" "$STATE/connect_fails" 2> /dev/null && exit 1
[[ -e $STATE/connect_blocks ]] && sleep 30
[[ -e $STATE/connected ]] && exit 1 # one VPN at a time, OpenVPN or WireGuard
echo "$2" > "$STATE/connected"
printf '%s\n' "$2" > "$XDG_STATE_HOME/vpn/last_profile"
sha256sum "$2" | cut -d' ' -f1 > "$XDG_STATE_HOME/vpn/last_profile.sha256"
exit 0
EOF
    # vpn-manager stop: "disconnects" and turns the kill switch off, unless
    # $STATE/stop_fails exists. With $STATE/stop_untracked it says it stopped,
    # and turns the kill switch off, but the connection stays (a wgproton0
    # without a session record)
    cat > "$BIN/vpn-manager" << 'EOF'
#!/bin/bash
echo "manager $*" >> "$CALLS"
[[ -e $STATE/stop_fails ]] && exit 1
[[ -e $STATE/stop_slow ]] && sleep 1
echo off > "$STATE/kill_switch"
[[ -e $STATE/stop_untracked ]] && exit 0
[[ $1 == stop ]] && rm -f "$STATE/connected"
exit 0
EOF
    # vpn-kill-switch is-enabled: whether $STATE/kill_switch says "on"
    printf '#!/bin/bash\n[[ $1 == is-enabled ]] && grep -qx on "$STATE/kill_switch" 2> /dev/null\n' > "$BIN/vpn-kill-switch"
    # pgrep -x openvpn: running while connected with an OpenVPN profile
    cat > "$FAKES/pgrep" << 'EOF'
#!/bin/bash
[[ -e $STATE/connected && $(cat "$STATE/connected") != *.conf ]] && echo 4242
EOF
    # ip: tun0 up while connected with OpenVPN, wgproton0 with WireGuard (a
    # .conf profile); route get <ip> through tun0 unless $STATE/route_outside
    cat > "$FAKES/ip" << 'EOF'
#!/bin/bash
args=" $* "
connected=$(cat "$STATE/connected" 2> /dev/null)
if [[ $args == *" link show "*wgproton0* ]]; then
    [[ $connected == *.conf ]] || exit 1
    echo "29: wgproton0: <POINTOPOINT,NOARP,UP,LOWER_UP> mtu 1420"
elif [[ $args == *" link show "* ]]; then
    [[ -n $connected && $connected != *.conf ]] || exit 0
    echo "28: tun0: <POINTOPOINT,UP,LOWER_UP> mtu 1500"
elif [[ $args == *" route get "* ]]; then
    if [[ -e $STATE/route_outside ]]; then echo "${*: -1} via 172.20.10.1 dev wlan0"; else echo "${*: -1} dev tun0 src 10.96.0.5"; fi
fi
exit 0
EOF
    # getent ahostsv4 <host>: one address
    printf '#!/bin/bash\necho "203.0.113.50 STREAM $3"\n' > "$FAKES/getent"
    # curl: records its arguments; prints "<size> <speed B/s> <http> <connect s>"
    # for the connected profile from $STATE/speed.<name> ("<down B/s> <up B/s>"),
    # 25 MB downloaded / 10 MB uploaded; it waits while $STATE/curl_hangs exists
    cat > "$FAKES/curl" << 'EOF'
#!/bin/bash
echo "curl $*" >> "$CALLS"
while [[ -e $STATE/curl_hangs ]]; do sleep 0.2; done
cat > /dev/null 2>&1 < /dev/stdin &
name=$(basename "$(cat "$STATE/connected" 2> /dev/null)" .ovpn)
read -r down up < "$STATE/speed.$name" 2> /dev/null || { down=0 up=0; }
if [[ " $* " == *" --data-binary "* ]]; then
    echo "10000000 $up 200 0.042"
else
    echo "25000000 $down 200 0.042"
fi
EOF
    chmod +x "$BIN"/* "$FAKES"/*
    # 12.5 MB/s = 100 Mbit/s; 2.5 MB/s = 20 Mbit/s
    echo "12500000 2500000" > "$STATE/speed.se-1"
    echo "1250000 250000" > "$STATE/speed.se-2"
    echo "12500000 2500000" > "$STATE/speed.dk-1"
}

# Run the copied script. Prints its output and "rc=<status>".
speedtest() {
    env -i PATH="$FAKES:/usr/bin:/bin" HOME="$WORK/home" XDG_STATE_HOME="$WORK/home/.local/state" \
        XDG_RUNTIME_DIR="$WORK/run" XDG_CONFIG_HOME="$WORK/home/.config" LOCATIONS_DIR="$LOC" \
        STATE="$STATE" CALLS="$CALLS" NO_COLOR=1 VPN_ACCESSIBLE_MODE=0 ${SPEEDTEST_DOWN_URL:+SPEEDTEST_DOWN_URL="$SPEEDTEST_DOWN_URL"} \
        "$BASH" "$BIN/vpn-speedtest" "$@" 2>&1
    echo "rc=$?"
}

hist() { cat "$VSTATE/throughput.tsv" 2> /dev/null; }

echo -e "${T_BLUE}A run over named profiles, starting disconnected${T_NC}"
setup
sha_before=$(cd "$LOC" && find . -type f -exec sha256sum {} + | sort)
out=$(speedtest se-1 se-2)
check "rc 0" "$out" grep -q '^rc=0$' <<< "$out"
check "each profile is connected, measured, then disconnected" "$(cat "$CALLS")" \
    bash -c '[[ $(grep -E "^(connect|manager)" "$0" | tr "\n" "|") == "connect custom $1/se-1.ovpn|manager stop|connect custom $1/se-2.ovpn|manager stop|" ]]' "$CALLS" "$LOC"
check "the history has one line per profile, in Mbit/s" "$(hist)" \
    bash -c '[[ $(cut -f2,3 <<< "$0" | tr "\t\n" ":|") == "se-1:100.0|se-2:10.0|" ]]' "$(hist)"
check "curl is bound to the tunnel, https only, pinned to the resolved address, no proxy" "$(grep '^curl' "$CALLS" | head -1)" \
    bash -c 'l=$(grep "^curl" "$0" | head -1); [[ $l == *"--interface tun0"* && $l == *"--proto =https"* && $l == *"--resolve speed.cloudflare.com:443:203.0.113.50"* && $l == *"--noproxy"* && $l == *"--fail"* ]]' "$CALLS"
check "no upload without --upload" "" bash -c '! grep -q -- "--data-binary" "$0"' "$CALLS"
check "without --upload, the report says how to measure the upload" "$out" grep -q "add --upload" <<< "$out"
check "no stray shell errors in the output (a broken pipe while finding profiles)" "$out" \
    bash -c '! grep -qiE "broken pipe|write error" <<< "$0"' "$out"
check "back to the start: disconnected" "" test ! -e "$STATE/connected"
check "the lock is released" "" bash -c 'exec 7>> "$0" && flock -n 7' "$WORK/run/vpn/vpn_speedtest.lock"
sha_after=$(cd "$LOC" && find . -type f -exec sha256sum {} + | sort)
check "the profile files are byte-identical" "" test "$sha_before" = "$sha_after"

echo -e "${T_BLUE}Starting connected: the original connection and last_profile come back${T_NC}"
setup
echo "$LOC/dk-1.ovpn" > "$STATE/connected"
printf '%s\n' "$LOC/dk-1.ovpn" > "$VSTATE/last_profile"
echo "ORIGINAL-HASH" > "$VSTATE/last_profile.sha256"
out=$(speedtest se-1)
check "after the run it reconnects to the original profile" "$(cat "$CALLS")" \
    bash -c '[[ $(grep "^connect" "$0" | tail -1) == "connect custom $1/dk-1.ovpn" && $(cat "$2") == "$1/dk-1.ovpn" ]]' "$CALLS" "$LOC" "$STATE/connected"
check "last_profile and its hash are restored byte for byte" "" \
    bash -c '[[ $(cat "$0/last_profile") == "$1/dk-1.ovpn" && $(cat "$0/last_profile.sha256") == ORIGINAL-HASH ]]' "$VSTATE" "$LOC"
check "the restore comes before the report, and says it is back" "$out" \
    bash -c 'r=$(grep -n "^Reconnecting to dk-1" <<< "$0" | cut -d: -f1); b=$(grep -n "^Back on dk-1" <<< "$0" | cut -d: -f1); p=$(grep -n "^Profile" <<< "$0" | cut -d: -f1); [[ -n $r && -n $b && -n $p && $r -lt $b && $b -lt $p ]]' "$out"

echo -e "${T_BLUE}Starting connected with WireGuard (#418)${T_NC}"
# connected_to <profile file>: as the connector leaves it
connected_to() {
    setup
    printf '[Interface]\n[Peer]\nEndpoint = 203.0.113.8:51820\n' > "$LOC/wg-1.conf"
    echo "$LOC/$1" > "$STATE/connected"
    printf '%s\n' "$LOC/$1" > "$VSTATE/last_profile"
    echo "ORIGINAL-HASH" > "$VSTATE/last_profile.sha256"
}
connected_to wg-1.conf
out=$(speedtest se-1 se-2)
check "WireGuard is stopped first, each profile is tested, then it is reconnected" "$(cat "$CALLS")" \
    bash -c '[[ $(grep -E "^(connect|manager)" "$0" | tr "\n" "|") == "manager stop|connect custom $1/se-1.ovpn|manager stop|connect custom $1/se-2.ovpn|manager stop|connect custom $1/wg-1.conf|" ]]' "$CALLS" "$LOC"
check "both profiles are measured, none skipped" "$out $(hist)" \
    bash -c '[[ $(cut -f2 <<< "$0" | tr "\n" " ") == "se-1 se-2 " && $1 != *skipped* && $1 == *"rc=0"* ]]' "$(hist)" "$out"
check "it says WireGuard is back, by its profile's name" "$out" \
    bash -c '[[ $0 == *"Reconnecting to wg-1..."*"Back on wg-1."* ]]' "$out"
check "last_profile and its hash are restored byte for byte (WireGuard)" "" \
    bash -c '[[ $(cat "$0/last_profile") == "$1/wg-1.conf" && $(cat "$0/last_profile.sha256") == ORIGINAL-HASH ]]' "$VSTATE" "$LOC"
# WireGuard is not taken down when there is no way back to it
printf '[Interface]\n' > "$WORK/outside.conf"
for last in "$WORK/elsewhere/gone.conf" "$WORK/outside.conf" wg-1.conf; do
    connected_to wg-1.conf
    printf '%s\n' "$last" > "$VSTATE/last_profile"
    out=$(speedtest se-1)
    check "WireGuard up, last_profile is ${last##*/tmp.*/}: refused, still connected" "$out $(cat "$CALLS")" \
        bash -c '[[ $0 == *"profile is unknown"*"vpn disconnect"*"rc=1"* && -e $2 ]] && ! grep -qE "^(connect|manager)" "$1"' "$out" "$CALLS" "$STATE/connected"
done

echo -e "${T_BLUE}The kill switch: the run turns it off, and says so${T_NC}"
NOTE="Turn it on again with: vpn kill-switch on"
for profile in dk-1.ovpn wg-1.conf; do
    connected_to "$profile"
    echo on > "$STATE/kill_switch"
    out=$(speedtest se-1)
    check "it was on, started from $profile: said once, after the reconnect" "$out" \
        bash -c '[[ $0 == *"Back on"*"$1"* && $(grep -cF "$1" <<< "$0") -eq 1 ]]' "$out" "$NOTE"
done
connected_to wg-1.conf
out=$(speedtest se-1)
check "it was off: nothing about it" "$out" bash -c '[[ $0 != *"kill switch"* ]]' "$out"
connected_to wg-1.conf
echo on > "$STATE/kill_switch"
touch "$STATE/stop_untracked"
out=$(speedtest se-1)
check "a disconnect that says it worked while WireGuard stays up: rc 1, nothing connects" "$out $(cat "$CALLS")" \
    bash -c '[[ $0 == *"could not be stopped"*"rc=1"* && $0 != *Reconnecting* ]] && ! grep -q "^connect" "$1"' "$out" "$CALLS"
check "and it says that the kill switch went off" "$out" grep -qF "$NOTE" <<< "$out"

# A connection that can't be stopped: nothing is tested, nothing reconnected
for proto in OpenVPN:dk-1.ovpn WireGuard:wg-1.conf; do
    connected_to "${proto#*:}"
    touch "$STATE/stop_fails"
    out=$(speedtest se-1 se-2)
    check "${proto%:*} can't be stopped: it says so, rc 1, nothing connects" "$out $(cat "$CALLS")" \
        bash -c '[[ $0 == *"could not be stopped"*"rc=1"* && $0 != *skipped* && $0 != *Reconnecting* ]] && ! grep -q "^connect" "$1"' "$out" "$CALLS"
    check "${proto%:*} can't be stopped: the lock and the saved copy are gone" "$(ls "$WORK/run/vpn")" \
        bash -c 'exec 7>> "$0/vpn_speedtest.lock" && flock -n 7 && ! compgen -G "$0/speedtest.*" > /dev/null' "$WORK/run/vpn"
done

echo -e "${T_BLUE}Upload, failures and the route check${T_NC}"
setup
out=$(speedtest --upload se-1)
check "--upload measures the upload too" "$(hist)" bash -c '[[ $(cut -f4 <<< "$0") == 20.0 ]]' "$(hist)"
setup
echo "$LOC/se-2.ovpn" > "$STATE/connect_fails"
out=$(speedtest se-1 se-2 dk-1)
check "a profile that fails to connect is skipped; the others are measured" "$(hist)" \
    bash -c '[[ $(cut -f2 <<< "$0" | tr "\n" " ") == "se-1 dk-1 " && $1 == *"se-2"* ]]' "$(hist)" "$out"
setup
touch "$STATE/route_outside"
out=$(speedtest se-1)
check "the target does not route through the tunnel: nothing measured, no curl" "$out" \
    bash -c '[[ -z $(cat "$0" 2> /dev/null) ]] && ! grep -q "^curl" "$1"' "$VSTATE/throughput.tsv" "$CALLS"

setup
out=$(speedtest se-1)
check "the RTT (curl's connect time) is recorded" "$(hist)" bash -c '[[ $(cut -f5 <<< "$0") == 42 ]]' "$(hist)"
setup
echo "$LOC/dk-1.ovpn" > "$STATE/connected"
printf '%s\n' "$LOC/dk-1.ovpn" > "$VSTATE/last_profile"
echo "$LOC/dk-1.ovpn" > "$STATE/connect_fails"
out=$(speedtest se-1)
check "a failed reconnect to the original profile is reported and never recorded as a measurement" "$out; $(hist)" \
    bash -c '[[ $0 == *"Could not reconnect"* ]] && ! grep -q "dk-1" <<< "$1"' "$out" "$(hist)"
check "and it names that profile, not a command that chooses another" "$out" \
    bash -c '[[ $0 == *"vpn custom"*"dk-1.ovpn"* && $0 != *"vpn connect"* ]]' "$out"
setup
echo "$LOC/gone.ovpn" > "$STATE/connected"
printf '%s\n' "$WORK/elsewhere/gone.ovpn" > "$VSTATE/last_profile"
out=$(speedtest se-1)
check "connected but the original profile is unknown: it says so" "$out" grep -q "original profile" <<< "$out"
check "and it names vpn reconnect, which stays on Secure Core" "$out" grep -q "vpn reconnect" <<< "$out"
setup
echo "$LOC/gone.ovpn" > "$STATE/connected"
rm -f "$VSTATE/last_profile" "$VSTATE/last_profile.sha256"
out=$(speedtest se-1)
check "connected without a record: it names vpn secure too, as reconnect can't know" "$out" \
    bash -c '[[ $0 == *"original profile is unknown"*"vpn secure"* ]]' "$out"
check "and the measured profile is not left as the last connection" "$(ls "$VSTATE")" test ! -e "$VSTATE/last_profile"
setup
printf 'client\nremote 192.0.2.10 1194\n' > "$LOC/dk 1;x.ovpn"
echo "$LOC/dk 1;x.ovpn" > "$STATE/connected"
printf '%s\n' "$LOC/dk 1;x.ovpn" > "$VSTATE/last_profile"
echo "$LOC/dk 1;x.ovpn" > "$STATE/connect_fails"
out=$(speedtest se-1)
rm -f "$LOC/dk 1;x.ovpn"
check "a path with a space or ; is quoted for pasting" "$out" grep -qF 'dk\ 1\;x.ovpn' <<< "$out"
setup
ln -s "$WORK/outside.ovpn" "$LOC/zz-link.ovpn"
printf 'client\nremote 203.0.113.9 1194\n' > "$WORK/outside.ovpn"
out=$(speedtest --all --yes)
check "--all only takes profiles inside the locations directory" "$(grep '^connect' "$CALLS")" \
    bash -c '! grep -q "zz-link" "$0"' "$CALLS"
setup
out=$(
    env -i PATH="$FAKES:/usr/bin:/bin" HOME="$WORK/home" XDG_STATE_HOME="$WORK/home/.local/state" \
        LOCATIONS_DIR="$LOC" STATE="$STATE" CALLS="$CALLS" "$BASH" "$BIN/vpn-speedtest" se-1 2>&1
    echo "rc=$?"
)
check "no XDG_RUNTIME_DIR: refused (no predictable /tmp lock)" "$out" \
    bash -c '[[ $0 == *rc=1* && $0 == *XDG_RUNTIME_DIR* ]] && ! grep -q "^connect" "$1"' "$out" "$CALLS"

echo -e "${T_BLUE}Refusals${T_NC}"
setup
out=$(speedtest no-such-1)
check "an unknown profile: rc 1, nothing connects" "$out" bash -c '[[ $0 == *rc=1* ]] && ! grep -q "^connect" "$1"' "$out" "$CALLS"
setup
out=$(SPEEDTEST_DOWN_URL=http://example.com/x speedtest se-1)
check "a URL that is not https is refused before anything connects" "$out" \
    bash -c '[[ $0 == *rc=1* && $0 == *https* ]] && ! grep -q "^connect" "$1"' "$out" "$CALLS"
setup
out=$(speedtest --all < /dev/null)
check "--all without --yes and no answer: declined, nothing connects" "$out" \
    bash -c '[[ $0 == *rc=1* ]] && ! grep -q "^connect" "$1"' "$out" "$CALLS"
setup
mkdir -p "$WORK/run/vpn"
(
    exec 7>> "$WORK/run/vpn/vpn_speedtest.lock"
    flock 7
    sleep 5
) &
holder=$!
sleep 0.3
out=$(speedtest se-1)
kill "$holder" 2> /dev/null
wait "$holder" 2> /dev/null
check "a second run while one holds the lock: refused" "$out" \
    bash -c '[[ $0 == *rc=1* && $0 == *"already running"* ]] && ! grep -q "^connect" "$1"' "$out" "$CALLS"

echo -e "${T_BLUE}Interrupted (TERM) mid-run: everything is put back${T_NC}"
setup
echo "$LOC/dk-1.ovpn" > "$STATE/connected"
printf '%s\n' "$LOC/dk-1.ovpn" > "$VSTATE/last_profile"
echo "ORIGINAL-HASH" > "$VSTATE/last_profile.sha256"
touch "$STATE/curl_hangs"
(speedtest se-1 se-2 > "$WORK/term.out") &
runner=$!
for _ in $(seq 50); do
    grep -q '^curl' "$CALLS" 2> /dev/null && break
    sleep 0.1
done
term_start=$(date +%s%N)
pkill -TERM -f "$BIN/vpn-speedtest" 2> /dev/null
for _ in $(seq 100); do
    kill -0 "$runner" 2> /dev/null || break
    sleep 0.1
done
term_ms=$((($(date +%s%N) - term_start) / 1000000))
rm -f "$STATE/curl_hangs"
out=$(cat "$WORK/term.out")
check "TERM: exit code 143" "$out" grep -q '^rc=143$' <<< "$out"
check "TERM during a transfer is handled at once (not after the transfer)" "${term_ms} ms" test "$term_ms" -lt 4000
check "TERM: reconnected to the original profile, last_profile restored" "$(cat "$CALLS")" \
    bash -c '[[ $(grep "^connect" "$0" | tail -1) == "connect custom $1/dk-1.ovpn" && $(cat "$2/last_profile.sha256") == ORIGINAL-HASH ]]' "$CALLS" "$LOC" "$VSTATE"
check "TERM: the lock is released" "" bash -c 'exec 7>> "$0" && flock -n 7' "$WORK/run/vpn/vpn_speedtest.lock"
check "TERM during a transfer: the restore is shown (not swallowed by the transfer's redirect)" "$out" \
    grep -q "^Reconnecting to dk-1" <<< "$out"
check "TERM during a transfer: no temporary measurement file is left" "$(ls "$WORK/run/vpn")" \
    bash -c '! compgen -G "$0/measure.*" > /dev/null' "$WORK/run/vpn"

setup
echo "$LOC/dk-1.ovpn" > "$STATE/connected"
printf '%s\n' "$LOC/dk-1.ovpn" > "$VSTATE/last_profile"
touch "$STATE/connect_blocks"
(speedtest se-1 > "$WORK/term.out") &
runner=$!
for _ in $(seq 50); do
    grep -q "^connect custom $LOC/se-1.ovpn" "$CALLS" 2> /dev/null && break
    sleep 0.1
done
sleep 0.2
rm -f "$STATE/connect_blocks"
pkill -TERM -f "$BIN/vpn-speedtest" 2> /dev/null
for _ in $(seq 100); do
    kill -0 "$runner" 2> /dev/null || break
    sleep 0.1
done
out=$(cat "$WORK/term.out")
check "TERM during a connect: the restore is shown and done" "$out" \
    bash -c '[[ $0 == *"Reconnecting to dk-1"* && $(grep "^connect" "$1" | tail -1) == "connect custom $2/dk-1.ovpn" ]]' "$out" "$CALLS" "$LOC"

# Started from WireGuard. TERM, not INT: a suite started in the background
# ignores INT, and both run on_exit
connected_to wg-1.conf
touch "$STATE/curl_hangs"
(speedtest se-1 se-2 > "$WORK/term.out") &
runner=$!
for _ in $(seq 50); do
    grep -q '^curl' "$CALLS" 2> /dev/null && break
    sleep 0.1
done
pkill -TERM -f "$BIN/vpn-speedtest" 2> /dev/null
for _ in $(seq 100); do
    kill -0 "$runner" 2> /dev/null || break
    sleep 0.1
done
out=$(cat "$WORK/term.out")
check "TERM, started from WireGuard: it is reconnected, last_profile restored" "$out $(cat "$CALLS")" \
    bash -c '[[ $0 == *"Back on wg-1."*"rc=143"* && $(grep "^connect" "$1" | tail -1) == "connect custom $2/wg-1.conf" && $(cat "$3/last_profile.sha256") == ORIGINAL-HASH ]]' "$out" "$CALLS" "$LOC" "$VSTATE"

# The signal comes while the original connection is being stopped
connected_to wg-1.conf
touch "$STATE/stop_slow"
(speedtest se-1 > "$WORK/term.out") &
runner=$!
for _ in $(seq 50); do
    grep -q '^manager stop' "$CALLS" 2> /dev/null && break
    sleep 0.1
done
pkill -TERM -f "$BIN/vpn-speedtest" 2> /dev/null
wait "$runner"
out=$(cat "$WORK/term.out")
check "TERM while WireGuard is being stopped: it is reconnected, nothing tested" "$out $(cat "$CALLS")" \
    bash -c '[[ $0 == *"Back on wg-1."*"rc=143"* && $(grep "^connect" "$1") == "connect custom $2/wg-1.conf" ]]' "$out" "$CALLS" "$LOC"

echo -e "${T_BLUE}--report (history only, nothing connects)${T_NC}"
setup
now=$(date +%s)
mkdir -p "$VSTATE"
for p in a-1 b-1 c-1; do printf '%s\t%s\t100.0\t\t\n%s\t%s\t100.0\t\t\n' "$((now - 86400))" "$p" "$now" "$p"; done > "$VSTATE/throughput.tsv"
printf '%s\tslow-1\t5.0\t\t\n%s\tslow-1\t5.0\t\t\n' "$((now - 86400))" "$now" >> "$VSTATE/throughput.tsv"
chmod 600 "$VSTATE/throughput.tsv"
out=$(speedtest --report)
check "--report lists the medians and proposes slow-1 with the command to quarantine it" "$out" \
    bash -c '[[ $0 == *"slow-1"* && $0 == *"vpn profiles quarantine slow-1"* && $0 == *rc=0* ]]' "$out"
check "--report connects nothing" "" bash -c '! grep -q "^connect" "$0"' "$CALLS"

echo
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
