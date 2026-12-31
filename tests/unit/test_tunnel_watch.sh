#!/bin/bash
# ABOUTME: Tests for vpn-tunnel-watch (#379): detection, recovery gates, backoff, start/stop, and the setting reader
# ABOUTME: The watcher is sourced and driven pass by pass against fake counters, clock and probes; nothing touches the network

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WATCH="$PROJECT_ROOT/src/vpn-tunnel-watch"
LIB="$PROJECT_ROOT/src/vpn-recovery"
UTILS="$PROJECT_ROOT/src/vpn-utils"
CONNECTOR="$PROJECT_ROOT/src/vpn-connector"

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

# has <haystack> <needle>: the output contains the line or text
has() { [[ $1 == *"$2"* ]]; }

# wait_for <seconds> <command...>: poll until the command succeeds
wait_for() {
    local deadline=$((SECONDS + $1))
    shift
    until "$@"; do
        ((SECONDS < deadline)) || return 1
        sleep 0.1
    done
}
gone() { ! kill -0 "$1" 2> /dev/null; }

if [[ ! -f $WATCH ]]; then
    test_fail "src/vpn-tunnel-watch exists"
    echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
    exit 1
fi

WORK=$(mktemp -d)
# A fake wg for tests that create no world: reaching it is marked too
mkdir -p "$WORK/guard"
printf '#!/bin/bash\necho "wg $*" >> "%s/guard/unplanned"\nexit 1\n' "$WORK" > "$WORK/guard/wg"
chmod +x "$WORK/guard/wg"
# Every process a test started from $WORK goes too, also when a test fails
trap 'pkill -f "$WORK/" 2> /dev/null; rm -rf "$WORK"' EXIT

# A world for one scenario: fake /sys counters for tun0 and a fake clock
new_world() {
    local W
    W=$(mktemp -d "$WORK/w.XXXXXX")
    mkdir -p "$W/sys/tun0/statistics" "$W/sys/wgproton0/statistics" "$W/run" "$W/watch" "$W/bin"
    local dev
    for dev in tun0 wgproton0; do
        echo 7 > "$W/sys/$dev/ifindex"
        echo 0 > "$W/sys/$dev/statistics/rx_packets"
        echo 0 > "$W/sys/$dev/statistics/tx_packets"
    done
    # Isolation (the machine may run WireGuard): a test reaching wg unplanned
    # leaves a mark the suite checks at the end
    printf '#!/bin/bash\necho "wg $*" >> "%s/unplanned"\nexit 1\n' "$W" > "$W/bin/wg"
    chmod +x "$W/bin/wg"
    # The same for ip: the routes and the uplink check are stubbed (#392)
    printf '#!/bin/bash\necho "ip $*" >> "%s/unplanned"\nexit 1\n' "$W" > "$W/bin/ip"
    chmod +x "$W/bin/ip"
    echo "0.00 0.00" > "$W/uptime"
    echo s1 > "$W/sid"
    echo "$W"
}

# steps <W> <code>: run code with the watcher sourced and its I/O stubbed
# (IFACE and PROTO choose the session: tun0/openvpn by default; for
# WireGuard, $W/hs_age holds the handshake age, empty = unknown; the
# uplink works unless $W/uplink_down exists):
#   pass <t> <rx> <tx> [probe rc] [sid]: one watch_step at uptime t; prints
#   "t:action:state:fails" (probe rc 0 when not given; "-" = no probe stub)
# Stub calls go to $W/trace
steps() {
    env -i PATH="$1/bin:/usr/bin:/bin" W="$1" WATCH="$WATCH" CODE="$2" IFACE="${IFACE:-tun0}" \
        PROTO="${PROTO:-openvpn}" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$WATCH"
        SYS_NET=$W/sys
        UPTIME_FILE=$W/uptime
        RECONNECT_LOCK=$W/run/reconnect.lock
        ATTEMPTS_FILE=$W/run/reconnect.attempts
        STATE_FILE=$W/watch/state
        trace() { echo "$*" >> "$W/trace"; }
        tw_gateway() { [[ ! -e $W/gw ]] || { read -r gw < "$W/gw" && echo "$gw"; }; }
        tw_log() { trace "log $1 $2"; }
        tw_bar_refresh() { :; }
        tw_notify_user() { :; }
        tw_session() {
            read -r TW_SID < "$W/sid"
            TW_IF=$IFACE
            TW_PROTO=$PROTO
            [[ ! -e $W/proto ]] || read -r TW_PROTO TW_IF < "$W/proto"
            [[ ! -e $W/dns ]] || { declare -gA SESSION_RECORD=(); read -r SESSION_RECORD[dns] < "$W/dns"; }
        }
        tw_handshake_age() {
            echo x >> "$W/hs_calls"
            [[ ! -e $W/hs_age ]] || cat "$W/hs_age"
        }
        tw_uplink_ok() { [[ ! -e $W/uplink_down ]]; }
        # The uplink state (#395): $W/uplink holds up, down or unknown
        # (default up); every check is traced
        tw_uplink_state() {
            W_UPLINK_STATE=up
            [[ ! -e $W/uplink ]] || read -r W_UPLINK_STATE < "$W/uplink"
            trace "uplink $W_UPLINK_STATE"
        }
        tunnel_gateway_probe() {
            local rc
            read -r rc < "$W/probe_rc"
            trace "probe $1"
            return "$rc"
        }
        pass() {
            echo "$1.00 0.00" > "$W/uptime"
            echo "$2" > "$W/sys/$IFACE/statistics/rx_packets"
            echo "$3" > "$W/sys/$IFACE/statistics/tx_packets"
            echo "${4:-0}" > "$W/probe_rc"
            [[ -z ${5:-} ]] || echo "$5" > "$W/sid"
            watch_step
            echo "$1:$W_ACTION:$W_STATE:$W_FAILS"
        }
        eval "$CODE"
    ' 2>&1
}

probes() { grep -c '^probe' "$1/trace" 2> /dev/null || true; }

echo -e "${T_BLUE}Detection (PDR D3)${T_NC}"

W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; pass 15 20 20; pass 30 30 30')
check "the first pass adopts the session: connected, no action" "$out" has "$out" "0:none:connected:0"
check "received packets: healthy, nothing probed" "probes=$(probes "$W")" test "$(probes "$W")" = 0
check "adopting is logged" "$(cat "$W/trace")" grep -q "^log INFO .*watching tun0" "$W/trace"

W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; pass 15 10 10; pass 30 10 10; pass 45 10 10; pass 60 10 10 0')
check "idle (nothing sent or received): no probe before 60 s" "probes=$(probes "$W")" test "$(probes "$W")" = 1
check "idle: probed once at 60 s, and it answers" "$out" has "$out" "60:none:connected:0"

W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; pass 15 10 20 1; pass 30 10 30 1')
check "sent but nothing received: probed every pass" "probes=$(probes "$W")" test "$(probes "$W")" = 2
check "a failed probe: not-passing, one failure per probe" "$out" has "$out" "30:none:not-passing:2"

W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; for t in 15 30 45 60 75 90; do pass $t 10 $((t + 10)) 1; done; pass 104 10 200 1; pass 105 10 210 1')
check "dead only once 90 s have passed since the first failure (89 s: not yet)" "$out" has "$out" "104:none:not-passing:7"
check "dead at 90 s with at least 3 failures: recover" "$out" has "$out" "105:recover:not-passing:8"
check "dead is logged as a warning" "$(cat "$W/trace")" grep -q "^log WARN .*has not been passing traffic" "$W/trace"

W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; pass 15 10 20 1; for t in 30 45 60 75 90 105; do pass $t 10 $((t + 10)) 2; done; pass 110 10 200 1; pass 120 10 210 1')
check "inconclusive probes are ignored: 2 failures after 95 s is not dead" "$out" has "$out" "110:none:not-passing:2"
check "the third failure after 90 s: dead" "$out" has "$out" "120:recover:not-passing:3"

W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; for t in 15 30 45 60; do pass $t 10 $((t + 10)) 1; done; pass 75 11 100; for t in 90 105 120 135 150; do pass $t 11 $((t + 10)) 1; done')
check "something received during the window clears the failures" "$out" has "$out" "75:none:connected:0"
check "after the clear, the 90 s start again (idle at 90, 45 s of failures at 150: not dead)" "$out" has "$out" "150:none:not-passing:4"

W=$(new_world)
out=$(steps "$W" 'pass 0 500 500; pass 15 3 9 1')
check "a counter that went down is a new tunnel: no failure counted" "$out" has "$out" "15:none:connected:0"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; echo 8 > "$W/sys/tun0/ifindex"; pass 15 10 20 1')
check "a new interface index is a new tunnel: no failure counted" "$out" has "$out" "15:none:connected:0"

W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; rm "$W/sys/tun0/ifindex"; for t in 15 30 45 60 75 90 105; do pass $t 10 10 0; done')
check "the interface gone while OpenVPN runs counts as failing: dead after 90 s" "$out" has "$out" "105:recover:not-passing:7"
W=$(new_world)
echo 10.96.0.1 > "$W/gw"
out=$(steps "$W" 'pass 0 10 10; for t in 15 30 45 60 75 90 105; do pass $t 10 $((t + 10)) 2; done')
check "no gateway route any more (it was there at adoption) counts as failing" "$out" has "$out" "105:recover:not-passing:7"

echo -e "${T_BLUE}Suspend (PDR D3 step 5)${T_NC}"
for gap in 44 45 46; do
    W=$(new_world)
    out=$(steps "$W" "pass 0 10 10; pass 100 10 20 1; pass $((100 + gap)) 10 30 1")
    if ((gap > 45)); then
        check "a gap of $gap s is a suspend: failures start over" "$out" has "$out" "$((100 + gap)):none:not-passing:1"
    else
        check "a gap of $gap s is not a suspend: failures add up" "$out" has "$out" "$((100 + gap)):none:not-passing:2"
    fi
done

echo -e "${T_BLUE}Following the session (PDR D2)${T_NC}"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; pass 15 20 20 0 none; pass 30 20 20 0 none; pass 45 20 20 0 none')
check "no session for less than 30 s: keep watching (a reconnect may be starting)" "$out" has "$out" "30:none:"
check "no session for 30 s, nothing reconnecting: someone else stopped the VPN, exit" "$out" has "$out" "45:exit:"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; pass 15 20 20 0 none; pass 30 20 20 0 s1; pass 45 30 30 0 none; pass 60 30 30 0 none')
check "a session seen again restarts the 30 s" "$out" has "$out" "60:none:"
# Seen live (#390): 50-vpn-reconnect tore the session down to reconnect,
# failed, and left no session; the watcher must take over, not exit
# The failed attempt must have started after the watcher last saw the
# session: then its cleanup is what took the session away
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10 > /dev/null; printf "%s:failed\n" "$(date +%s)" > "$W/run/reconnect.attempts"; pass 15 20 20 0 none')
check "the session gone right after a failed reconnect by 50: the watcher takes over the recovery" "$out" \
    has "$out" "15:recover:"
check "taking over is logged" "$(cat "$W/trace")" grep -q "^log INFO .*another reconnect failed" "$W/trace"
W=$(new_world)
printf '%s:failed\n' "$(($(date +%s) - 60))" > "$W/run/reconnect.attempts"
out=$(steps "$W" 'pass 0 10 10; pass 15 20 20 0 none; pass 30 20 20 0 none; pass 45 20 20 0 none')
check "a failure from before the session was last seen, then a stop: no take-over (exit after 30 s)" "$out" has "$out" "45:exit:"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10 > /dev/null; now=$(date +%s); printf "%s:failed\n%s:success\n" "$now" "$now" > "$W/run/reconnect.attempts"; pass 15 20 20 0 none')
check "the last line decides: failed, then success: no take-over" "$out" has "$out" "15:none:"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10 > /dev/null; now=$(date +%s); printf "%s:success\n%s:failed\n" "$now" "$now" > "$W/run/reconnect.attempts"; pass 15 20 20 0 none')
check "the last line decides: success, then failed: take-over" "$out" has "$out" "15:recover:"
for case in "600:recover" "601:none"; do
    W=$(new_world)
    age=${case%%:*}
    out=$(steps "$W" 'pass 0 10 10 > /dev/null; now=$(date +%s); W_SEEN_WALL=$((now - 700)); printf "%s:failed\n" "$((now - '"$age"'))" > "$W/run/reconnect.attempts"; pass 15 20 20 0 none')
    check "a failed attempt $age s old: ${case##*:} (the window is 600 s)" "$out" has "$out" "15:${case##*:}:"
done
for line in "abc:failed" "FUTURE:failed"; do
    W=$(new_world)
    out=$(steps "$W" 'pass 0 10 10 > /dev/null; l='"'$line'"'; printf "%s\n" "${l/FUTURE/$(($(date +%s) + 300))}" > "$W/run/reconnect.attempts"; pass 15 20 20 0 none')
    check "a malformed or future-dated line ($line): no take-over" "$out" has "$out" "15:none:"
done
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10 > /dev/null; printf "%s:failed\n" "$(date +%s)" > "$W/real"; ln -s "$W/real" "$W/run/reconnect.attempts"; pass 15 20 20 0 none')
check "a symlinked attempts file: no take-over" "$out" has "$out" "15:none:"
W=$(new_world)
(
    exec 7> "$W/run/reconnect.lock"
    flock 7
    sleep 8
) &
holder=$!
until ! flock -n "$W/run/reconnect.lock" true 2> /dev/null; do sleep 0.05; done
out=$(steps "$W" 'pass 0 10 10; pass 15 20 20 0 none; pass 50 20 20 0 none')
kill "$holder" 2> /dev/null
wait "$holder" 2> /dev/null
check "no session while 50 holds the reconnect lock: keep watching (to adopt its session)" "$out" has "$out" "50:none:"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; pass 15 20 20 0 other')
check "a pending session or a foreign record ('other'): nothing done" "$out" has "$out" "15:none:connected:0"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; W_RECOVERING=1; pass 15 10 20 0 none')
check "no session while recovering: keep recovering" "$out" has "$out" "15:recover:"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; W_RECOVERING=1; W_ATTEMPT=2; W_STATE=fallback; pass 15 0 0 0 s2; echo "rec=$W_RECOVERING att=$W_ATTEMPT"')
check "a new session while recovering is adopted: recovered, connected" "$out" has "$out" "15:none:connected:0"
check "recovering ends and the attempt count resets" "$out" has "$out" "rec=0 att=0"
check "the recovery is logged" "$(cat "$W/trace")" grep -q "^log INFO .*recovered" "$W/trace"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; W_RECOVERING=1; pass 15 12 20')
check "the same session passing traffic again ends recovering" "$out" has "$out" "15:none:connected:0"

echo -e "${T_BLUE}Recovery (PDR D4)${T_NC}"

# recover <W> <code>: as steps, with the recovery gates stubbed; files in
# $W switch them: setting_off, speedtest, route_busy, grace, ks_on,
# reconnect_rc (default 1), lock_busy
recover() {
    steps "$1" '
        tw_setting_enabled() { trace setting; [[ ! -e $W/setting_off ]]; }
        speedtest_running() { trace speedtest; [[ -e $W/speedtest ]]; }
        wait_for_server_route() { trace route; [[ ! -e $W/route_busy ]]; }
        in_restore_grace() { trace grace; [[ -e $W/grace ]]; }
        tw_kill_switch_enabled() { trace "ks-check"; [[ -e $W/ks_on ]]; }
        tw_kill_switch_refresh() { trace "ks-refresh"; }
        tw_dns_check() { trace dns-check; }
        tw_reconnect() {
            local rc=1
            [[ -e $W/reconnect_rc ]] && read -r rc < "$W/reconnect_rc"
            trace "reconnect state=$W_STATE"
            # The uplink changes during the attempt
            [[ ! -e $W/uplink_after ]] || command cp -f "$W/uplink_after" "$W/uplink"
            # The clock when the attempt ends
            [[ ! -e $W/uptime_after ]] || command cp -f "$W/uptime_after" "$W/uptime"
            return "$rc"
        }
        attempt() { echo "$1.00 0.00" > "$W/uptime"; tw_now; recover_attempt; echo "$1:$W_ACTION:$W_STATE:att=$W_ATTEMPT:next=$W_NEXT_TRY"; }
        W_RECOVERING=1
        W_STATE=not-passing
        '"$2"
}

W=$(new_world)
out=$(recover "$W" 'attempt 100')
check "gates in order: setting, speedtest, server route, grace, kill switch, then the reconnect" \
    "$(tr '\n' '|' < "$W/trace")" test "$(grep -oE '^(setting|speedtest|route|grace|ks-check|reconnect)' "$W/trace" | tr '\n' '|')" = "setting|speedtest|route|grace|ks-check|reconnect|"
check "kill switch off: fallback is set before the reconnect runs (X1)" "$(cat "$W/trace")" grep -q "^reconnect state=fallback" "$W/trace"
check "kill switch off, first attempt: the DNS is checked" "$(cat "$W/trace")" grep -q "^dns-check" "$W/trace"
check "a failed attempt: next try 60 s later" "$out" has "$out" "100:none:fallback:att=1:next=160"

W=$(new_world)
touch "$W/ks_on"
out=$(recover "$W" 'attempt 100')
check "kill switch on: refreshed, reconnecting, never fallback" "$(cat "$W/trace")" \
    grep -q "^reconnect state=reconnecting" "$W/trace"
check "kill switch on: the refresh comes before the reconnect" "$(cat "$W/trace")" \
    test "$(grep -nE '^(ks-refresh|reconnect)' "$W/trace" | cut -d: -f2 | cut -d' ' -f1 | tr '\n' ' ')" = "ks-refresh reconnect "
check "kill switch on: no DNS check" "$(cat "$W/trace")" bash -c '! grep -q "^dns-check" "$0"' "$W/trace"

