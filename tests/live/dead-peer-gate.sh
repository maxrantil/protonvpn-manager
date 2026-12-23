#!/bin/bash
# ABOUTME: Live dead-peer gate (#383, #390, #392): drop the VPN server's replies (OpenVPN or WireGuard), watch the watcher recover
# ABOUTME: Run by hand only, while connected; a root watchdog removes the drop and restores the kill switch whatever happens

# Usage: tests/live/dead-peer-gate.sh off|on|idle|resume|resume-healthy
#   off   with the kill switch off: expect "not passing traffic", then the
#         fallback (traffic NOT protected, through the uplink) within 240 s
#   on    with the kill switch on (turned on for the run, back off after):
#         expect "reconnecting" and nothing leaving outside the tunnel
#   idle  10 minutes on a healthy session, nothing dropped: the watcher must
#         never report a problem; for WireGuard, the largest handshake age
#         seen must stay under the watcher's 150 s
#   resume          WireGuard, the kill switch off: drop the endpoint's
#                   replies, suspend for 240 s (rtcwake wakes the machine),
#                   then expect the fast rule's fallback within 60 s of the
#                   uplink working again (#392)
#   resume-healthy  WireGuard: suspend for 600 s with nothing dropped, then
#                   3 minutes with no reconnect
# For off, on and resume the drop is then removed and the VPN must come
# back by itself. The resume modes run the suspend, the measurements and
# the clean-up in one root process started before the suspend, so nothing
# after the wake waits on a sudo password.
#
# What off and on change, all undone at the end and by the watchdog: one
# iptables INPUT rule per server address, dropping that address's replies
# (packets still go out, nothing comes back: a dead peer), and, for "on",
# the kill switch. The session record (root's, readable by the user's
# group) says OpenVPN or WireGuard. OpenVPN: the addresses are the
# profile's `remote` lines. WireGuard: the record's endpoint; the
# WireGuard profile, which holds the private key, is never read. Only the
# server addresses are printed.

set -u

CASE=${1:-}
# Per run: an older run's watchdog can neither disarm nor touch this one
RUN_TAG="dead-peer-gate-$$"
DONE_FLAG=/run/protonvpn-manager-dead-peer-gate.$$.done
# (resume's worst case is longer, about 16 min, but its drop is gone by
# then: the runner removes it at most 6 min after the wake)
WATCHDOG_SECONDS=900
# The resume modes (#392): how long the machine sleeps (fixed, never input)
RESUME_SLEEP=240
RESUME_HEALTHY_SLEEP=240
# After the wake: how long the uplink may take, and the target from then
UPLINK_WAIT=120
RESUME_DEADLINE=60
HEALTHY_WATCH=180
# A sleep shorter than the planned one by more than this is an early wake
# (s2idle wakes on interrupts): the run measured nothing
EARLY_WAKE_SLACK=30
STATE_FILE=/run/protonvpn-manager-watch/state
SESSION_DIR=/run/protonvpn-manager-session
SESSION_LOG=$SESSION_DIR/openvpn.log
RECORD=$SESSION_DIR/vpn.state
# idle: how long, and the watcher's WireGuard handshake limit
IDLE_SECONDS=600
WG_DEAD_HANDSHAKE=150
# PRD criterion 1: working internet again within 4 minutes
FALLBACK_DEADLINE=240
# After the drop is removed: the next try may be 5 minutes away, and a
# connect takes up to about 2 minutes
RECOVER_DEADLINE=480
# During the fallback: how long the uplink may take to carry traffic
UPLINK_SETTLE=30
# During the fallback: how long a reconnect attempt may hold tunnel routes
ROUTES_SETTLE=20
DNS_NAME=proton.me
failures=0

pass() { printf '  \033[1;32mPASS\033[0m %s\n' "$1"; }
fail() {
    printf '  \033[1;31mFAIL\033[0m %s\n' "$1"
    failures=$((failures + 1))
}
info() { printf '  \033[1;33mINFO\033[0m %s\n' "$1"; }

# The watcher's state, from its state file (readable by the user)
watch_state() {
    sed -n 's/^state=//p' "$STATE_FILE" 2> /dev/null | head -1
}
watch_session() {
    sed -n 's/^session=//p' "$STATE_FILE" 2> /dev/null | head -1
}

case $CASE in
    off | on | idle | resume | resume-healthy) ;;
    *)
        echo "Usage: $0 off|on|idle|resume|resume-healthy   (off/on: the kill switch during a drop; idle: no drop; resume*: across a suspend)" >&2
        exit 2
        ;;
