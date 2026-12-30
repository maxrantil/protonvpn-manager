#!/bin/bash
# ABOUTME: Live WireGuard gate (#361, PDR-WIREGUARD §6): connect one profile, check DNS, routes and teardown
# ABOUTME: Run by hand only; a root watchdog runs `vpn cleanup` after 45 s whatever happens to this script

# Usage: tests/live/wireguard-gate.sh <profile.conf>
# Touch ~/vpn-wg-keep before a run to keep the session up after the checks
# (read once, then deleted). Prints no key and no server address.

set -u

PROFILE=${1:-}
WATCHDOG_SECONDS=45
# Per run: an older run's watchdog can neither disarm nor fire on this one
DONE_FLAG=/run/protonvpn-manager-wg-gate.$$.done
KEEP_FILE="$HOME/vpn-wg-keep"
DNS_NAME=proton.me
failures=0

pass() { printf '  \033[1;32mPASS\033[0m %s\n' "$1"; }
fail() {
    printf '  \033[1;31mFAIL\033[0m %s\n' "$1"
    failures=$((failures + 1))
}
info() { printf '  \033[1;33mINFO\033[0m %s\n' "$1"; }

if [[ -z $PROFILE || ! -f $PROFILE || $PROFILE != *.conf ]]; then
    echo "Usage: $0 <WireGuard profile.conf>" >&2
    exit 2
fi
VPN=$(command -v vpn) || {
    echo "vpn is not installed (run ./install.sh)" >&2
    exit 2
}
# Root runs only the installed, root-owned vpn-manager, never one found
# through PATH in a checkout or a user-writable directory
PROGRAMS=/usr/lib/protonvpn-manager
[[ -e $PROGRAMS/vpn-manager ]] || PROGRAMS=/usr/local/bin
VPN_MANAGER=$PROGRAMS/vpn-manager
if [[ ! -f $VPN_MANAGER || -L $VPN_MANAGER || $(stat -c '%u %A' "$VPN_MANAGER" 2> /dev/null) != 0\ -????-??-?* ]]; then
    echo "$VPN_MANAGER is missing or not root-owned and private: run ./install.sh" >&2
    exit 2
fi
if pgrep -f 'wireguard-gate [0-9]' > /dev/null 2>&1; then
    echo "Another gate's watchdog is still waiting: try again in a minute" >&2
    exit 2
fi
# A VPN up: an OpenVPN process or this tool's WireGuard link (not the word
# CONNECTED in vpn status, which DISCONNECTED also contains)
if pgrep -f '(^|/)openvpn .*--config' > /dev/null 2>&1 || ip link show wgproton0 > /dev/null 2>&1; then
    echo "A VPN is connected: run 'vpn disconnect' first" >&2
    exit 2
fi

keep=no
if [[ -e $KEEP_FILE ]]; then
    keep=yes
    rm -f "$KEEP_FILE"
fi

echo "WireGuard live gate: $(basename "$PROFILE")"
sudo -v || exit 2

# 1. The watchdog, before anything touches the network: a detached root
#    shell that cleans up after $WATCHDOG_SECONDS unless this run disarms it.
#    Its cleanup also turns the kill switch off: it is there to give the
#    host its network back
sudo rm -f "$DONE_FLAG"
sudo setsid -f bash -c '
    sleep "$1"
    if [[ ! -e $2 ]]; then
        HOME=$3 "$4" cleanup > /dev/null 2>&1
        logger -t wireguard-gate "watchdog ran vpn cleanup" 2> /dev/null
    fi
    rm -f "$2"
' wireguard-gate "$WATCHDOG_SECONDS" "$DONE_FLAG" "$HOME" "$VPN_MANAGER" < /dev/null > /dev/null 2>&1
pass "watchdog armed: vpn cleanup in ${WATCHDOG_SECONDS}s"

rules_before=$(ip rule show)

teardown() {
    "$VPN" disconnect > /dev/null 2>&1 || sudo env HOME="$HOME" "$VPN_MANAGER" cleanup > /dev/null 2>&1
}

