#!/bin/bash
# ABOUTME: Live dead-peer gate (#383, #390, #392, #395): drop the VPN server's replies (OpenVPN or WireGuard), watch the watcher recover
# ABOUTME: Run by hand only, while connected; a root watchdog removes the drop and restores the kill switch whatever happens

# Usage: tests/live/dead-peer-gate.sh off|on|idle|resume|resume-healthy|uplink-off|uplink-on
#   off   with the kill switch off: expect "not passing traffic", then the
#         fallback (traffic NOT protected, through the uplink) within 240 s
#   on    with the kill switch on (turned on for the run, back off after):
#         expect "reconnecting" and nothing leaving outside the tunnel, and
#         vpn status naming the fault for the whole time (#455, #457)
#   idle  10 minutes on a healthy session, nothing dropped: the watcher must
#         never report a problem; for WireGuard, the largest handshake age
#         seen must stay under the watcher's 150 s
#   resume          WireGuard, the kill switch off: drop the endpoint's
#                   replies, suspend for 240 s (rtcwake wakes the machine),
#                   then expect the fast rule's fallback within 60 s of the
#                   uplink working again (#392)
#   resume-healthy  WireGuard: suspend for 600 s with nothing dropped, then
#                   3 minutes with no reconnect
#   uplink-off      the kill switch off: drop the server's replies until the
#   uplink-on       fallback (on: reconnecting, the kill switch turned on for
#                   the run), turn Wi-Fi off until the watcher sees no
#                   network, then turn it on and remove the drop: the next
#                   attempt must start within 30 s of the uplink working,
#                   and the log must say the uplink works again (#395)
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
# The uplink modes (#395): Wi-Fi is off at most WIFI_OFF_MAX seconds (it
# waits for the watcher's "no network", then WIFI_SETTLE more); the next
# attempt must start within RETRY_TARGET seconds of the uplink working
# (a pass, the checks, the gate's polling), the tunnel be back within
# RECOVER_AFTER_RETURN
WIFI_OFF_MAX=200
WIFI_SETTLE=20
RETRY_TARGET=30
RETRY_WAIT=60
RECOVER_AFTER_RETURN=120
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
# on: how long to keep reading vpn status while it reconnects, and how long
# one OpenVPN attempt has to be shown (its line once vanished after 45 s)
STATUS_WATCH=150
STATUS_LONG=60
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
watch_attempt() {
    sed -n 's/^attempt=//p' "$STATE_FILE" 2> /dev/null | head -1
}
# What is wrong with a vpn status report while the tunnel is dead; nothing
# when it is right. Args: $1 = the watcher's state, $2 = the report
status_problem() {
    if [[ $2 == *"Status: CONNECTED"* ]]; then
        echo "says CONNECTED while $1"
    elif [[ $1 == not-passing && $2 != *"NOT PASSING TRAFFIC"* ]]; then
        echo "doesn't say that no traffic passes"
    elif [[ $1 == reconnecting && $2 != *"RECONNECTING"* ]]; then
        echo "doesn't say that it reconnects"
    elif [[ $1 == reconnecting && $2 == *"attempt 0"* ]]; then
        echo "says attempt 0"
    fi
}
watch_session() {
    sed -n 's/^session=//p' "$STATE_FILE" 2> /dev/null | head -1
}

case $CASE in
    off | on | idle | resume | resume-healthy | uplink-off | uplink-on) ;;
    *)
        echo "Usage: $0 off|on|idle|resume|resume-healthy|uplink-off|uplink-on   (off/on: the kill switch during a drop; idle: no drop; resume*: across a suspend; uplink-*: Wi-Fi off and on)" >&2
        exit 2
        ;;
esac
case $CASE in
    uplink-*) WATCHDOG_SECONDS=1200 ;;
esac
VPN=$(command -v vpn) || {
    echo "vpn is not installed (the package, or ./install.sh)" >&2
    exit 2
}
# Root runs only installed, root-owned programs, never ones found through
# PATH in a checkout or a user-writable directory
# The package's programs, or install.sh's
PROGRAMS=/usr/lib/protonvpn-manager
WATCH=$PROGRAMS/vpn-tunnel-watch
if [[ ! -e $WATCH ]]; then
    PROGRAMS=/usr/local/bin
    WATCH=/usr/local/lib/protonvpn-manager/vpn-tunnel-watch