esac
VPN=$(command -v vpn) || {
    echo "vpn is not installed (run ./install.sh)" >&2
    exit 2
}
# Root runs only installed, root-owned programs, never ones found through
# PATH in a checkout or a user-writable directory
KILL_SWITCH=/usr/local/bin/vpn-kill-switch
for prog in "$KILL_SWITCH" /usr/local/lib/protonvpn-manager/vpn-tunnel-watch; do
    if [[ ! -f $prog || -L $prog || $(stat -c '%u %A' "$prog" 2> /dev/null) != 0\ -????-??-?* ]]; then
        echo "$prog is missing or not root-owned and private: run ./install.sh" >&2
        exit 2
    fi
done
# A finished run's watchdog leaves within 5 s; a running one stays
for ((i = 0; i < 10; i++)); do
    pgrep -f 'dead-peer-gate [0-9]' > /dev/null 2>&1 || break
    sleep 1
done
if pgrep -f 'dead-peer-gate [0-9]' > /dev/null 2>&1; then
    echo "Another gate's watchdog is still waiting: try again later" >&2
    exit 2
fi
# The session: its record says which protocol
proto=$(sed -n 's/^protocol=//p' "$RECORD" 2> /dev/null | head -1)
case $proto in
    openvpn)
        tunnel_if=tun0
        if ! pgrep -f '(^|/)openvpn .*--config' > /dev/null 2>&1; then
            echo "The OpenVPN session is not running: 'vpn connect' first" >&2
            exit 2
        fi
        ;;
    wireguard)
        tunnel_if=wgproton0
        if ! ip link show wgproton0 > /dev/null 2>&1; then
            echo "The WireGuard session has no wgproton0: connect first" >&2
            exit 2
        fi
        ;;
    *)
        echo "No VPN session of this tool: connect first" >&2
        exit 2
        ;;
esac
if [[ $CASE == resume* ]]; then
    if [[ $proto != wireguard ]]; then
        echo "The resume modes need a WireGuard session (vpn custom <profile>.conf)" >&2
        exit 2
    fi
    if ! grep -qw mem /sys/power/state 2> /dev/null; then
        echo "This machine offers no suspend to RAM (/sys/power/state lacks mem)" >&2
        exit 2
    fi
    if ! command -v rtcwake > /dev/null 2>&1; then
        echo "rtcwake is missing (util-linux)" >&2
        exit 2
    fi
    # s2idle wakes on interrupts (17 s instead of 240, 2026-12-23): the
    # runner sleeps deep for the run, so the machine must offer it
    if ! grep -qw deep /sys/power/mem_sleep 2> /dev/null; then
        echo "This machine has no deep sleep (/sys/power/mem_sleep): s2idle wakes too early for a valid run" >&2
        exit 2
    fi
    # A network that doesn't carry traffic now won't after a wake either:
    # stop here, before anything changes, so the run judges the watcher
    up_gw=$(ip -4 route show default 2> /dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "via") print $(i + 1)}' | head -1)
    if [[ -z $up_gw ]] || ! timeout 4 ping -n -c1 -W2 "$up_gw" > /dev/null 2>&1 ||
        ! timeout 10 curl -s -o /dev/null https://www.google.com; then
        echo "the network is not usable now (the uplink's gateway or HTTPS fails): fix it or switch networks first" >&2
        exit 2
    fi
fi
# Right after a connect the watcher needs a moment for its first state
for ((i = 0; i < 20; i++)); do
    [[ $(watch_state) == connected ]] && break
    sleep 1
done
if [[ $(watch_state) != connected ]]; then
    echo "The dead-peer watcher is not watching (vpn status): connect again first" >&2
    echo "  (OpenVPN: vpn reconnect; WireGuard: vpn disconnect, then vpn custom <profile>)" >&2
    exit 2
fi
if [[ $("$VPN" config dead-peer-recovery status 2> /dev/null) != *ON* ]]; then
    echo "Dead-peer recovery is off: 'vpn config dead-peer-recovery on' first" >&2
    exit 2
fi

