#!/bin/bash
# ABOUTME: Installs, updates and removes the built package with the real pacman, as root, in a throwaway container only
# ABOUTME: Checks namcap, help and doctor, a removal that is refused, and that nothing stays behind; needs NET_ADMIN to read the firewall

set -uo pipefail

if [[ $# -ne 2 || $2 != --in-a-container ]]; then
    echo "Usage: $0 <folder with the packages of scripts/test-package.sh> --in-a-container" >&2
    echo "It installs and removes packages, and changes the firewall and /etc" >&2
    exit 1
fi
packages=$(realpath "$1")
root=$(unset CDPATH && cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
user=vpntester

# A real computer has an init system as process 1, and somebody's home
first=$(cat /proc/1/comm)
if [[ $EUID -ne 0 || $first =~ ^(init|systemd|runit|openrc-init|s6-svscan|dinit)$ || -e /usr/local/bin/vpn ]] || pacman -Q protonvpn-manager > /dev/null 2>&1; then
    echo "Error: this is not a fresh container (process 1 is $first), or you are not root" >&2
    exit 1
fi

export LC_ALL=C
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
pass() { echo "  ✓ $1"; }
fail() {
    echo "  ✗ $1"
    [[ -z ${2:-} ]] || echo "    ${2//$'\n'/$'\n'    }"
    failed=1
}
# check <name> <detail> <command...>
check() {
    local name=$1 detail=$2
    shift 2
    if "$@"; then pass "$name"; else fail "$name" "$detail"; fi
}
has() { [[ $1 == *"$2"* ]]; }
as_user() { runuser -u "$user" -- env -i HOME="/home/$user" PATH=/usr/bin TERM=dumb LC_ALL=C "$@"; }

# Every path with its type, mode, owner, link target and content. Not
# pacman's own records, and not what every program writes
snapshot() {
    find /etc /usr /var /home /root /opt /srv /run \
        \( -path /var/lib/pacman -o -path /var/cache -o -path /var/log -o -path /run/lock -o -path /etc/ld.so.cache \) -prune \
        -o -printf '%y %m %U:%G %p %l\n' | sort
    find /etc /usr/lib/NetworkManager /usr/share/libalpm "/home/$user" -type f -not -path /etc/ld.so.cache -exec sha256sum {} + 2> /dev/null | sort
}

echo "namcap"
pacman -S --noconfirm --needed namcap openvpn openresolv iptables iputils sudo procps-ng > "$work/deps" 2>&1 || fail "the dependencies install" "$(tail -5 "$work/deps")"
lint=$(namcap "$root/packaging/aur/PKGBUILD" "$packages/protonvpn-manager-0.0.0-1-any.pkg.tar" 2>&1)
rc=$?
check "namcap runs and finds no error" "rc=$rc $lint" bash -c '[[ $0 == 0 ]] && ! grep -q " E: " <<< "$1"' "$rc" "$lint"
echo "$lint" | sed 's/^/    /'

useradd -m "$user"
snapshot > "$work/before"

echo "Installing"
out=$(pacman -U --noconfirm "$packages/protonvpn-manager-0.0.0-1-any.pkg.tar" 2>&1)
rc=$?
check "pacman installs it with its dependencies" "$out" test "$rc" -eq 0
check "it says to run vpn setup" "$out" has "$out" "vpn setup"
check "no step failed" "$out" bash -c '! grep -qiE "error|command failed" <<< "$0"' "$out"
out=$(pacman -Qkk protonvpn-manager 2>&1)
check "every file is as in the package" "$out" has "$out" " 0 altered files"
out=$(as_user vpn help 2>&1)
rc=$?
check "vpn help works for a user" "rc=$rc $out" bash -c '[[ $0 == 0 && $1 == *connect* ]]' "$rc" "$out"

out=$(as_user vpn doctor --json --no-network 2>&1)
# A machine without profiles, credentials and a VPN: these, and no others
found=$(sed -nE 's/^ *"([a-z_]+)": \{"status": "([A-Z]+)".*/\1=\2/p' <<< "$out" | grep -v '=PASS$' | sort | tr '\n' ' ')
want="credentials=FAIL dns=SKIP network=SKIP profiles=FAIL setup=WARN "
check "vpn doctor finds exactly what is missing here" "found: $found
want:  $want
$out" test "$found" = "$want"

echo "Updating"
echo "# mine" > /etc/protonvpn-manager.conf
out=$(pacman -U --noconfirm "$packages/protonvpn-manager-0.0.0-2-any.pkg.tar" 2>&1)
rc=$?
check "pacman updates it" "$out" bash -c '[[ $0 == 0 && $(pacman -Q protonvpn-manager) == *0.0.0-2 ]]' "$rc"
check "no step failed" "$out" bash -c '! grep -qiE "error|command failed" <<< "$0"' "$out"
check "the settings file is left alone" "" grep -qx "# mine" /etc/protonvpn-manager.conf
check "the note about the update is gone" "" test ! -e /run/protonvpn-manager-update

echo "Removing"
chain=$(sed -n 's/^CHAIN_NAME="\(.*\)"$/\1/p' /usr/lib/protonvpn-manager/vpn-kill-switch)
if ! iptables -N "$chain" || ! iptables -A OUTPUT -j "$chain"; then
    fail "the test can set up a kill switch chain (is NET_ADMIN there?)"
fi
snapshot > "$work/refused-before"
out=$(pacman -R --noconfirm protonvpn-manager 2>&1)
rc=$?
snapshot > "$work/refused-after"
check "refused while the kill switch is on" "rc=$rc $out" bash -c '[[ $0 != 0 && ${1,,} == *"kill switch"* ]] && pacman -Q protonvpn-manager > /dev/null' "$rc" "$out"
check "and every file is still there" "$(diff "$work/refused-before" "$work/refused-after")" cmp -s "$work/refused-before" "$work/refused-after"
iptables -D OUTPUT -j "$chain"
iptables -X "$chain"

# What a disconnect leaves behind on some systems: openresolv's folder, empty
mkdir -p /run/resolvconf/keys
out=$(pacman -R --noconfirm protonvpn-manager 2>&1)
rc=$?
check "removed once it is off" "rc=$rc $out" bash -c '[[ $0 == 0 ]] && ! pacman -Q protonvpn-manager > /dev/null 2>&1' "$rc"
rmdir /run/resolvconf/keys /run/resolvconf 2> /dev/null
snapshot > "$work/after"
check "nothing of it is left, and nothing else changed" "$(diff "$work/before" "$work/after" | head -30)" cmp -s "$work/before" "$work/after"

echo ""
if ((failed)); then
    echo "The package test failed"
    exit 1
fi
echo "The package installs, updates and is removed as it should"