fi
KILL_SWITCH=$PROGRAMS/vpn-kill-switch
for prog in "$KILL_SWITCH" "$WATCH"; do
    if [[ ! -f $prog || -L $prog || $(stat -c '%u %A' "$prog" 2> /dev/null) != 0\ -????-??-?* ]]; then
        echo "$prog is missing or not root-owned and private: install the package, or run ./install.sh" >&2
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
if [[ $CASE == uplink-* ]]; then
    if [[ -n ${SSH_CONNECTION:-} || -n ${SSH_TTY:-} ]]; then
        echo "The uplink modes turn Wi-Fi off: not over SSH (the session would be cut)" >&2
        exit 2
    fi
    if ! command -v nmcli > /dev/null 2>&1 || [[ $(nmcli -t -f RUNNING general 2> /dev/null) != running ]]; then
        echo "The uplink modes need NetworkManager (nmcli) running" >&2
        exit 2
    fi
    up_dev=$(ip -4 route show default 2> /dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") print $(i + 1)}' | head -1)
    if [[ -z $up_dev ]] || ! nmcli -t -f DEVICE,TYPE device 2> /dev/null | grep -qx "$up_dev:wifi"; then
        echo "the uplink isn't Wi-Fi (${up_dev:-no default route}): the uplink modes turn Wi-Fi off and on" >&2
        exit 2
    fi
    if ! timeout 10 curl -s -o /dev/null https://www.google.com; then
        echo "the network is not usable now (HTTPS fails): fix it first" >&2
        exit 2
    fi
    echo "Wi-Fi goes off for up to ${WIFI_OFF_MAX} s: this machine loses the network (SSH, Tailscale, this session) until it is back."
    echo "If it doesn't come back: sudo rfkill unblock wifi; sudo nmcli radio wifi on"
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
    source "$PROGRAMS/vpn-utils"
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
        # The uplink modes: Wi-Fi back on, retrying (NetworkManager may be busy)
        if [[ $7 == uplink* ]]; then
            for i in 1 2 3 4 5 6; do
                rfkill unblock wifi > /dev/null 2>&1
                timeout 10 nmcli radio wifi on > /dev/null 2>&1 && break
                sleep 10
            done
        fi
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
# The uplink modes: Wi-Fi back on (the radio unblocked first), retried
# until NetworkManager says it is enabled. Returns 1 if it never is
wifi_on() {
    local i
    for ((i = 0; i < 5; i++)); do
        sudo -n rfkill unblock wifi > /dev/null 2>&1
        sudo -n timeout 10 nmcli radio wifi on > /dev/null 2>&1
        [[ $(timeout 5 nmcli radio wifi 2> /dev/null) == enabled ]] && return 0
        sleep 2
    done
    return 1
}
wifi_off=no
ks_changed=no
# The resume modes: once the root runner has started, it removes the drop,
# clears the RTC alarm and marks the run done itself
runner_started=no
restore() {
    trap - EXIT INT TERM HUP
    # Wi-Fi first: without it nothing else matters to the user
    if [[ $wifi_off == yes ]] && wifi_on; then
        wifi_off=no
    fi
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
    # Wi-Fi still off: leave the watchdog armed (it retries Wi-Fi)
    if [[ $wifi_off == yes ]]; then
        echo "Wi-Fi is still off. Turn it on: sudo rfkill unblock wifi; sudo nmcli radio wifi on" >&2
        return 0
    fi
    sudo touch "$DONE_FLAG"
}
trap restore EXIT
trap 'exit 130' INT TERM HUP

# 2. For "on": the kill switch on for the run
if [[ ($CASE == on || $CASE == uplink-on) && $ks_before == off ]]; then
    if sudo env HOME="$HOME" "$KILL_SWITCH" enable > /dev/null 2>&1; then
        ks_changed=yes
        pass "kill switch on for the run"
    else
        fail "the kill switch could not be turned on"
        exit 1
    fi
elif [[ ($CASE == off || $CASE == resume || $CASE == uplink-off) && $ks_before == on ]]; then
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

# Read vpn status once and check it (on, #455 and #457). It counts only when
# the watcher's state was the same before and after
status_bad="" status_good=0 dead_good=0
sample_status() {
    local st=$1 report problem
    [[ $st == not-passing || $st == reconnecting ]] || return 0
    report=$(NO_COLOR=1 timeout 30 "$VPN" status 2> /dev/null)
    [[ $(watch_state) == "$st" ]] || return 0
    problem=$(status_problem "$st" "$report")
    if [[ -n $problem ]]; then
        [[ -n $status_bad ]] || status_bad="+$((SECONDS - t0)) s: it $problem"
    elif [[ $st == reconnecting ]]; then
        status_good=$((status_good + 1))
    else
        dead_good=$((dead_good + 1))
    fi
}

# Keep reading vpn status for STATUS_WATCH seconds of reconnecting. The
# time one attempt was shown includes the wait for the next one
watch_status() {
    local start=$SECONDS st attempt last_attempt="" since=$SECONDS longest=0
    while ((SECONDS - start < STATUS_WATCH)); do
        st=$(watch_state)
        attempt=$(watch_attempt)
        if [[ $attempt != "$last_attempt" ]]; then
            info "+$((SECONDS - t0)) s: attempt $attempt"
            last_attempt=$attempt
            since=$SECONDS
        fi
        sample_status "$st"
        ((SECONDS - since > longest)) && longest=$((SECONDS - since))
        sleep 3
    done
    if [[ -n $status_bad ]]; then
        fail "vpn status was wrong at $status_bad"
    elif ((status_good == 0)); then
        fail "vpn status could not be read while reconnecting"
    else
        pass "vpn status was right in every report: $dead_good while not passing traffic, $status_good while reconnecting"
    fi
    ((dead_good > 0)) || info "no report was read in the 'not passing traffic' phase (it is short)"
    if [[ $proto == openvpn ]] && ((longest < STATUS_LONG)); then
        fail "no attempt was shown for ${STATUS_LONG} s (longest: ${longest} s): the case of #455 was not seen, run it again"
    else
        info "one attempt was shown for up to ${longest} s"
    fi
}

# With the kill switch on and reconnecting: nothing leaves outside the tunnel
leak_checks() {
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
}

# Does the uplink's gateway answer? A ping, or with the kill switch on
# (which drops that ping) ARP, as the watcher decides
uplink_answers() {
    local -a tok=()
    local i gw="" dev=""
    read -ra tok < <(ip -4 -o route show default 2> /dev/null) || tok=()
    for ((i = 0; i < ${#tok[@]} - 1; i++)); do
        case ${tok[i]} in
            via) gw=${tok[i + 1]} ;;
            dev) dev=${tok[i + 1]} ;;
        esac
    done
    [[ -n $gw && $dev =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,14}$ && $dev != "$tunnel_if" ]] || return 1
    timeout 2 ping -n -c1 -W1 -I "$dev" -- "$gw" > /dev/null 2>&1 && return 0
    [[ $CASE == uplink-on ]] && sudo -n timeout 3 arping -c1 -w1 -I "$dev" -- "$gw" > /dev/null 2>&1
}

# The uplink modes (#395, PDR-UPLINK-RETRY D8): the drop already holds and
# the watcher is recovering. Wi-Fi off until it sees no network, then on
# with the drop removed: measure from the uplink working (T0) to the next
# attempt (T1) and the tunnel back (T2)
run_uplink() {
    local log=$HOME/.local/state/vpn/reconnect.log new size_off size_on size_t0
    local t_off t_on t0="" t1="" t2="" seen_off=no
    if [[ $CASE == uplink-on ]]; then
        if [[ -z ${first_seen["reconnecting"]:-} ]]; then
            fail "never reported 'reconnecting' within ${FALLBACK_DEADLINE} s"
            return 1
        fi
        pass "reconnecting after ${first_seen["reconnecting"]} s, kill switch on"
        leak_checks
    else
        if [[ -z ${first_seen["fallback"]:-} ]]; then
            fail "no fallback within ${FALLBACK_DEADLINE} s"
            return 1
        fi
        pass "fallback after ${first_seen["fallback"]} s"
    fi
    size_off=$(stat -c %s "$log" 2> /dev/null) || size_off=0
    info "Wi-Fi goes off for up to ${WIFI_OFF_MAX} s now"
    wifi_off=yes
    if ! sudo -n nmcli radio wifi off > /dev/null 2>&1; then
        fail "could not turn Wi-Fi off"
        return 1
    fi
    t_off=$SECONDS
    while ((SECONDS - t_off < WIFI_OFF_MAX - WIFI_SETTLE)); do
        new=$(tail -c +"$((size_off + 1))" "$log" 2> /dev/null)
        if grep -q "no network" <<< "$new"; then
            seen_off=yes
            break
        fi
        sleep 1
    done
    if [[ $seen_off == yes ]]; then
        pass "the watcher saw no network $((SECONDS - t_off)) s after Wi-Fi went off"
    else
        fail "no 'no network' line within $((WIFI_OFF_MAX - WIFI_SETTLE)) s of Wi-Fi going off"
    fi
    sleep "$WIFI_SETTLE"
    new=$(tail -c +"$((size_off + 1))" "$log" 2> /dev/null)
    if grep -qE "attempt [0-9]+ failed; next try" <<< "$new"; then
        fail "an ordinary failure while Wi-Fi was off (the backoff grew)"
    else
        pass "nothing while Wi-Fi was off grew the backoff"
    fi
    size_on=$(stat -c %s "$log" 2> /dev/null) || size_on=0
    if ! wifi_on; then
        fail "Wi-Fi did not come back on"
        return 1
    fi
    wifi_off=no
    remove_drop
    t_on=$SECONDS
    info "Wi-Fi on and the drop removed after $((t_on - t_off)) s"
    while ((SECONDS - t_on < UPLINK_WAIT)); do
        if uplink_answers; then
            t0=$SECONDS
            break
        fi
        sleep 0.5
    done
    if [[ -z $t0 ]]; then
        fail "the uplink's gateway never answered within ${UPLINK_WAIT} s of Wi-Fi on: the network, not the watcher (run again)"
        return 1
    fi
    info "the uplink works $((t0 - t_on)) s after Wi-Fi on"
    size_t0=$(stat -c %s "$log" 2> /dev/null) || size_t0=0
    # An attempt that began while Wi-Fi was off and still runs: the watcher
    # can't try again before it ends, so this run measures nothing
    new=$(tail -c +"$((size_off + 1))" "$log" 2> /dev/null | head -c "$((size_on - size_off))")
    if [[ $(grep -E "Attempting reconnect|Reconnect (successful|failed)" <<< "$new" | tail -1) == *"Attempting reconnect"* ]] &&
        ! tail -c +"$((size_on + 1))" "$log" 2> /dev/null | head -c "$((size_t0 - size_on))" | grep -qE "Reconnect (successful|failed)"; then
        fail "an attempt from before Wi-Fi came back was still running: this run measured nothing, run it again"
        return 1
    fi
    # An attempt already started after Wi-Fi came on counts from T0: the
    # watcher saw the uplink before the gate did
    new=$(tail -c +"$((size_on + 1))" "$log" 2> /dev/null | head -c "$((size_t0 - size_on))")
    if grep -q "Attempting reconnect" <<< "$new"; then
        t1=$t0
    fi
    while [[ -z $t1 ]] && ((SECONDS - t0 < RETRY_WAIT)); do
        new=$(tail -c +"$((size_t0 + 1))" "$log" 2> /dev/null)
        if grep -q "Attempting reconnect" <<< "$new"; then
            t1=$SECONDS
            break
        fi
        sleep 0.5
    done
    new=$(tail -c +"$((size_on + 1))" "$log" 2> /dev/null)
    if grep -q "the uplink works again" <<< "$new"; then
        pass "the watcher saw the uplink work again"
    else
        fail "no 'the uplink works again' line: the attempt did not come from the uplink's return"
    fi
    if [[ -n $t1 ]] && ((t1 - t0 <= RETRY_TARGET)); then
        pass "the next attempt started $((t1 - t0)) s after the uplink worked (target: ${RETRY_TARGET} s)"
    else
        fail "no attempt within ${RETRY_TARGET} s of the uplink working (${t1:+after $((t1 - t0)) s}${t1:-none within ${RETRY_WAIT} s})"
    fi
    while ((SECONDS - t0 < RECOVER_AFTER_RETURN)); do
        if [[ $(watch_state) == connected && $(watch_session) != "$session_before" ]]; then
            t2=$SECONDS
            break
        fi
        sleep 1
    done
    if [[ -z $t2 ]]; then
        fail "not reconnected within ${RECOVER_AFTER_RETURN} s of the uplink working"
        return 1
    fi
    pass "reconnected $((t2 - t0)) s after the uplink worked"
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
}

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
[[ $CASE == on || $CASE == uplink-on ]] && want=reconnecting
last=""
while ((SECONDS - t0 < FALLBACK_DEADLINE)); do
    st=$(watch_state)
    if [[ -n $st && $st != "$last" ]]; then
        info "+$((SECONDS - t0)) s: $st"
        [[ -n ${first_seen[$st]:-} ]] || first_seen[$st]=$((SECONDS - t0))
        last=$st
    fi
    [[ $st == "$want" ]] && break
    [[ $CASE != on ]] || sample_status "$st"
    sleep 3
done
if [[ -n ${first_seen["not-passing"]:-} ]]; then
    pass "not passing traffic noticed after ${first_seen["not-passing"]} s"
else
    fail "never reported 'not passing traffic'"
fi

if [[ $CASE == uplink-* ]]; then
    run_uplink
    restore
    if [[ $wifi_off == no ]]; then
        pass "Wi-Fi on, the drop removed$([[ $ks_changed == yes ]] && echo ", kill switch back off")"
    else
        fail "Wi-Fi is still off (the watchdog keeps trying)"
    fi
    echo
    if ((failures == 0)); then
        echo "Dead-peer live gate ($CASE, $proto): all checks passed"
    else
        echo "Dead-peer live gate ($CASE, $proto): $failures check(s) failed"
    fi
    ((failures == 0))
    exit $?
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
        leak_checks
        watch_status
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