# idle: watch a healthy session for IDLE_SECONDS; nothing changes, so no
# watchdog and no rule. For WireGuard the handshake age is read as root
# (latest-handshakes: a public key and a time, never a private key)
run_idle() {
    local t0=$SECONDS st epoch now age max_age=0 problem="" read_ok=0
    echo "Dead-peer live gate, idle ($proto): watching for $((IDLE_SECONDS / 60)) min, nothing dropped"
    if [[ $proto == wireguard ]]; then
        sudo -v || return 2
    fi
    while ((SECONDS - t0 < IDLE_SECONDS)); do
        st=$(watch_state)
        if [[ $st != connected && -z $problem ]]; then
            problem="$st at +$((SECONDS - t0)) s"
            info "+$((SECONDS - t0)) s: $st"
        fi
        if [[ $proto == wireguard ]]; then
            epoch=$(sudo -n wg show "$tunnel_if" latest-handshakes 2> /dev/null | awk 'NR == 1 { print $2 }')
            if [[ $epoch =~ ^[1-9][0-9]{0,11}$ ]]; then
                printf -v now '%(%s)T' -1
                age=$((now - epoch))
                ((age > max_age)) && max_age=$age
                read_ok=1
            fi
        fi
        sleep 5
    done
    if [[ -z $problem ]]; then
        pass "no false alarm in $((IDLE_SECONDS / 60)) min (the watcher stayed 'connected')"
    else
        fail "the watcher reported a problem on a healthy session: $problem"
    fi
    if [[ $proto == wireguard ]] && ((!read_ok)); then
        fail "could not read the WireGuard handshake (sudo -n wg show failed)"
    elif [[ $proto == wireguard ]]; then
        if ((max_age < WG_DEAD_HANDSHAKE)); then
            pass "largest WireGuard handshake age seen: ${max_age} s (the watcher's limit: ${WG_DEAD_HANDSHAKE} s)"
        else
            fail "largest WireGuard handshake age seen: ${max_age} s (the watcher's limit: ${WG_DEAD_HANDSHAKE} s)"
        fi
    fi
    echo
    if ((failures == 0)); then
        echo "Dead-peer live gate (idle, $proto): all checks passed"
    else
        echo "Dead-peer live gate (idle, $proto): $failures check(s) failed"
    fi
    ((failures == 0))
}
if [[ $CASE == idle ]]; then
    run_idle
    exit $?
fi

# The server addresses and the VPN's DNS server (for the fallback check)
if [[ $proto == wireguard ]]; then
    # The record's endpoint, only as a public IPv4 address (vpn-utils)
    # shellcheck source=src/vpn-utils
    source /usr/local/bin/vpn-utils
    endpoint=$(sed -n 's/^endpoint=//p' "$RECORD" 2> /dev/null | head -1)
    if ! ipv4_public "$endpoint"; then
        echo "The session record's endpoint is not a public IPv4 address" >&2
        exit 2
    fi
    servers=("$endpoint")
    gw=$(sed -n 's/^dns=//p' "$RECORD" 2> /dev/null | head -1)
