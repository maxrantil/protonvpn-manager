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

# Docker and Podman leave a mark. A real computer has an init system as
# process 1, and may have the tool
first=$(cat /proc/1/comm)
if [[ $EUID -ne 0 || (! -e /.dockerenv && ! -e /run/.containerenv) || -z $first ||
    $first =~ ^(init|systemd|runit|openrc-init|s6-svscan|dinit)$ || -e /usr/local/bin/vpn ]] || pacman -Q protonvpn-manager > /dev/null 2>&1; then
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

# clean <output>: no step of the package failed or complained
clean() { ! grep -qiE "error|failed|warning|line [0-9]+:|could not" <<< "$1"; }

# Every path with its type, mode, owner, link target and content. Not
# pacman's own records, what sudo, logins, openresolv and Docker write, the
# test's own sudo rule, or the user's home: that has its own check
system_files() {
    find /etc /usr /var /home /root /opt /srv /run \
        \( -path /var/lib/pacman -o -path /var/cache -o -path /var/log -o -path /run/lock -o -path /etc/ld.so.cache \
        -o -path /run/sudo -o -path /var/lib/lastlog -o -path /run/resolvconf -o -path /run/docker.sock -o -path /etc/sudoers.d -o -path "/home/$user" \) -prune -o "$@"
}
snapshot() {
    system_files -printf '%y %m %U:%G %p %l\n' | sort
    system_files -type f -print0 | sort -z | xargs -0 sha256sum
}
home_files() { find "/home/$user" -printf '%y %m %U:%G %p %l\n' -type f -exec sha256sum {} + | sort; }

echo "namcap"
pacman -S --noconfirm --needed namcap openvpn openresolv iptables iputils sudo procps-ng > "$work/deps" 2>&1 || fail "the dependencies install" "$(tail -5 "$work/deps")"
lint=$(namcap "$root/packaging/aur/PKGBUILD" "$packages/protonvpn-manager-0.0.0-1-any.pkg.tar" 2>&1)
rc=$?
check "namcap runs and finds no error" "rc=$rc $lint" bash -c '[[ $0 == 0 ]] && ! grep -q " E: " <<< "$1"' "$rc" "$lint"
echo "$lint" | sed 's/^/    /'

useradd -m "$user"
# What vpn setup needs of NetworkManager: its folders, and an nmcli that
# answers. The service itself can't run in this container
mkdir -p /etc/NetworkManager/{conf.d,dispatcher.d}
printf '#!/bin/bash\necho "$*" >> /var/log/nmcli-calls\n' > /usr/bin/nmcli
chmod 755 /usr/bin/nmcli
# Called by the user and by root
touch /var/log/nmcli-calls
chmod 666 /var/log/nmcli-calls
snapshot > "$work/before"

echo "Installing"
out=$(pacman -U --noconfirm "$packages/protonvpn-manager-0.0.0-1-any.pkg.tar" 2>&1)
rc=$?
check "pacman installs it with its dependencies" "$out" test "$rc" -eq 0
check "it says to run vpn setup" "$out" has "$out" "vpn setup"
check "no step complained" "$out" clean "$out"
out=$(pacman -Qkk protonvpn-manager 2>&1)
check "every file is as in the package" "$out" has "$out" " 0 altered files"
out=$(as_user vpn help 2>&1)
rc=$?
check "vpn help works for a user" "rc=$rc $out" bash -c '[[ $0 == 0 && $1 == *connect* ]]' "$rc" "$out"

out=$(as_user vpn doctor --json --no-network 2>&1)
# A machine without profiles, credentials and a VPN: these, and no others
found=$(sed -nE 's/^ *"([a-z_]+)": \{"status": "([A-Z]+)".*/\1=\2/p' <<< "$out" | grep -v '=PASS$' | sort | tr '\n' ' ')
want="configuration=FAIL file_permissions=FAIL network=SKIP process_health=INFO setup=WARN sudoers=INFO "
check "vpn doctor finds exactly what is missing here" "found: $found
want:  $want
$out" test "$found" = "$want"

echo "Setting up"
echo "$user ALL=(ALL) NOPASSWD: ALL" > "/etc/sudoers.d/$user"
out=$(as_user vpn setup 2>&1)
rc=$?
dropin=/etc/NetworkManager/conf.d/protonvpn-manager-dns.conf
repair=/etc/NetworkManager/dispatcher.d/40-vpn-dns-repair
reconnect=/etc/NetworkManager/dispatcher.d/50-vpn-reconnect
check "vpn setup links the DNS settings and hook, and writes the settings file" "rc=$rc $out" \
    test "$rc" -eq 0 -a -L "$dropin" -a -L "$repair" -a -f /etc/protonvpn-manager.conf
out=$(as_user vpn setup --enable reconnect 2>&1)
check "and an opt-in hook on request" "$out" test -L "$reconnect"
check "all links reach a file of the package" "" test -f "$dropin" -a -x "$repair" -a -x "$reconnect"

echo "Updating"
# As if the next version's DNS settings differ, and with a hook copied by hand
[[ ! -L $dropin ]] || echo "# before the update" >> "$(realpath "$dropin")"
rm "$reconnect"
install -m 755 "$root/etc/NetworkManager/dispatcher.d/50-vpn-reconnect" "$reconnect"
cp /etc/protonvpn-manager.conf "$work/conf"
: > /var/log/nmcli-calls
out=$(pacman -U --noconfirm "$packages/protonvpn-manager-0.0.0-2-any.pkg.tar" 2>&1)
rc=$?
check "pacman updates it" "$out" bash -c '[[ $0 == 0 && $(pacman -Q protonvpn-manager) == *0.0.0-2 ]]' "$rc"
check "no step complained" "$out" clean "$out"
check "pre_upgrade and post_upgrade: NetworkManager reloads its changed settings" "$(cat /var/log/nmcli-calls)" grep -qx "general reload conf" /var/log/nmcli-calls
check "post_upgrade: a known copy of a hook becomes a link" "$out" test -L "$reconnect" -a -x "$reconnect"
check "the settings file is left alone" "" cmp -s "$work/conf" /etc/protonvpn-manager.conf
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
check "refused while the kill switch is on" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *"The kill switch is on. Run: vpn kill-switch off"* ]] && pacman -Q protonvpn-manager > /dev/null' "$rc" "$out"
check "and every file is still there" "$(diff "$work/refused-before" "$work/refused-after")" cmp -s "$work/refused-before" "$work/refused-after"
iptables -D OUTPUT -j "$chain"
iptables -X "$chain"

# What a disconnect leaves behind on some systems: openresolv's folder, empty
mkdir -p /run/resolvconf/keys
home_files > "$work/home"
: > /var/log/nmcli-calls
out=$(pacman -R --noconfirm protonvpn-manager 2>&1)
rc=$?
check "removed once it is off" "rc=$rc $out" bash -c '[[ $0 == 0 ]] && ! pacman -Q protonvpn-manager > /dev/null 2>&1' "$rc"
check "no step complained" "$out" clean "$out"
check "NetworkManager gets its DNS back" "$out" grep -qx "general reload conf" /var/log/nmcli-calls
check "the user's home is as it was" "$(diff "$work/home" <(home_files))" cmp -s "$work/home" <(home_files)
snapshot > "$work/after"
check "nothing of it is left, and nothing else changed" "$(diff "$work/before" "$work/after" | head -30)" cmp -s "$work/before" "$work/after"

echo ""
if ((failed)); then
    echo "The package test failed"
    exit 1
fi
echo "The package installs, updates and is removed as it should"
