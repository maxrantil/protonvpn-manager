#!/bin/bash
# ABOUTME: Tests for what pacman runs around the package (packaging/package-steps) and for old copies of the tool (#167, PDR-AUR-PACKAGE §4)
# ABOUTME: The package's files are built into a sandbox with every system path in it; iptables, ip, nmcli, resolvconf and sudo are fakes

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

TESTS_RUN=0
TESTS_FAILED=0
FAILED_TESTS=()

# check <name> <detail> <command...>: passes when the command succeeds
check() {
    local name=$1 detail=$2
    shift 2
    TESTS_RUN=$((TESTS_RUN + 1))
    if "$@"; then
        echo "  ✓ $name"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        FAILED_TESTS+=("$name")
        echo "  ✗ $name"
        [[ -n $detail ]] && echo "    ${detail//$'\n'/$'\n'    }"
    fi
}
has() { [[ $1 == *"$2"* ]]; }
hasnt() { [[ $1 != *"$2"* ]]; }
gone() { [[ ! -e $1 && ! -L $1 ]]; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
umask 022
export LC_ALL=C
bash "$PROJECT_ROOT/packaging/build-tree.sh" "$PROJECT_ROOT" "$WORK/tree"

DISPATCHER=etc/NetworkManager/dispatcher.d
DROPIN=etc/NetworkManager/conf.d/protonvpn-manager-dns.conf
SHARE=usr/share/protonvpn-manager
LIB=usr/lib/protonvpn-manager

# begin <name>: a sandbox of its own with the package in it. A fake prints
# $ROOT/out.<program>, fails when fail.<program> is there and hangs when
# hang.<program> is; every call is written down
begin() {
    ROOT="$WORK/$1"
    mkdir -p "$ROOT/fakes" "$ROOT/proc/1" "$ROOT/proc/self" "$ROOT/run/NetworkManager" "$ROOT/run/protonvpn-manager" "$ROOT/run/protonvpn-manager-session" \
        "$ROOT/run/protonvpn-manager-watch" "$ROOT/etc/NetworkManager/conf.d" "$ROOT/$DISPATCHER" "$ROOT/etc/elogind/system-sleep" \
        "$ROOT/usr/lib/elogind/system-sleep" "$ROOT/usr/local/bin" "$ROOT/usr/local/lib/protonvpn-manager" "$ROOT/home/.config/vpn" "$ROOT/ipv6"
    cp -a "$WORK/tree/." "$ROOT/"
    ln -s / "$ROOT/proc/1/root"
    : > "$ROOT/calls"
    printf 'nameserver 192.0.2.53\n' > "$ROOT/etc/resolv.conf"
    printf '1: lo: <LOOPBACK> mtu 65536 \\    link/loopback\n' > "$ROOT/out.ip"
    printf -- '-P OUTPUT ACCEPT\n' | tee "$ROOT/out.iptables" > "$ROOT/out.ip6tables"
    echo "NetworkManager" > "$ROOT/out.resolvconf"
    local program
    for program in ip iptables iptables-nft ip6tables ip6tables-nft iptables-legacy ip6tables-legacy resolvconf nmcli pacman pgrep getent who tailscale; do
        cat > "$ROOT/fakes/$program" << F
#!/bin/bash
echo "$program \$*" >> "$ROOT/calls"
[[ -e $ROOT/hang.$program ]] && exec sleep 20
[[ -e $ROOT/fail.$program ]] && { echo "$program: broken" >&2; exit 4; }
[[ "$program \$*" == "resolvconf --version" ]] && { echo "openresolv 3.17.4"; exit; }
[[ "$program \$*" == "ip link show wgproton0" ]] && ! grep -q wgproton0 "$ROOT/out.ip" && exit 1
[[ "$program \$*" == "resolvconf -i" && ! -s "$ROOT/out.resolvconf" ]] && exit 2
[[ "$program" == pacman ]] && { grep -qxF -- "\${!#}" "$ROOT/owned" 2> /dev/null && exit 0; exit 1; }
[[ "$program" == pgrep ]] && exit 1
[[ "$program \$*" == "ip -o link show dev "* ]] && exit 1
[[ "$program \$*" == "resolvconf -l "* ]] && exit 2
cat "$ROOT/out.$program" 2> /dev/null
exit 0
F
    done
    # Everything in the sandbox is root's, except what FOREIGN names
    cat > "$ROOT/fakes/stat" << F
#!/bin/bash
args=("\$@")
if [[ \${!#} == "$ROOT"/* && \$* == *%u* ]]; then
    owner=0
    grep -qxF -- "\${!#}" "$ROOT/foreign" 2> /dev/null && owner=1000
    for i in "\${!args[@]}"; do args[i]=\${args[i]//%u/\$owner}; done
fi
exec /usr/bin/stat "\${args[@]}"
F
    # Refuses anything outside the sandbox
    cat > "$ROOT/fakes/sudo" << F
#!/bin/bash
echo "sudo \$*" >> "$ROOT/calls"
for arg in "\$@"; do
    case "\$arg" in
        "$ROOT"/*) ;;
        /*) echo "\$*" >> "$WORK/outside"; exit 99 ;;
    esac
done
exec "\$@"
F
    printf '#!/bin/bash\n[[ -e "%s/hang.rm" ]] && exec sleep 20\nfor a in "$@"; do case $a in "%s"/*|-*) ;; *) echo "rm $*" >> "%s/outside"; exit 99;; esac; done\n[[ -e "%s/fail.rm" ]] && exit 1\nexec /usr/bin/rm "$@"\n' "$ROOT" "$ROOT" "$WORK" "$ROOT" > "$ROOT/fakes/rm"
    cat > "$ROOT/fakes/install" << 'F'
#!/bin/bash
args=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o | -g) shift 2 ;;
        *) args+=("$1"); shift ;;
    esac
done
exec /usr/bin/install "${args[@]}"
F
    chmod +x "$ROOT"/fakes/*
    # Only paths, the root check and the limits are changed
    sed -i -E "s#(^|[\"'(= :\\-])/(etc|run|var/run|usr/lib/elogind|usr/lib/NetworkManager|usr/lib/protonvpn-manager)/#\1$ROOT/\2/#g; s#-d /run/#-d $ROOT/run/#; s#^OLD_PREFIX=.*#OLD_PREFIX=$ROOT/usr/local#; s#/proc/(\\$|sys)#$ROOT/proc/\1#g" \
        "$ROOT/$LIB"/{package-steps,vpn-setup,vpn-utils,vpn-doctor,vpn-tunnel-watch}
    sed -i -E "s#^STEPS_PATH=.*#STEPS_PATH=$ROOT/fakes:/usr/bin:/bin#; s#^PROC_DIR=.*#PROC_DIR=$ROOT/proc#; s#^IPV6_DIR=.*#IPV6_DIR=$ROOT/ipv6#; s#^LEGACY_TABLES=.*#LEGACY_TABLES=$ROOT/proc/ip#; s#^UPGRADE_NOTE=.*#UPGRADE_NOTE=$ROOT/run/note#; s#^STEP_LIMIT=.*#STEP_LIMIT=1#; s#^WATCH_STOP_LIMIT=.*#WATCH_STOP_LIMIT=2#; s#EUID != 0#0#" "$ROOT/$LIB/package-steps"
    printf '#!/bin/bash\necho "watch $*" >> "%s/calls"\n[[ -e "%s/hang.watch" ]] && exec sleep 20\n[[ ! -e "%s/fail.watch" ]]\n' "$ROOT" "$ROOT" "$ROOT" > "$ROOT/$LIB/vpn-tunnel-watch"
}
steps() { env HOME="$ROOT/home" bash "$ROOT/$LIB/package-steps" "$1" 2>&1; }
vpn_setup() { env -i PATH="$ROOT/fakes:/usr/bin:/bin" HOME="$ROOT/home" USER=tester LC_ALL=C NO_COLOR=1 bash "$ROOT/$LIB/vpn-setup" "$@" 2>&1; }
# A process in the sandbox's /proc. Args: $1 = pid, $2 = name, $3... = command line
process() {
    local pid=$1 name=$2
    shift 2
    mkdir -p "$ROOT/proc/$pid"
    echo "$name" > "$ROOT/proc/$pid/comm"
    printf '%s\0' "$@" > "$ROOT/proc/$pid/cmdline"
}
# refused <name> <text> <command>: the removal is refused, with this reason and command only
refused() {
    local out rc
    out=$(steps check-removal)
    rc=$?
    check "refused: $1" "rc=$rc $out" bash -c '[[ $0 == 1 && $1 == *"$2"*"$3"* && $(grep -c "^- " <<< "$1") == 1 ]]' "$rc" "$out" "$2" "$3"
}

echo "The check before a removal"
begin off
out=$(steps check-removal)
rc=$?
check "nothing is on: allowed, without a word" "rc=$rc $out" test "$rc" -eq 0 -a -z "$out"
check "it only reads" "$(cat "$ROOT/calls")" bash -c '! grep -qvE "^(ip -d -o link show|ip6?tables(-nft)? -w 5 -S|resolvconf (--version|-i))$" "$0"' "$ROOT/calls"
: > "$ROOT/out.resolvconf"
check "openresolv has no entry at all (it then exits with 2): allowed" "$(steps check-removal)" steps check-removal
echo "4: wgproton0: <UP> mtu 1420 \\    link/none \\    wireguard addrgenmode none" >> "$ROOT/out.ip"
refused "WireGuard is up" "connected (WireGuard)" "vpn disconnect"
sed -i 's/wireguard addr/dummy addr/' "$ROOT/out.ip"
echo "5: wg0: <UP> mtu 1420 \\    link/none \\    wireguard addrgenmode none" >> "$ROOT/out.ip"
process 70 openvpn /usr/bin/openvpn --config /etc/openvpn/work.conf
check "another program's WireGuard and OpenVPN: allowed" "" steps check-removal
process 71 openvpn /usr/bin/openvpn --config /home/tester/se.ovpn --writepid "$ROOT/var/run/openvpn.pid" --daemon
refused "an OpenVPN from an older version of this tool runs" "connected (OpenVPN)" "vpn disconnect"
process 71 openvpn /usr/bin/openvpn --config "$ROOT/run/protonvpn-manager-session/profile.ovpn" --daemon
refused "this tool's OpenVPN runs" "connected (OpenVPN)" "vpn disconnect"
begin chains
echo "-N VPN_KILL_SWITCH" >> "$ROOT/out.iptables"
refused "the kill switch is on" "kill switch is on" "vpn kill-switch off"
begin chains-nft
echo "-N VPN_KILL_SWITCH" > "$ROOT/out.iptables-nft"
refused "the kill switch is on, and iptables was switched to legacy since" "kill switch is on" "vpn kill-switch off"
begin chains-legacy
echo "-N VPN_KILL_SWITCH" > "$ROOT/out.iptables-legacy"
steps check-removal > /dev/null
check "legacy tables that aren't loaded aren't asked (that would load them)" "$(cat "$ROOT/calls")" bash -c '! grep -q legacy "$0"' "$ROOT/calls"
echo filter > "$ROOT/proc/ip_tables_names"
refused "the kill switch is on in the legacy tables" "kill switch is on" "vpn kill-switch off"
: > "$ROOT/fail.iptables-legacy"
refused "loaded legacy tables that can't be read" "iptables-legacy" "exit code 4"
begin hang-nft
: > "$ROOT/hang.iptables-nft"
refused "the nft tables give no answer" "iptables-nft" "no answer"
begin chains6
echo "-N VPN_IPV6_GUARD" >> "$ROOT/out.ip6tables"
refused "the IPv6 guard is on" "guards against" "vpn disconnect"
begin dns
echo "NetworkManager tun0.protonvpn" > "$ROOT/out.resolvconf"
refused "the VPN's DNS is left" "DNS is still set" "vpn cleanup"
begin reconnect
: > "$ROOT/run/protonvpn-manager/reconnect.lock"
exec 9> "$ROOT/run/protonvpn-manager/reconnect.lock"
flock -n 9
refused "a reconnect holds its lock" "reconnecting" "vpn disconnect"
exec 9>&-
check "the lock is free again: allowed" "" steps check-removal
process 72 bash /bin/bash "$ROOT/$LIB/vpn-tunnel-watch" run
echo 72 > "$ROOT/run/protonvpn-manager-watch/pid"
up=$(cut -d. -f1 /proc/uptime)
for state in reconnecting fallback connected; do
    printf 'version=1\nstate=%s\nsince=%s\nattempt=1\nnext=\nsession=\nupdated=%s\n' "$state" "$up" "$((up > 100 ? up - 100 : 0))" > "$ROOT/run/protonvpn-manager-watch/state"
    [[ $state == connected ]] || refused "the watcher is recovering ($state), also when it last said so a while ago" "reconnecting" "vpn disconnect"
done
check "an idle watcher doesn't stop the removal" "$(steps check-removal)" steps check-removal
begin pending
printf 'version=1\nprotocol=wireguard\ninterface=wgproton0\nstarted=%s\nstate=pending\nendpoint=1.1.1.1\nport=51820\naddress=10.2.0.2/32\ndns=10.2.0.1\n' "$(date +%s)" > "$ROOT/run/protonvpn-manager-session/vpn.state"
refused "a connect is under way" "connecting" "vpn disconnect"
begin all
echo "4: wgproton0: <UP> mtu 1420 \\    link/none \\    wireguard addrgenmode none" >> "$ROOT/out.ip"
echo "-N VPN_KILL_SWITCH" >> "$ROOT/out.iptables"
echo "-N VPN_DNS_GUARD" >> "$ROOT/out.iptables"
echo "wgproton0.protonvpn" > "$ROOT/out.resolvconf"
out=$(steps check-removal)
check "all together: every reason is named, and what to do then" "$out" bash -c '[[ $(grep -c "^- " <<< "$0") == 4 && $0 == *"remove the package again"*"vpn cleanup"* ]]' "$out"
ln -sfn "$ROOT/home" "$ROOT/proc/1/root"
check "in a chroot: allowed" "$(steps check-removal)" steps check-removal

echo "A check that fails, or takes too long"
for program in ip iptables ip6tables resolvconf; do
    begin "fail-$program"
    : > "$ROOT/fail.$program"
    # resolvconf --version has to work: only the list fails
    [[ $program != resolvconf ]] || sed -i 's/^\[\[ -e .*fail.resolvconf/[[ $1 == -i ]] \&\& &/' "$ROOT/fakes/resolvconf"
    refused "$program fails" "can't be read" "exit code 4"
done
for program in ip iptables resolvconf; do
    begin "hang-$program"
    : > "$ROOT/hang.$program"
    out=$(steps check-removal)
    rc=$?
    check "refused: $program hangs" "rc=$rc $out" bash -c '[[ $0 == 1 && $1 == *"no answer within 1 seconds"* ]]' "$rc" "$out"
done
begin fail-version
: > "$ROOT/fail.resolvconf"
sed -i '/resolvconf --version/d' "$ROOT/fakes/resolvconf"
refused "resolvconf doesn't work at all" "can't be read" "exit code 4"
begin no-ipv6
rmdir "$ROOT/ipv6"
: > "$ROOT/fail.ip6tables"
check "without IPv6 in the kernel ip6tables isn't asked" "" steps check-removal
begin whole-limit
: > "$ROOT/hang.iptables"
sed -i 's/^STEP_LIMIT=.*/STEP_LIMIT=9/; s/^WHOLE_LIMIT=.*/WHOLE_LIMIT=1/' "$ROOT/$LIB/package-steps"
out=$(steps check-removal)
rc=$?
check "the whole takes too long: refused, and it says so" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *"longer than 1 seconds"*"not removed"* ]]' "$rc" "$out"

echo "Removing"
# full_setup: what vpn setup leaves in /etc
full_setup() {
    ln -s "$ROOT/$SHARE/$DISPATCHER/40-vpn-dns-repair" "$ROOT/$DISPATCHER/"
    ln -s "$ROOT/$SHARE/$DISPATCHER/50-vpn-reconnect" "$ROOT/$DISPATCHER/"
    ln -s "$ROOT/$SHARE/$DROPIN" "$ROOT/$DROPIN"
    echo "VPN_USER=tester" > "$ROOT/etc/protonvpn-manager.conf"
}
begin remove
full_setup
cp "$PROJECT_ROOT/etc/elogind/system-sleep/50-vpn-sleep" "$ROOT/usr/lib/elogind/system-sleep/"
echo "mine" > "$ROOT/$DISPATCHER/41-vpn-server-route"
echo "mine" > "$ROOT/$DISPATCHER/10-mine"
echo "secret" > "$ROOT/home/.config/vpn/vpn-credentials.txt"
# Written an hour ago, never read since: reading it changes the access time
touch -d '1 hour ago' "$ROOT/home/.config/vpn/vpn-credentials.txt"
home_state() { find "$ROOT/home" -type d -printf '%p %M %T@\n' -o -printf '%p %M %T@ %A@\n'; }
home=$(home_state)
out=$(steps pre-remove)
rc=$?
check "links, known copies and the settings file are removed" "rc=$rc $out" bash -c 'cd "$0" && [[ $1 == 0 && $(find etc/NetworkManager etc/elogind usr/lib/elogind etc/protonvpn-manager.conf ! -type d 2> /dev/null | sort | tr "\n" " ") == "etc/NetworkManager/dispatcher.d/10-mine etc/NetworkManager/dispatcher.d/41-vpn-server-route " ]]' "$ROOT" "$rc"
check "a file that isn't the tool's is named and kept" "$out" grep -q "Kept: .*41-vpn-server-route" <<< "$out"
check "the idle watcher is stopped first" "$(cat "$ROOT/calls")" test "$(grep -m1 . "$ROOT/calls")" = "watch stop"
check "DNS goes back to NetworkManager" "$(cat "$ROOT/calls")" bash -c 'grep -qx "nmcli general reload conf" "$0" && grep -qx "nmcli general reload dns-full" "$0"' "$ROOT/calls"
check "it says where the user's data is, and what to do about Tailscale" "$out" bash -c '[[ $0 == *".config/vpn"* && $0 == *"tailscale set --accept-dns=true"* ]]' "$out"
check "the home directory isn't touched or read, and no user is looked up" "$(diff <(echo "$home") <(home_state))" \
    bash -c '[[ $0 == "$1" ]] && ! grep -qE "^(getent|who|sudo)" "$2"' "$home" "$(home_state)" "$ROOT/calls"
begin remove-chroot
full_setup
ln -sfn "$ROOT/home" "$ROOT/proc/1/root"
out=$(steps pre-remove)
check "in a chroot: the files go, nothing that runs is asked" "$out $(cat "$ROOT/calls")" bash -c '[[ ! -L $0 ]] && ! grep -qE "^(watch|nmcli|resolvconf)" "$1"' "$ROOT/$DROPIN" "$ROOT/calls"
begin remove-owned
cp "$PROJECT_ROOT/etc/elogind/system-sleep/50-vpn-sleep" "$ROOT/usr/lib/elogind/system-sleep/"
echo "$ROOT/usr/lib/elogind/system-sleep/50-vpn-sleep" > "$ROOT/owned"
steps pre-remove > /dev/null
check "a file of another package stays" "" test -f "$ROOT/usr/lib/elogind/system-sleep/50-vpn-sleep"
begin remove-both
full_setup
cp "$PROJECT_ROOT/src/vpn" "$ROOT/usr/local/bin/"
out=$(steps pre-remove)
check "install.sh's copy is still there: says what it lost" "$out" bash -c '[[ $0 == *"./install.sh"* && $0 == *"./uninstall.sh"* ]]' "$out"
begin remove-no-setup
out=$(steps pre-remove)
check "without a setup NetworkManager is left alone" "$(cat "$ROOT/calls")" bash -c '! grep -q nmcli "$0"' "$ROOT/calls"
begin remove-rm-fails
full_setup
: > "$ROOT/fail.rm"
out=$(steps pre-remove)
rc=$?
check "rm fails: each file is named, and the rest still runs" "rc=$rc $out" bash -c '[[ $0 == 0 && $(grep -c "Could not remove" <<< "$1") == 4 && $1 == *".config/vpn"* ]]' "$rc" "$out"
for program in watch nmcli resolvconf; do
    begin "remove-fail-$program"
    full_setup
    : > "$ROOT/fail.$program"
    out=$(steps pre-remove)
    rc=$?
    check "$program fails: the files still go" "rc=$rc $out" bash -c '[[ $0 == 0 && ! -L $1 && $2 == *".config/vpn"* ]]' "$rc" "$ROOT/$DROPIN" "$out"
done
begin remove-hang-rm
full_setup
: > "$ROOT/hang.rm"
out=$(steps pre-remove)
check "rm hangs: each file is named, and it goes on to the end" "$out" bash -c '[[ $(grep -c "Could not remove" <<< "$0") == 4 && $0 == *".config/vpn"* ]]' "$out"
for program in watch nmcli resolvconf; do
    begin "remove-hang-$program"
    full_setup
    : > "$ROOT/hang.$program"
    out=$(steps pre-remove)
    rc=$?
    check "$program hangs: stopped, and the files still go" "rc=$rc $out" bash -c '[[ $0 == 0 && ! -L $1 && $2 == *".config/vpn"* ]]' "$rc" "$ROOT/$DROPIN" "$out"
done

echo "Installing and updating"
begin install
out=$(steps post-install)
check "a first install says what to run" "$out" bash -c '[[ $0 == *"vpn setup"* && $0 != *remove-old* ]]' "$out"
echo "mine" > "$ROOT/usr/local/bin/vpn"
out=$(steps post-install)
check "another vpn in the way: the command is given in full" "$out" bash -c '[[ $0 == *"$1/usr/local/bin/vpn"* && $0 == *"/usr/bin/vpn setup"* && $0 != *remove-old* ]]' "$out" "$ROOT"
cp "$PROJECT_ROOT/src/vpn" "$PROJECT_ROOT/src/vpn-utils" "$ROOT/usr/local/bin/"
out=$(steps post-install)
check "old copies are named, with the full path of the command" "$out" bash -c '[[ $0 == *"$1/usr/local/bin/vpn"* && $0 == *"/usr/bin/vpn setup --remove-old"* ]]' "$out" "$ROOT"
begin upgrade
cp "$PROJECT_ROOT/$DISPATCHER/40-vpn-dns-repair" "$ROOT/$DISPATCHER/"
cp "$PROJECT_ROOT/$DROPIN" "$ROOT/$DROPIN"
echo "changed by hand" > "$ROOT/$DISPATCHER/50-vpn-reconnect"
process 73 bash /bin/bash "$ROOT/$LIB/vpn-tunnel-watch" run
echo 73 > "$ROOT/run/protonvpn-manager-watch/pid"
out=$(steps post-upgrade)
rc=$?
check "known copies become links to the package's" "rc=$rc $out" test -L "$ROOT/$DISPATCHER/40-vpn-dns-repair" -a -L "$ROOT/$DROPIN"
check "a changed hook is kept" "$out" test "$(cat "$ROOT/$DISPATCHER/50-vpn-reconnect")" = "changed by hand"
check "the same DNS settings: no reload" "$(cat "$ROOT/calls")" bash -c '! grep -q reload "$0"' "$ROOT/calls"
check "a running watcher is left alone" "$(cat "$ROOT/calls")" bash -c '! grep -q "^watch" "$0"' "$ROOT/calls"
begin upgrade-older
echo "# another version" > "$ROOT/$DROPIN"
echo "$(sha256sum < "$ROOT/$DROPIN" | cut -d' ' -f1)  ${DROPIN##*/}" >> "$ROOT/$SHARE/known-files.sha256"
steps post-upgrade > /dev/null
check "an older version of the DNS settings: renewed, and reloaded" "$(cat "$ROOT/calls")" bash -c '[[ -L $0 ]] && grep -qx "nmcli general reload conf" "$1"' "$ROOT/$DROPIN" "$ROOT/calls"

begin upgrade-package-dropin
full_setup
steps pre-upgrade > /dev/null
steps post-upgrade > /dev/null
check "the package's DNS settings are the same: no reload" "$(cat "$ROOT/calls")" bash -c '! grep -q reload "$0"' "$ROOT/calls"
steps pre-upgrade > /dev/null
echo "# changed" >> "$ROOT/$SHARE/$DROPIN"
steps post-upgrade > /dev/null
check "the package's DNS settings changed: one reload" "$(cat "$ROOT/calls")" test "$(grep -c "general reload conf" "$ROOT/calls")" -eq 1
check "nothing is left of the comparison" "" gone "$ROOT/run/note"

echo "vpn setup --remove-old"
old_install() {
    cp "$PROJECT_ROOT"/src/* "$ROOT/usr/local/bin/"
    mv "$ROOT/usr/local/bin/vpn-dns-update" "$ROOT/usr/local/bin/vpn-tunnel-watch" "$ROOT/usr/local/lib/protonvpn-manager/"
    printf '#!/bin/bash\n%s\necho "oldwatch $*" >> "%s/calls"\n' "$(sed -n 2p "$PROJECT_ROOT/src/vpn-tunnel-watch")" "$ROOT" > "$ROOT/usr/local/lib/protonvpn-manager/vpn-tunnel-watch"
    cp "$PROJECT_ROOT/$DISPATCHER"/* "$ROOT/$DISPATCHER/"
    cp "$PROJECT_ROOT/$DROPIN" "$ROOT/$DROPIN"
}
begin old
old_install
cp "$PROJECT_ROOT/etc/elogind/system-sleep/50-vpn-sleep" "$ROOT/etc/elogind/system-sleep/"
printf '#!/bin/bash\necho mine\n' > "$ROOT/usr/local/bin/fix-ovpn-configs"
echo mine > "$ROOT/usr/local/bin/mine"
out=$(vpn_setup --remove-old)
rc=$?
check "it removes install.sh's copy, and only that" "rc=$rc $out" bash -c '[[ $0 == 0 && $(cd "$1/usr/local" && find . ! -type d | sort | tr "\n" " ") == "./bin/fix-ovpn-configs ./bin/mine " ]]' "$rc" "$ROOT"
check "a file with one of its names and another header is named and kept" "$out" grep -q "Kept: .*/fix-ovpn-configs" <<< "$out"
check "that file overrides nothing: no word of it" "$out" hasnt "$out" "instead of the package's"
check "the empty folder of its helpers goes too" "" gone "$ROOT/usr/local/lib/protonvpn-manager"
check "the old watcher is stopped before anything goes" "$(cat "$ROOT/calls")" bash -c 'grep -qx "oldwatch stop" "$0" && [[ $(grep -n "^oldwatch stop" "$0" | cut -d: -f1) -lt $(grep -n "^sudo rm" "$0" | head -1 | cut -d: -f1) ]]' "$ROOT/calls"
check "what was on stays on, as links" "$out" bash -c 'for f in "${@}"; do [[ -L $f && -e $f ]] || exit 1; done' _ \
    "$ROOT/$DISPATCHER/40-vpn-dns-repair" "$ROOT/$DISPATCHER/50-vpn-reconnect" "$ROOT/$DROPIN" "$ROOT/etc/elogind/system-sleep/50-vpn-sleep"
check "the old 41 goes: the package's is active by itself" "" gone "$ROOT/$DISPATCHER/41-vpn-server-route"
check "it says that the user's own scripts may call the removed programs, and what to use (#441)" "$out" \
    bash -c '[[ $0 == *"$1/usr/local/bin/vpn-"* && $0 == *"vpn kill-switch is-enabled"* && $0 == *"vpn latency"* ]]' "$(grep -i 'own scripts' <<< "$out")" "$ROOT"
check "it ends with hash -r" "$out" has "$(tail -1 <<< "$out")" "hash -r"
rm "$ROOT/usr/local/bin/fix-ovpn-configs"
out=$(vpn_setup --remove-old)
check "a second run finds nothing" "$out" has "$out" "No old copies"
check "and says nothing about scripts" "$out" hasnt "$out" "own scripts"
begin old-in-use
old_install
echo "-N VPN_KILL_SWITCH" >> "$ROOT/out.iptables"
before=$(find "$ROOT/usr/local" "$ROOT/etc" -printf '%p %M %l\n' | sort)
out=$(vpn_setup --remove-old)
rc=$?
check "refused while the kill switch is on, and nothing is changed" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *"vpn kill-switch off"* && $2 == "$3" ]]' "$rc" "$out" "$before" "$(find "$ROOT/usr/local" "$ROOT/etc" -printf '%p %M %l\n' | sort)"
begin limited
out=$(bash "$ROOT/$LIB/package-steps" --limited id 2>&1)
rc=$?
check "only its own steps can be run" "rc=$rc $out" bash -c '[[ $0 == 2 && $1 == *Usage* ]]' "$rc" "$out"
begin old-kept
old_install
echo "# mine" >> "$ROOT/$DISPATCHER/41-vpn-server-route"
sed -i "s#/usr/local/#$ROOT/usr/local/#g" "$ROOT/$DISPATCHER/41-vpn-server-route"
printf '#!/bin/bash\necho custom\n' > "$ROOT/$DISPATCHER/50-vpn-reconnect"
out=$(vpn_setup --remove-old)
check "a kept hook that called install.sh's programs: says it no longer works" "$out" \
    bash -c 'grep "Kept: .*41-vpn-server-route" <<< "$0" | grep -q "no longer works.*package'"'"'s own"' "$out"
check "a kept hook that works by itself: only named" "$out" bash -c 'grep "Kept: .*50-vpn-reconnect" <<< "$0" | grep -qv "no longer"' "$out"
out=$(steps post-upgrade)
check "an update doesn't call kept files old copies" "$out" hasnt "$out" "remove-old"
begin old-watcher-stays
old_install
sed -i 's/^echo "oldwatch.*/&\nexit 1/' "$ROOT/usr/local/lib/protonvpn-manager/vpn-tunnel-watch"
out=$(vpn_setup --remove-old)
rc=$?
check "the old watcher can't be stopped: nothing is removed" "rc=$rc $out" bash -c '[[ $0 != 0 && -f $1/usr/local/bin/vpn && ! -L $1/$2 ]]' "$rc" "$ROOT" "$DROPIN"
begin old-reload-fails
old_install
echo "# another version" > "$ROOT/$DROPIN"
echo "$(sha256sum < "$ROOT/$DROPIN" | cut -d' ' -f1)  ${DROPIN##*/}" >> "$ROOT/$SHARE/known-files.sha256"
: > "$ROOT/out.nmcli"
sed -i 's/^echo "nmcli.*/&\n[[ $* == *reload* ]] \&\& exit 1/' "$ROOT/fakes/nmcli"
out=$(vpn_setup --remove-old)
rc=$?
check "only the reload fails: the programs still go, and it says what to run" "rc=$rc $out" \
    bash -c '[[ $0 != 0 && $1 == *"nmcli general reload conf"* && $1 != *"still calls"* && ! -e $2/usr/local/bin/vpn ]]' "$rc" "$out" "$ROOT"
begin old-watcher-unsafe
old_install
echo "$ROOT/usr/local/lib/protonvpn-manager/vpn-tunnel-watch" > "$ROOT/foreign"
process 74 bash /bin/bash "$ROOT/usr/local/lib/protonvpn-manager/vpn-tunnel-watch" run
echo 74 > "$ROOT/run/protonvpn-manager-watch/pid"
out=$(vpn_setup --remove-old)
rc=$?
check "a running watcher that others can change: nothing is removed" "rc=$rc $out" bash -c '[[ $0 != 0 && -f $1/usr/local/bin/vpn ]]' "$rc" "$ROOT"
begin old-fifo
mkfifo "$ROOT/usr/local/bin/vpn"
out=$(timeout 5 env -i PATH="$ROOT/fakes:/usr/bin:/bin" HOME="$ROOT/home" bash "$ROOT/$LIB/vpn-setup" --remove-old 2>&1)
rc=$?
check "a pipe with a command's name isn't read" "rc=$rc $out" test "$rc" -ne 124
begin old-owned
old_install
echo "$ROOT/usr/local/bin/vpn" > "$ROOT/owned"
echo "changed by hand" >> "$ROOT/$DISPATCHER/50-vpn-reconnect"
echo "$ROOT/usr/local/lib/protonvpn-manager/vpn-tunnel-watch" > "$ROOT/foreign"
out=$(vpn_setup --remove-old)
check "a file pacman owns is never an old copy" "$out" test -f "$ROOT/usr/local/bin/vpn"
check "a changed hook is named and kept" "$out" bash -c '[[ ! -L $0 && $1 == *"Kept: $0"* ]]' "$ROOT/$DISPATCHER/50-vpn-reconnect" "$out"
check "a watcher others can change isn't run as root" "$(cat "$ROOT/calls")" bash -c '! grep -q "^oldwatch" "$0"' "$ROOT/calls"
begin old-link-fails
old_install
printf '#!/bin/bash\nexit 1\n' > "$ROOT/fakes/ln"
chmod +x "$ROOT/fakes/ln"
out=$(vpn_setup --remove-old)
rc=$?
check "a hook can't be renewed: the programs it calls stay, and it says what to run" "rc=$rc $out" \
    bash -c '[[ $0 != 0 && $1 == *"/usr/bin/vpn setup --remove-old"* && -f $2/usr/local/bin/vpn-utils ]]' "$rc" "$out" "$ROOT"

echo "vpn doctor"
doctor() { env -i PATH="$ROOT/fakes:/usr/bin:/bin" HOME="$ROOT/home" LC_ALL=C NO_COLOR=1 bash "$ROOT/$LIB/vpn-doctor" "--check=$1" 2>&1; }
begin doctor
out=$(doctor old)
check "no old copies: fine" "$out" has "$out" PASS
cp "$PROJECT_ROOT/src/vpn" "$ROOT/usr/local/bin/"
out=$(doctor old)
check "an old copy: a warning with the command" "$out" bash -c '[[ $0 == *WARNING* && $0 == *"/usr/local/bin/vpn"* && $0 == *"/usr/bin/vpn setup --remove-old"* ]]' "$out"
rm "$ROOT/usr/local/bin/vpn"
echo "mine" > "$ROOT/$DISPATCHER/50-vpn-reconnect"
out=$(doctor old)
check "a changed hook that works: no warning" "$out" has "$out" PASS
echo "mine" > "$ROOT/$DISPATCHER/41-vpn-server-route"
out=$(doctor old)
check "a changed 41, which switches the package's off: a warning" "$out" bash -c '[[ $0 == *WARNING*41-vpn-server-route* && $0 != *remove-old* ]]' "$out"
sudo_rules() { printf '#!/bin/bash\n[[ "$*" == "-n -l" ]] && echo "    (root) NOPASSWD: %s start, %s stop"\n' "$1" "$1" > "$ROOT/fakes/sudo"; }
sudo_rules /usr/local/lib/protonvpn-manager/vpn-tunnel-watch
out=$(doctor sudoers)
check "a sudo rule with the old path: a warning with the right one" "$out" bash -c '[[ $0 == *WARNING* && $0 == *"change it to "*"/usr/lib/protonvpn-manager/vpn-tunnel-watch"* ]]' "$out"
sudo_rules "$ROOT/$LIB/vpn-tunnel-watch"
out=$(doctor sudoers)
check "a sudo rule with the right path: fine" "$out" has "$out" PASS

echo "Session files from before the package"
begin session
cp "$PROJECT_ROOT"/tests/fixtures/session/* "$ROOT/run/protonvpn-manager-session/"
read_session() {
    env -i PATH="$ROOT/fakes:/usr/bin:/bin" ROOT="$ROOT" bash -c 'source "$ROOT/usr/lib/protonvpn-manager/vpn-utils"
        cp "$ROOT/run/protonvpn-manager-session/$1" "$ROOT/run/protonvpn-manager-session/vpn.state"
        session_record_load "$ROOT/run/protonvpn-manager-session" && echo "${SESSION_RECORD[protocol]} ${SESSION_RECORD[interface]} ${SESSION_RECORD[state]}"' _ "$1"
}
check "the package's code reads an OpenVPN session's" "$(read_session openvpn)" test "$(read_session openvpn)" = "openvpn tun0 up"
echo "4: wgproton0: <UP>" >> "$ROOT/out.ip"
check "and a WireGuard session's" "$(read_session wireguard)" test "$(read_session wireguard)" = "wireguard wgproton0 up"

echo "The list of known versions"
if [[ $(git -C "$PROJECT_ROOT" rev-parse --is-shallow-repository 2> /dev/null) == false ]]; then
    out=$("$PROJECT_ROOT/scripts/update-known-files.sh" --check 2>&1)
    check "every version in the history is listed" "$out" test $? -eq 0
else
    echo "  skipped: no full git history here (its own job in CI has it)"
fi

check "nothing outside the sandbox was touched" "$(cat "$WORK/outside" 2> /dev/null)" test ! -e "$WORK/outside"

echo ""
echo "Results: $((TESTS_RUN - TESTS_FAILED))/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  - %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