# What vpn status reads while an attempt runs (#455)
for ks in on off; do
    W=$(new_world)
    [[ $ks == off ]] || touch "$W/ks_on"
    out=$(recover "$W" '
        STATE_FILE=$W/watch/state
        tw_reconnect() { echo "during: $(grep -E "^(attempt|next)=" "$STATE_FILE" | tr "\n" " ")"; return 1; }
        attempt 100; attempt 160')
    check "kill switch $ks: during the first attempt the state file says attempt 1, no next try" "$out" \
        bash -c '[[ $(grep "^during" <<< "$0" | head -1) == "during: attempt=1 next= " ]]' "$out"
    check "kill switch $ks: during the second it says attempt 2" "$out" \
        bash -c '[[ $(grep "^during" <<< "$0" | tail -1) == "during: attempt=2 next= " ]]' "$out"
done

# The safety attempt while the network looks down: the 300 s only count
# once it has failed
W=$(new_world)
echo down > "$W/uplink"
out=$(recover "$W" '
    STATE_FILE=$W/watch/state
    tw_reconnect() { echo "during: $(grep "^next=" "$STATE_FILE")"; return 1; }
    W_LAST_ATTEMPT_AT=-1000; attempt 100; tw_write_state; echo "after: $(grep "^next=" "$STATE_FILE")"')
check "network down: no next try while the attempt runs, one after it" "$out" \
    bash -c 'grep -qx "during: next=" <<< "$0" && grep -qE "^after: next=[0-9]+$" <<< "$0"' "$out"
W=$(new_world)
out=$(recover "$W" 'STATE_FILE=$W/watch/state; echo 75 > "$W/reconnect_rc"; attempt 100; tw_write_state; cat "$STATE_FILE"')
check "another reconnect holds the lock: the state file goes back to attempt 0" "$out" grep -qx "attempt=0" <(echo "$out")

W=$(new_world)
out=$(recover "$W" 'attempt 100; attempt 120; attempt 160; attempt 280; attempt 580; attempt 880')
check "too early for the next try: nothing happens" "$out" has "$out" "120:none:fallback:att=1:next=160"
check "backoff: 60, 120, 300, then 300 s" "$out" bash -c '[[ $0 == *"160:none:fallback:att=2:next=280"* && $0 == *"280:none:fallback:att=3:next=580"* && $0 == *"880:none:fallback:att=5:next=1180"* ]]' "$out"

W=$(new_world)
out=$(recover "$W" 'attempt 100; touch "$W/ks_on"; attempt 160')
check "the kill switch turned on during a fallback: reconnecting at the next attempt" "$out" has "$out" "160:none:reconnecting:att=2"

for gate in setting_off speedtest route_busy grace; do
    W=$(new_world)
    touch "$W/$gate"
    out=$(recover "$W" 'attempt 100')
    if [[ $gate == setting_off ]]; then
        check "the setting off: no reconnect, the watcher exits" "$out" bash -c '[[ $0 == *"100:exit:"* ]] && ! grep -q "^reconnect" "$1"' "$out" "$W/trace"
    else
        check "gate $gate: no reconnect, no attempt counted" "$out" bash -c '[[ $0 == *"att=0"* ]] && ! grep -q "^reconnect" "$1"' "$out" "$W/trace"
    fi
done

# A reconnect takes minutes (the connector's attempts): the next pass must
# not take that for a suspend
W=$(new_world)
out=$(recover "$W" 'pass 0 10 10 > /dev/null; W_RECOVERING=1; W_STATE=not-passing
    tw_reconnect() { trace reconnect; echo "$((W_NOW + 130)).00 0.00" > "$W/uptime"; return 1; }
    attempt 100; echo "after=$W_LAST_PASS"; pass 240 10 20 1; echo "idx=$W_BACKOFF_IDX"')
check "a reconnect that took 130 s is not a suspend: the backoff is kept" "$out" bash -c '[[ $0 == *"idx=1"* ]] && ! grep -q "resumed" "$1"' "$out" "$W/trace"

W=$(new_world)
echo 75 > "$W/reconnect_rc"
out=$(recover "$W" 'attempt 100')
check "the reconnect lock is busy (50 is reconnecting): no attempt counted, no backoff" "$out" has "$out" "100:none:fallback:att=0:next=0"

W=$(new_world)
echo 0 > "$W/reconnect_rc"
out=$(recover "$W" 'attempt 100; echo "backoff=$W_BACKOFF_IDX"')
check "a successful reconnect: no next try scheduled, the backoff is kept" "$out" has "$out" "100:none:fallback:att=1:next=0"
check "a successful reconnect: no DNS warning check (the new tunnel names the same DNS)" "$(cat "$W/trace")" \
    bash -c '! grep -q "^dns-check" "$0"' "$W/trace"

W=$(new_world)
touch "$W/ks_on"
out=$(recover "$W" 'attempt 100; rm -f "$W/ks_on"; attempt 160')
check "the kill switch turned off during recovery: fallback at the next attempt, no refresh" "$out" \
    bash -c '[[ $0 == *"160:none:fallback:att=2"* && $(grep -c "^ks-refresh" "$1") == 1 ]]' "$out" "$W/trace"

W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; W_BACKOFF_IDX=3; for ((t = 15; t <= 585; t += 15)); do pass $t $((t + 20)) $((t + 20)) > /dev/null; done; echo "idx=$W_BACKOFF_IDX"; pass 600 700 700; echo "idx=$W_BACKOFF_IDX"')
check "the backoff starts over only after 10 minutes connected" "$out" bash -c '[[ $0 == *"idx=3"*"idx=0"* ]]' "$out"

echo -e "${T_BLUE}Healthy pass spawns nothing (PDR §5)${T_NC}"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; PATH=/nonexistent; pass 15 20 20; pass 30 30 30')
check "a healthy pass runs with no external command (PATH empty)" "$out" \
    bash -c '[[ $0 == *"30:none:connected:0"* && $0 != *"not found"* ]]' "$out"

echo -e "${T_BLUE}The real session reader (fast path is builtins only)${T_NC}"
W=$(new_world)
mkdir -p "$W/proc/4242" "$W/session"
echo openvpn > "$W/proc/4242/comm"
printf 'version=1\nprotocol=openvpn\ninterface=tun0\nstarted=1797400000\nstate=up\n' > "$W/session/vpn.state"
out=$(env -i PATH="$W/bin:/usr/bin:/bin" W="$W" WATCH="$WATCH" UTILS="$UTILS" "$BASH" -c '
    set -euo pipefail
    # shellcheck disable=SC1090
    source "$UTILS"
    # shellcheck disable=SC1090
    source "$WATCH"
    SESSION_DIR=$W/session
    VPN_PROC_DIR=$W/proc
    session_record_load() {
        declare -gA SESSION_RECORD=([version]=1 [protocol]=openvpn [interface]=tun0 [started]=1797400000 [state]=up)
    }
    openvpn_is_ours() { true; }
    openvpn_pid_read() { echo 4242; }
    tw_session; echo "first=$TW_SID if=$TW_IF"
    W_SESSION=$TW_SID W_PID=4242 W_STARTED=1797400000
    PATH=/nonexistent
    tw_session; echo "fast=$TW_SID"
    echo openvpnx > "$W/proc/4242/comm"
    PATH=/usr/bin:/bin
    openvpn_is_ours() { false; }
    tw_session; echo "gone=$TW_SID"
    openvpn_is_ours() { true; }
    wg_is_ours() { false; }
    session_record_load() {
        declare -gA SESSION_RECORD=([version]=1 [protocol]=wireguard [interface]=wgproton0 [started]=1797400100 [state]=up)
    }
    tw_session; echo "wg=$TW_SID"
    session_record_load() {
        declare -gA SESSION_RECORD=([version]=1 [protocol]=openvpn [interface]=tun0 [started]=1797400200 [state]=up)
    }
    openvpn_pid_read() { :; }
    W_PID=""
    tw_session; echo "nopid=$TW_SID"
' 2>&1)
check "the session id is started:pid, on the record's interface" "$out" has "$out" "first=1797400000:4242 if=tun0"
check "an unchanged session is recognised with no external command" "$out" has "$out" "fast=1797400000:4242"
check "the OpenVPN process gone: no session" "$out" has "$out" "gone=none"
check "a WireGuard record whose link isn't ours (wg_is_ours fails here): no session" "$out" has "$out" "wg=none"
check "no readable OpenVPN PID: no session (never an id without a PID)" "$out" has "$out" "nopid=none"

echo -e "${T_BLUE}WireGuard sessions (#387): the session reader${T_NC}"
W=$(new_world)
mkdir -p "$W/session"
printf 'version=1\nprotocol=wireguard\ninterface=wgproton0\nstarted=1797500000\nstate=up\n' > "$W/session/vpn.state"
out=$(env -i PATH="$W/bin:/usr/bin:/bin" W="$W" WATCH="$WATCH" UTILS="$UTILS" "$BASH" -c '
    set -euo pipefail
    # shellcheck disable=SC1090
    source "$UTILS"
    # shellcheck disable=SC1090
    source "$WATCH"
    SESSION_DIR=$W/session
    SYS_NET=$W/sys
    VPN_PROC_DIR=$W/proc
    wg_rec() { declare -gA SESSION_RECORD=([version]=1 [protocol]=wireguard [interface]=wgproton0 [started]=$1 [state]=$2 [dns]=10.2.0.1); }
    session_record_load() { wg_rec 1797500000 up; }
    wg_is_ours() { true; }
    tw_session; echo "first=$TW_SID if=$TW_IF proto=$TW_PROTO"
    W_PROTO=wireguard W_SESSION=$TW_SID W_STARTED=1797500000 W_IF=wgproton0 W_PID=""
    session_record_load() { echo slow >> "$W/slow"; wg_rec 1797500000 up; }
    PATH=/nonexistent
    tw_session; echo "fast=$TW_SID"
    PATH=$W/bin:/usr/bin:/bin
    [[ ! -e $W/slow ]] && echo "no-slow-path"
    rm -rf "$W/sys/wgproton0"
    wg_is_ours() { false; }
    tw_session; echo "linkgone=$TW_SID"
    mkdir -p "$W/sys/wgproton0"
    wg_is_ours() { true; }
    sed -i "s/^started=.*/started=1797500999/" "$W/session/vpn.state"
    session_record_load() { wg_rec 1797500999 up; }
    tw_session; echo "new=$TW_SID"
    session_record_load() { wg_rec 1797501000 pending; }
    W_PROTO="" W_SESSION=""
    tw_session; echo "pending=$TW_SID"
    session_record_load() { wg_rec 1797501001 up; }
    wg_is_ours() { false; }
    tw_session; echo "foreign=$TW_SID"
    # The fast path: a replaced link (another ifindex) or a record no longer
    # up sends it to the full check
    sed -i "s/^started=.*/started=1797500999/" "$W/session/vpn.state"
    W_PROTO=wireguard W_SESSION=1797500999:wg W_STARTED=1797500999 W_IF=wgproton0 W_IFINDEX=7
    rm -f "$W/slow"
    session_record_load() { echo slow >> "$W/slow"; wg_rec 1797500999 up; }
    wg_is_ours() { true; }
    echo 8 > "$W/sys/wgproton0/ifindex"
    tw_session; echo "replaced=$(cat "$W/slow" 2> /dev/null)"
    echo 7 > "$W/sys/wgproton0/ifindex"
    rm -f "$W/slow"
    sed -i "s/^state=.*/state=pending/" "$W/session/vpn.state"
    session_record_load() { echo slow >> "$W/slow"; wg_rec 1797500999 pending; }
    tw_session; echo "notup=$TW_SID slow=$(cat "$W/slow" 2> /dev/null)"
' 2>&1)
check "a WireGuard session: id started:wg, on wgproton0" "$out" has "$out" "first=1797500000:wg if=wgproton0 proto=wireguard"
check "an unchanged WireGuard session is recognised with no external command" "$out" \
    bash -c '[[ $0 == *"fast=1797500000:wg"* && $0 == *"no-slow-path"* ]]' "$out"
check "wgproton0 gone (and not ours): no session" "$out" has "$out" "linkgone=none"
check "a new started=: the slow path finds the new session" "$out" has "$out" "new=1797500999:wg"
check "a pending WireGuard setup: other" "$out" has "$out" "pending=other"
check "a WireGuard record whose link isn't ours: no session" "$out" has "$out" "foreign=none"
check "the fast path: a replaced wgproton0 (another ifindex) goes to the full check" "$out" has "$out" "replaced=slow"
check "the fast path: a record no longer up goes to the full check" "$out" has "$out" "notup=other slow=slow"

echo -e "${T_BLUE}WireGuard sessions (#387): adoption and detection${T_NC}"
wgsteps() { IFACE=wgproton0 PROTO=wireguard steps "$@"; }
W=$(new_world)
echo 1797500000:wg > "$W/sid"
out=$(wgsteps "$W" 'pass 0 10 10; echo "proto=$W_PROTO pid=[$W_PID] started=$W_STARTED"')
check "adopting a WireGuard session: W_PROTO wireguard, no PID, its start" "$out" has "$out" "proto=wireguard pid=[] started=1797500000"

W=$(new_world)
echo 1797500000:wg > "$W/sid"
out=$(wgsteps "$W" 'pass 0 10 10; pass 15 10 11; pass 30 10 11; pass 45 10 13; pass 60 10 14')
check "keepalives only (0, 1 or 2 sent per pass, nothing back): idle, no probe before 60 s" "probes=$(probes "$W")" \
    test "$(probes "$W")" = 1
W=$(new_world)
echo 1797500000:wg > "$W/sid"
out=$(wgsteps "$W" 'pass 0 10 10; pass 15 10 13 1')
check "3 sent in a pass with nothing back (handshake retries): probed" "$out" has "$out" "15:none:not-passing:1"
W=$(new_world)
echo 1797500000:wg > "$W/sid"
out=$(wgsteps "$W" 'pass 0 10 10; pass 15 11 12 1')
check "something received (with keepalives sent): healthy, no probe" "probes=$(probes "$W") $out" \
    bash -c '[[ $0 == 0 && $1 == *"15:none:connected:0"* ]]' "$(probes "$W")" "$out"

# 7 failed probes from 15 to 105 s (3 sent each pass); the handshake decides
wg_dead_run() {
    local W=$1 age=$2
    echo 1797500000:wg > "$W/sid"
    printf '%s\n' "$age" > "$W/hs_age"
    wgsteps "$W" 'pass 0 10 10; for t in 15 30 45 60 75 90 105; do pass $t 10 $((10 + t / 5)) 1; done'
}
for age in 149 150 151; do
    W=$(new_world)
    out=$(wg_dead_run "$W" "$age")
    if ((age > 150)); then
        check "the OpenVPN rule holds and the handshake is $age s old: dead" "$out" has "$out" "105:recover:not-passing:7"
    else
        check "the OpenVPN rule holds but the handshake is $age s old: not dead" "$out" has "$out" "105:none:not-passing:7"
    fi
done
W=$(new_world)
touch "$W/uplink_down"
out=$(wg_dead_run "$W" 151)
check "the uplink down: the handshake age is read only once the OpenVPN rule holds" "reads=$(wc -l < "$W/hs_calls" 2> /dev/null)" \
    test "$(wc -l < "$W/hs_calls" 2> /dev/null)" = 1
W=$(new_world)
out=$(wg_dead_run "$W" 151)
check "the uplink working: the handshake age is read once per failed probe (the fast rule, #392)" "reads=$(wc -l < "$W/hs_calls" 2> /dev/null)" \
    test "$(wc -l < "$W/hs_calls" 2> /dev/null)" = 7
W=$(new_world)
out=$(wg_dead_run "$W" 0)
check "a handshake 0 s old: not dead" "$out" has "$out" "105:none:not-passing:7"
for age in "" abc; do
    W=$(new_world)
    echo 1797500000:wg > "$W/sid"
    printf '%s\n' "$age" > "$W/hs_age"
    out=$(wgsteps "$W" 'pass 0 10 10; for t in 15 30 45 60 75 90 105 120 135 150 165; do pass $t 10 $((10 + t / 5)) 1; done')
    check "an unknown handshake age ('$age'): never dead" "$out" bash -c '[[ $0 != *":recover:"* ]]' "$out"
    check "an unknown handshake age ('$age'): logged once, read again at most once a minute" \
        "reads=$(wc -l < "$W/hs_calls" 2> /dev/null) $(grep -c 'handshake age is unknown' "$W/trace" 2> /dev/null)" \
        bash -c '[[ $(wc -l < "$0/hs_calls") == 3 && $(grep -c "handshake age is unknown" "$0/trace") == 1 ]]' "$W"
    check "an unknown handshake age ('$age'): the warning comes only once the OpenVPN rule holds" "$out" \
        bash -c 'l=$(grep -n "handshake age is unknown" "$0/trace" | cut -d: -f1); n=$(grep -c "" "$0/trace"); [[ -n $l ]] && sed -n "1,${l}p" "$0/trace" | grep -q "^probe" && [[ $(sed -n "1,${l}p" "$0/trace" | grep -c "^probe") -ge 7 ]]' "$W"
done
W=$(new_world)
echo 1797500000:wg > "$W/sid"
out=$(wgsteps "$W" 'pass 0 10 10; rm -f "$W/sys/wgproton0/ifindex"; for t in 15 30 45 60 75 90 105; do pass $t 10 10; done')
check "wgproton0 gone while the session runs: dead after 90 s, no handshake read" "$out reads=$(wc -l < "$W/hs_calls" 2> /dev/null)" \
    bash -c '[[ $0 == *"105:recover:not-passing:7"* && ! -e $1/hs_calls ]]' "$out" "$W"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; for t in 15 30 45 60 75 90 105; do pass $t 10 $((t + 10)) 1; done')
check "an OpenVPN session never reads a handshake age" "$out" \
    bash -c '[[ $0 == *"105:recover:"* && ! -e $1/hs_calls ]]' "$out" "$W"
W=$(new_world)
echo 1797500000:wg > "$W/sid"
out=$(wgsteps "$W" 'pass 0 10 10; PATH=/nonexistent; pass 15 20 21; pass 30 30 31')
check "a healthy WireGuard pass runs with no external command, no probe, no handshake read" "$out probes=$(probes "$W")" \
    bash -c '[[ $0 == *"30:none:connected:0"* && $0 != *"not found"* && $1 == 0 && ! -e $2/hs_calls ]]' "$out" "$(probes "$W")" "$W"

W=$(new_world)
echo 1797500000:wg > "$W/sid"
out=$(wgsteps "$W" 'pass 0 10 10; for t in 15 30 45 60 75 90 105 120 135; do pass $t 10 $((10 + t / 25)) > /dev/null; done')
check "an idle WireGuard tunnel (keepalives only) for 135 s: probed at most once a minute" "probes=$(probes "$W")" \
    test "$(probes "$W")" -le 2
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; pass 15 10 11 0; pass 30 10 12 0')
check "OpenVPN, unchanged: 1 packet sent and nothing back is probed every pass" "probes=$(probes "$W")" test "$(probes "$W")" = 2

# Switching protocols: OpenVPN, then WireGuard, then OpenVPN again
W=$(new_world)
echo 1797400000:4242 > "$W/sid"
out=$(steps "$W" '
    pass 0 10 10 > /dev/null; echo "a: proto=$W_PROTO pid=[$W_PID]"
    echo "wireguard wgproton0" > "$W/proto"; echo 10.2.0.1 > "$W/dns"; echo 1797500000:wg > "$W/sid"
    pass 15 0 0 > /dev/null; echo "b: proto=$W_PROTO pid=[$W_PID] if=$W_IF gw=$W_GW"
    echo "openvpn tun0" > "$W/proto"; rm -f "$W/dns"; echo 1797600000:4343 > "$W/sid"
    pass 30 0 0 > /dev/null; echo "c: proto=$W_PROTO pid=[$W_PID] if=$W_IF"')
check "OpenVPN then WireGuard: adopted, no PID, on wgproton0, the DNS check on the session's DNS" "$out" \
    has "$out" "b: proto=wireguard pid=[] if=wgproton0 gw=10.2.0.1"
check "WireGuard then OpenVPN: adopted with its PID" "$out" has "$out" "c: proto=openvpn pid=[4343] if=tun0"

# Recovering, while a reconnect that was killed left a pending record
W=$(new_world)
echo 1797500000:wg > "$W/sid"
out=$(wgsteps "$W" 'pass 0 10 10 > /dev/null; W_RECOVERING=1; pass 15 10 13 0 other')
check "a pending record left by a killed reconnect, while recovering: keep recovering" "$out" has "$out" "15:recover:"

# The real handshake reader, with a fake wg
W=$(new_world)
mkdir -p "$W/wgbin"
cat > "$W/wgbin/wg" << 'EOF'
#!/bin/bash
echo "$*" >> "$W/wg_args"
[[ -e $W/wg_fails ]] && exit 1
[[ -e $W/wg_out ]] && cat "$W/wg_out"
exit 0
EOF
chmod +x "$W/wgbin/wg"
age_says() {
    env -i PATH="$W/wgbin:/usr/bin:/bin" W="$W" WATCH="$WATCH" IFNAME="${1:-wgproton0}" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$WATCH"
        W_IF=$IFNAME
        echo "age=[$(tw_handshake_age)]"
    ' 2>&1
}
printf 'PUBKEYbase64=\t%s\n' "$(($(date +%s) - 40))" > "$W/wg_out"
out=$(age_says)
check "the real reader: a handshake 40 s ago reads as about 40" "$out" bash -c '[[ $0 =~ age=\[(3[89]|4[0-2])\] ]]' "$out"
check "the real reader asks only for latest-handshakes on wgproton0" "$(cat "$W/wg_args")" \
    test "$(head -1 "$W/wg_args")" = "show wgproton0 latest-handshakes"
printf 'PUBKEYbase64=\t0\n' > "$W/wg_out"
out=$(age_says)
check "the real reader: no handshake yet (epoch 0) is unknown" "$out" test "$out" = "age=[]"
printf 'PUBKEYbase64=\tsoon\n' > "$W/wg_out"
out=$(age_says)
check "the real reader: a non-numeric epoch is unknown" "$out" test "$out" = "age=[]"
printf 'PUBKEYbase64=\t%s\n' "$(($(date +%s) + 300))" > "$W/wg_out"
out=$(age_says)
check "the real reader: an epoch in the future reads as 0" "$out" test "$out" = "age=[0]"
rm -f "$W/wg_out"
out=$(age_says)
check "the real reader: no output is unknown" "$out" test "$out" = "age=[]"
touch "$W/wg_fails"
out=$(age_says)
check "the real reader: wg failing is unknown" "$out" test "$out" = "age=[]"
rm -f "$W/wg_fails" "$W/wg_args"
out=$(age_says "-x")
check "the real reader: a bad interface name runs no wg at all" "$out" bash -c '[[ $0 == "age=[]" && ! -e $1/wg_args ]]' "$out" "$W"

echo -e "${T_BLUE}WireGuard fast rule after a suspend (#392, PDR-WIREGUARD-RESUME D1-D5)${T_NC}"
# fast_run <W> <age> <code>: a WireGuard session adopted at uptime 1000 (so
# an age of 181 s is plausible: it is under the uptime), the handshake <age>
# s old, then <code>. fail <t>: a failed probe at uptime t with handshake
# retries sent (tx grows by 15 a pass)
fast_run() {
    local W=$1
    echo 1797500000:wg > "$W/sid"
    printf '%s\n' "$2" > "$W/hs_age"
    wgsteps "$W" 'fail() { pass "$1" 10 "$1" 1; }; pass 1000 10 10 > /dev/null; '"$3"
}
fast_lines() { grep -c 'fast rule' "$1/trace" 2> /dev/null || true; }

W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; fail 1030; fail 1045')
check "fast: a handshake 181 s old at one failed probe is not dead yet" "$out" has "$out" "1015:none:not-passing:1"
check "fast: the second failed probe one pass later, still 181 s, the uplink working: dead" "$out" has "$out" "1030:recover:not-passing:2"
check "fast: the log names the fast rule and the age, once" "$(cat "$W/trace")" \
    bash -c '[[ $(grep -c "fast rule" "$0") == 1 ]] && grep -q "handshake is 181 s old.*fast rule" "$0"' "$W/trace"
W=$(new_world)
out=$(fast_run "$W" 180 'fail 1015; fail 1030')
check "fast: a handshake exactly 180 s old never fires it" "$out" has "$out" "1030:none:not-passing:2"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; fail 1029; fail 1030')
check "fast: a second failure under one pass later keeps the first one's time" "$out" \
    bash -c '[[ $0 == *"1029:none:"* && $0 == *"1030:recover:"* ]]' "$out"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; fail 1075; fail 1090')
check "fast: a resume between the failures starts the count over" "$out" \
    bash -c '[[ $0 == *"1075:none:not-passing:1"* && $0 == *"1090:recover:"* ]]' "$out"

# The uplink (X1): both failures need it working
W=$(new_world)
out=$(fast_run "$W" 181 'touch "$W/uplink_down"; fail 1015; rm "$W/uplink_down"; fail 1030; fail 1045')
check "fast: the uplink down at the first failure, working at the second: not dead until one more pass" "$out" \
    bash -c '[[ $0 == *"1030:none:"* && $0 == *"1045:recover:"* ]]' "$out"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; touch "$W/uplink_down"; fail 1030; rm "$W/uplink_down"; fail 1045; fail 1060')
check "fast: the uplink down at the second failure starts the count over" "$out" \
    bash -c '[[ $0 == *"1030:none:"* && $0 == *"1045:none:"* && $0 == *"1060:recover:"* ]]' "$out"
W=$(new_world)
out=$(fast_run "$W" 181 'touch "$W/uplink_down"; fail 1015; fail 1030; fail 1045; echo "reads=$(wc -l < "$W/hs_calls" 2> /dev/null || echo 0)"')
check "fast: with the uplink down no handshake is read before the 90 s rule holds" "$out" \
    bash -c '[[ $0 == *"1045:none:"* && $0 == *"reads=0"* ]]' "$out"

# What starts the count over
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; pass 1030 11 1030; pass 1045 11 1045 1')
check "fast: something received between the failures starts over" "$out" has "$out" "1045:none:not-passing:1"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; pass 1030 10 1030 0; fail 1045')
check "fast: a probe that answers between the failures starts over" "$out" has "$out" "1045:none:not-passing:1"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; pass 1030 10 1015 0; fail 1045')
check "fast: an idle pass (nothing sent) whose probe answers between the failures starts over" "$out" has "$out" "1045:none:not-passing:1"
W=$(new_world)
out=$(fast_run "$W" 181 'W_RECOVERING=1; fail 1015; fail 1030')
check "fast: already recovering: no fast rule, no second log line" "$out" \
    bash -c '[[ $0 == *"1030:recover:"* && $(grep -c "fast rule" "$1") == 0 ]]' "$out" "$W/trace"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; pass 1030 10 1030 2; fail 1045; fail 1060')
check "fast: a probe that can't run (no gateway) between the failures starts over" "$out" \
    bash -c '[[ $0 == *"1045:none:"* && $0 == *"1060:recover:"* ]]' "$out"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; echo 100 > "$W/hs_age"; fail 1030; echo 181 > "$W/hs_age"; fail 1045; fail 1060')
check "fast: eligible, a fresh handshake, eligible: starts over (the age is read again each pass)" "$out" \
    bash -c '[[ $0 == *"1030:none:"* && $0 == *"1045:none:"* && $0 == *"1060:recover:"* ]]' "$out"

# The age
W=$(new_world)
out=$(fast_run "$W" "" 'fail 1015; echo 181 > "$W/hs_age"; for t in 1030 1045 1060 1075 1090; do fail $t; done')
check "fast: an unknown age blocks it until it is read again a minute later" "$out" \
    bash -c '[[ $0 == *"1030:none:"* && $0 == *"1045:none:"* && $0 == *"1060:none:"* && $0 == *"1075:none:"* && $0 == *"1090:recover:"* ]]' "$out"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; : > "$W/hs_age"; fail 1030')
check "fast: an unknown age at the second failure: not dead" "$out" has "$out" "1030:none:"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; echo 1030 > "$W/hs_age"; fail 1030')
check "fast: an age equal to the uptime is plausible (the second failure counts)" "$out" has "$out" "1030:recover:"
W=$(new_world)
out=$(fast_run "$W" 1015 'fail 1015; echo 1030 > "$W/hs_age"; fail 1030')
check "fast: ages equal to the uptime at both failures: dead" "$out" has "$out" "1030:recover:"
W=$(new_world)
out=$(fast_run "$W" 1016 'fail 1015; echo 1031 > "$W/hs_age"; fail 1030')
check "fast: an age over the uptime (a handshake before the boot) is never eligible" "$out" has "$out" "1030:none:"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; echo 50 > "$W/hs_age"; fail 1030')
check "fast: the clock stepped back between the failures (age 50 s): not dead" "$out" has "$out" "1030:none:"

# Where it never applies
W=$(new_world)
out=$(fast_run "$W" 181 'rm -f "$W/sys/wgproton0/ifindex"; pass 1015 10 10; pass 1030 10 10')
check "fast: not on the no-link path (wgproton0 gone)" "$out" has "$out" "1030:none:"
W=$(new_world)
printf '181\n' > "$W/hs_age"
out=$(steps "$W" 'pass 1000 10 10 > /dev/null; pass 1015 10 1015 1; pass 1030 10 1030 1')
check "fast: never for an OpenVPN session" "$out" bash -c '[[ $0 == *"1030:none:"* && ! -e $1/hs_calls ]]' "$out" "$W"
for age in 160 170; do
    W=$(new_world)
    out=$(fast_run "$W" "$age" 'for ((t = 1015; t <= 1105; t += 15)); do fail $t; done')
    check "a handshake $age s old throughout: dead at 90 s by the current rule, not the fast one" "$out" \
        bash -c '[[ $0 == *"1090:none:"* && $0 == *"1105:recover:"* && $(grep -c "fast rule" "$1") == 0 ]]' "$out" "$W/trace"
done
W=$(new_world)
out=$(fast_run "$W" 170 'fail 1015; echo 185 > "$W/hs_age"; fail 1030; echo 200 > "$W/hs_age"; fail 1045')
check "mid-session: a handshake ageing past 180 s fires the fast rule before 90 s" "$out" \
    bash -c '[[ $0 == *"1030:none:"* && $0 == *"1045:recover:"* ]]' "$out"

# One age read per pass, shared with the current rule
W=$(new_world)
out=$(fast_run "$W" 160 'for ((t = 1015; t <= 1105; t += 15)); do fail $t > /dev/null; done')
check "the age is read at most once per failed pass, the current rule sharing it" "reads=$(wc -l < "$W/hs_calls")" \
    test "$(wc -l < "$W/hs_calls")" = 7

# After a resume (D4)
W=$(new_world)
out=$(fast_run "$W" 181 'pass 1015 10 11 > /dev/null; pass 1500 10 11 1; pass 1515 10 11 1')
check "resume: an idle WireGuard tunnel is probed in the resume pass" "$out" has "$out" "1500:none:not-passing:1"
check "resume: a dead WireGuard peer is found one pass after the resume pass" "$out" has "$out" "1515:recover:"
W=$(new_world)
out=$(steps "$W" 'pass 1000 10 10 > /dev/null; pass 1015 10 10 > /dev/null; pass 1500 10 10 1')
check "resume: an idle OpenVPN tunnel waits, as before" "$out probes=$(probes "$W")" test "$(probes "$W")" = 0
W=$(new_world)
out=$(fast_run "$W" 181 'pass 1500 11 11 1')
check "resume: a WireGuard tunnel that received packets is not probed" "$out probes=$(probes "$W")" \
    bash -c '[[ $0 == *"1500:none:connected:0"* && $1 == 0 ]]' "$out" "$(probes "$W")"
W=$(new_world)
out=$(fast_run "$W" 181 'touch "$W/uplink_down"; pass 1500 10 10 1; rm "$W/uplink_down"; pass 1515 10 10 1; pass 1530 10 10 1')
check "resume with the uplink not working yet: dead two passes after it works" "$out" \
    bash -c '[[ $0 == *"1515:none:"* && $0 == *"1530:recover:"* ]]' "$out"

# The log of the current rule gains the age, for WireGuard only
W=$(new_world)
out=$(wg_dead_run "$W" 151)
check "the current rule's log names the handshake age for WireGuard" "$(cat "$W/trace")" \
    grep -q "peer is dead.*handshake 151 s old\|handshake 151 s old.*peer is dead" "$W/trace"
W=$(new_world)
out=$(steps "$W" 'pass 0 10 10; for t in 15 30 45 60 75 90 105; do pass $t 10 $((t + 10)) 1; done')
check "the current rule's log for OpenVPN names no handshake" "$(cat "$W/trace")" \
    bash -c 'grep -q "peer is dead" "$0" && ! grep "peer is dead" "$0" | grep -q handshake' "$W/trace"

# The kill switch on: the fast rule leads to reconnecting, never fallback
W=$(new_world)
touch "$W/ks_on"
echo 1797500000:wg > "$W/sid"
printf '181\n' > "$W/hs_age"
out=$(IFACE=wgproton0 PROTO=wireguard recover "$W" 'W_RECOVERING=0; W_STATE=""
    pass 1000 10 10 > /dev/null; pass 1015 10 1015 1 > /dev/null; pass 1030 10 1030 1; attempt 1031')
check "fast rule, the kill switch on: reconnecting, never fallback" "$out $(cat "$W/trace")" \
    bash -c '[[ $0 == *"1030:recover:"* ]] && grep -q "^reconnect state=reconnecting" "$1"' "$out" "$W/trace"
check "fast rule, then a failed reconnect: the usual 60 s backoff" "$out" has "$out" ":reconnecting:att=1:next=1091"

# The real uplink check, with fake ip and ping
W=$(new_world)
mkdir -p "$W/upbin"
cat > "$W/upbin/ip" << 'EOS'
#!/bin/bash
echo "ip $*" >> "$W/ip_args"
[[ -e $W/route ]] && cat "$W/route"
exit 0
EOS
cat > "$W/upbin/ping" << 'EOS'
#!/bin/bash
echo "ping $*" >> "$W/ping_args"
[[ ! -e $W/ping_fails ]]
EOS
chmod +x "$W/upbin/ip" "$W/upbin/ping"
uplink_says() {
    env -i PATH="$W/upbin:/usr/bin:/bin" W="$W" WATCH="$WATCH" UTILS="$UTILS" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source "$WATCH"
        W_IF=wgproton0
        if tw_uplink_ok; then echo uplink=ok; else echo uplink=no; fi
    ' 2>&1
}
echo "default via 192.168.1.1 dev wlan0 proto dhcp metric 600" > "$W/route"
out=$(uplink_says)
check "uplink: the default gateway answering a ping through its device is a working uplink" "$out" has "$out" "uplink=ok"
check "uplink: one ping to the gateway, through the uplink's device" "$(cat "$W/ping_args")" \
    bash -c '[[ $(wc -l < "$0") == 1 ]] && grep -q -- "-c1 .*-I wlan0 -- 192.168.1.1" "$0"' "$W/ping_args"
check "uplink: only the default route is read" "$(cat "$W/ip_args")" grep -q "route show default" "$W/ip_args"
touch "$W/ping_fails"
out=$(uplink_says)
check "uplink: the gateway not answering (a route left from before the suspend): not working" "$out" has "$out" "uplink=no"
rm -f "$W/ping_fails" "$W/ping_args"
rm -f "$W/route"
out=$(uplink_says)
check "uplink: no default route: not working, no ping" "$out" bash -c '[[ $0 == uplink=no && ! -e $1/ping_args ]]' "$out" "$W"
echo "default dev wlan0 scope link" > "$W/route"
out=$(uplink_says)
check "uplink: a default route with no gateway: not working, no ping" "$out" bash -c '[[ $0 == uplink=no && ! -e $1/ping_args ]]' "$out" "$W"
echo "default via 10.2.0.1 dev wgproton0" > "$W/route"
out=$(uplink_says)
check "uplink: a default route through the tunnel itself: not working, no ping" "$out" bash -c '[[ $0 == uplink=no && ! -e $1/ping_args ]]' "$out" "$W"
echo "default via 999.1.1.1 dev wlan0" > "$W/route"
out=$(uplink_says)
check "uplink: a gateway that is no unicast address: not working, no ping" "$out" bash -c '[[ $0 == uplink=no && ! -e $1/ping_args ]]' "$out" "$W"

echo -e "${T_BLUE}The uplink check: up, down, unknown (#395, PDR-UPLINK-RETRY D1, D2, D6)${T_NC}"
# state_says: the real tw_uplink_state with fake ip, ping and arping;
# TW_ARPING from $W/arping_path; the kill switch state from $W/ks_on
# (each read traced in $W/ks_reads)
cat > "$W/upbin/arping" << 'EOS'
#!/bin/bash
echo "arping $*" >> "$W/arp_args"
[[ ! -e $W/arp_rc ]] || exit "$(cat "$W/arp_rc")"
[[ ! -e $W/arp_fails ]]
EOS
chmod +x "$W/upbin/arping"
state_says() {
    env -i PATH="$W/upbin:/usr/bin:/bin" W="$W" WATCH="$WATCH" UTILS="$UTILS" TWICE="${TWICE:-}" SYSNET_FLAGS="${SYSNET_FLAGS:-}" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source "$WATCH"
        W_IF=wgproton0
        [[ ! -e $W/arping_path ]] || read -r TW_ARPING < "$W/arping_path"
        tw_kill_switch_enabled() { echo x >> "$W/ks_reads"; [[ -e $W/ks_on ]]; }
        SYS_NET=$W/sysnet
        [[ -z $SYSNET_FLAGS ]] || { mkdir -p "$W/sysnet/wlan0"; command cp -f "$SYSNET_FLAGS" "$W/sysnet/wlan0/flags"; }
        tw_uplink_state
        echo "state=$W_UPLINK_STATE"
        [[ -z ${TWICE:-} ]] || { tw_uplink_state; echo "state=$W_UPLINK_STATE"; }
    ' 2>&1
}
st_reset() { rm -f "$W/ping_fails" "$W/arp_fails" "$W/ks_on" "$W/ks_reads" "$W/arp_args" "$W/ping_args" "$W/arping_path"; }
st_reset
rm -f "$W/route"
check "state: no default route is down" "" test "$(state_says)" = "state=down"
echo "default dev ppp0 scope link" > "$W/route"
check "state: a default route with no gateway (point-to-point) is unknown, not down" "" test "$(state_says)" = "state=unknown"
echo "default via 10.2.0.1 dev wgproton0" > "$W/route"
check "state: a default route through the tunnel is unknown" "" test "$(state_says)" = "state=unknown"
echo "default via 999.1.1.1 dev wlan0" > "$W/route"
check "state: an invalid gateway is unknown" "" test "$(state_says)" = "state=unknown"
echo "default via 192.168.1.1 dev wlan0 proto dhcp metric 600" > "$W/route"
echo "$W/upbin/arping" > "$W/arping_path"
out=$(state_says)
check "state: the ping answers: up, no arping, no kill switch read" "$out" \
    bash -c '[[ $0 == state=up && ! -e $1/arp_args && ! -e $1/ks_reads ]]' "$out" "$W"
st_reset
touch "$W/ping_fails"
out=$(state_says)
check "state: the ping fails and no trusted arping: unknown" "$out" \
    bash -c '[[ $0 == state=unknown && ! -e $1/arp_args ]]' "$out" "$W"
echo "$W/upbin/arping" > "$W/arping_path"
touch "$W/arp_fails"
out=$(state_says)
check "state: the ping fails and the gateway doesn't answer ARP: down, no kill switch read" "$out" \
    bash -c '[[ $0 == state=down && ! -e $1/ks_reads ]]' "$out" "$W"
for rc in 2 124; do
    echo "$rc" > "$W/arp_rc"
    out=$(state_says)
    check "state: arping failing with an error ($rc), not a missing reply: unknown, not down" "$out" test "$out" = "state=unknown"
done
rm -f "$W/arp_rc"
mkdir -p "$W/sysnet"
echo 0x10d1 > "$W/sysnet/noarp0-flags"
out=$(SYSNET_FLAGS="$W/sysnet/noarp0-flags" state_says)
check "state: no ARP reply on a link that doesn't use ARP (NOARP) is unknown, not down" "$out" test "$out" = "state=unknown"
rm -f "$W/arp_fails" "$W/arp_args"
touch "$W/ks_on"
out=$(state_says)
check "state: the ping fails, ARP answers, the kill switch on: up" "$out" test "$out" = "state=up"
check "state: ARP is asked exactly -c1 -w1 -I <dev> -- <gw>" "$(cat "$W/arp_args")" \
    test "$(cat "$W/arp_args")" = "arping -c1 -w1 -I wlan0 -- 192.168.1.1"
rm -f "$W/ks_on" "$W/ks_reads"
out=$(state_says)
check "state: the ping fails, ARP answers, the kill switch off: unknown" "$out" test "$out" = "state=unknown"
rm -f "$W/ks_reads"
touch "$W/ks_on"
out=$(TWICE=1 state_says)
check "state: the kill switch is read at most once per pass" "reads=$(wc -l < "$W/ks_reads")" \
    bash -c '[[ $0 == *"state=up"*"state=up"* && $(wc -l < "$1/ks_reads") == 1 ]]' "$out" "$W"
st_reset
check "state: ip, ping and arping run with every lock descriptor closed, arping under a timeout" "" \
    bash -c 'f=$(sed -n "/^tw_uplink_state() {\$/,/^}\$/p" "$0"); [[ $(grep "9>&-" <<< "$f" | grep "8>&-" | grep -c "200>&-") -ge 3 ]] && grep -q "timeout 2 \"\$TW_ARPING\"" <<< "$f"' "$WATCH"
check "state: the kill switch read has a timeout" "" \
    bash -c 'sed -n "/^tw_kill_switch_enabled() {\$/,/^}\$/p" "$0" | grep -q "timeout 5"' "$WATCH"

# tw_find_arping: a trusted iputils arping only
mkdir -p "$W/arpbin"
find_says() {
    env -i PATH="$W/arpbin:/usr/bin:/bin" W="$W" WATCH="$WATCH" UTILS="$UTILS" TRUST="${TRUST:-}" NOARP="${NOARP:-}" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source "$WATCH"
        [[ -z $TRUST ]] || trusted_exec() { [[ -x $1 ]]; }
        # No arping anywhere (the machine has one in /usr/bin)
        [[ -z $NOARP ]] || command() { [[ $* == "-v arping" ]] && return 1; builtin command "$@"; }
        tw_find_arping
        echo "arping=[$TW_ARPING]"
    ' 2>&1
}
printf '#!/bin/bash\necho "arping from iputils 20250605"\n' > "$W/arpbin/arping"
chmod +x "$W/arpbin/arping"
out=$(TRUST=1 find_says)
check "find: a trusted iputils arping is used" "$out" test "$out" = "arping=[$W/arpbin/arping]"
out=$(find_says)
check "find: an arping that isn't root-owned is not used" "$out" test "$out" = "arping=[]"
printf '#!/bin/bash\necho "ARPing 2.24, by Thomas Habets"\nexit 1\n' > "$W/arpbin/arping"
out=$(TRUST=1 find_says)
check "find: another arping (-V failing) is not used, and the watcher goes on" "$out" test "$out" = "arping=[]"
printf '#!/bin/bash\necho "arping from iputils 20250605"\n' > "$W/arpbin/real-arping"
chmod +x "$W/arpbin/real-arping"
rm -f "$W/arpbin/arping"
ln -s "$W/arpbin/real-arping" "$W/arpbin/arping"
out=$(TRUST=1 find_says)
check "find: a symlink is resolved to the file it names" "$out" test "$out" = "arping=[$W/arpbin/real-arping]"
rm -f "$W/arpbin/arping" "$W/arpbin/real-arping"
out=$(TRUST=1 NOARP=1 find_says)
check "find: no arping at all: none used, and the watcher goes on" "$out" test "$out" = "arping=[]"
check "find: it runs from tw_setup" "" bash -c 'sed -n "/^tw_setup() {\$/,/^}\$/p" "$0" | grep -q tw_find_arping' "$WATCH"

# The fast rule with the kill switch on (#392's gap): ARP decides
check "fast rule: tw_uplink_ok means the state is up" "" \
    bash -c 'sed -n "/^tw_uplink_ok() {\$/,/^}\$/p" "$0" | grep -q "W_UPLINK_STATE == up"' "$WATCH"
echo "default via 192.168.1.1 dev wlan0" > "$W/route"
echo "$W/upbin/arping" > "$W/arping_path"
touch "$W/ping_fails" "$W/ks_on"
out=$(env -i PATH="$W/upbin:/usr/bin:/bin" W="$W" WATCH="$WATCH" UTILS="$UTILS" "$BASH" -c '
    source "$UTILS"; source "$WATCH"
    W_IF=wgproton0; read -r TW_ARPING < "$W/arping_path"
    tw_kill_switch_enabled() { [[ -e $W/ks_on ]]; }
    tw_age_cached() { W_AGE=900; }
    W_NOW=5000
    if tw_fast_eligible; then echo eligible; else echo not; fi
    rm -f "$W/ks_on"; W_PASS=$((W_PASS + 1))
    if tw_fast_eligible; then echo eligible; else echo not; fi' 2>&1)
check "fast rule: the kill switch on, the ping dropped, ARP answering: eligible" "$out" bash -c '[[ $(head -1 <<< "$0") == eligible ]]' "$out"
check "fast rule: the kill switch off, only ARP answering: not eligible (the ping decides)" "$out" bash -c '[[ $(tail -1 <<< "$0") == not ]]' "$out"
st_reset

echo -e "${T_BLUE}Retry when the uplink returns (#395, PDR-UPLINK-RETRY D3-D5)${T_NC}"
# In recover: $W/uplink is the uplink's state now; $W/uplink_after its
# state once an attempt has run. attempt prints t:action:state:att=N:next=T
mem() { echo 'echo "mem=$W_UPLINK_DOWN idx=$W_BACKOFF_IDX"'; }
ups() { grep -c '^uplink' "$1/trace" 2> /dev/null || true; }
reconnects() { grep -c '^reconnect' "$1/trace" 2> /dev/null || true; }

W=$(new_world)
echo down > "$W/uplink"
out=$(recover "$W" 'attempt 100; '"$(mem)")
check "skip: the network proven down when an attempt is due: no attempt, next try still due" "$out" \
    bash -c '[[ $0 == *"100:none:not-passing:att=0:next=0"* && $0 == *"mem=1"* ]] && ! grep -q "^reconnect" "$1"' "$out" "$W/trace"
check "skip: no kill switch step, no state change, and it says why" "$(cat "$W/trace")" \
    bash -c '! grep -qE "^(ks-check|ks-refresh)" "$0" && grep -q "no network (no default route, or the gateway doesn.t answer): not trying now" "$0"' "$W/trace"
W=$(new_world)
echo down > "$W/uplink"
out=$(recover "$W" 'attempt 100; attempt 115; attempt 130')
check "skip: said once per outage, not every pass" "$(cat "$W/trace")" test "$(grep -c 'not trying now' "$W/trace")" = 1
W=$(new_world)
echo down > "$W/uplink"
out=$(recover "$W" 'attempt 100; echo up > "$W/uplink"; attempt 115; echo down > "$W/uplink"; attempt 175; attempt 190')
check "skip: said again for the next outage" "$(cat "$W/trace")" test "$(grep -c 'not trying now' "$W/trace")" = 2
W=$(new_world)
echo down > "$W/uplink"
out=$(recover "$W" 'W_LAST_ATTEMPT_AT=100; attempt 100; attempt 385; attempt 400; '"$(mem)")
check "safety: while down, an attempt still runs once 300 s have passed since the last" "$out" \
    bash -c '[[ $0 == *"385:none:not-passing:att=0:"* && $0 == *"400:none:fallback:att=1:next=460"* ]]' "$out"
check "safety: that attempt failing with no network keeps the backoff" "$out $(cat "$W/trace")" \
    bash -c '[[ $0 == *"idx=0"* ]] && grep -q "attempt 1 failed with no network; next try when the network is back, at the latest in about 300 s (the backoff is kept)" "$1"' "$out" "$W/trace"

W=$(new_world)
echo down > "$W/uplink_after"
echo "140.00 0.00" > "$W/uptime_after"
out=$(recover "$W" 'attempt 100; rm -f "$W/uptime_after"; attempt 395; attempt 400')
check "no-network failure: the time it names counts from the attempt's start, and is when the next one runs" "$out $(cat "$W/trace")" \
    bash -c '[[ $0 == *"395:none:fallback:att=1:"* && $0 == *"400:none:fallback:att=2:"* ]] && grep -q "attempt 1 failed with no network; next try when the network is back, at the latest in about 260 s" "$1"' "$out" "$W/trace"

W=$(new_world)
echo down > "$W/uplink_after"
echo "390.00 0.00" > "$W/uptime_after"
out=$(recover "$W" 'attempt 100')
check "no-network failure: after a long attempt it never names less than the backoff" "$out $(cat "$W/trace")" \
    grep -q "at the latest in about 60 s" "$W/trace"
# What vpn status shows: seconds from now until the published next try
published() { echo 'STATE_FILE=$W/state_out; tw_write_state; n=$(sed -n "s/^next=//p" "$STATE_FILE"); echo "in=${n:+$(((n - $(date +%s) + 2) / 5 * 5))}"'; }
W=$(new_world)
echo down > "$W/uplink_after"
out=$(recover "$W" 'attempt 100; '"$(published)"'; attempt 200; '"$(published)")
check "no-network failure: vpn status gets the time the try really comes, also once the backoff is over" "$out" \
    bash -c '[[ $0 == *"in=300"*"in=200"* ]]' "$out"
W=$(new_world)
out=$(recover "$W" 'attempt 100; '"$(published)"'; W_RECOVERING=0; W_NEXT_TRY=0; W_UPLINK_STATE=down; '"$(published)")
check "vpn status: an ordinary failure keeps its 60 s, and nothing once recovered" "$out" \
    bash -c '[[ $0 == *"in=60"* && $(tail -1 <<< "$0") == "in=" ]]' "$out"

W=$(new_world)
echo down > "$W/uplink_after"
out=$(recover "$W" 'attempt 100; '"$(mem)"'; echo up > "$W/uplink"; rm -f "$W/uplink_after"; attempt 115; '"$(mem)")
check "no-network failure: down after a failed attempt: the backoff kept, next try +60 s, counted" "$out" \
    bash -c '[[ $0 == *"100:none:fallback:att=1:next=160"* && $0 == *"mem=1 idx=0"* ]]' "$out"
check "return: the uplink up again while waiting: it says so and tries in that pass" "$out $(cat "$W/trace")" \
    bash -c '[[ $0 == *"115:none:fallback:att=2:"* ]] && grep -q "the uplink works again: trying now" "$1"' "$out" "$W/trace"
check "return: an early attempt that fails with the uplink up is ordinary: the backoff advances" "$out" \
    bash -c '[[ $(tail -1 <<< "$0") == "mem=0 idx=1" ]]' "$out"

W=$(new_world)
echo down > "$W/uplink_after"
out=$(recover "$W" 'attempt 100; echo up > "$W/uplink"; rm -f "$W/uplink_after"; W_LAST_ATTEMPT_END=105; attempt 115; attempt 120')
check "floor: an early try waits until a pass after the last attempt ended" "$out" \
    bash -c '[[ $0 == *"115:none:fallback:att=1:next=160"* && $0 == *"120:none:fallback:att=2:"* ]]' "$out"

W=$(new_world)
echo down > "$W/uplink_after"
out=$(recover "$W" 'attempt 100; echo unknown > "$W/uplink"; rm -f "$W/uplink_after"; attempt 115; attempt 130')
check "unknown never brings an attempt forward" "$out" \
    bash -c '[[ $0 == *"115:none:fallback:att=1:next=160"* && $0 == *"130:none:fallback:att=1:next=160"* ]]' "$out"

for st in up unknown; do
    W=$(new_world)
    echo "$st" > "$W/uplink"
    out=$(recover "$W" 'attempt 100; attempt 160; attempt 280; attempt 580; '"$(mem)")
    check "ordinary failures with the uplink $st: today's backoff, 60, 120, 300 s" "$out" \
        bash -c '[[ $0 == *"160:none:fallback:att=2:next=280"* && $0 == *"280:none:fallback:att=3:next=580"* && $0 == *"idx=2"* ]]' "$out"
done

W=$(new_world)
echo down > "$W/uplink_after"
out=$(recover "$W" 'attempt 100; echo up > "$W/uplink"; rm -f "$W/uplink_after"; touch "$W/speedtest"; attempt 115; rm -f "$W/speedtest"; attempt 130')
check "a gate holding the early try: still due at the next pass, said once" "$out $(cat "$W/trace")" \
    bash -c '[[ $0 == *"115:none:fallback:att=1:next=115"* && $0 == *"130:none:fallback:att=2:"* && $(grep -c "the uplink works again" "$1") == 1 ]]' "$out" "$W/trace"

W=$(new_world)
echo down > "$W/uplink_after"
out=$(recover "$W" 'attempt 100; echo up > "$W/uplink"; rm -f "$W/uplink_after"; echo 75 > "$W/reconnect_rc"; attempt 115; '"$(mem)"'; echo "end=$W_LAST_ATTEMPT_END at=$W_LAST_ATTEMPT_AT"; rm -f "$W/reconnect_rc"; attempt 130')
check "rc 75 on the early try: not counted, the memory and the times as before, tried again next pass" "$out" \
    bash -c '[[ $0 == *"115:none:fallback:att=1:next=115"* && $0 == *"mem=1 idx=0"* && $0 == *"end=100 at=100"* && $0 == *"130:none:fallback:att=2:"* ]]' "$out"

W=$(new_world)
echo down > "$W/uplink"
echo 0 > "$W/reconnect_rc"
out=$(recover "$W" 'W_LAST_ATTEMPT_AT=-1000; attempt 100; '"$(mem)")
check "rc 0 after a check that said down: recovered, the memory cleared" "$out" \
    bash -c '[[ $0 == *"100:none:fallback:att=1:next=0"* && $0 == *"mem=0"* ]]' "$out"

W=$(new_world)
out=$(recover "$W" 'attempt 100 > /dev/null; : > "$W/trace"; attempt 115 > /dev/null; echo "waiting=$(grep -c "^uplink" "$W/trace")"; : > "$W/trace"; attempt 160 > /dev/null; echo "attempt=$(grep -c "^uplink" "$W/trace")"')
check "checks: one per waiting pass, one before and one after a failed attempt" "$out" \
    bash -c '[[ $0 == *"waiting=1"* && $0 == *"attempt=2"* ]]' "$out"

W=$(new_world)
touch "$W/ks_on"
echo down > "$W/uplink"
out=$(recover "$W" 'attempt 100')
check "kill switch on, skipped: no refresh, no reconnecting state" "$out $(cat "$W/trace")" \
    bash -c '[[ $0 == *"100:none:not-passing:"* ]] && ! grep -qE "^(ks-check|ks-refresh)" "$1"' "$out" "$W/trace"
W=$(new_world)
touch "$W/ks_on"
echo down > "$W/uplink_after"
out=$(recover "$W" 'attempt 100; echo up > "$W/uplink"; rm -f "$W/uplink_after"; attempt 115')
check "kill switch on, early try: reconnecting, never fallback" "$out $(cat "$W/trace")" \
    bash -c '[[ $0 == *"115:none:reconnecting:att=2"* ]] && ! grep -q "state=fallback" "$1"' "$out" "$W/trace"

W=$(new_world)
echo down > "$W/uplink_after"
out=$(recover "$W" 'attempt 100')
check "kill switch off: the first-attempt DNS check runs after a no-network failure too" "$(cat "$W/trace")" grep -q "^dns-check" "$W/trace"

# Flapping: down in even passes, up in odd ones (keyed on the time)
W=$(new_world)
out=$(recover "$W" 'for ((t = 100; t <= 385; t += 15)); do if (((t / 15) % 2 == 0)); then echo down > "$W/uplink"; else echo up > "$W/uplink"; fi; attempt $t > /dev/null; done; echo "att=$W_ATTEMPT"')
check "flapping: exactly one attempt per two passes (each early try after a fresh down)" "$out" \
    bash -c '[[ ${0##*att=} == 10 ]]' "$out"
W=$(new_world)
out=$(recover "$W" 'for ((t = 100; t <= 385; t += 15)); do if (((t / 15) % 2 == 0)); then echo down > "$W/uplink"; else echo up > "$W/uplink"; fi; attempt $t; done')
# The times at which the attempt count went up
starts=$(
    prev=0
    while IFS=: read -r t _ _ a _; do
        n=${a#att=}
        ((n > prev)) && echo "$t"
        prev=$n
    done <<< "$out"
)
check "flapping: no two attempts closer than two passes" "$starts" \
    bash -c '[[ $(wc -l <<< "$0") == 10 ]] && p="" && while read -r t; do [[ -z $p ]] || ((t - p >= 30)) || exit 1; p=$t; done <<< "$0"' "$starts"

# Resets, through steps: the memory set, then the event
W=$(new_world)
echo 1797500000:wg > "$W/sid"
out=$(wgsteps "$W" 'pass 0 10 10 > /dev/null; W_UPLINK_DOWN=1; W_LAST_ATTEMPT_END=5; pass 15 10 10 0 1797600000:wg > /dev/null; echo "adopt=$W_UPLINK_DOWN/$W_LAST_ATTEMPT_END"
    W_RECOVERING=1; W_UPLINK_DOWN=1; pass 30 20 20 > /dev/null; echo "traffic=$W_UPLINK_DOWN"
    W_RECOVERING=1; W_UPLINK_DOWN=1; pass 200 20 20 1 > /dev/null; echo "resume=$W_UPLINK_DOWN/$W_LAST_ATTEMPT_AT"
    W_RECOVERING=0; W_UPLINK_DOWN=1; tw_failed_reconnect_recent() { true; }; pass 215 20 20 0 none > /dev/null; echo "takeover=$W_UPLINK_DOWN/$W_LAST_ATTEMPT_AT/$W_RECOVERING"')
check "reset: adopting a session clears the memory" "$out" has "$out" "adopt=0/0"
check "reset: the tunnel passing traffic again clears it" "$out" has "$out" "traffic=0"
check "reset: a resume clears it and starts the 300 s safety over" "$out" has "$out" "resume=0/200"
check "reset: a take-over begins a recovery with it cleared" "$out" has "$out" "takeover=0/215/1"
W=$(new_world)
out=$(fast_run "$W" 181 'fail 1015; fail 1030; echo "begin=$W_LAST_ATTEMPT_AT"')
check "a recovery begun by the fast rule starts the 300 s safety then" "$out" has "$out" "begin=1030"

echo -e "${T_BLUE}The reconnect: lock and descriptors (PDR D1, D4)${T_NC}"
W=$(new_world)
out=$(env -i PATH="$W/bin:/usr/bin:/bin" W="$W" WATCH="$WATCH" "$BASH" -c '
    set -euo pipefail
    # shellcheck disable=SC1090
    source "$WATCH"
    RECONNECT_LOCK=$W/run/reconnect.lock
    validate_profile() { echo /p.ovpn; }
    attempt_reconnect() { ls /proc/self/fd > "$W/child_fds"; echo "reconnect $1" >> "$W/trace"; }
    exec 9> "$W/run/tunnel-watch.lock"
    rc=0; tw_reconnect || rc=$?; echo "free=$rc"
    (exec 7> "$W/run/reconnect.lock"; flock 7; sleep 30) &
    holder=$!
    until ! flock -n "$W/run/reconnect.lock" true; do sleep 0.05; done
    rc=0; tw_reconnect || rc=$?; echo "busy=$rc"
    kill "$holder"
    wait "$holder" 2> /dev/null || true
    rc=0; tw_reconnect || rc=$?; echo "freed=$rc"
' 2>&1)
check "the reconnect lock free: validate, then reconnect" "$out" bash -c '[[ $0 == *"free=0"* ]] && grep -q "^reconnect /p.ovpn" "$1"' "$out" "$W/trace"
check "the reconnect lock held (by 50): 75, no reconnect" "$out" bash -c '[[ $0 == *"busy=75"* ]]' "$out"
check "the lock holder killed mid-reconnect: the lock is free again, the next attempt runs" "$out" \
    bash -c '[[ $0 == *"freed=0"* && $(grep -c "^reconnect" "$1") == 2 ]]' "$out" "$W/trace"
check "the watcher's own lock (fd 9) is not inherited by the reconnect" "$(tr '\n' ' ' < "$W/child_fds" 2> /dev/null)" \
    bash -c '! grep -qx 9 "$0"' "$W/child_fds"

echo -e "${T_BLUE}start and stop (PDR D1, D5)${T_NC}"
out=$(env -i PATH="$WORK/guard:/usr/bin:/bin" "$BASH" "$WATCH" start extra 2>&1)
rc=$?
check "start with an extra argument is refused" "rc=$rc $out" test "$rc" -ne 0
out=$(env -i PATH="$WORK/guard:/usr/bin:/bin" "$BASH" "$WATCH" bogus 2>&1)
rc=$?
check "an unknown command is refused" "rc=$rc $out" test "$rc" -ne 0
if [[ $EUID -ne 0 ]]; then
    out=$(env -i PATH="$WORK/guard:/usr/bin:/bin" "$BASH" "$WATCH" start 2>&1)
    rc=$?
    check "start as a user (not root) is refused" "rc=$rc $out" test "$rc" -ne 0
fi

# stop against a fake watcher: a process group led by a script at
# WATCH_BIN's path with "run", plus a child in its group
W=$(new_world)
FAKES="$W/fakes"
mkdir -p "$FAKES"
ln -s "$PROJECT_ROOT/tests/fakes/fake-stat-root" "$FAKES/stat"
cat > "$W/fake-watch" << 'EOF'
#!/bin/bash
sleep 30 &
wait
EOF
# One that ignores TERM: only KILL ends it
cat > "$W/stubborn-watch" << 'EOF'
#!/bin/bash
trap '' TERM
while :; do sleep 1; done
EOF
chmod +x "$W/fake-watch" "$W/stubborn-watch"
# stop_says [watcher path] [wait s]
stop_says() {
    env -i PATH="$FAKES:/usr/bin:/bin" STATE="$W" W="$W" WATCH="$WATCH" BIN="${1:-$W/fake-watch}" \
        WAIT="${2:-4}" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$WATCH"
        WATCH_BIN=$BIN
        WATCH_DIR=$W/watch
        PID_FILE=$W/watch/pid
        VPN_PROC_DIR=/proc
        TW_STOP_WAIT=$WAIT
        rc=0; tw_stop || rc=$?; echo "rc=$rc"
    ' 2>&1
}
# start_fake <script>: start it as a group leader with "run"; sets leader
start_fake() {
    setsid "$BASH" "$1" run &
    leader=""
    local deadline=$((SECONDS + 5))
    until [[ -n $leader ]] || ((SECONDS >= deadline)); do
        leader=$(pgrep -f "^$BASH $1 run$" | head -1)
        [[ -n $leader ]] || sleep 0.05
    done
}
start_fake "$W/fake-watch"
child=""
wait_for 5 bash -c '[[ -n $(pgrep -P "$0" sleep) ]]' "${leader:-0}"
child=$(pgrep -P "${leader:-0}" sleep | head -1)
echo "$leader" > "$W/watch/pid"
out=$(stop_says)
check "stop signals the watcher's process group: the watcher is gone" "$out leader=$leader" \
    bash -c '[[ -n $0 ]] && ! kill -0 "$0" 2> /dev/null' "$leader"
check "stop also ends what the watcher was running (its group)" "child=$child" \
    bash -c '[[ -n $0 ]] && ! kill -0 "$0" 2> /dev/null' "$child"
check "stop removes the PID file" "" test ! -e "$W/watch/pid"

start_fake "$W/stubborn-watch"
echo "$leader" > "$W/watch/pid"
SECONDS_BEFORE=$SECONDS
out=$(stop_says "$W/stubborn-watch" 1)
check "a watcher that ignores TERM: KILL after the wait, and stop returns" "$out leader=$leader" \
    bash -c '[[ -n $0 ]] && ! kill -0 "$0" 2> /dev/null && [[ $1 == *rc=0* ]]' "$leader" "$out"
check "stop waited (about TW_STOP_WAIT) before KILL" "$((SECONDS - SECONDS_BEFORE)) s" \
    test $((SECONDS - SECONDS_BEFORE)) -ge 1

sleep 30 &
other=$!
echo "$other" > "$W/watch/pid"
out=$(stop_says)
check "a PID file naming another program (a reused PID): nothing signalled" "$out" kill -0 "$other"
kill "$other" 2> /dev/null
wait "$other" 2> /dev/null

start_fake "$W/fake-watch"
echo "$leader" > "$W/watch/pid"
echo "/proc/$leader" > "$W/not_root"
out=$(stop_says)
check "a watcher-like process not owned by root: nothing signalled" "$out" kill -0 "$leader"
pkill -g "$leader" 2> /dev/null
rm -f "$W/not_root"

echo 99999999 > "$W/watch/pid"
out=$(stop_says)
check "a stale PID file (no such process): nothing to stop, rc 0" "$out" has "$out" "rc=0"
rm -f "$W/watch/pid"
out=$(stop_says)
check "no PID file: nothing to stop, rc 0" "$out" has "$out" "rc=0"

echo -e "${T_BLUE}run, end to end in a sandbox (PDR D1)${T_NC}"
# The real tw_run and tw_loop; only the root check, where the libraries
# come from and the paths (all under $W) are replaced
RUN_SCRIPT="$WORK/run-sandbox.sh"
cat > "$RUN_SCRIPT" << 'EOF'
set -euo pipefail
# shellcheck disable=SC1090
source "$WATCH"
TW_INTERVAL=1
NONE_GRACE=2
RUN_DIR=$W/run
LOCK_FILE=$RUN_DIR/tunnel-watch.lock
RECONNECT_LOCK=$RUN_DIR/reconnect.lock
WATCH_DIR=$W/watch
PID_FILE=$WATCH_DIR/pid
STATE_FILE=$WATCH_DIR/state
SYS_NET=$W/sys
tw_require_root() { :; }
tw_bar_refresh() { :; }
tw_notify_user() { echo "notify $1" >> "$W/trace"; }
tw_load_libs() {
    # shellcheck disable=SC1090
    source "$UTILS"
    # shellcheck disable=SC1090
    source "$LIB"
    as_user() { "$@"; }
}
tw_setup() {
    REAL_USER=$(id -un)
    CONFIG_FILE=$W/config
    LOG_FILE=$W/reconnect.log
    KILL_SWITCH=$W/ks
}
trusted_exec() { [[ -x $1 ]]; }
tw_log() { echo "log $1 $2" >> "$W/trace"; }
tw_session() {
    read -r TW_SID < "$W/sid"
    TW_IF=tun0
}
tunnel_gateway_probe() { return 0; }
tw_gateway() { return 1; }
tw_uplink_ok() { return 0; }
tw_run
EOF
run_bg() {
    env -i PATH="$1/bin:/usr/bin:/bin" W="$1" WATCH="$WATCH" UTILS="$UTILS" LIB="$LIB" "$BASH" "$RUN_SCRIPT" &
}
# A world with a kill switch program run accepts
new_run_world() {
    local W
    W=$(new_world)
    printf '#!/bin/bash\nexit 1\n' > "$W/ks"
    chmod +x "$W/ks"
    echo "$W"
}

W=$(new_run_world)
run_bg "$W"
first=$!
wait_for 5 test -s "$W/watch/pid"
check "run writes its PID file, readable by the user (644)" "$(cat "$W/watch/pid" 2> /dev/null)" \
    bash -c '[[ $(cat "$0") == "$1" && $(stat -c %a "$0") == 644 ]]' "$W/watch/pid" "$first"
run_bg "$W"
second=$!
wait_for 5 gone "$second"
check "a second run exits at once (the lock is held) and leaves the PID file alone" "" \
    bash -c '! kill -0 "$0" 2> /dev/null && [[ $(cat "$1") == "$2" ]]' "$second" "$W/watch/pid" "$first"
check "the first run keeps watching" "" kill -0 "$first"
check "the wait FIFO is private (600) in RUN_DIR" "" \
    bash -c '[[ -p $0 && $(stat -c %a "$0") == 600 ]]' "$W/run/tunnel-watch.wait"
kill -TERM "$first"
wait_for 5 gone "$first"
check "TERM: the run exits and removes its PID file and FIFO" "" \
    bash -c '! kill -0 "$0" 2> /dev/null && [[ ! -e $1 && ! -e $2 ]]' "$first" "$W/watch/pid" "$W/run/tunnel-watch.wait"

W=$(new_run_world)
run_bg "$W"
first=$!
wait_for 5 test -s "$W/watch/pid"
echo none > "$W/sid"
wait_for 10 gone "$first"
check "the VPN stopped by someone else: the run exits by itself after NONE_GRACE" "$(cat "$W/trace" 2> /dev/null)" \
    bash -c '! kill -0 "$0" 2> /dev/null && [[ ! -e $1 ]] && grep -q "^log INFO stopped" "$2"' "$first" "$W/watch/pid" "$W/trace"

W=$(new_run_world)
echo DEAD_PEER_RECOVERY=false > "$W/config"
run_bg "$W"
first=$!
wait_for 5 gone "$first"
check "DEAD_PEER_RECOVERY=false: run says so and exits" "$(cat "$W/trace" 2> /dev/null)" \
    bash -c '! kill -0 "$0" 2> /dev/null && grep -q "not started" "$1"' "$first" "$W/trace"

W=$(new_world)
run_bg "$W"
first=$!
wait_for 5 gone "$first"
check "no trusted kill switch program: run logs why and exits" "$(cat "$W/trace" 2> /dev/null)" \
    bash -c '! kill -0 "$0" 2> /dev/null && grep -q "^log WARN .*not started" "$1"' "$first" "$W/trace"

echo -e "${T_BLUE}Who starts and stops it${T_NC}"
check "vpn-connector starts the watcher after a successful OpenVPN connect" "" \
    bash -c 'sed -n "/^handle_connection_success() {\$/,/^}\$/p" "$0" | grep -q "start_tunnel_watch"' "$CONNECTOR"
check "vpn-connector starts it after a WireGuard connect too (#390)" "" \
    bash -c 'sed -n "/^connect_wireguard_profile() {\$/,/^}\$/p" "$0" | grep -q "start_tunnel_watch"' "$CONNECTOR"
# The vpn commands, run for real in a copy of src/ with fake vpn-manager,
# vpn-connector, sudo and stat: the watcher is stopped before anything else
FRONT="$WORK/front"
mkdir -p "$FRONT/src" "$FRONT/bin"
command cp -f "$PROJECT_ROOT"/src/* "$FRONT/src/"
for prog in vpn-manager vpn-connector; do
    printf '#!/bin/bash\necho "%s $*" >> "%s/calls"\n[[ ! -e "%s/int_$1" ]] || { kill -INT "$PPID"; kill -INT $$; }\n[[ ! -e "%s/fails_$1" ]] || exit 3\nexit 0\n' "$prog" "$FRONT" "$FRONT" "$FRONT" > "$FRONT/src/$prog"
done
printf '#!/bin/bash\nexit "$(cat "%s/kill_switch" 2> /dev/null || echo 1)"\n' "$FRONT" > "$FRONT/src/vpn-kill-switch"
printf '#!/bin/bash\necho "sudo $*" >> "%s/calls"\n[[ $1 == -n && -e %s/sudo_n_fails ]] && exit 1\nexit 0\n' "$FRONT" "$FRONT" > "$FRONT/bin/sudo"
printf '#!/bin/bash\nexit 0\n' > "$FRONT/bin/sleep"
# No tunnel, whatever this machine has, unless a test says so
printf '#!/bin/bash\n[[ -e "%s/tunnel_$3" ]]\n' "$FRONT" > "$FRONT/bin/ip"
ln -s "$PROJECT_ROOT/tests/fakes/fake-stat-root" "$FRONT/bin/stat"
mkdir -m 700 "$FRONT/lib"
printf '#!/bin/bash\n' > "$FRONT/lib/vpn-tunnel-watch"
chmod +x "$FRONT/src"/* "$FRONT/bin"/* "$FRONT/lib/vpn-tunnel-watch"
mkdir -p "$FRONT/home/.config/vpn/locations"
echo 1 > "$FRONT/pid"
front_says() {
    rm -f "$FRONT/calls"
    env -i PATH="$FRONT/bin:/usr/bin:/bin" HOME="$FRONT/home" STATE="$FRONT" \
        VPN_TUNNEL_WATCH="$FRONT/lib/vpn-tunnel-watch" VPN_TUNNEL_WATCH_PID="$FRONT/pid" \
        "$BASH" "$FRONT/src/vpn" "$@" < /dev/null > "$FRONT/out" 2>&1
    cat "$FRONT/calls" 2> /dev/null
}
for cmd in connect disconnect best fast secure "custom /x.ovpn" kill cleanup emergency-reset; do
    read -ra args <<< "$cmd"
    out=$(front_says "${args[@]}")
    first=$(head -1 <<< "$out")
    check "vpn $cmd stops the watcher before it runs vpn-manager or vpn-connector" "$(tr '\n' '|' <<< "$out")" \
        bash -c '[[ $0 == "sudo -n $1 stop" && $(wc -l <<< "$2") -ge 2 ]]' "$first" "$FRONT/lib/vpn-tunnel-watch" "$out"
done

# vpn reconnect asks first whether there is anything to connect to (#476)
want="vpn-connector reconnect-check se|sudo -n $FRONT/lib/vpn-tunnel-watch stop|vpn-manager stop|vpn-connector reconnect se|"
out=$(front_says reconnect se | tr '\n' '|')
check "vpn reconnect: the check, the watcher, the VPN, then the connect, each with the country" "$out" test "$out" = "$want"
touch "$FRONT/fails_reconnect-check"
out=$(front_says reconnect | tr '\n' '|')
check "nothing to connect to: the watcher and the VPN stay" "$out" test "$out" = "vpn-connector reconnect-check |"
touch "$FRONT/tunnel_tun0"
front_says reconnect > /dev/null
check "... and it says that the VPN was not stopped" "$(cat "$FRONT/out")" grep -q "was not stopped.*vpn disconnect" "$FRONT/out"
rm -f "$FRONT/fails_reconnect-check" "$FRONT/tunnel_tun0"
touch "$FRONT/fails_reconnect"
for row in "0:blocked by the kill switch" "1:traffic is not protected" "2:vpn status"; do
    echo "${row%%:*}" > "$FRONT/kill_switch"
    front_says reconnect > /dev/null
    check "a failed reconnect, kill switch ${row%%:*}: ${row#*:}" "$(cat "$FRONT/out")" \
        bash -c '[[ $(tail -1 "$0") == *"$1"* ]]' "$FRONT/out" "${row#*:}"
done
for args in "--accessible reconnect" "reconnect"; do
    read -ra words <<< "$args"
    rc=0
    env -i PATH="$FRONT/bin:/usr/bin:/bin" HOME="$FRONT/home" NO_COLOR=1 VPN_TUNNEL_WATCH="$FRONT/lib/vpn-tunnel-watch" \
        VPN_TUNNEL_WATCH_PID="$FRONT/pid" "$BASH" "$FRONT/src/vpn" "${words[@]}" < /dev/null > "$FRONT/out" 2>&1 || rc=$?
    check "a failed 'vpn $args' keeps the exit status and is plain text" "rc=$rc $(cat -v "$FRONT/out")" \
        bash -c '[[ $0 == 3 ]] && ! grep -q $'"'\\033'"' "$1"' "$rc" "$FRONT/out"
done
for link in tun0 wgproton0; do
    touch "$FRONT/tunnel_$link"
    front_says reconnect > /dev/null
    check "a failed reconnect with $link up never says traffic is unprotected" "$(cat "$FRONT/out")" \
        bash -c '[[ $(tail -1 "$0") == *"tunnel is up"*"vpn status"* ]] && ! grep -q "not protected" "$0"' "$FRONT/out"
    rm -f "$FRONT/tunnel_$link"
done
rm -f "$FRONT/fails_reconnect"
touch "$FRONT/int_reconnect"
echo 1 > "$FRONT/kill_switch"
front_says reconnect > /dev/null
check "Ctrl+C during the reconnect: still says traffic is not protected" "$(cat "$FRONT/out")" \
    grep -q "traffic is not protected" "$FRONT/out"
rc=0
env -i PATH="$FRONT/bin:/usr/bin:/bin" HOME="$FRONT/home" VPN_TUNNEL_WATCH="$FRONT/lib/vpn-tunnel-watch" \
    VPN_TUNNEL_WATCH_PID="$FRONT/pid" "$BASH" "$FRONT/src/vpn" reconnect < /dev/null > /dev/null 2>&1 || rc=$?
check "... and it ends by the interrupt" "rc=$rc" test "$rc" -eq 130
rm -f "$FRONT/int_reconnect" "$FRONT/kill_switch"
out=$(front_says config dead-peer-recovery status)
check "vpn config passes its arguments to vpn-manager config, and leaves the watcher alone" "$(tr '\n' '|' <<< "$out")" \
    test "$out" = "vpn-manager config dead-peer-recovery status"
out=$(front_says status)
check "vpn status leaves the watcher alone" "$(tr '\n' '|' <<< "$out")" bash -c '! grep -q "tunnel-watch" <<< "$0"' "$out"
rm -f "$FRONT/pid"
out=$(front_says disconnect)
check "no watcher running (no PID file): no sudo for it" "$(tr '\n' '|' <<< "$out")" bash -c '! grep -q "^sudo" <<< "$0"' "$out"
echo 1 > "$FRONT/pid"
touch "$FRONT/sudo_n_fails"
out=$(front_says disconnect)
check "sudo -n refused and no terminal: a warning, and the command still runs" "$(cat "$FRONT/out")" \
    bash -c 'grep -q "^vpn-manager stop" <<< "$0" && grep -q "watcher could not be stopped" "$1"' "$out" "$FRONT/out"
rm -f "$FRONT/sudo_n_fails"
chmod 777 "$FRONT/lib"
out=$(front_says disconnect)
check "a watcher in a directory others can write: never run with sudo" "$(tr '\n' '|' <<< "$out")" \
    bash -c '! grep -q "^sudo" <<< "$0"' "$out"
chmod 700 "$FRONT/lib"

check "vpn-manager and vpn-connector never stop the watcher (internal cleanups keep it)" "" \
    bash -c '! grep -q "tunnel-watch\"\? stop\|stop_tunnel_watch" "$0" "$1"' "$PROJECT_ROOT/src/vpn-manager" "$CONNECTOR"

# start_tunnel_watch (connector): sudo -n only for a root-owned watcher; a
# failing sudo only warns
W=$(new_world)
mkdir -p "$W/bin"
printf '#!/bin/bash\necho "sudo $*" >> "%s/calls"\n[[ -e %s/sudo_fails ]] && exit 1\nexit 0\n' "$W" "$W" > "$W/bin/sudo"
chmod +x "$W/bin/sudo"
ln -s "$PROJECT_ROOT/tests/fakes/fake-stat-root" "$W/bin/stat"
touch "$W/watcher"
chmod 755 "$W/watcher"
start_says() {
    env -i PATH="$W/bin:/usr/bin:/bin" STATE="$W" W="$W" CONNECTOR="$CONNECTOR" UTILS="$UTILS" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source <(sed -n "/^start_tunnel_watch() {\$/,/^}\$/p" "$CONNECTOR")
        TUNNEL_WATCH=$W/watcher
        start_tunnel_watch
        echo "rc=$?"
    ' 2>&1
}
out=$(start_says)
check "a root-owned watcher: started with sudo -n ... start" "$(cat "$W/calls" 2> /dev/null)" grep -qx "sudo -n $W/watcher start" "$W/calls"
touch "$W/sudo_fails"
out=$(start_says)
check "sudo -n fails: a warning, and the connect still succeeds" "$out" bash -c '[[ $0 == *"rc=0"* && $0 == *"ead-peer recovery"* ]]' "$out"
rm -f "$W/sudo_fails" "$W/calls"
echo "$W/watcher" > "$W/not_root"
out=$(start_says)
check "a watcher not owned by root: never run with sudo" "$out" test ! -e "$W/calls"

echo -e "${T_BLUE}DEAD_PEER_RECOVERY (vpn-recovery)${T_NC}"
setting_says() {
    env -i PATH=/usr/bin:/bin CONFIG_FILE="$1" LIB="$LIB" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$LIB"
        as_user() { "$@"; }
        if recovery_setting_enabled; then echo on; else echo off; fi
    ' 2>&1
}
C="$WORK/config"
for pair in "DEAD_PEER_RECOVERY=false:off" "DEAD_PEER_RECOVERY=\"false\":off" "DEAD_PEER_RECOVERY=true:on" \
    "DEAD_PEER_RECOVERY=no:on" "DEAD_PEER_RECOVERY=false # x:on" " DEAD_PEER_RECOVERY=false:on" \
    "AUTO_RECONNECT=false:on"; do
    printf '%s\n' "${pair%:*}" > "$C"
    out=$(setting_says "$C")
    check "config '${pair%:*}' -> ${pair##*:}" "$out" test "$out" = "${pair##*:}"
done
printf 'DEAD_PEER_RECOVERY=false\nDEAD_PEER_RECOVERY=true\n' > "$C"
out=$(setting_says "$C")
check "the last line wins (false, then true -> on)" "$out" test "$out" = on
rm -f "$C"
out=$(setting_says "$C")
check "no config file -> on" "$out" test "$out" = on
mkfifo "$C"
out=$(timeout 10 bash -c "$(declare -f setting_says); LIB='$LIB' setting_says '$C'")
check "a FIFO as the config is not read (no hang) -> on" "$out" test "$out" = on
rm -f "$C"
ln -s /etc/passwd "$C"
out=$(setting_says "$C")
check "a symlinked config is not followed -> on" "$out" test "$out" = on
rm -f "$C"

echo -e "${T_BLUE}State file: the watcher's writer (#381, PDR D6)${T_NC}"
W=$(new_world)
out=$(steps "$W" '
    STATE_FILE=$W/watch/state
    tw_bar_refresh() { trace bar; }
    tw_notify_user() { trace "notify $1"; }
    pass 0 10 10 > /dev/null
    tw_write_state; cat "$STATE_FILE"; echo ---
    W_ATTEMPT=0; W_RECOVERING=1
    tw_set_state fallback; tw_set_state fallback
    W_ATTEMPT=2; W_NEXT_TRY=$((W_NOW + 120))
    tw_write_state; cat "$STATE_FILE"
')
check "the state file: version, state, since, attempt, next, session, updated" "$out" \
    bash -c '[[ $0 == *"version=1"*"state=connected"*"since="[0-9]*"attempt=0"*"next="*"session="*"updated=0"* ]]' "$out"
check "the state file holds only known keys, each once" "$out" \
    bash -c 'awk -F= "/^---/{exit} {print \$1}" <<< "$0" | sort | uniq -d | grep -q . && exit 1; awk -F= "/^---/{exit} {print \$1}" <<< "$0" | grep -qvE "^(version|state|since|attempt|next|session|updated)$" && exit 1; exit 0' "$out"
check "next is a wall-clock time about 120 s ahead" "$out" \
    bash -c 'n=$(sed -n "/^---/,\$p" <<< "$0" | sed -n "s/^next=//p"); now=$(date +%s); ((n >= now + 110 && n <= now + 130))' "$out"
check "entering fallback notifies the user once (not again while it stays)" "$(cat "$W/trace")" \
    test "$(grep -c '^notify ' "$W/trace")" = 1
check "every state change refreshes the status bar" "$(cat "$W/trace")" \
    test "$(grep -c '^bar' "$W/trace")" = 2

# tw_notify_user: notify-send as the user on their session bus; none: nothing
W=$(new_world)
mkdir -p "$W/bin" "$W/runuser/1000"
printf '#!/bin/bash\necho "notify-send DBUS=$DBUS_SESSION_BUS_ADDRESS $*" >> "%s/calls"\n' "$W" > "$W/bin/notify-send"
printf '#!/bin/bash\necho 1000\n' > "$W/bin/id"
chmod +x "$W/bin"/*
notify_says() {
    env -i PATH="$W/bin:/usr/bin:/bin" W="$W" WATCH="$WATCH" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$WATCH"
        REAL_USER=tester
        USER_RUNTIME_BASE=$W/runuser
        as_user() { "$@"; }
        tw_notify_user "traffic is NOT protected"
        echo done
    ' 2>&1
}
out=$(notify_says)
check "no session bus for the user: no notification, no error" "$out" bash -c '[[ $0 == done && ! -e $1 ]]' "$out" "$W/calls"
python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$W/runuser/1000/bus"
out=$(notify_says)
check "a session bus: notify-send on it, as the user" "$(cat "$W/calls" 2> /dev/null)" \
    grep -q "^notify-send DBUS=unix:path=$W/runuser/1000/bus .*traffic is NOT protected" "$W/calls"

# run: stopped on exit, off with the setting off
W=$(new_run_world)
run_bg "$W"
first=$!
wait_for 5 test -s "$W/watch/state"
check "run writes the state file, readable by the user (644)" "$(cat "$W/watch/state" 2> /dev/null)" \
    bash -c 'grep -qx "state=connected" "$0" && [[ $(stat -c %a "$0") == 644 ]]' "$W/watch/state"
kill -TERM "$first"
wait_for 5 gone "$first"
check "on exit the state says stopped" "$(cat "$W/watch/state" 2> /dev/null)" grep -qx "state=stopped" "$W/watch/state"
W=$(new_run_world)
echo DEAD_PEER_RECOVERY=false > "$W/config"
run_bg "$W"
first=$!
wait_for 5 gone "$first"
check "DEAD_PEER_RECOVERY=false: the state says off" "$(cat "$W/watch/state" 2> /dev/null)" grep -qx "state=off" "$W/watch/state"

echo -e "${T_BLUE}State file: the reader in vpn-utils (#381, PDR D6)${T_NC}"
W=$(new_world)
mkdir -p "$W/bin"
ln -s "$PROJECT_ROOT/tests/fakes/fake-stat-root" "$W/bin/stat"
echo "1000.00 0.00" > "$W/uptime"
# reader_says [started] [alive]: load and judge $W/state; "alive": the
# watcher's process runs
reader_says() {
    env -i PATH="$W/bin:/usr/bin:/bin" STATE="$W" W="$W" UTILS="$UTILS" STARTED="${1:-}" ALIVE="${2:-}" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$UTILS"
        WATCH_STATE_FILE=$W/state
        WATCH_UPTIME_FILE=$W/uptime
        watch_running() { [[ -n $ALIVE ]]; }
        if watch_state_current "$STARTED"; then echo "current ${WATCH_STATE[state]}"; else echo stale; fi
    ' 2>&1
}
good='version=1\nstate=fallback\nsince=1797400000\nattempt=2\nnext=1797400300\nsession=1797300000\nupdated=990\n'
printf '%b' "$good" > "$W/state"
check "a valid, fresh state is read" "$(reader_says)" test "$(reader_says)" = "current fallback"
check "a matching session: current" "$(reader_says 1797300000)" test "$(reader_says 1797300000)" = "current fallback"
check "recovering (fallback) while the reconnect's new session starts: still current (#383)" "$(reader_says 1797999999)" \
    test "$(reader_says 1797999999)" = "current fallback"
printf '%b' "${good/state=fallback/state=reconnecting}" > "$W/state"
check "recovering (reconnecting) while the reconnect's new session starts: still current (#383)" "$(reader_says 1797999999)" \
    test "$(reader_says 1797999999)" = "current reconnecting"
printf '%b' "${good/state=fallback/state=connected}" > "$W/state"
check "connected, but for another session: stale" "$(reader_says 1797999999)" test "$(reader_says 1797999999)" = stale
printf '%b' "${good/state=fallback/state=not-passing}" > "$W/state"
check "not passing, but for another session: stale" "$(reader_says 1797999999)" test "$(reader_says 1797999999)" = stale
printf '%b' "$good" > "$W/state"
printf '%b' "${good/updated=990/updated=954}" > "$W/state"
check "updated 46 s ago: stale (the watcher is not running)" "$(reader_says)" test "$(reader_says)" = stale
printf '%b' "${good/updated=990/updated=955}" > "$W/state"
check "updated 45 s ago: still current" "$(reader_says)" test "$(reader_says)" = "current fallback"
# An attempt takes minutes and the watcher writes nothing meanwhile (#455)
for st in reconnecting fallback connected not-passing; do
    want=stale
    [[ $st != reconnecting && $st != fallback ]] || want="current $st"
    printf '%b' "${good/state=fallback/state=$st}" | sed 's/updated=990/updated=850/' > "$W/state"
    out=$(reader_says "" alive)
    check "$st, updated 150 s ago, the watcher's process runs: $want" "$out" test "$out" = "$want"
    out=$(reader_says)
    check "$st, updated 150 s ago, no watcher process: stale" "$out" test "$out" = stale
done
printf '%b' "${good/updated=990/updated=399}" > "$W/state"
out=$(reader_says "" alive)
check "fallback, updated 601 s ago, the watcher's process runs: stale (no attempt takes that long)" "$out" test "$out" = stale
printf '%b' "${good/state=fallback/state=stopped}" > "$W/state"
check "state=stopped: stale" "$(reader_says)" test "$(reader_says)" = stale
printf '%b' "${good}evil=1\n" > "$W/state"
check "an unknown key: rejected" "$(reader_says)" test "$(reader_says)" = stale
printf '%b' "${good}state=connected\n" > "$W/state"
check "a key twice: rejected" "$(reader_says)" test "$(reader_says)" = stale
printf '%b' "${good/state=fallback/state=\$(id)}" > "$W/state"
check "a bad value: rejected" "$(reader_says)" test "$(reader_says)" = stale
printf '%b' "$good" > "$W/state"
head -c 1100 /dev/zero | tr '\0' '#' >> "$W/state"
check "over 1 KiB: rejected" "$(reader_says)" test "$(reader_says)" = stale
printf '%b' "$good" > "$W/real"
rm -f "$W/state"
ln -s "$W/real" "$W/state"
check "a symlink: rejected" "$(reader_says)" test "$(reader_says)" = stale
rm -f "$W/state"
printf '%b' "$good" > "$W/state"
echo "$W/state" > "$W/not_root"
check "not owned by root: rejected" "$(reader_says)" test "$(reader_says)" = stale
rm -f "$W/not_root" "$W/state"
check "no state file: stale" "$(reader_says)" test "$(reader_says)" = stale
printf '%b' "${good/attempt=2\\n/}" > "$W/state"
check "a key missing: rejected" "$(reader_says)" test "$(reader_says)" = stale
printf '%b' "${good/updated=990/updated=0990}" > "$W/state"
check "a number with a leading zero: rejected" "$(reader_says)" test "$(reader_says)" = stale
printf '%b' "${good/updated=990/updated=1006}" > "$W/state"
check "updated more than 5 s ahead of the clock: stale" "$(reader_says)" test "$(reader_says)" = stale
printf '%b' "${good/next=1797400300/next=}" > "$W/state"
check "an empty next (no retry scheduled): still valid" "$(reader_says)" test "$(reader_says)" = "current fallback"
printf '%b' "${good/state=fallback/state=off}" > "$W/state"
check "state=off (a watcher that ended): not current" "$(reader_says)" test "$(reader_says)" = stale
echo garbage > "$W/state"
(sleep 0.05 && printf '%b' "$good" > "$W/state.new" && mv -f "$W/state.new" "$W/state") &
out=$(reader_says)
wait
check "a file caught mid-write is read again: current" "$out" test "$out" = "current fallback"

echo -e "${T_BLUE}vpn status lines (#381, PDR D6)${T_NC}"
MANAGER="$PROJECT_ROOT/src/vpn-manager"
# status_says <plain|accessible> <openvpn yes|no> <state|none|stale> [setting] [attempt] [is-blocking exit code]
status_says() {
    env -i PATH=/usr/bin:/bin MANAGER="$MANAGER" UTILS="$UTILS" MODE="$1" OPENVPN="$2" ST="$3" \
        VPN_TUNNEL_WATCH_PID="$WORK/no-watch.pid" \
        SETTING="${4:-true}" ATTEMPT="${5:-2}" KS="${6:-0}" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source <(sed -n "/^show_watch_state() {\$/,/^}\$/p" "$MANAGER")
        RED="" GREEN="" YELLOW="" NC="" BOLD=""
        get_config_value() { [[ $1 == DEAD_PEER_RECOVERY ]] && echo "$SETTING" || echo "$2"; }
        vpn_session_started() { echo 1797300000; }
        uplink_device() { echo wlan0; }
        kill_switch_blocks() { return "$KS"; }
        watch_state_current() {
            [[ $ST != none && $ST != stale ]] || return 1
            declare -gA WATCH_STATE=([version]=1 [state]=$ST [since]=1797400000 [attempt]=$ATTEMPT [next]=1797400300 [session]=1797300000 [updated]=1)
        }
        TZ=UTC show_watch_state "$MODE" "$OPENVPN"
    ' 2>&1
}
out=$(status_says plain yes not-passing)
check "not-passing: NOT PASSING TRAFFIC since the local time it started" "$out" \
    has "$out" "⚠ VPN Status: NOT PASSING TRAFFIC (since $(TZ=UTC date -d @1797400000 +%H:%M))"
out=$(status_says plain yes reconnecting)
check "reconnecting: the attempt, and traffic blocked by the kill switch" "$out" \
    has "$out" "⚠ VPN Status: RECONNECTING (attempt 2; the kill switch blocks traffic until the VPN is back)"
out=$(status_says plain no fallback)
check "fallback (no OpenVPN running): NOT CONNECTED, traffic NOT protected, the uplink and the next try" "$out" \
    has "$out" "✗ VPN Status: NOT CONNECTED, traffic NOT protected: it bypasses the VPN through wlan0 (reconnecting, attempt 2, next try at $(TZ=UTC date -d @1797400300 +%H:%M))"
out=$(status_says plain yes connected)
check "connected: recovery is watching" "$out" has "$out" "Dead-peer recovery: watching"
out=$(status_says plain yes stale)
check "an OpenVPN session with no current state: recovery is not running" "$out" has "$out" "Dead-peer recovery is not running"
out=$(status_says plain no stale)
check "no VPN and no current state: nothing about recovery" "$out" test -z "$out"
out=$(status_says plain yes stale false)
check "DEAD_PEER_RECOVERY=false: recovery is off" "$out" has "$out" "Dead-peer recovery: off"
for st in not-passing reconnecting fallback stale; do
    out=$(status_says accessible yes "$st")
    check "accessible status, $st: words only, no symbols" "$out" bash -c '[[ -n $0 && $0 != *"⚠"* && $0 != *"✗"* ]]' "$out"
done
out=$(status_says accessible no fallback)
check "accessible fallback says traffic is NOT protected and names the uplink" "$out" \
    bash -c '[[ $0 == *"NOT protected"* && $0 == *wlan0* ]]' "$out"
for st in not-passing reconnecting fallback; do
    out=$(status_says accessible yes "$st")
    case $st in
        not-passing) want="Status: the VPN tunnel has passed no traffic since" ;;
        reconnecting) want="Status: reconnecting, attempt 2. The kill switch blocks all traffic until the VPN is back." ;;
        fallback) want="Status: not connected, and your traffic is NOT protected. It bypasses the VPN through wlan0. Reconnecting, attempt 2; next try at" ;;
    esac
    check "accessible status, $st: the sentence says what it means" "$out" has "$out" "$want"
done
# The kill switch as it is now, not as it was when the attempt began (#455)
for m in plain accessible; do
    out=$(status_says "$m" yes reconnecting true 2 1)
    check "$m, reconnecting, the kill switch turned off meanwhile: NOT protected" "$out" \
        bash -c '[[ $0 == *"NOT protected"* && $0 == *"attempt 2"* && $0 == *"Status: "* && $0 != *"until the VPN is back"* ]]' "$out"
    out=$(status_says "$m" yes reconnecting true 2 2)
    check "$m, reconnecting, the kill switch can't be read: says so" "$out" \
        bash -c '[[ $0 == *"attempt 2"*"an'"'"'t tell whether the kill switch blocks traffic"* && $0 != *"until the VPN is back"* ]]' "$out"
done
out=$(status_says plain yes reconnecting true 2 3)
check "plain, reconnecting, LAN DNS allowed: says that DNS to the router gets out" "$out" \
    has "$out" "RECONNECTING (attempt 2; the kill switch blocks traffic, except DNS to your router, until the VPN is back)"
out=$(status_says accessible yes reconnecting true 2 3)
check "accessible, reconnecting, LAN DNS allowed: says that DNS to the router gets out" "$out" \
    has "$out" "reconnecting, attempt 2. The kill switch blocks all traffic, except DNS to your router, until the VPN is back."
# No attempt of the watcher's own yet (another reconnect holds the lock)
out="$(for m in plain accessible; do for st in reconnecting fallback; do status_says "$m" yes "$st" true 0; done; done)"
check "no attempt counted yet: never 'attempt 0'" "$out" bash -c '[[ $0 != *attempt* ]]' "$out"
next=$(TZ=UTC date -d @1797400300 +%H:%M)
for want in "RECONNECTING (the kill switch blocks traffic until the VPN is back)" \
    "through wlan0 (reconnecting, next try at $next)" \
    "Status: reconnecting. The kill switch blocks all traffic until the VPN is back." \
    "through wlan0. Reconnecting; next try at $next."; do
    check "no attempt counted yet: '$want'" "$out" has "$out" "$want"
done
out=$(status_says plain yes stale false)
check "recovery off: the line says what that means" "$out" has "$out" "if the VPN server stops answering, the VPN is not reconnected"

# The real show_status and show_status_accessible, with the real reader
# and vpn-colors under NO_COLOR, on a state file in a sandbox
E2E="$WORK/e2e"
mkdir -p "$E2E/bin" "$E2E/session"
ln -s "$PROJECT_ROOT/tests/fakes/fake-stat-root" "$E2E/bin/stat"
real_status() {
    env -i PATH="$E2E/bin:/usr/bin:/bin" STATE="$E2E" E2E="$E2E" MANAGER="$MANAGER" UTILS="$UTILS" \
        COLORS="$PROJECT_ROOT/src/vpn-colors" RUNNING="$2" NO_COLOR=1 TZ=UTC \
        VPN_WATCH_STATE_FILE="$E2E/state" VPN_SESSION_DIR="$E2E/session" \
        VPN_TUNNEL_WATCH_PID="${VPN_TUNNEL_WATCH_PID:-$E2E/no-watch.pid}" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$COLORS"
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source <(sed -n "/^show_status() {\$/,/^}\$/p; /^show_status_accessible() {\$/,/^}\$/p; /^show_watch_state() {\$/,/^}\$/p; /^show_wireguard_status() {\$/,/^}\$/p; /^get_config_value() {\$/,/^}\$/p" "$MANAGER")
        CONFIG_FILE=$E2E/config
        VPN_PID_FILE=$E2E/none.pid
        VPN_LOG_FILE=$E2E/none.log
        check_process_health() { return 2; }
        wireguard_session_up() { [[ $RUNNING == wg ]] && session_record_load; }
        wg_handshake_age() { echo 184; }
        kill_switch_blocks() { return 0; }
        is_vpn_running() { [[ $RUNNING == yes || $RUNNING == notun ]]; }
        get_vpn_pid() { echo 4242; }
        get_vpn_interface() { [[ $RUNNING == notun ]] || echo tun0; }
        get_interface_ip() { echo 10.96.0.26; }
        get_vpn_gateway() { echo 10.96.0.1; }
        get_cached_external_ip() { echo 203.0.113.7; }
        show_dns_state() { :; }
        count_tunnels() { echo 1; }
        log_message() { :; }
        notify_event() { echo "NOTIFY: $*"; }
        uplink_device() { echo wlan0; }
        session_record_load() {
            [[ -e $E2E/session/up ]] || return 1
            local proto=openvpn
            [[ $RUNNING == wg ]] && proto=wireguard
            declare -gA SESSION_RECORD=([protocol]=$proto [started]=1797300000 [endpoint]=192.0.2.10 [port]=51820)
        }
        ps() { echo " 01:02"; }
        # As vpn-manager runs
        set -euo pipefail
        "$1"
        echo "END rc=0"
    ' _ "$1" 2>&1
}
up=$(cut -d. -f1 /proc/uptime)
printf 'version=1\nstate=fallback\nsince=1797400000\nattempt=1\nnext=1797400300\nsession=1797300000\nupdated=%s\n' "$up" > "$E2E/state"
out=$(real_status show_status no)
check "vpn status, VPN down and the watcher in fallback: DISCONNECTED, then NOT protected" "$out" \
    bash -c '[[ $0 == *"DISCONNECTED"*"NOT CONNECTED, traffic NOT protected: it bypasses the VPN through wlan0"* ]]' "$out"
check "vpn status under NO_COLOR has no escape codes" "$(cat -v <<< "$out" | head -5)" bash -c '! grep -q $'"'"'\e'"'"' <<< "$0"' "$out"
out=$(real_status show_status_accessible no)
check "accessible vpn status, VPN down and in fallback: says traffic is NOT protected" "$out" has "$out" "your traffic is NOT protected"
check "...and the report goes on to its end" "$out" has "$out" "END rc=0"
# 100 s into an attempt, the watcher's process still running (#455)
mkdir -p "$E2E/fakewatch"
printf '#!/bin/bash\nsleep 30\n' > "$E2E/fakewatch/vpn-tunnel-watch"
chmod +x "$E2E/fakewatch/vpn-tunnel-watch"
"$BASH" "$E2E/fakewatch/vpn-tunnel-watch" run > /dev/null 2>&1 &
fake_watch=$!
echo "$fake_watch" > "$E2E/watch.pid"
printf 'version=1\nstate=fallback\nsince=1797400000\nattempt=1\nnext=\nsession=1797300000\nupdated=%s\n' "$((up - 100))" > "$E2E/state"
out=$(VPN_TUNNEL_WATCH_PID="$E2E/watch.pid" real_status show_status no)
check "vpn status 100 s into an attempt with the kill switch off: still says NOT protected" "$out" has "$out" "traffic NOT protected"
kill "$fake_watch" 2> /dev/null
wait "$fake_watch" 2> /dev/null
rm -f "$E2E/watch.pid"
touch "$E2E/session/up"
printf 'version=1\nstate=connected\nsince=1797400000\nattempt=0\nnext=\nsession=1797300000\nupdated=%s\n' "$up" > "$E2E/state"
out=$(real_status show_status yes)
check "vpn status, connected and watched: recovery is watching" "$out" has "$out" "Dead-peer recovery: watching"
printf 'version=1\nstate=connected\nsince=1797400000\nattempt=0\nnext=\nsession=1797300000\nupdated=%s\n' "$((up - 60))" > "$E2E/state"
out=$(real_status show_status yes)
check "vpn status, connected but the state 60 s old: recovery is not running" "$out" has "$out" "Dead-peer recovery is not running"
check "show_status and show_status_accessible show the watcher's state (OpenVPN, WireGuard, disconnected)" "" \
    bash -c '[[ $(sed -n "/^show_status() {\$/,/^}\$/p; /^show_status_accessible() {\$/,/^}\$/p" "$0" | grep -c "show_watch_state") -eq 6 ]]' "$MANAGER"

echo -e "${T_BLUE}vpn doctor and vpn config (#381, PDR D6, D7)${T_NC}"
DOCTOR="$PROJECT_ROOT/src/vpn-doctor"
doctor_says() {
    env -i PATH=/usr/bin:/bin DOCTOR="$DOCTOR" UTILS="$UTILS" ST="$1" SETTING="${2:-true}" WG="${3:-}" \
        VPN_TUNNEL_WATCH_PID="$WORK/no-watch.pid" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source <(sed -n "/^DEAD_PEER_MISSING_NOTE=/p; /^dead_peer_watch_missing() {\$/,/^}\$/p; /^check_process_health() {\$/,/^}\$/p" "$DOCTOR")
        pgrep() { if [[ $WG == yes ]]; then echo 0; else echo 1; fi; }
        wireguard_session_up() { [[ $WG == yes ]]; }
        wg_handshake_age() { echo 30; }
        vpn_config_value() { [[ $1 == DEAD_PEER_RECOVERY ]] && echo "$SETTING" || echo "$2"; }
        vpn_session_started() { echo 1797300000; }
        watch_state_current() { [[ $ST == running ]]; }
        store_check_result() { echo "$2|$3"; }
        check_process_health
    ' 2>&1
}
out=$(doctor_says running)
check "doctor: one OpenVPN and a running watcher: PASS" "$out" has "$out" "PASS|"
out=$(doctor_says none)
check "doctor: one OpenVPN, no watcher: WARN, recovery is not running" "$out" \
    bash -c '[[ $0 == WARN\|* && $0 == *"Dead-peer recovery is not running"* ]]' "$out"
out=$(doctor_says none false)
check "doctor: no watcher but DEAD_PEER_RECOVERY=false: PASS" "$out" has "$out" "PASS|"

echo -e "${T_BLUE}WireGuard sessions (#387): status, doctor, the session reader${T_NC}"
printf 'version=1\nstate=connected\nsince=1797400000\nattempt=0\nnext=\nsession=1797300000\nupdated=%s\n' "$(cut -d. -f1 /proc/uptime)" > "$E2E/state"
out=$(real_status show_status wg)
check "vpn status, a watched WireGuard session: recovery is watching" "$out" \
    bash -c '[[ $0 == *"CONNECTED (WireGuard)"*"Dead-peer recovery: watching"* ]]' "$out"
out=$(real_status show_status_accessible wg)
check "accessible vpn status, a watched WireGuard session: recovery is watching" "$out" has "$out" "Dead-peer recovery: watching"
printf 'version=1\nstate=connected\nsince=1797400000\nattempt=0\nnext=\nsession=1797300000\nupdated=%s\n' "$(($(cut -d. -f1 /proc/uptime) - 60))" > "$E2E/state"
out=$(real_status show_status wg)
check "vpn status, a WireGuard session with no current watcher: recovery is not running" "$out" has "$out" "Dead-peer recovery is not running"
# A tunnel that passes no traffic is never called connected and fine: the
# watcher's line is the status line (#457, seen live)
for run in wg yes notun; do
    for st in not-passing reconnecting fallback; do
        printf 'version=1\nstate=%s\nsince=1797400000\nattempt=1\nnext=\nsession=1797300000\nupdated=%s\n' \
            "$st" "$(cut -d. -f1 /proc/uptime)" > "$E2E/state"
        case $st in
            not-passing) want="NOT PASSING TRAFFIC" say="passed no traffic" ;;
            reconnecting) want="RECONNECTING (attempt 1" say="Status: reconnecting, attempt 1" ;;
            fallback) want="traffic NOT protected" say="NOT protected" ;;
        esac
        out=$(real_status show_status "$run")
        if [[ $run == notun ]]; then
            check "vpn status, OpenVPN still connecting, $st: NO TUNNEL, then the watcher's line, once" "$out" \
                bash -c '[[ $0 == *"NO TUNNEL"*"$1"* && $(grep -c "$2" <<< "$0") == 1 && $0 != *"✓"* ]]' "$out" "$want" "${want%% (*}"
            continue
        fi
        first=$(grep -m1 "VPN Status:" <<< "$out")
        check "vpn status ($run), $st: its line is the first and only status line, no green one" "$out" \
            bash -c '[[ $0 == *"$2"* && $(grep -c "VPN Status:" <<< "$1") == 1 && $1 != *"[OK]"* && $1 != *"✓"* ]]' "$first" "$out" "$want"
        check "vpn status ($run), $st: the details stay, the event isn't 'connection_established'" "$out" \
            bash -c '[[ $0 == *"Interface: "* && $0 == *"VPN IP: "* && $0 == *"NOTIFY: status_check"* && $0 != *connection_established* ]]' "$out"
        out=$(real_status show_status_accessible "$run")
        check "accessible vpn status ($run), $st: says so instead of 'Status: Connected'" "$out" \
            bash -c '[[ $0 != *[Cc]"onnected ("* && $(grep -c "  Status: " <<< "$0") == 1 && $(grep -c "$1" <<< "$0") == 1 && $0 == *"$1"*"Network Interface: "* ]]' "$out" "$say"
    done
    [[ $run != notun ]] || continue
    printf 'version=1\nstate=connected\nsince=1797400000\nattempt=0\nnext=\nsession=1797300000\nupdated=%s\n' "$(cut -d. -f1 /proc/uptime)" > "$E2E/state"
    out=$(real_status show_status "$run")
    check "vpn status ($run), traffic passing: CONNECTED first, then the watcher" "$out" \
        bash -c '[[ $0 == *"✓ VPN Status: CONNECTED"*"Dead-peer recovery: watching"*"NOTIFY: connection_established"* ]]' "$out"
done
# Right after a connect the watcher runs but has not written its state yet
# (#390, seen live): "starting", not "not running"
mkdir -p "$E2E/fakewatch"
printf '#!/bin/bash\nsleep 30\n' > "$E2E/fakewatch/vpn-tunnel-watch"
chmod +x "$E2E/fakewatch/vpn-tunnel-watch"
"$BASH" "$E2E/fakewatch/vpn-tunnel-watch" run &
fake_watch=$!
echo "$fake_watch" > "$E2E/watch.pid"
rm -f "$E2E/state"
out=$(VPN_TUNNEL_WATCH_PID="$E2E/watch.pid" real_status show_status wg)
check "vpn status right after a connect (the watcher runs, no state yet): starting, not 'not running'" "$out" \
    bash -c '[[ $0 == *"Dead-peer recovery: starting"* && $0 != *"not running"* ]]' "$out"
kill "$fake_watch" 2> /dev/null
wait "$fake_watch" 2> /dev/null
out=$(VPN_TUNNEL_WATCH_PID="$E2E/watch.pid" real_status show_status wg)
check "a PID file whose watcher is gone: not running" "$out" has "$out" "Dead-peer recovery is not running"
sleep 30 &
other=$!
echo "$other" > "$E2E/watch.pid"
out=$(VPN_TUNNEL_WATCH_PID="$E2E/watch.pid" real_status show_status wg)
check "a PID file naming another live program (a reused PID): not running" "$out" has "$out" "Dead-peer recovery is not running"
kill "$other" 2> /dev/null
wait "$other" 2> /dev/null
echo "junk" > "$E2E/watch.pid"
out=$(VPN_TUNNEL_WATCH_PID="$E2E/watch.pid" real_status show_status wg)
check "a PID file with no number: not running" "$out" has "$out" "Dead-peer recovery is not running"
"$BASH" "$E2E/fakewatch/vpn-tunnel-watch" run &
fake_watch=$!
echo "$fake_watch" > "$E2E/real.pid"
rm -f "$E2E/watch.pid"
ln -s "$E2E/real.pid" "$E2E/watch.pid"
out=$(VPN_TUNNEL_WATCH_PID="$E2E/watch.pid" real_status show_status wg)
check "a symlinked PID file is not followed: not running" "$out" has "$out" "Dead-peer recovery is not running"
rm -f "$E2E/watch.pid"
echo "$fake_watch" > "$E2E/watch.pid"
echo "/proc/$fake_watch" > "$E2E/not_root"
out=$(VPN_TUNNEL_WATCH_PID="$E2E/watch.pid" real_status show_status wg)
check "a watcher-like process not owned by root: not running" "$out" has "$out" "Dead-peer recovery is not running"
rm -f "$E2E/not_root"
kill "$fake_watch" 2> /dev/null
wait "$fake_watch" 2> /dev/null
out=$(doctor_says none true yes)
check "doctor: a WireGuard session, no watcher: WARN, recovery is not running" "$out" \
    bash -c '[[ $0 == WARN\|* && $0 == *"Dead-peer recovery is not running"* ]]' "$out"
out=$(doctor_says running true yes)
check "doctor: a WireGuard session with a running watcher: PASS, no dead-peer warning" "$out" \
    bash -c '[[ $0 == PASS\|* && $0 != *"Dead-peer recovery is not running"* ]]' "$out"
out=$(env -i PATH=/usr/bin:/bin UTILS="$UTILS" "$BASH" -c '
    # shellcheck disable=SC1090
    source "$UTILS"
    session_record_load() { declare -gA SESSION_RECORD=([protocol]=wireguard [started]=1797500000); }
    echo "wg=$(vpn_session_started)"
    session_record_load() { declare -gA SESSION_RECORD=([protocol]=openvpn [started]=1797400000); }
    echo "ovpn=$(vpn_session_started) alias=$(openvpn_session_started)"
    session_record_load() { return 1; }
    echo "none=[$(vpn_session_started)]"
' 2>&1)
check "vpn_session_started: a WireGuard session's start" "$out" has "$out" "wg=1797500000"
check "vpn_session_started: an OpenVPN session's start, and the old name still works" "$out" has "$out" "ovpn=1797400000 alias=1797400000"
check "vpn_session_started: no session, nothing" "$out" has "$out" "none=[]"
check "no caller uses the old name openvpn_session_started" "" \
    bash -c '! grep -n "openvpn_session_started" "$0"/vpn-manager "$0"/vpn-doctor "$0"/vpn-tunnel-watch' "$PROJECT_ROOT/src"

C="$WORK/cfg"
mkdir -p "$C"
config_says() {
    env -i PATH=/usr/bin:/bin MANAGER="$MANAGER" UTILS="$UTILS" CONFIG_FILE="$C/config" KS="${KS:-}" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source <(sed -n "/^get_config_value() {\$/,/^}\$/p; /^set_config_value() {\$/,/^}\$/p; /^handle_config_dead_peer_recovery() {\$/,/^}\$/p; /^handle_config() {\$/,/^}\$/p" "$MANAGER")
        print_title() { echo "$*"; }
        vpn_session_started() { :; }
        watch_state_current() { [[ -n $KS ]] && WATCH_STATE=([state]=reconnecting); }
        kill_switch_blocks() { return "$KS"; }
        handle_config "$@"
    ' _ "$@" 2>&1
}
out=$(config_says dead-peer-recovery off)
check "vpn config dead-peer-recovery off: DEAD_PEER_RECOVERY=false" "$out" grep -qx "DEAD_PEER_RECOVERY=false" "$C/config"
out=$(config_says dead-peer-recovery status)
check "vpn config dead-peer-recovery status: off" "$out" bash -c 'plain=$(sed "s/\x1b\[[0-9;]*m//g" <<< "$0"); [[ ${plain,,} == *"dead-peer recovery: off"* ]]' "$out"
out=$(config_says dead-peer-recovery on)
check "vpn config dead-peer-recovery on: DEAD_PEER_RECOVERY=true" "$out" grep -qx "DEAD_PEER_RECOVERY=true" "$C/config"
out=$(config_says dead-peer-recovery status)
check "vpn config dead-peer-recovery status: on" "$out" bash -c 'plain=$(sed "s/\x1b\[[0-9;]*m//g" <<< "$0"); [[ ${plain,,} == *"dead-peer recovery: on"* ]]' "$out"
for want in "0:the kill switch blocks traffic" "1:NOT protected" "2:can't tell whether the kill switch blocks traffic" \
    "3:the kill switch blocks traffic, except DNS to your router"; do
    out=$(KS=${want%%:*} config_says dead-peer-recovery status)
    check "vpn config dead-peer-recovery status, reconnecting, is-blocking ${want%%:*}: ${want#*:}" "$out" has "$out" "${want#*:}"
done
out=$(config_says show)
check "vpn config lists dead-peer-recovery" "$out" has "$out" "vpn config dead-peer-recovery"
out=$(config_says dpr status)
check "vpn config dpr is short for dead-peer-recovery" "$out" bash -c 'plain=$(sed "s/\x1b\[[0-9;]*m//g" <<< "$0"); [[ ${plain,,} == *"dead-peer recovery: on"* ]]' "$out"
rc=0
out=$(config_says dead-peer-recovery maybe) || rc=$?
check "vpn config dead-peer-recovery with a bad argument: usage, and a failure" "rc=$rc $out" \
    bash -c '[[ $0 != 0 && $1 == *"Usage: vpn config dead-peer-recovery"* ]]' "$rc" "$out"

echo -e "${T_BLUE}The live gate (#383): safe by construction${T_NC}"
GATE="$PROJECT_ROOT/tests/live/dead-peer-gate.sh"
check "the gate exists, is executable and has two ABOUTME lines" "" \
    bash -c '[[ -x $0 && $(grep -c "^# ABOUTME:" "$0") -eq 2 ]]' "$GATE"
check "the gate parses (bash -n)" "" bash -n "$GATE"
# Installed by the package or by install.sh: the live gates find either
for gate in "$GATE" "${GATE%/*}/wireguard-gate.sh"; do
    check "${gate##*/} looks for the package first, then for install.sh's copy" "" \
        bash -c 'grep -q "^PROGRAMS=/usr/lib/protonvpn-manager$" "$0" && grep -q "PROGRAMS=/usr/local/bin" "$0" && [[ $(grep -c "/usr/local/bin" "$0") == 1 ]]' "$gate"
done
# status_problem: what the gate says about a line of vpn status
status_problem() {
    "$BASH" -c 'eval "$(sed -n "/^status_problem() {\$/,/^}\$/p" "$0")"; status_problem "$@"' "$GATE" "$@"
}
check "status during a reconnect: RECONNECTING with its attempt is right" "" \
    test -z "$(status_problem reconnecting $'x\n⚠ VPN Status: RECONNECTING (attempt 2; the kill switch blocks traffic until the VPN is back)')"
check "status during a reconnect: CONNECTED is a problem" "" \
    test -n "$(status_problem reconnecting $'✓ VPN Status: CONNECTED (WireGuard)\n⚠ VPN Status: RECONNECTING (attempt 2; the')"
check "status during a reconnect: attempt 0 is a problem" "" \
    test -n "$(status_problem reconnecting '⚠ VPN Status: RECONNECTING (attempt 0; the kill switch blocks')"
check "status during a reconnect: no line about it is a problem" "" \
    test -n "$(status_problem reconnecting '✗ VPN Status: DISCONNECTED')"
check "status on a dead tunnel: NOT PASSING TRAFFIC is right" "" \
    test -z "$(status_problem not-passing '⚠ VPN Status: NOT PASSING TRAFFIC (since 10:00)')"
check "status on a dead tunnel: CONNECTED is a problem" "" \
    test -n "$(status_problem not-passing '✓ VPN Status: CONNECTED')"
watch_line=$(grep -n 'setsid' "$GATE" | head -1 | cut -d: -f1)
trap_line=$(grep -n '^trap restore' "$GATE" | head -1 | cut -d: -f1)
drop_line=$(grep -n 'iptables -I ' "$GATE" | head -1 | cut -d: -f1)
check "the root watchdog is armed, and the restore trap set, before the first drop rule" \
    "watchdog $watch_line, trap $trap_line, drop $drop_line" \
    bash -c '[[ -n $0 && -n $1 && -n $2 ]] && (($0 < $2 && $1 < $2))' "$watch_line" "$trap_line" "$drop_line"
check "every rule it adds drops only replies from one server address, tagged for this run" "" \
    bash -c '! grep "iptables -I " "$0" | grep -vqE "iptables -I INPUT 1 -s \"\\\$ip\" -m comment --comment \"\\\$RUN_TAG\" -j DROP"' "$GATE"
check "the run tag is per run (\$\$), so an older watchdog can't touch this run" "" \
    grep -qE '^RUN_TAG="dead-peer-gate-\$\$"' "$GATE"
check "it never changes a chain policy, OUTPUT or the nat table" "" \
    bash -c '! grep -qE "iptables[^#]* (-P |-I OUTPUT|-A OUTPUT|-t nat)" "$0"' "$GATE"
check "the watchdog removes this run's rules and restores the kill switch" "" \
    bash -c 'sed -n "/setsid -f bash -c/,/dead-peer-gate \"\\\$WATCHDOG_SECONDS\"/p" "$0" | grep -q -- "-D" && sed -n "/setsid -f bash -c/,/dead-peer-gate \"\\\$WATCHDOG_SECONDS\"/p" "$0" | grep -q "disable"' "$GATE"
check "it reads only the profile's remote lines, never prints the profile" "" \
    bash -c '! grep -qE "cat [^|]*(profile|PROFILE)" "$0" && grep -qE "\^remote" "$0"' "$GATE"
check "it is registered as by-hand only (never run by the suite)" "" \
    grep -q "live/dead-peer-gate.sh" "$PROJECT_ROOT/tests/unit/test_suite_safety.sh"
# WireGuard and idle (#390)
check "the gate takes off, on and idle" "" grep -q 'off|on|idle' "$GATE"
check "the gate reads the session's protocol from its record" "" grep -q 's/^protocol=//p' "$GATE"
endpoint_check=$(grep -n 'ipv4_public' "$GATE" | head -1 | cut -d: -f1)
check "a WireGuard endpoint passes ipv4_public before the first drop rule" "check $endpoint_check, drop $drop_line" \
    bash -c '[[ -n $0 && -n $1 ]] && (($0 < $1))' "$endpoint_check" "$drop_line"
check "the WireGuard endpoint comes from the session record, never the profile (no key read)" "" \
    bash -c 'wg=$(sed -n "/^if \[\[ \$proto == wireguard \]\]; then\$/,/^else\$/p" "$0"); [[ -n $wg ]] && grep -q "s/^endpoint=//p" <<< "$wg" && ! grep -q "profile" <<< "$wg" && ! grep -qi privatekey "$0"' "$GATE"
idle_exit=$(grep -n 'exit_idle\|^    run_idle' "$GATE" | head -1 | cut -d: -f1)
check "idle runs before the watchdog and the drop, and adds no rule" "idle $idle_exit, watchdog $watch_line, drop $drop_line" \
    bash -c '[[ -n $0 && -n $1 ]] && (($0 < $1 && $0 < $2)) && ! sed -n "/^run_idle() {\$/,/^}\$/p" "$3" | grep -q iptables' "$idle_exit" "$watch_line" "$drop_line" "$GATE"
check "the route check after the return uses the session's own interface" "" bash -c '! grep -q "\"dev tun\"" "$0"' "$GATE"
check "idle reads the handshake of the session's interface, not a fixed name" "" \
    bash -c 'sed -n "/^run_idle() {\$/,/^}\$/p" "$0" | grep -q "wg show \"\$tunnel_if\""' "$GATE"
check "idle says so when it can't read the handshake" "" \
    bash -c 'sed -n "/^run_idle() {\$/,/^}\$/p" "$0" | grep -q "could not read"' "$GATE"
check "the gate never prints or lists the session directory" "" \
    bash -c '! grep -qE "(cat|ls|find|tail|head)[^|]*\\\$SESSION_DIR([^/]|\$)" "$0"' "$GATE"

# The resume modes (#392, PDR-WIREGUARD-RESUME D6, D7)
check "the gate takes resume and resume-healthy" "" grep -q 'off|on|idle|resume|resume-healthy' "$GATE"
check "resume modes refuse an OpenVPN session" "" grep -q 'resume modes need a WireGuard session' "$GATE"
check "resume modes refuse a machine without suspend to RAM" "" \
    bash -c 'grep -q "/sys/power/state" "$0" && grep -q "suspend to RAM" "$0"' "$GATE"
check "resume refuses the kill switch on" "" grep -q "turn it off for the '\$CASE' case" "$GATE"
warn_line=$(grep -n 'suspends for .* and wakes by itself' "$GATE" | head -1 | cut -d: -f1)
rtc_line=$(grep -n 'rtcwake -m mem' "$GATE" | head -1 | cut -d: -f1)
check "the suspend warning comes before rtcwake" "warning $warn_line, rtcwake $rtc_line" \
    bash -c '[[ -n $0 && -n $1 ]] && (($0 < $1))' "$warn_line" "$rtc_line"
check "the suspend times are fixed (240 s both, Doctor Hubert 2026-12-23), no user input" "" \
    bash -c 'grep -q "RESUME_SLEEP=240" "$0" && grep -q "RESUME_HEALTHY_SLEEP=240" "$0" && ! grep -qE "rtcwake[^#]*\\\$\{?[1-9]" "$0"' "$GATE"
check "the watchdog counts /proc/uptime (time suspended included), not sleeps" "" \
    bash -c 'w=$(sed -n "/setsid -f bash -c/,/dead-peer-gate \"\\\$WATCHDOG_SECONDS\"/p" "$0"); grep -q /proc/uptime <<< "$w" && ! grep -q "waited +=" <<< "$w"' "$GATE"
check "the watchdog also clears the RTC alarm" "" \
    bash -c 'sed -n "/setsid -f bash -c/,/dead-peer-gate \"\\\$WATCHDOG_SECONDS\"/p" "$0" | grep -q "rtcwake -m disable"' "$GATE"
check "the root runner's EXIT trap removes the drop, clears the RTC alarm and marks the run done" "" \
    bash -c 'r=$(sed -n "/^resume_runner() {\$/,/^}\$/p" "$0"); grep -q "trap runner_cleanup EXIT" <<< "$r" && grep -q "rtcwake -m disable" <<< "$r" && grep -q -- "-D " <<< "$r" && grep -q "touch \"\\\$done_flag\"" <<< "$r"' "$GATE"
check "after the wake nothing asks sudo: the runner is one root process started before the suspend" "" \
    bash -c 'r=$(sed -n "/^resume_runner() {\$/,/^}\$/p" "$0"); [[ -n $r ]] && ! grep -q sudo <<< "$r" && grep -q "sudo bash -c" "$0"' "$GATE"
check "both resume modes keep the 15 min watchdog (240 s asleep); only the uplink modes get 20" "" \
    bash -c '[[ $(grep -c "WATCHDOG_SECONDS=1200" "$0") == 1 ]] && grep -q "uplink-\*) WATCHDOG_SECONDS=1200" "$0"' "$GATE"
check "resume modes refuse a machine without deep sleep" "" grep -q 'no deep sleep' "$GATE"
check "the runner sleeps deep (s2idle wakes early) and puts the old mode back on exit" "" \
    bash -c 'r=$(sed -n "/^resume_runner() {\$/,/^}\$/p" "$0"); c=$(sed -n "/^    runner_cleanup() {\$/,/^    }\$/p" "$0"); grep -q "echo deep > /sys/power/mem_sleep" <<< "$r" && grep -q "mem_before" <<< "$c" && grep -q "> /sys/power/mem_sleep" <<< "$c"' "$GATE"
check "deep is set before the suspend" "" \
    bash -c 'r=$(sed -n "/^resume_runner() {\$/,/^}\$/p" "$0"); d=$(grep -n "echo deep >" <<< "$r" | cut -d: -f1); w=$(grep -n "rtcwake -m mem" <<< "$r" | cut -d: -f1); [[ -n $d && -n $w ]] && ((d < w))' "$GATE"
check "deep is set before the drop (a refusal changes nothing)" "" \
    bash -c 'r=$(sed -n "/^resume_runner() {\$/,/^}\$/p" "$0"); d=$(grep -n "echo deep >" <<< "$r" | cut -d: -f1); i=$(grep -n "iptables -I" <<< "$r" | cut -d: -f1); [[ -n $d && -n $i ]] && ((d < i))' "$GATE"
check "the watchdog puts the old sleep mode back too" "" \
    bash -c 'sed -n "/setsid -f bash -c/,/dead-peer-gate \"\\\$WATCHDOG_SECONDS\"/p" "$0" | grep -q "/sys/power/mem_sleep"' "$GATE"
check "before anything changes, the uplink must carry traffic (a bad network stops the run, not the watcher)" "" \
    bash -c 'p=$(grep -n "the network is not usable" "$0" | head -1 | cut -d: -f1); w=$(grep -n "setsid -f bash -c" "$0" | head -1 | cut -d: -f1); [[ -n $p && -n $w ]] && ((p < w))' "$GATE"
check "an uplink that never comes back after the wake is reported as the network's fault" "" \
    grep -q "the network, not the watcher" "$GATE"
check "the runner measures how long the machine really slept (s2idle can wake early)" "" \
    bash -c 'r=$(sed -n "/^resume_runner() {\$/,/^}\$/p" "$0"); grep -q "slept=" <<< "$r" && grep -q "pre=\$(up_s)" <<< "$r"' "$GATE"
check "an early wake makes the run invalid, judged before any other check" "" \
    bash -c 'f=$(sed -n "/^run_resume() {\$/,/^}\$/p" "$0"); e=$(grep -n "woke early" <<< "$f" | head -1 | cut -d: -f1); c=$(grep -n "uplink.s gateway never answered" <<< "$f" | head -1 | cut -d: -f1); [[ -n $e && -n $c ]] && ((e < c))' "$GATE"
check "the runner's HTTPS check runs as the user, not as root" "" \
    bash -c 'sed -n "/^resume_runner() {\$/,/^}\$/p" "$0" | grep "curl" | grep -q "runuser -u"' "$GATE"
check "the runner checks the uplink's gateway and device as the watcher does (never the tunnel)" "" \
    bash -c 'sed -n "/^resume_runner() {\$/,/^}\$/p" "$0" | grep -q "\$dev != \"\$tunnel_if\""' "$GATE"
check "the watchdog clears the RTC alarm only for the resume modes" "" \
    bash -c 'sed -n "/setsid -f bash -c/,/dead-peer-gate \"\\$WATCHDOG_SECONDS\"/p" "$0" | grep -q "\[\[ \$7 == resume\* \]\] && rtcwake -m disable"' "$GATE"

# The uplink modes (#395, PDR-UPLINK-RETRY D8, D9)
check "the gate takes uplink-off and uplink-on" "" grep -q 'off|on|idle|resume|resume-healthy|uplink-off|uplink-on' "$GATE"
check "uplink modes refuse a machine without NetworkManager" "" grep -q 'The uplink modes need NetworkManager' "$GATE"
check "uplink modes refuse an uplink that isn't Wi-Fi" "" grep -q "the uplink isn't Wi-Fi" "$GATE"
check "uplink modes refuse to run over SSH" "" bash -c 'grep -q "SSH_CONNECTION" "$0" && grep -q "over SSH" "$0"' "$GATE"
uw_line=$(grep -n 'Wi-Fi goes off for up to' "$GATE" | head -1 | cut -d: -f1)
off_line=$(grep -n 'nmcli radio wifi off' "$GATE" | head -1 | cut -d: -f1)
check "the Wi-Fi warning comes before Wi-Fi goes off" "warning $uw_line, off $off_line" \
    bash -c '[[ -n $0 && -n $1 ]] && (($0 < $1))' "$uw_line" "$off_line"
check "the restore turns Wi-Fi on first, before the drop and the kill switch" "" \
    bash -c 'r=$(sed -n "/^restore() {\$/,/^}\$/p" "$0"); w=$(grep -n "wifi_on" <<< "$r" | head -1 | cut -d: -f1); d=$(grep -n "remove_drop" <<< "$r" | head -1 | cut -d: -f1); [[ -n $w && -n $d ]] && ((w < d))' "$GATE"
check "turning Wi-Fi on unblocks the radio and has a timeout" "" \
    bash -c 'f=$(sed -n "/^wifi_on() {\$/,/^}\$/p" "$0"); grep -q "rfkill unblock wifi" <<< "$f" && grep -q "timeout 10 nmcli radio wifi on" <<< "$f"' "$GATE"
check "turning Wi-Fi on retries and checks that it really is on" "" \
    bash -c 'f=$(sed -n "/^wifi_on() {\$/,/^}\$/p" "$0"); grep -q "for " <<< "$f" && grep -q "nmcli radio wifi 2> /dev/null) == enabled" <<< "$f"' "$GATE"
check "Wi-Fi still off: the run isn't marked done (the watchdog stays armed) and it says how to fix it" "" \
    bash -c 'r=$(sed -n "/^restore() {\$/,/^}\$/p" "$0"); grep -q "wifi_off == yes" <<< "$r" && grep -q "sudo rfkill unblock wifi; sudo nmcli radio wifi on" <<< "$r"' "$GATE"
check "the watchdog turns Wi-Fi on again, retrying, for the uplink modes" "" \
    bash -c 'w=$(sed -n "/setsid -f bash -c/,/dead-peer-gate \"\\\$WATCHDOG_SECONDS\"/p" "$0"); grep -q "uplink\*" <<< "$w" && grep -q "rfkill unblock wifi" <<< "$w" && grep -q "nmcli radio wifi on" <<< "$w"' "$GATE"
check "the uplink modes get a 20 min watchdog" "" grep -q 'uplink-\*) WATCHDOG_SECONDS=1200' "$GATE"
check "an uplink run passes only with 'the uplink works again' in the log" "" \
    bash -c 'sed -n "/^run_uplink() {\$/,/^}\$/p" "$0" | grep -q "the uplink works again"' "$GATE"
check "the leak checks are one function, used by on and uplink-on" "" \
    bash -c '[[ $(grep -c "^    *leak_checks\$" "$0") -ge 2 ]] && grep -q "^leak_checks() {" "$0"' "$GATE"
check "Wi-Fi is off for at most a bounded time" "" grep -q 'WIFI_OFF_MAX=' "$GATE"

echo -e "${T_BLUE}The watcher's grace after a server route restore (#385)${T_NC}"
W=$(new_world)
mkdir -p "$W/bin"
ln -s "$PROJECT_ROOT/tests/fakes/fake-stat-root" "$W/bin/stat"
# grace_says <age of the restore, s>: the watcher's GRACE, then the real
# in_restore_grace on a restore record that old, for this session
grace_says() {
    env -i PATH="$W/bin:/usr/bin:/bin" STATE="$W" W="$W" WATCH="$WATCH" UTILS="$UTILS" LIB="$LIB" AGE="$1" "$BASH" -c '
        # shellcheck disable=SC1090
        source "$UTILS"
        # shellcheck disable=SC1090
        source "$LIB"
        # shellcheck disable=SC1090
        source "$WATCH"
        detect_real_user() { id -un; }
        tw_setup
        RESTORED_FILE=$W/restored
        printf "%s 1797300000\n" "$(($(date +%s) - AGE))" > "$RESTORED_FILE"
        chmod 644 "$RESTORED_FILE"
        vpn_is_ours() { true; }
        session_token() { echo 1797300000; }
        if in_restore_grace; then echo "grace=$GRACE wait"; else echo "grace=$GRACE reconnect"; fi
    ' 2>&1
}
out=$(grace_says 20)
check "the watcher's grace after a route restore is 30 s" "$out" bash -c '[[ $0 == grace=30\ * ]]' "$out"
check "a restore 20 s old: the watcher still waits" "$out" has "$out" "grace=30 wait"
out=$(grace_says 35)
check "a restore 35 s old: the watcher reconnects (it would have waited 90 s before)" "$out" has "$out" "grace=30 reconnect"
check "50-vpn-reconnect keeps its own 90 s grace" "" \
    grep -qx 'DEFAULT_GRACE=90' "$PROJECT_ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"

echo -e "${T_BLUE}Install${T_NC}"
check "install.sh installs the watcher root-owned (755) into the helper directory" "" \
    bash -c 'l=/usr/local/lib/protonvpn-manager; grep -qE "^file +src/vpn-tunnel-watch +755 +$l/vpn-tunnel-watch " "$0/packaging/files" && grep -qxF "  > sudo install -o root -g root -m 755 src/vpn-tunnel-watch $l/vpn-tunnel-watch" "$0/tests/fixtures/install-record.txt"' "$PROJECT_ROOT"
check "uninstall.sh stops the watcher, then removes it" "" \
    bash -c 'l=/usr/local/lib/protonvpn-manager/vpn-tunnel-watch; grep -xF -A1 "  > sudo $l stop" "$0" | grep -qxF "  > sudo rm -f $l"' "$PROJECT_ROOT/tests/fixtures/install-record.txt"
check "the watcher has two ABOUTME lines" "" test "$(grep -c '^# ABOUTME:' "$WATCH")" -eq 2

check "isolation: no test reached the real wg or ip (the machine may be on WireGuard)" \
    "$(find "$WORK" -name unplanned -exec cat {} + 2> /dev/null)" \
    test -z "$(find "$WORK" -name unplanned 2> /dev/null)"

echo
echo "Results: $TESTS_PASSED/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  failed: %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
