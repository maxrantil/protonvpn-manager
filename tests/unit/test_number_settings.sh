#!/bin/bash
# ABOUTME: Number settings are read as decimal (#414): 010 is 10 and 08 is 8, never octal; nonsense gives the default
# ABOUTME: Real scripts and functions with stubbed ping, timeout, xargs and curl; no network, no VPN

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC="$PROJECT_ROOT/src"
HOOK="$PROJECT_ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"

TESTS_RUN=0
TESTS_PASSED=0
T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_BLUE='\033[1;34m'
T_NC='\033[0m'

# check <name> <wanted> <got>
check() {
    TESTS_RUN=$((TESTS_RUN + 1))
    if [[ $3 == "$2" ]]; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        echo -e "  ${T_GREEN}✓${T_NC} $1"
    else
        echo -e "  ${T_RED}✗${T_NC} $1"
        echo "    wanted: $2"
        echo "    got:    $3"
    fi
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" XDG_RUNTIME_DIR="$WORK/run" XDG_STATE_HOME="$WORK/home/.local/state"
# vpn-manager writes its settings below XDG_CONFIG_HOME: never the real one
export XDG_CONFIG_HOME="$HOME/.config"
export VPN_CONFIG_DIR="$HOME/.config/vpn" LOCATIONS_DIR="$HOME/.config/vpn/locations" NO_COLOR=1 VPN_ACCESSIBLE_MODE=0
# In this locale [0-9] matches a superscript 2 as well; not in C.UTF-8. Where
# it isn't installed, the checks with 1² prove less
if locale -a 2> /dev/null | grep -qix 'en_US.utf-\?8'; then
    export LC_ALL=en_US.UTF-8
fi
CONFIG="$VPN_CONFIG_DIR/config"
CACHE="$XDG_STATE_HOME/vpn/vpn_performance.cache"
mkdir -p "$LOCATIONS_DIR" "$XDG_RUNTIME_DIR" "$XDG_STATE_HOME/vpn" "$WORK/bin"
chmod 700 "$XDG_RUNTIME_DIR" "$XDG_STATE_HOME/vpn" "$VPN_CONFIG_DIR"
printf 'client\nremote 192.0.2.10 1194\n' > "$LOCATIONS_DIR/se-1.ovpn"

HUGE=99999999999999999999
# each <name> <function> <default>: the function prints what a value gives.
# Its stderr is part of the output: a bash error fails the check.
each() {
    check "$1: 08 is 8" 8 "$("$2" 08 2>&1)"
    check "$1: 010 is 10" 10 "$("$2" 010 2>&1)"
    check "$1: a 20-digit number gives the default" "$3" "$("$2" $HUGE 2>&1)"
    check "$1: 1² gives the default" "$3" "$("$2" "1²" 2>&1)"
    check "$1: a word gives the default" "$3" "$("$2" "a[0]" 2>&1)"
}

echo -e "${T_BLUE}Settings in the config file${T_NC}"
# connector <snippet>: runs it with the connector's functions
connector() {
    "$BASH" -c 'source "$0/vpn-connector" > /dev/null 2>&1; set +e; '"$1" "$SRC"
}
# The connect loop never connects; it sleeps 10 times a second
connect_timeout() {
    echo "CONNECT_TIMEOUT=$1" > "$CONFIG"
    connector 'polls=0; sleep() { polls=$((polls + 1)); }
        check_authentication_failure() { :; }; check_connection_progress() { echo in_progress; }
        monitor_connection_establishment_with_backoff se-1 > /dev/null; echo "$((polls / 10))"'
}
failover_servers() {
    echo "FAILOVER_SERVERS=$1" > "$CONFIG"
    connector failover_count
}
# The cache age each kind of connect passes on
CACHE_AGE='find_profiles_by_country() { printf "/x/ch-se-1.ovpn\n/x/ch-se-2.ovpn\n"; }
    detect_secure_core_profiles() { find_profiles_by_country; }
    select_fastest_profile() { cat > /dev/null; echo "$1" >&3; echo /x/ch-se-1.ovpn; }
    connect_with_failover() { cat > /dev/null; }; connect_to_profile() { :; }; '
country_cache_age() {
    echo "LATENCY_CACHE_MAX_AGE=$1" > "$CONFIG"
    connector "$CACHE_AGE connect_by_country 3>&1 > /dev/null"
}
secure_cache_age() {
    echo "LATENCY_CACHE_MAX_AGE=$1" > "$CONFIG"
    connector "$CACHE_AGE secure_core_connect 3>&1 > /dev/null"
}
each CONNECT_TIMEOUT connect_timeout 35
each FAILOVER_SERVERS failover_servers 3
each "LATENCY_CACHE_MAX_AGE, by country" country_cache_age 900
each "LATENCY_CACHE_MAX_AGE, Secure Core" secure_cache_age 900
check "CONNECT_TIMEOUT: 04 is still below its minimum" 35 "$(connect_timeout 04 2>&1)"
check "FAILOVER_SERVERS: 011 is still above its maximum" 3 "$(failover_servers 011 2>&1)"
check "LATENCY_CACHE_MAX_AGE: 0 still means no cache" 0 "$(country_cache_age 0 2>&1)"

echo -e "${T_BLUE}Settings in the environment${T_NC}"
# Stubs that say what they were given: xargs its -P, ping its -c, timeout its
# limit. xargs reads its input to the end: where SIGPIPE is ignored, as in
# CI, its writer would report a broken pipe
printf '#!/bin/bash\nwhile [[ $1 != -P ]]; do shift; done\necho "$2" > "%s/jobs"\ncat > /dev/null\n' "$WORK" > "$WORK/bin/xargs"
printf '#!/bin/bash\nwhile [[ $1 != -c ]]; do shift; done\necho "$2" >> "%s/pings"\nexit 1\n' "$WORK" > "$WORK/bin/ping"
printf '#!/bin/bash\necho "$1" >> "%s/limits"\nshift\n[[ $1 == ping ]] && "$@"\nexit 1\n' "$WORK" > "$WORK/bin/timeout"
chmod +x "$WORK/bin"/*
latency() {
    : > "$WORK/pings"
    : > "$WORK/limits"
    PATH="$WORK/bin:$PATH" "$BASH" "$SRC/best-vpn-profile" "$@" > /dev/null
}
jobs_used() {
    : > "$WORK/jobs"
    VPN_LATENCY_JOBS=$1 latency rank <<< "$LOCATIONS_DIR/se-1.ovpn" 2>&1 | grep -v '^Note: no server answered ping'
    cat "$WORK/jobs"
}
pings_used() {
    VPN_LATENCY_PINGS=$1 latency __measure "192.0.2.10 1194"
    # The time limit around ping is the count and 2 seconds
    [[ $(head -1 "$WORK/limits") == $(($(cat "$WORK/pings") + 2)) ]] || echo "the limit does not match"
    cat "$WORK/pings"
}
tcp_timeout_used() {
    VPN_LATENCY_TCP_TIMEOUT=$1 latency __measure "192.0.2.10 1194"
    tail -1 "$WORK/limits"
}
each VPN_LATENCY_JOBS jobs_used 16
each VPN_LATENCY_PINGS pings_used 3
each VPN_LATENCY_TCP_TIMEOUT tcp_timeout_used 2
check "VPN_LATENCY_TCP_TIMEOUT: 00 is not 'no limit'" 2 "$(tcp_timeout_used 00 2>&1)"

# The speedtest, all but its main call; prints curl's limit, checked
# against the one around it (15 seconds more)
speedtest_seconds() {
    local copy="$WORK/speedtest"
    mkdir -p "$copy"
    command cp -f "$SRC"/vpn-{throughput,quarantine,colors} "$copy/"
    sed '$d' "$SRC/vpn-speedtest" > "$copy/vpn-speedtest"
    SPEEDTEST_SECONDS=$1 "$BASH" -c 'source "$0/vpn-speedtest"
        lock() { :; }; vpn_running() { return 1; }; wireguard_up() { return 1; }; kill_switch_on() { return 1; }; show_report() { :; }
        timeout() { echo "$1" >&3; shift; "$@"; }
        curl() { while [[ $1 != --max-time ]]; do shift; done; echo "$2" >&3; }
        measure_profile() { measure_mbps tun0 192.0.2.1 "$DOWN_URL" down; }
        exec 3>&1; main --yes se-1 > /dev/null' "$copy" 2>&1 |
        awk 'NR == 1 { limit = $1; next } NR == 2 && limit == $1 + 15 { print $1; next } { print limit, $0 }'
}
each SPEEDTEST_SECONDS speedtest_seconds 10

echo -e "${T_BLUE}best-vpn-profile rank --max-age${T_NC}"
# rank_age <value> <age of the cached result>: used, measured or the error
rank_age() {
    local out
    printf '%s\t12.5\ticmp\t%s\n' "$(($(date +%s) - $2))" "$LOCATIONS_DIR/se-1.ovpn" > "$CACHE"
    : > "$WORK/jobs"
    out=$(PATH="$WORK/bin:$PATH" "$BASH" "$SRC/best-vpn-profile" rank --max-age "$1" <<< "$LOCATIONS_DIR/se-1.ovpn" 2>&1)
    if [[ $out == 12.5$'\t'* ]]; then echo used; elif [[ -s $WORK/jobs ]]; then echo measured; else echo "$out"; fi
}
check "--max-age 08: a result 2 seconds old is used" used "$(rank_age 08 2)"
check "--max-age 0100: a result 80 seconds old is used (octal: 64)" used "$(rank_age 0100 80)"
check "--max-age 0100: a result 200 seconds old is not" measured "$(rank_age 0100 200)"
check "--max-age with 20 digits is refused" "Invalid --max-age: $HUGE" "$(rank_age $HUGE 2)"
check "--max-age 1² is refused" "Invalid --max-age: 1²" "$(rank_age "1²" 2)"

echo -e "${T_BLUE}The reconnect hook's limits${T_NC}"
# hook <setting> <seconds since the last attempt> <attempts>: allowed or not
hook() {
    printf 'AUTO_RECONNECT=true\n%s\n' "$1" > "$CONFIG"
    local now i
    now=$(date +%s)
    for ((i = 0; i < $3; i++)); do echo "$((now - $2)):x"; done > "$WORK/attempts"
    CONFIG_FILE="$CONFIG" ATTEMPTS_FILE="$WORK/attempts" "$BASH" -c '
        DEFAULT_COOLDOWN=30 DEFAULT_MAX_ATTEMPTS=3 DEFAULT_GRACE=0
        user_cat() { cat "$1"; }; log_event() { :; }
        eval "$(sed -n "/^load_config() {/,/^}/p; /^check_cooldown() {/,/^}/p" "$0")"
        load_config; [[ -n ${SHOW:-} ]] && { echo "${!SHOW}"; exit; }
        check_cooldown && echo allowed || echo stopped' "$HOOK" 2>&1
}
check "cooldown 090, 80 seconds ago: stopped" stopped "$(hook AUTO_RECONNECT_COOLDOWN=090 80 1)"
check "cooldown 0100, 80 seconds ago: stopped (octal: 64)" stopped "$(hook AUTO_RECONNECT_COOLDOWN=0100 80 1)"
check "cooldown 010, 20 seconds ago: allowed" allowed "$(hook AUTO_RECONNECT_COOLDOWN=010 20 1)"
check "cooldown 1²: the default 30" stopped "$(hook AUTO_RECONNECT_COOLDOWN="1²" 20 1)"
check "at most 08 attempts, 8 made: stopped" stopped "$(hook AUTO_RECONNECT_MAX_ATTEMPTS=08 60 8)"
check "at most 010 attempts, 9 made: allowed (octal: 8)" allowed "$(hook AUTO_RECONNECT_MAX_ATTEMPTS=010 60 9)"
check "at most 010 attempts, 10 made: stopped" stopped "$(hook AUTO_RECONNECT_MAX_ATTEMPTS=010 60 10)"
# AUTO_RECONNECT_GRACE is refused with a leading zero, not converted
export SHOW=GRACE
check "grace 45 is 45" 45 "$(hook AUTO_RECONNECT_GRACE=45 60 1)"
check "grace 045: the default" 0 "$(hook AUTO_RECONNECT_GRACE=045 60 1)"
check "grace 1²: the default" 0 "$(hook AUTO_RECONNECT_GRACE="1²" 60 1)"

echo -e "${T_BLUE}vpn config auto-reconnect: only numbers the hook uses${T_NC}"
# AUTO_RECONNECT stays off here: status then doesn't ask the kill switch
config() { "$BASH" "$SRC/vpn-manager" config auto-reconnect "$@" 2>&1; }
# sets <cooldown|max-attempts> <value>: the exit code and the file after it
sets() {
    local rc=0
    printf 'AUTO_RECONNECT=false\n' > "$CONFIG"
    config "$1" "$2" > /dev/null || rc=$?
    echo "$rc $(sed -n 's/^AUTO_RECONNECT_[A-Z_]*=//p' "$CONFIG")"
}
# used_by_hook <COOLDOWN|MAX_ATTEMPTS> <value>: what the hook makes of it
used_by_hook() { SHOW=$1 hook "AUTO_RECONNECT_$1=$2" 60 1; }
check "cooldown 60 is set" "0 60" "$(sets cooldown 60)"
check "cooldown 090 is set as 90" "0 90" "$(sets cooldown 090)"
check "cooldown 999999 is set" "0 999999" "$(sets cooldown 999999)"
check "the hook uses 999999" 999999 "$(used_by_hook COOLDOWN 999999)"
check "max-attempts 9999 is set" "0 9999" "$(sets max-attempts 9999)"
check "the hook uses 9999" 9999 "$(used_by_hook MAX_ATTEMPTS 9999)"
check "cooldown 1000000: refused, nothing written" "1 " "$(sets cooldown 1000000)"
check "the hook would use its default" 30 "$(used_by_hook COOLDOWN 1000000)"
check "max-attempts 10000: refused, nothing written" "1 " "$(sets max-attempts 10000)"
check "the hook would use its default" 3 "$(used_by_hook MAX_ATTEMPTS 10000)"
for bad in $HUGE "1²" -5 abc "1 2"; do
    check "cooldown $bad: refused, nothing written" "1 " "$(sets cooldown "$bad")"
    check "max-attempts $bad: refused, nothing written" "1 " "$(sets max-attempts "$bad")"
done
check "a refusal names the limit" "Error: the cooldown is a number of seconds from 0 to 999999" \
    "$(config cooldown 1000000 | head -1)"
check "a refusal names the limit" "Error: the maximum is a number of attempts from 0 to 9999" \
    "$(config max-attempts 10000 | head -1)"
check "no value: the usage and the current one" "Usage: vpn config auto-reconnect cooldown <seconds>|Current: 30s" \
    "$(: > "$CONFIG"; config cooldown | paste -sd'|')"
# The same line gives the same number in the hook and in status
for line in 'COOLDOWN=120 ' $'COOLDOWN=120\r' 'COOLDOWN="120" ' "COOLDOWN='120'" 'COOLDOWN=12 0' 'COOLDOWN='; do
    want=$(used_by_hook "${line%%=*}" "${line#*=}")
    printf 'AUTO_RECONNECT_%s\n' "$line" > "$CONFIG"
    check "$(printf '%q' "$line"): status shows $want, as the hook uses" "$want" "$(config status | sed -n 's/^Cooldown: \([0-9]*\)s.*/\1/p')"
done
check "'COOLDOWN=120 ' is 120, not the default" 120 "$(used_by_hook COOLDOWN '120 ')"
check "'AUTO_RECONNECT=true ' is on in the hook, as status says" true \
    "$(SHOW=AUTO_RECONNECT hook 'AUTO_RECONNECT=true ' 60 1)"
# shown <settings line>...: the two lines of status
shown() {
    printf '%s\n' "$@" > "$CONFIG"
    config status | grep -E '^(Cooldown|Max)' | paste -sd'|'
}
check "status shows what is set" "Cooldown: 60s between attempts|Max attempts: 8 per 5-minute window" \
    "$(shown AUTO_RECONNECT_COOLDOWN=60 AUTO_RECONNECT_MAX_ATTEMPTS=08)"
check "status shows the default the hook uses, and why" \
    "Cooldown: 30s between attempts (the default: the config file's value can't be used)|Max attempts: 3 per 5-minute window (the default: the config file's value can't be used)" \
    "$(shown AUTO_RECONNECT_COOLDOWN=1000000 AUTO_RECONNECT_MAX_ATTEMPTS=many)"

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
[[ $TESTS_PASSED -eq $TESTS_RUN ]]
