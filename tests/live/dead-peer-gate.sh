#!/bin/bash
# ABOUTME: Live dead-peer gate (#383, PDR-DEAD-PEER-RECOVERY §6): drop the VPN server's replies, watch the watcher recover
# ABOUTME: Run by hand only, while connected; a root watchdog removes the drop and restores the kill switch whatever happens

# Usage: tests/live/dead-peer-gate.sh off|on
#   off  with the kill switch off: expect "not passing traffic", then the
#        fallback (traffic NOT protected, through the uplink) within 240 s
#   on   with the kill switch on (turned on for the run, back off after):
#        expect "reconnecting" and nothing leaving outside the tunnel
# Then the drop is removed and the VPN must come back by itself.
#
# What it changes, all undone at the end and by the watchdog: one iptables
# INPUT rule per server address of the connected profile, dropping that
# address's replies (packets still go out, nothing comes back: a dead
# peer), and, for "on", the kill switch. It reads only the profile's
# `remote` lines and prints only the server addresses.

set -u

CASE=${1:-}
# Per run: an older run's watchdog can neither disarm nor touch this one
RUN_TAG="dead-peer-gate-$$"
DONE_FLAG=/run/protonvpn-manager-dead-peer-gate.$$.done
WATCHDOG_SECONDS=900
STATE_FILE=/run/protonvpn-manager-watch/state
SESSION_LOG=/run/protonvpn-manager-session/openvpn.log
# PRD criterion 1: working internet again within 4 minutes
FALLBACK_DEADLINE=240
# After the drop is removed: the next try may be 5 minutes away, and a
# connect takes up to about 2 minutes
RECOVER_DEADLINE=480
# During the fallback: how long the uplink may take to carry traffic
UPLINK_SETTLE=30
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

if [[ $CASE != off && $CASE != on ]]; then
    echo "Usage: $0 off|on   (the kill switch during the run)" >&2
    exit 2
fi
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
if pgrep -f 'dead-peer-gate [0-9]' > /dev/null 2>&1; then
    echo "Another gate's watchdog is still waiting: try again later" >&2
    exit 2
fi
if ! pgrep -f '(^|/)openvpn .*--config' > /dev/null 2>&1; then
    echo "No OpenVPN session: 'vpn connect' first" >&2
    exit 2
fi
if [[ $(watch_state) != connected ]]; then
    echo "The dead-peer watcher is not watching (vpn status): 'vpn reconnect' first" >&2
    exit 2
fi
if [[ $("$VPN" config dead-peer-recovery status 2> /dev/null) != *ON* ]]; then
    echo "Dead-peer recovery is off: 'vpn config dead-peer-recovery on' first" >&2
    exit 2
fi

# The server addresses: the profile's remote lines (IPv4 only), or the
# address OpenVPN talks to now
profile=$(head -1 "$HOME/.local/state/vpn/last_profile" 2> /dev/null)
mapfile -t servers < <(grep -E '^remote [0-9.]+ ' "$profile" 2> /dev/null | awk '{print $2}' | sort -u |
    grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$')
if ((${#servers[@]} == 0)); then
    mapfile -t servers < <(grep -oE 'link remote: \[AF_INET\][0-9.]+' "$SESSION_LOG" 2> /dev/null | tail -1 | grep -oE '[0-9.]+$')
fi
if ((${#servers[@]} == 0)); then
    echo "Could not tell the VPN server's address" >&2
    exit 2
fi
gw=$(ip -4 route show 0.0.0.0/1 2> /dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "via") print $(i + 1)}' | head -1)
session_before=$(watch_session)

echo "Dead-peer live gate, kill switch $CASE: dropping replies from ${servers[*]}"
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
sudo setsid -f bash -c '
    for ((waited = 0; waited < $1; waited += 5)); do
        [[ -e $2 ]] && break
        sleep 5
    done
    if [[ ! -e $2 ]]; then
        iptables -S INPUT 2> /dev/null | grep -F -- "--comment $3 " | sed "s/^-A /-D /" |
            while read -r -a spec; do iptables "${spec[@]}"; done
        [[ $4 == off ]] && HOME=$5 "$6" disable > /dev/null 2>&1
        logger -t dead-peer-gate "watchdog removed the drop rules ($3)" 2> /dev/null
    fi
    rm -f "$2"
' dead-peer-gate "$WATCHDOG_SECONDS" "$DONE_FLAG" "$RUN_TAG" "$ks_before" "$HOME" "$KILL_SWITCH" \
    < /dev/null > /dev/null 2>&1
pass "watchdog armed: removes the drop after $((WATCHDOG_SECONDS / 60)) min whatever happens"

# Remove this run's rules (by their tag)
remove_drop() {
    sudo iptables -S INPUT 2> /dev/null | grep -F -- "--comment $RUN_TAG " | sed 's/^-A /-D /' |
        while read -r -a spec; do sudo iptables "${spec[@]}"; done
}
ks_changed=no
restore() {
    trap - EXIT INT TERM HUP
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
elif [[ $CASE == off && $ks_before == on ]]; then
    echo "The kill switch is on: turn it off for the 'off' case (vpn kill-switch off)" >&2
    exit 2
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
        if [[ -z $(ip -4 route show 0.0.0.0/1 2> /dev/null) ]]; then
            pass "the dead tunnel's routes are gone"
        else
            fail "a tunnel route is still there"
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
    if [[ $(ip route get 1.1.1.1 2> /dev/null) == *"dev tun"* ]]; then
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
    echo "Dead-peer live gate ($CASE): all checks passed"
else
    echo "Dead-peer live gate ($CASE): $failures check(s) failed"
fi
((failures == 0))