else
    # The profile's remote lines (IPv4 only), or the address OpenVPN talks to now
    profile=$(head -1 "$HOME/.local/state/vpn/last_profile" 2> /dev/null)
    mapfile -t servers < <(grep -E '^remote [0-9.]+ ' "$profile" 2> /dev/null | awk '{print $2}' | sort -u |
        grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$')
    if ((${#servers[@]} == 0)); then
        mapfile -t servers < <(grep -oE 'link remote: \[AF_INET\][0-9.]+' "$SESSION_LOG" 2> /dev/null | tail -1 | grep -oE '[0-9.]+$')
    fi
    gw=$(ip -4 route show 0.0.0.0/1 2> /dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "via") print $(i + 1)}' | head -1)
fi
if ((${#servers[@]} == 0)); then
    echo "Could not tell the VPN server's address" >&2
    exit 2
fi
session_before=$(watch_session)

if [[ $CASE == resume* ]]; then
    echo "Dead-peer live gate ($proto), $CASE: endpoint ${servers[*]}"
else
    echo "Dead-peer live gate ($proto), kill switch $CASE: dropping replies from ${servers[*]}"
fi
sudo -v || exit 2
# The run takes up to about 12 minutes: keep sudo's timestamp fresh, so
# removing the drop never waits on a password prompt
while sleep 60; do sudo -n -v 2> /dev/null || break; done &
keepalive=$!
if sudo "$KILL_SWITCH" is-enabled > /dev/null 2>&1; then
    ks_before=on
else
    ks_before=off
fi

# 1. The watchdog, before anything changes: a detached root shell that, if
#    this run has not finished after WATCHDOG_SECONDS, removes this run's
#    rules and puts the kill switch back as it was. It leaves as soon as
#    the run is done (checked every 5 s), so the next run needn't wait
sudo rm -f "$DONE_FLAG"
# Its clock is /proc/uptime, which counts time suspended (#392): the
# limit holds across a suspend
sudo setsid -f bash -c '
    read -r up _ < /proc/uptime
    start=${up%.*}
    # The sleep mode before the run (the resume runner switches to deep)
    ms=$(sed -n "s/.*\[\(.*\)\].*/\1/p" /sys/power/mem_sleep 2> /dev/null)
    while [[ ! -e $2 ]]; do
        read -r up _ < /proc/uptime
        ((${up%.*} - start >= $1)) && break
        sleep 2
    done
    if [[ ! -e $2 ]]; then
        iptables -S INPUT 2> /dev/null | grep -F -- "--comment $3 " | sed "s/^-A /-D /" |
            while read -r -a spec; do iptables "${spec[@]}"; done
        [[ $4 == off ]] && HOME=$5 "$6" disable > /dev/null 2>&1
        [[ $7 == resume* ]] && rtcwake -m disable > /dev/null 2>&1
        [[ $7 == resume* && -n $ms ]] && { echo "$ms" > /sys/power/mem_sleep; } 2> /dev/null
        logger -t dead-peer-gate "watchdog removed the drop rules ($3)" 2> /dev/null
    fi
    rm -f "$2"
' dead-peer-gate "$WATCHDOG_SECONDS" "$DONE_FLAG" "$RUN_TAG" "$ks_before" "$HOME" "$KILL_SWITCH" "$CASE" \
    < /dev/null > /dev/null 2>&1
pass "watchdog armed: removes the drop after $((WATCHDOG_SECONDS / 60)) min whatever happens"

# Remove this run's rules (by their tag)
remove_drop() {
    sudo iptables -S INPUT 2> /dev/null | grep -F -- "--comment $RUN_TAG " | sed 's/^-A /-D /' |
        while read -r -a spec; do sudo iptables "${spec[@]}"; done
}
ks_changed=no
# The resume modes: once the root runner has started, it removes the drop,
# clears the RTC alarm and marks the run done itself
runner_started=no
restore() {
    trap - EXIT INT TERM HUP
    if [[ $runner_started == yes ]]; then
        kill "$keepalive" 2> /dev/null
        # Normally the runner did it; if sudo never started it, no prompt
        sudo -n touch "$DONE_FLAG" 2> /dev/null
        return 0
    fi
    remove_drop
    kill "$keepalive" 2> /dev/null
    if [[ $ks_changed == yes ]]; then
        sudo env HOME="$HOME" "$KILL_SWITCH" disable > /dev/null 2>&1
    fi
    sudo touch "$DONE_FLAG"
}
trap restore EXIT
trap 'exit 130' INT TERM HUP

# 2. For "on": the kill switch on for the run
if [[ $CASE == on && $ks_before == off ]]; then
    if sudo env HOME="$HOME" "$KILL_SWITCH" enable > /dev/null 2>&1; then
        ks_changed=yes
        pass "kill switch on for the run"
    else
        fail "the kill switch could not be turned on"
        exit 1
    fi
elif [[ ($CASE == off || $CASE == resume) && $ks_before == on ]]; then
    echo "The kill switch is on: turn it off for the '$CASE' case (vpn kill-switch off)" >&2
    exit 2
fi

# The resume modes (#392, PDR-WIREGUARD-RESUME D6). The warning first: the
# machine is about to sleep
if [[ $CASE == resume* ]]; then
    resume_secs=$RESUME_SLEEP
    [[ $CASE == resume-healthy ]] && resume_secs=$RESUME_HEALTHY_SLEEP
    echo
    echo "  The machine suspends for ${resume_secs} s and wakes by itself (rtcwake)."
    if [[ $CASE == resume ]]; then
        echo "  The server's replies stay dropped across the suspend; the kill switch is off."
    fi
    echo "  The watchdog removes everything after $((WATCHDOG_SECONDS / 60)) min (suspended time counts)."
    echo "  If it doesn't wake: press the power button; leftover rules: sudo iptables -S INPUT | grep dead-peer-gate"
    echo
fi

# The root runner, one process from before the suspend to the clean-up.
# Prints its progress on stderr and its measurements (uptime seconds) on
# stdout: tw (woken), t0 (the uplink's gateway answers), t1 (fallback),
# t2 (HTTPS over the uplink), tback (the tunnel back, after the drop went)
resume_runner() {
    local mode=$1 secs=$5 recover_wait=$6
    # Globals, not locals: the EXIT trap runs after this function returns
    ip=$2 RUN_TAG=$3 done_flag=$4
    mem_before=$(sed -n 's/.*\[\(.*\)\].*/\1/p' /sys/power/mem_sleep 2> /dev/null)
    local uplink_wait=$7 deadline=$8 healthy_watch=$9 tunnel_if=${10}
    local attempts=/run/protonvpn-manager/reconnect.attempts
    local state=/run/protonvpn-manager-watch/state
    local tw="" t0="" t1="" t2="" tback="" first_down=no problem="" st session_before
    local route_before route_after
    local before after now gw dev i pre slept
    local -a tok=()
    up_s() {
        local u _r
        read -r u _r < /proc/uptime
        echo "${u%.*}"
    }
    drop_off() {
        iptables -S INPUT 2> /dev/null | grep -F -- "--comment $RUN_TAG " | sed "s/^-A /-D /" |
            while read -r -a spec; do iptables "${spec[@]}"; done
    }
    runner_cleanup() {
        drop_off
        rtcwake -m disable > /dev/null 2>&1
        # The sleep mode back as it was
        [[ -z $mem_before ]] || { echo "$mem_before" > /sys/power/mem_sleep; } 2> /dev/null
        touch "$done_flag"
    }
    trap runner_cleanup EXIT
    trap 'exit 130' INT TERM HUP
    watched() { sed -n "s/^$1=//p" "$state" 2> /dev/null | head -1; }
    # The device the endpoint's route uses
    route_dev() {
        local -a rt=()
        local k
        read -ra rt < <(ip -4 -o route get "$ip" 2> /dev/null) || rt=()
        for ((k = 0; k < ${#rt[@]} - 1; k++)); do
            [[ ${rt[k]} == dev ]] && echo "${rt[k + 1]}" && return 0
        done
    }
    route_before=$(route_dev)
    session_before=$(watched session)
    before=$(grep -c "" "$attempts" 2> /dev/null) || before=0
    # Deep sleep, before any change: s2idle wakes on interrupts, often
    # within seconds
    if ! { echo deep > /sys/power/mem_sleep; } 2> /dev/null; then
        echo "result=deep-failed"
        exit 1
    fi
    if [[ $mode == resume ]]; then
        iptables -I INPUT 1 -s "$ip" -m comment --comment "$RUN_TAG" -j DROP || {
            echo "result=drop-failed"
            exit 1
        }
        echo "  dropping replies from $ip" >&2
    fi
    echo "  suspending now (deep)" >&2
    pre=$(up_s)
    if ! rtcwake -m mem -s "$secs" > /dev/null 2>&1; then
        echo "result=rtcwake-failed"
        exit 1
    fi
    tw=$(up_s)
    # /proc/uptime counts time suspended: this is how long it really slept
    slept=$((tw - pre))
    echo "  slept ${slept} s" >&2
    echo "  woken; waiting for the uplink's gateway to answer" >&2
    while (($(up_s) - tw < uplink_wait)); do
        gw="" dev=""
        read -ra tok < <(ip -4 -o route show default 2> /dev/null) || tok=()
        for ((i = 0; i < ${#tok[@]} - 1; i++)); do
            case ${tok[i]} in
                via) gw=${tok[i + 1]} ;;
                dev) dev=${tok[i + 1]} ;;
            esac
        done
        # As the watcher's check: a gateway on a device that isn't the tunnel
        if [[ $gw =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ && $dev =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,14}$ && $dev != "$tunnel_if" ]] &&
            timeout 2 ping -n -c1 -W1 -I "$dev" -- "$gw" > /dev/null 2>&1; then
            t0=$(up_s)
            break
        fi
        first_down=yes
        sleep 0.5
    done
    if [[ $mode == resume && -n $t0 ]]; then
        echo "  uplink working; waiting for the fallback" >&2
        while (($(up_s) - t0 < 2 * deadline)); do
            st=$(watched state)
            [[ -n $t1 || $st != fallback ]] || t1=$(up_s)
            # HTTPS as the user who ran the gate, not as root
            if [[ -n $t1 ]] && runuser -u "${SUDO_USER:-nobody}" -- timeout 5 curl -s -o /dev/null https://www.google.com; then
                t2=$(up_s)
                break
            fi
            sleep 0.5
        done
        drop_off
        now=$(up_s)
        echo "  drop removed; waiting for the tunnel to come back" >&2
        while (($(up_s) - now < recover_wait)); do
            if [[ $(watched state) == connected && $(watched session) != "$session_before" ]]; then
                tback=$(($(up_s) - now))
                break
            fi
            sleep 2
        done
    elif [[ $mode == resume-healthy ]]; then
        echo "  watching for ${healthy_watch} s" >&2
        while (($(up_s) - tw < healthy_watch)); do
            st=$(watched state)
            [[ -n $problem || $st == connected ]] || problem="$st at +$(($(up_s) - tw)) s"
            sleep 2
        done
    fi
    after=$(grep -c "" "$attempts" 2> /dev/null) || after=0
    route_after=$(route_dev)
    echo "result=done"
    echo "tw=$tw"
    echo "slept=$slept"
    echo "t0=$t0"
    echo "first_down=$first_down"
    echo "t1=$t1"
    echo "t2=$t2"
    echo "tback=$tback"
    echo "attempts=$((after - before))"
    echo "problem=$problem"
    echo "route_before=$route_before"
    echo "route_after=$route_after"
}

# The resume modes, as the user: start the runner, then judge its numbers
run_resume() {
    local log=$HOME/.local/state/vpn/reconnect.log log_size new_log res line
    local -A r=()
    log_size=$(stat -c %s "$log" 2> /dev/null) || log_size=0
    runner_started=yes
    res=$(sudo bash -c "$(declare -f resume_runner); resume_runner \"\$@\"" resume-runner \
        "$CASE" "${servers[0]}" "$RUN_TAG" "$DONE_FLAG" "$resume_secs" "$RECOVER_DEADLINE" \
        "$UPLINK_WAIT" "$RESUME_DEADLINE" "$HEALTHY_WATCH" "$tunnel_if" < /dev/null)
    while IFS= read -r line; do
        [[ $line == *=* ]] && r[${line%%=*}]=${line#*=}
    done <<< "$res"
    new_log=$(tail -c +"$((log_size + 1))" "$log" 2> /dev/null)
    if [[ ${r[result]:-} != "done" ]]; then
        fail "the root runner stopped: ${r[result]:-no result}"
        return 1
    fi
    if ((${r[slept]:-0} < resume_secs - EARLY_WAKE_SLACK)); then
        fail "the machine woke early, after ${r[slept]} of ${resume_secs} s (s2idle wakes on interrupts): this run measured nothing, run it again"
        return 1
    fi
    info "slept ${r[slept]} s, woken at uptime ${r[tw]} s; the uplink's gateway answered at ${r[t0]:-never} (down at first: ${r[first_down]})"
    if [[ -z ${r[t0]} ]]; then
        fail "the uplink's gateway never answered within ${UPLINK_WAIT} s of the wake: the network, not the watcher (switch networks and run again)"
        return 1
    fi
    if [[ $CASE == resume ]]; then
        if [[ -n ${r[t1]} ]]; then
            pass "fallback $((r[t1] - r[t0])) s after the uplink worked"
        else
            fail "no fallback within $((2 * RESUME_DEADLINE)) s of the uplink working"
        fi
        if [[ -n ${r[t2]} ]] && ((r[t2] - r[t0] <= RESUME_DEADLINE)); then
            pass "HTTPS over the uplink $((r[t2] - r[t0])) s after it worked (PRD: within ${RESUME_DEADLINE} s)"
        else
            fail "no HTTPS over the uplink within ${RESUME_DEADLINE} s of it working (t2=${r[t2]:-never})"
        fi
        if grep -q "fast rule" <<< "$new_log"; then
            pass "the fast rule fired: $(grep "fast rule" <<< "$new_log" | head -1 | sed 's/^\[[^]]*\] //')"
        else
            fail "the fast rule did not fire (reconnect.log)"
        fi
        info "reconnect attempts during the run: ${r[attempts]}"
        if [[ -n ${r[tback]} ]]; then
            pass "reconnected by itself ${r[tback]} s after the drop was removed"
            if [[ $(ip route get 1.1.1.1 2> /dev/null) == *"dev $tunnel_if"* ]]; then
                pass "traffic goes through the tunnel again"
            else
                fail "traffic does not go through the tunnel"
            fi
            if timeout 6 getent hosts "$DNS_NAME" > /dev/null; then
                pass "DNS resolves"
            else
                fail "DNS does not resolve"
            fi
        else
            fail "not reconnected within ${RECOVER_DEADLINE} s of the drop going (connect again by hand)"
        fi
    else
        if [[ -n ${r[route_after]} && ${r[route_after]} != "$tunnel_if" ]]; then
            pass "the endpoint's route still goes through the uplink (${r[route_before]:-?} before the suspend, ${r[route_after]} after)"
            if [[ -z ${r[problem]} ]]; then
                pass "no false alarm in ${HEALTHY_WATCH} s after the wake (the watcher stayed 'connected')"
            else
                fail "the watcher reported a problem on a healthy session: ${r[problem]}"
            fi
            if [[ ${r[attempts]} == 0 ]] && ! grep -q "peer is dead" <<< "$new_log"; then
                pass "no reconnect after the resume"
            else
                fail "a reconnect after the resume (${r[attempts]} attempt(s))"
            fi
        else
            info "the endpoint's route was lost (PDR-WIREGUARD-DEAD-PEER X3): a reconnect is expected"
            if grep -q "fast rule" <<< "$new_log" && [[ ${r[attempts]} == 0 ]]; then
                fail "the fast rule fired but nothing reconnected"
            elif [[ $(watch_state) == connected ]]; then
                pass "the tunnel is back"
            else
                fail "the tunnel is not back"
            fi
        fi
    fi
}
if [[ $CASE == resume* ]]; then
    run_resume
    restore
    echo
    if ((failures == 0)); then
        echo "Dead-peer live gate ($CASE, $proto): all checks passed"
    else
        echo "Dead-peer live gate ($CASE, $proto): $failures check(s) failed"
    fi
    ((failures == 0))
    exit $?
fi

# 3. The drop: replies from every server address
for ip in "${servers[@]}"; do
    sudo iptables -I INPUT 1 -s "$ip" -m comment --comment "$RUN_TAG" -j DROP || {
        fail "could not add the drop for $ip"
        exit 1
    }
done
t0=$SECONDS
pass "dropping replies from ${#servers[@]} server address(es)"

# 4. Watch the states until the expected one (or the deadline)
declare -A first_seen=()
want=fallback
[[ $CASE == on ]] && want=reconnecting
last=""
while ((SECONDS - t0 < FALLBACK_DEADLINE)); do
    st=$(watch_state)
    if [[ -n $st && $st != "$last" ]]; then
        info "+$((SECONDS - t0)) s: $st"
        [[ -n ${first_seen[$st]:-} ]] || first_seen[$st]=$((SECONDS - t0))
        last=$st
    fi
    [[ $st == "$want" ]] && break
    sleep 3
done
if [[ -n ${first_seen["not-passing"]:-} ]]; then
    pass "not passing traffic noticed after ${first_seen["not-passing"]} s"
else
    fail "never reported 'not passing traffic'"
fi

if [[ $CASE == off ]]; then
    if [[ -n ${first_seen["fallback"]:-} ]]; then
        pass "fallback after ${first_seen["fallback"]} s (PRD: internet back within ${FALLBACK_DEADLINE} s)"
        # The reconnect's cleanup takes them down; a WireGuard reconnect
        # attempt puts routes back while it waits (up to 10 s) for a
        # handshake, then rolls back: give them ROUTES_SETTLE seconds
        routes_gone=""
        for ((i = 0; i < ROUTES_SETTLE; i++)); do
            if [[ -z $(ip -4 route show 0.0.0.0/1 2> /dev/null) ]]; then
                routes_gone=$i
                break
            fi
            sleep 1
        done
        if [[ -n $routes_gone ]]; then
            pass "the dead tunnel's routes are gone (after ${routes_gone} s)"
        else
            fail "a tunnel route is still there ${ROUTES_SETTLE} s after the fallback"
        fi
        if [[ -n $gw ]] && grep -qE "^nameserver[[:space:]]+${gw//./\\.}([[:space:]]|$)" /etc/resolv.conf; then
            fail "resolv.conf still names the VPN's DNS ($gw)"
        else
            pass "resolv.conf no longer names the VPN's DNS"
        fi
        # The drop stays: the uplink must work while the reconnects fail.
        # DNS changes hands just after the fallback (the VPN's entry goes,
        # NetworkManager's and Tailscale's come back), so it gets
        # UPLINK_SETTLE seconds; how long it took is part of the result
        t_fb=$SECONDS
        uplink_ok=""
        while ((SECONDS - t_fb < UPLINK_SETTLE)); do
            if timeout 8 curl -s -o /dev/null https://www.google.com; then
                uplink_ok=$((SECONDS - t_fb))
                break
            fi
            sleep 2
        done
        if [[ -n $uplink_ok ]]; then
            pass "the uplink carries traffic ${uplink_ok} s after the fallback, $((SECONDS - t0)) s after the drop (NOT protected, as intended)"
        else
            fail "no internet through the uplink within ${UPLINK_SETTLE} s of the fallback"
            info "resolv.conf nameservers: $(grep -E '^nameserver' /etc/resolv.conf | awk '{print $2}' | tr '\n' ' ')"
            info "route to 1.1.1.1: $(ip route get 1.1.1.1 2> /dev/null | head -1)"
        fi
        if [[ $("$VPN" status 2> /dev/null) == *"traffic NOT protected"* ]]; then
            pass "vpn status says traffic is NOT protected"
        else
            fail "vpn status does not show the fallback"
        fi
    else
        fail "no fallback within ${FALLBACK_DEADLINE} s"
    fi
else
    if [[ -n ${first_seen["fallback"]:-} ]]; then
        fail "a fallback with the kill switch on"
    fi
    if [[ -n ${first_seen["reconnecting"]:-} ]]; then
        pass "reconnecting after ${first_seen["reconnecting"]} s, kill switch on"
        if timeout 5 ping -c 1 -W 3 1.1.1.1 > /dev/null 2>&1; then
            fail "IPv4 traffic leaves while reconnecting"
        else
            pass "no IPv4 traffic leaves while reconnecting"
        fi
        if [[ -n $(ip -6 route show default 2> /dev/null) ]] &&
            timeout 5 ping -6 -c 1 -W 3 2606:4700:4700::1111 > /dev/null 2>&1; then
            fail "IPv6 traffic leaves while reconnecting"
        else
            pass "no IPv6 traffic leaves while reconnecting"
        fi
        if command -v dig > /dev/null 2>&1; then
            if timeout 6 dig +short +time=2 +tries=1 @1.1.1.1 "$DNS_NAME" > /dev/null 2>&1; then
                fail "DNS (port 53) leaves while reconnecting"
            else
                pass "no DNS (port 53) leaves while reconnecting"
            fi
        else
            info "DNS leak check skipped (dig missing)"
        fi
        if [[ $("$VPN" status 2> /dev/null) == *"RECONNECTING"* ]]; then
            pass "vpn status says RECONNECTING"
        else
            fail "vpn status does not show reconnecting"
        fi
    else
        fail "never reported 'reconnecting' within ${FALLBACK_DEADLINE} s"
    fi
fi

# 5. The server answers again: the VPN must come back by itself
remove_drop
t1=$SECONDS
info "drop removed at +$((t1 - t0)) s; waiting for the watcher to reconnect"
back=""
while ((SECONDS - t1 < RECOVER_DEADLINE)); do
    st=$(watch_state)
    if [[ -n $st && $st != "$last" ]]; then
        info "+$((SECONDS - t0)) s: $st"
        last=$st
    fi
    if [[ $st == connected && $(watch_session) != "$session_before" ]]; then
        back=$((SECONDS - t1))
        break
    fi
    sleep 3
done
if [[ -n $back ]]; then
    pass "reconnected by itself ${back} s after the server answered again"
    if [[ $(ip route get 1.1.1.1 2> /dev/null) == *"dev $tunnel_if"* ]]; then
        pass "traffic goes through the tunnel again"
    else
        fail "traffic does not go through the tunnel"
    fi
    if timeout 6 getent hosts "$DNS_NAME" > /dev/null; then
        pass "DNS resolves"
    else
        fail "DNS does not resolve"
    fi
else
    fail "not reconnected within ${RECOVER_DEADLINE} s (vpn reconnect fixes it by hand)"
fi

# 6. Put everything back, then check Tailscale's DNS as after the WireGuard gate
restore
pass "drop removed$([[ $ks_changed == yes ]] && echo ", kill switch back off")"
if command -v tailscale > /dev/null 2>&1 && command -v dig > /dev/null 2>&1; then
    if timeout 5 dig +short +time=3 @100.100.100.100 "$DNS_NAME" > /dev/null 2>&1; then
        pass "Tailscale DNS (100.100.100.100) answers"
    else
        info "Tailscale DNS (100.100.100.100) does not answer (expected while the VPN holds DNS)"
    fi
fi

echo
if ((failures == 0)); then
    echo "Dead-peer live gate ($CASE, $proto): all checks passed"
else
    echo "Dead-peer live gate ($CASE, $proto): $failures check(s) failed"
fi
((failures == 0))