# 2. Connect
if ! "$VPN" custom "$PROFILE" > /dev/null 2>&1; then
    fail "vpn custom did not connect (see ~/.local/state/vpn/vpn_connect.log)"
    teardown
    sudo touch "$DONE_FLAG"
    exit 1
fi
pass "connected"

# 3. DNS first: on a failure tear down at once
if timeout 5 getent hosts "$DNS_NAME" > /dev/null; then
    pass "DNS resolves through the tunnel"
else
    fail "DNS does not resolve: tearing down now"
    teardown
    sudo touch "$DONE_FLAG"
    exit 1
fi

# 4. The session
status=$("$VPN" status 2> /dev/null)
if [[ $status == *"CONNECTED (WireGuard)"* ]]; then
    pass "vpn status: CONNECTED (WireGuard)"
else
    fail "vpn status does not show the WireGuard session"
fi
if timeout 5 ping -c 1 -W 3 1.1.1.1 > /dev/null 2>&1; then
    pass "traffic passes"
else
    fail "no traffic (ping 1.1.1.1)"
fi
if [[ $(ip route get 1.1.1.1 2> /dev/null) == *"dev wgproton0"* ]]; then
    pass "traffic goes through wgproton0"
else
    fail "traffic does not go through wgproton0"
fi
if [[ $("$VPN" status 2> /dev/null) == *"Last handshake: "*"s ago"* ]]; then
    pass "a handshake happened"
else
    fail "no handshake"
fi
if [[ $(ip rule show) == "$rules_before" ]]; then
    pass "no policy rules added (Tailscale's stay first)"
else
    fail "the policy rules changed"
fi
# IPv6 is blocked by the IPv6 guard (ip6tables), not by routes: the uplink
# keeps its IPv6 default route, the guard rejects what would use it
if sudo "$PROGRAMS/vpn-kill-switch" ipv6-guard status > /dev/null 2>&1; then
    pass "the IPv6 guard is on"
else
    fail "the IPv6 guard is off while connected"
fi
if [[ -z $(ip -6 route show default 2> /dev/null) ]]; then
    pass "no IPv6 out: no IPv6 default route"
elif timeout 5 ping -6 -c 1 -W 3 2606:4700:4700::1111 > /dev/null 2>&1; then
    fail "IPv6 traffic leaves outside the tunnel"
else
    pass "IPv6 traffic is blocked outside the tunnel"
fi
if "$VPN" doctor --check=process > /dev/null 2>&1; then
    pass "vpn doctor --check=process"
else
    fail "vpn doctor --check=process"
fi

# 5. Keep the session, or tear down and check the host is back
if [[ $keep == yes && $failures -eq 0 ]]; then
    sudo touch "$DONE_FLAG"
    info "kept connected (~/vpn-wg-keep); 'vpn disconnect' when done"
    exit 0
fi
teardown
sudo touch "$DONE_FLAG"
if ip link show wgproton0 > /dev/null 2>&1; then
    fail "wgproton0 still exists"
else
    pass "wgproton0 removed"
fi
if [[ -e /run/protonvpn-manager-session/vpn.state ]]; then
    fail "the session record is still there"
else
    pass "session record removed"
fi
if [[ -z $(ip route show 0.0.0.0/1) ]]; then
    pass "the tunnel routes are gone"
else
    fail "a tunnel route is left"
fi
if [[ $(ip rule show) == "$rules_before" ]]; then
    pass "policy rules as before"
else
    fail "the policy rules changed"
fi
if timeout 5 getent hosts "$DNS_NAME" > /dev/null; then
    pass "DNS resolves after teardown"
else
    fail "DNS does not resolve after teardown"
fi
if command -v tailscale > /dev/null 2>&1 && command -v dig > /dev/null 2>&1; then
    if timeout 5 dig +short +time=3 @100.100.100.100 "$DNS_NAME" > /dev/null 2>&1; then
        pass "Tailscale DNS (100.100.100.100) answers again"
    else
        fail "Tailscale DNS (100.100.100.100) does not answer"
    fi
else
    info "Tailscale DNS check skipped (tailscale or dig missing)"
fi

echo
if ((failures == 0)); then
    echo "WireGuard live gate: all checks passed"
else
    echo "WireGuard live gate: $failures check(s) failed"
fi
((failures == 0))
