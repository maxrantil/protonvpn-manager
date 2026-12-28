#!/bin/bash
# ABOUTME: Tests for vpn setup (#167, PDR-AUR-PACKAGE §3) in both layouts, its messages in doctor and connect, and the vpn forms of old commands
# ABOUTME: Runs copies of the programs with fake sudo, nmcli and resolvconf and every system path in a sandbox; nothing real is set up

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

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
umask 022
export LC_ALL=C
FAKES="$WORK/fakes"
mkdir -p "$FAKES"

# sudo writes its call down; a path outside the sandbox is refused
cat > "$FAKES/sudo" << 'F'
#!/bin/bash
echo "sudo $*" >> "$ROOT/calls"
[[ -n ${NO_SUDO:-} ]] && exit 1
for arg in "$@"; do
    case "$arg" in
        "$ROOT"/*) ;;
        /*) echo "$*" >> "$ROOT/../outside"; exit 99 ;;
    esac
done
exec "$@"
F
cat > "$FAKES/install" << 'F'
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
# The package's files belong to root, unless FOREIGN is set
cat > "$FAKES/stat" << 'F'
#!/bin/bash
if [[ $* == *"%u"* && ($* == *"$ROOT/usr/"* || $* == *"$ROOT/etc/protonvpn-manager.conf") ]]; then
    mode=$(/usr/bin/stat -Lc %a "${!#}") || exit 1
    owner=${FOREIGN:-0}
    out=${*: -2:1}
    [[ $out == "--" ]] && out=${*: -3:1}
    out=${out//%u/$owner}
    echo "${out//%a/$mode}"
    exit
fi
exec /usr/bin/stat "$@"
F
cat > "$FAKES/nmcli" << 'F'
#!/bin/bash
echo "nmcli $*" >> "$ROOT/calls"
[[ $* == "-t general status" ]] && exit "${NM_DOWN:-0}"
[[ $* == "general reload conf" ]] && exit "${NM_RELOAD_FAILS:-0}"
exit 0
F
printf '#!/bin/bash\n[[ $1 == --version ]] && echo "openresolv 3.17.4"\nexit 0\n' > "$FAKES/resolvconf"
printf '#!/bin/bash\n[[ $1 == -un ]] && { echo "${WHO:-tester}"; exit; }\nexec /usr/bin/id "$@"\n' > "$FAKES/id"
printf '#!/bin/bash\nexit 1\n' > "$FAKES/pgrep"
printf '#!/bin/bash\nexit 0\n' | tee "$FAKES/ip" > "$FAKES/gsettings"
chmod +x "$FAKES"/*

# begin <name> <package|local>: a sandbox of its own, with the tool installed
begin() {
    ROOT="$WORK/$1"
    mkdir -p "$ROOT/home" "$ROOT/run/NetworkManager" "$ROOT/etc/NetworkManager/conf.d" "$ROOT/etc/NetworkManager/dispatcher.d" "$ROOT/etc/elogind"
    printf '[main]\nplugins=keyfile\n' > "$ROOT/etc/NetworkManager/NetworkManager.conf"
    printf 'nameserver 192.0.2.53\n' > "$ROOT/etc/resolv.conf"
    : > "$ROOT/calls"
    if [[ $2 == package ]]; then
        bash "$PROJECT_ROOT/packaging/build-tree.sh" "$PROJECT_ROOT" "$ROOT" > /dev/null 2>&1
        BIN="$ROOT/usr/lib/protonvpn-manager"
    else
        BIN="$ROOT/usr/local/bin"
        mkdir -p "$BIN"
        cp "$PROJECT_ROOT"/src/* "$BIN/"
    fi
    # Only the system paths are changed
    sed -i -E "s#(^|[\"'(= :\-])/(etc|run|usr/lib/NetworkManager|usr/lib/elogind)/#\1$ROOT/\2/#g; s#-d /run/NetworkManager#-d $ROOT/run/NetworkManager#; s#=\"/usr/lib/#=\"$ROOT/usr/lib/#" \
        "$BIN/vpn-setup" "$BIN/vpn-utils" 2> /dev/null
}
# vpn <args...>: as the user would run it
vpn() {
    env -i PATH="$FAKES:/usr/bin:/bin" HOME="$ROOT/home" USER="${WHO:-tester}" LC_ALL=C ROOT="$ROOT" WHO="${WHO:-tester}" \
        NM_DOWN="${NM_DOWN:-0}" NM_RELOAD_FAILS="${NM_RELOAD_FAILS:-0}" ${FOREIGN:+FOREIGN="$FOREIGN"} ${NO_SUDO:+NO_SUDO=1} NO_COLOR=1 \
        bash "$BIN/vpn" "$@" 2>&1
}
SHARE=usr/share/protonvpn-manager/etc
HOOK=NetworkManager/dispatcher.d/40-vpn-dns-repair
DROPIN=NetworkManager/conf.d/protonvpn-manager-dns.conf
links_to() { [[ -L $1 && $(readlink "$1") == "$2" ]]; }
tree_state() { (
    cd "$ROOT" && find etc home -printf '%p %M %l %T@\n' | sort
    cat etc/protonvpn-manager.conf
); }

echo "vpn setup, from the package"
begin first package
out=$(vpn setup)
rc=$?
check "it runs to the end" "rc=$rc $out" test "$rc" -eq 0
check "the DNS hook is a link into the package" "$out" links_to "$ROOT/etc/$HOOK" "$ROOT/$SHARE/$HOOK"
check "so are the DNS settings" "$out" links_to "$ROOT/etc/$DROPIN" "$ROOT/$SHARE/$DROPIN"
check "NetworkManager reloads its settings" "$(cat "$ROOT/calls")" grep -qx "nmcli general reload conf" "$ROOT/calls"
check "the opt-in hooks stay off" "" test ! -e "$ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect" -a ! -e "$ROOT/etc/elogind/system-sleep"
check "the settings file names the user" "$(cat "$ROOT/etc/protonvpn-manager.conf" 2>&1)" grep -qx "VPN_USER=tester" "$ROOT/etc/protonvpn-manager.conf"
check "the config folder is private" "" test "$(stat -c %a "$ROOT/home/.config/vpn" 2>&1)" = 700 -a "$(stat -c %a "$ROOT/home/.config/vpn/vpn-credentials.txt" 2>&1)" = 600
check "the credentials file is two lines to fill in, as OpenVPN reads it" "$(cat "$ROOT/home/.config/vpn/vpn-credentials.txt")" \
    test "$(cat "$ROOT/home/.config/vpn/vpn-credentials.txt")" = "your-username-here"$'\n'"your-password-here"
check "it ends with what is left: credentials and profiles" "$out" bash -c '[[ $0 == *vpn-credentials.txt* && $0 == *locations* ]]' "$(tail -5 <<< "$out")"
check "it says how to undo it the package's way" "$out" bash -c '[[ $0 == *"vpn setup --no-nm-dns"* && $0 != *install.sh* ]]' "$out"
before=$(tree_state)
: > "$ROOT/calls"
out=$(vpn setup)
check "a second run changes nothing" "$(diff <(echo "$before") <(tree_state))" test "$before" = "$(tree_state)"
check "a second run doesn't reload NetworkManager" "$(cat "$ROOT/calls")" bash -c '! grep -q reload "$0"' "$ROOT/calls"
check "a second run says so" "$out" test "$(grep -c "Unchanged" <<< "$out")" -ge 3
before=$(cd "$ROOT/etc/NetworkManager" && find . -type f -exec cat {} + | sort)
out=$(vpn setup --no-nm-dns)
check "--no-nm-dns takes the DNS setup away again" "$out" test ! -e "$ROOT/etc/$HOOK" -a ! -L "$ROOT/etc/$HOOK" -a ! -L "$ROOT/etc/$DROPIN"
check "--no-nm-dns: the choice is kept" "$(cat "$ROOT/etc/protonvpn-manager.conf")" test "$(grep -c '^NM_DNS=off$' "$ROOT/etc/protonvpn-manager.conf")" = 1
check "--no-nm-dns leaves /etc/NetworkManager as it was" "$(find "$ROOT/etc/NetworkManager" -type f)" \
    test "$(cd "$ROOT/etc/NetworkManager" && find . -type f)" = ./NetworkManager.conf
out=$(vpn setup)
check "vpn setup turns it on again, and drops the choice" "$out" \
    bash -c '[[ -L $0 ]] && ! grep -q NM_DNS "$1"' "$ROOT/etc/$DROPIN" "$ROOT/etc/protonvpn-manager.conf"

begin copies package
echo "older" > "$ROOT/etc/$HOOK"
cp "$PROJECT_ROOT/etc/$DROPIN" "$ROOT/etc/$DROPIN"
out=$(vpn setup)
check "copies of the hook and the settings become links" "$out" \
    bash -c '[[ -L $0 && -L $1 ]]' "$ROOT/etc/$HOOK" "$ROOT/etc/$DROPIN"
begin reload-fails package
echo "older" > "$ROOT/etc/$DROPIN"
out=$(NM_RELOAD_FAILS=1 vpn setup)
check "the reload fails: the settings are as before, and it says so" "$out" \
    bash -c '[[ ! -L $0 && $(cat "$0") == older && $1 == *"put back"* ]]' "$ROOT/etc/$DROPIN" "$out"
begin foreign package
out=$(FOREIGN=1000 vpn setup)
rc=$?
check "a source that isn't root's is never linked" "$out" test ! -e "$ROOT/etc/$HOOK" -a ! -e "$ROOT/etc/$DROPIN"
check "it says why, and that the setup is not complete" "rc=$rc $out" \
    bash -c '[[ $0 == 1 && $1 == *"others than root can change it"* && $1 == *"not complete"* && $1 != *"Nothing is left"* ]]' "$rc" "$out"
check "doctor then still says the setup has not been run" "" has "$(vpn doctor --check=setup)" "has not been run"
begin no-sudo package
mkdir -p "$ROOT/home/.config/vpn/locations"
touch "$ROOT/home/.config/vpn/locations/se.ovpn"
printf 'me\nsecret\n' > "$ROOT/home/.config/vpn/vpn-credentials.txt"
for args in "" --no-nm-dns; do
    # shellcheck disable=SC2086  # split on purpose
    out=$(NO_SUDO=1 vpn setup $args)
    rc=$?
    check "sudo is refused: not complete, exit 1 (vpn setup $args)" "rc=$rc $out" \
        bash -c '[[ $0 == 1 && $1 == *"not complete"* && $1 != *"Nothing is left"* ]]' "$rc" "$out"
done
vpn setup > /dev/null
out=$(NO_SUDO=1 vpn setup --no-nm-dns)
check "the undo fails: the choice isn't written as made" "$out" bash -c '[[ -L $0 ]] && ! grep -q NM_DNS "$1"' "$ROOT/etc/$DROPIN" "$ROOT/etc/protonvpn-manager.conf"
rm "$ROOT/$SHARE/$DROPIN" "$ROOT/$SHARE/$HOOK"
vpn setup --no-nm-dns > /dev/null
check "links to files that are gone are removed too" "" test ! -L "$ROOT/etc/$DROPIN" -a ! -L "$ROOT/etc/$HOOK"
begin skipped package
printf '[main]\nrc-manager=file\n' > "$ROOT/etc/NetworkManager/conf.d/mine.conf"
vpn setup > /dev/null
out=$(vpn setup --status)
check "a lasting reason to skip: --status gives it" "$out" bash -c '[[ $0 == *"off ("*rc-manager* && $0 != *"not been run"* ]]' "$out"
out=$(vpn doctor --check=setup)
check "a lasting reason to skip: doctor points to it" "$out" has "$out" "vpn setup --status"
begin nm-down package
out=$(NM_DOWN=1 vpn setup)
rc=$?
check "NetworkManager is down: says to run it again" "$out" has "$out" "once NetworkManager runs"
check "without NetworkManager: skipped, with the reason, and the rest is done" "rc=$rc $out" \
    bash -c '[[ $0 == 0 && $1 == *"NetworkManager is not running"* && -f $2 ]]' "$rc" "$out" "$ROOT/etc/protonvpn-manager.conf"

echo "The settings file"
begin conf package
printf '# mine\nVPN_USER=other\nKEEP=this\n' > "$ROOT/etc/protonvpn-manager.conf"
out=$(vpn setup)
check "another user stays, and is named" "$out" bash -c '[[ $0 == *other* && $0 == *tester* ]] && grep -qx VPN_USER=other "$1"' "$out" "$ROOT/etc/protonvpn-manager.conf"
vpn setup --no-nm-dns > /dev/null
check "the other lines stay" "$(cat "$ROOT/etc/protonvpn-manager.conf")" \
    test "$(cat "$ROOT/etc/protonvpn-manager.conf")" = $'# mine\nVPN_USER=other\nKEEP=this\nNM_DNS=off'
begin conf-other package
printf 'VPN_USER=other\nKEEP=this\n' > "$ROOT/etc/protonvpn-manager.conf"
FOREIGN=1000 vpn setup > /dev/null
check "a settings file that isn't root's is written again" "" grep -q "mv -T .*protonvpn-manager.conf" "$ROOT/calls"
printf 'VPN_USER=\n' > "$ROOT/etc/protonvpn-manager.conf"
vpn setup > /dev/null
check "an empty VPN_USER is filled in on its line" "$(cat "$ROOT/etc/protonvpn-manager.conf")" test "$(cat "$ROOT/etc/protonvpn-manager.conf")" = "VPN_USER=tester"
begin odd-user package
out=$(WHO=john.doe vpn setup --no-nm-dns)
check "an unusual user name: the choice is still kept, without VPN_USER" "$out" \
    bash -c 'grep -qx NM_DNS=off "$0" && ! grep -q ^VPN_USER "$0"' "$ROOT/etc/protonvpn-manager.conf"
if [[ $EUID -ne 0 ]]; then
    chmod 000 "$ROOT/etc/protonvpn-manager.conf"
    out=$(vpn setup)
    rc=$?
    check "a settings file it can't read: says so, exit 1" "rc=$rc $out" bash -c '[[ $0 == 1 && $1 == *"Cannot read"* && $1 != *"ermission denied"* ]]' "$rc" "$out"
    chmod 644 "$ROOT/etc/protonvpn-manager.conf"
fi
begin conf-link package
echo "VPN_USER=other" > "$ROOT/target"
ln -s "$ROOT/target" "$ROOT/etc/protonvpn-manager.conf"
vpn setup > /dev/null
check "a link is replaced, its target isn't written" "" test ! -L "$ROOT/etc/protonvpn-manager.conf" -a "$(cat "$ROOT/target")" = "VPN_USER=other"

echo "The opt-in hooks"
begin hooks package
out=$(vpn setup --enable reconnect)
rc=$?
check "--enable reconnect: a link" "rc=$rc $out" links_to "$ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect" "$ROOT/$SHARE/NetworkManager/dispatcher.d/50-vpn-reconnect"
check "--enable reconnect: names the setting it needs" "$out" has "$out" "vpn config auto-reconnect on"
out=$(vpn setup --enable sleep)
check "--enable sleep: a link where elogind looks" "$out" links_to "$ROOT/etc/elogind/system-sleep/50-vpn-sleep" "$ROOT/$SHARE/elogind/system-sleep/50-vpn-sleep"
out=$(vpn setup --status)
check "--status names what is on" "$out" bash -c 'grep -qi "reconnect.*: on" <<< "$0" && grep -qi "sleep.*: on" <<< "$0"' "$out"
vpn setup --disable reconnect > /dev/null
vpn setup --disable sleep > /dev/null
check "--disable takes both away" "" test ! -L "$ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect" -a ! -L "$ROOT/etc/elogind/system-sleep/50-vpn-sleep"
echo "foreign" > "$ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"
out=$(vpn setup --disable reconnect)
rc=$?
check "--disable doesn't remove a file that isn't its link, and says so" "rc=$rc $out" \
    bash -c '[[ $0 != 0 && $1 == *50-vpn-reconnect* && $(cat "$2") == foreign ]]' "$rc" "$out" "$ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"
out=$(vpn setup --enable reconnect)
rc=$?
check "--enable doesn't replace a file that isn't its link" "rc=$rc $out" \
    bash -c '[[ $0 != 0 && $(cat "$1") == foreign ]]' "$rc" "$ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"
begin elsewhere package
mkdir -p "$ROOT/usr/lib/elogind/system-sleep"
echo hook > "$ROOT/usr/lib/elogind/system-sleep/50-vpn-sleep"
out=$(vpn setup --status)
check "a sleep hook in /usr/lib counts as on" "$out" grep -q "sleep: on" <<< "$out"
out=$(vpn setup --disable sleep)
check "--disable names that file" "$out" has "$out" "sudo rm $ROOT/usr/lib/elogind/system-sleep/50-vpn-sleep"
begin no-elogind package
rmdir "$ROOT/etc/elogind"
out=$(vpn setup --enable sleep)
rc=$?
check "--enable sleep without elogind: refused, with the reason" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *elogind* && ! -e $2 ]]' "$rc" "$out" "$ROOT/etc/elogind"

echo "Status, options and root"
begin status package
out=$(vpn setup --status)
rc=$?
check "--status before the setup: says it has not been run" "rc=$rc $out" bash -c '[[ $0 == 0 && $1 == *"not been run"* ]]' "$rc" "$out"
check "--status changes nothing and asks for no password" "$(cat "$ROOT/calls")" bash -c '! grep -q sudo "$0" && [[ ! -e $1 && ! -e $2 ]]' "$ROOT/calls" "$ROOT/etc/protonvpn-manager.conf" "$ROOT/home/.config"
vpn setup --no-nm-dns > /dev/null
out=$(vpn setup --status)
check "--status: DNS setup off by choice" "$out" has "$out" "off by choice"
out=$(vpn setup --enable "")
check "--enable with an empty name: says what is wrong" "$out" has "$out" Usage
for args in --bogus "--enable" "--enable other" "--status --no-nm-dns"; do
    : > "$ROOT/calls"
    # shellcheck disable=SC2086  # split on purpose
    out=$(vpn setup $args)
    rc=$?
    check "refused, with the usage and nothing done: $args" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *Usage* ]] && ! grep -q sudo "$2"' "$rc" "$out" "$ROOT/calls"
done
out=$(vpn setup --help)
rc=$?
check "--help" "rc=$rc $out" bash -c '[[ $0 == 0 && $1 == *--enable* && $1 == *--status* ]]' "$rc" "$out"
if unshare -r true 2> /dev/null; then
    out=$(unshare -r env ROOT="$ROOT" PATH="$FAKES:/usr/bin:/bin" HOME="$ROOT/home" NO_COLOR=1 bash "$BIN/vpn" setup 2>&1)
    rc=$?
    check "not as root" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *root* ]]' "$rc" "$out"
fi

echo "vpn setup, from install.sh"
begin local local
out=$(vpn setup)
rc=$?
check "it does the user's part" "rc=$rc $out" test "$rc" -eq 0 -a -f "$ROOT/home/.config/vpn/vpn-credentials.txt"
check "it names ./install.sh for the rest, and leaves /etc alone" "$out" \
    bash -c '[[ $0 == *./install.sh* && ! -e $1 ]] && ! grep -q sudo "$2"' "$out" "$ROOT/etc/$HOOK" "$ROOT/calls"
out=$(vpn setup --enable reconnect)
rc=$?
check "--enable prints the command to run in the checkout" "rc=$rc $out" \
    bash -c '[[ $0 != 0 && $1 == *"sudo install -D -o root -g root -m 755 etc/NetworkManager/dispatcher.d/50-vpn-reconnect /etc/NetworkManager/dispatcher.d/50-vpn-reconnect"* ]] && ! grep -q sudo "$2"' "$rc" "${out//$ROOT/}" "$ROOT/calls"
out=$(vpn setup --enable sleep)
check "--enable sleep: its command makes the folder too" "$out" has "${out//$ROOT/}" "sudo install -D -o root -g root -m 755 etc/elogind/system-sleep/50-vpn-sleep /etc/elogind/system-sleep/50-vpn-sleep"
echo hook > "$ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"
out=$(vpn setup --disable reconnect)
check "--disable names the file to remove" "$out" has "$out" "sudo rm $ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"
out=$(vpn setup --no-nm-dns)
check "--no-nm-dns names install.sh's option" "$out" has "$out" "./install.sh --no-nm-dns"

echo "What doctor and connect say"
# state_line <function>: from vpn-utils in the sandbox
from_utils() {
    env -i PATH="$FAKES:/usr/bin:/bin" HOME="$ROOT/home" ROOT="$ROOT" bash -c 'source "$0/vpn-utils"; '"$1" "$BIN" 2>&1
}
begin says package
out=$(vpn doctor --check=setup)
check "doctor: vpn setup has not been run" "$out" bash -c '[[ $0 == *"has not been run"* && $0 == *"vpn setup"* && $0 != *install.sh* ]]' "$out"
out=$(from_utils warn_setup_not_run)
check "connect: vpn setup has not been run" "$out" bash -c '[[ $0 == *"has not been run"* && $(wc -l <<< "$0") == 1 ]]' "$out"
mv "$ROOT/run/NetworkManager" "$ROOT/run/off"
out=$(from_utils warn_setup_not_run)
check "connect without NetworkManager: nothing" "$out" test -z "$out"
mv "$ROOT/run/off" "$ROOT/run/NetworkManager"
vpn setup --no-nm-dns > /dev/null
out=$(vpn doctor --check=setup)
check "doctor: off by choice, and no warning" "$out" bash -c '[[ $0 == *"off by choice"* && $0 != *"not been run"* ]]' "$out"
out=$(from_utils warn_setup_not_run)
check "connect after the choice: nothing" "$out" test -z "$out"
vpn setup > /dev/null
out=$(vpn doctor --check=setup)
check "doctor after the setup: fine" "$out" bash -c '[[ $0 != *"not been run"* && $0 != *"off by choice"* ]]' "$out"
check "doctor after the setup: says it is on" "$out" has "$out" "PASS"
begin undo-reload package
vpn setup > /dev/null
out=$(NM_RELOAD_FAILS=1 vpn setup --no-nm-dns)
rc=$?
check "the undo's reload fails: not complete, exit 1" "rc=$rc $out" bash -c '[[ $0 == 1 && $1 == *"not complete"* ]]' "$rc" "$out"
begin undo-edited package
echo "edited" > "$ROOT/etc/$HOOK"
out=$(vpn setup --no-nm-dns)
check "the undo names a file that differs from the package's" "$out" has "$out" "$ROOT/etc/$HOOK differs"
begin both-places package
vpn setup --enable sleep > /dev/null
mkdir -p "$ROOT/usr/lib/elogind/system-sleep"
echo hook > "$ROOT/usr/lib/elogind/system-sleep/50-vpn-sleep"
out=$(vpn setup --disable sleep)
check "--disable names a second copy that still runs" "$out" has "$out" "$ROOT/usr/lib/elogind/system-sleep/50-vpn-sleep"
begin not-roots package
echo "VPN_USER=other" > "$ROOT/etc/protonvpn-manager.conf"
FOREIGN=1000 vpn setup > /dev/null
check "a settings file that isn't root's: its user isn't taken over" "" grep -qx VPN_USER=tester "$ROOT/etc/protonvpn-manager.conf"
begin says-local local
printf 'me\nsecret\n' | (mkdir -p "$ROOT/home/.config/vpn/locations" && touch "$ROOT/home/.config/vpn/locations/se.ovpn" && cat > "$ROOT/home/.config/vpn/vpn-credentials.txt")
out=$(vpn setup)
check "not set up yet: doesn't say that nothing is left" "$out" hasnt "$out" "Nothing is left"
cp "$PROJECT_ROOT/etc/$DROPIN" "$ROOT/etc/$DROPIN"
out=$(vpn setup)
check "set up: doesn't send anyone to install.sh" "$out" bash -c '[[ $0 == *"Nothing is left"* && $0 != *install.sh* ]]' "$out"
rm "$ROOT/etc/$DROPIN"
for note in off skipped; do
    printf 'VPN_USER=tester\nNM_DNS=%s\n' "$note" > "$ROOT/etc/protonvpn-manager.conf"
    out=$(vpn setup)
    check "NM_DNS=$note: doesn't send anyone to install.sh" "$out" hasnt "$out" "run: ./install.sh"
done
rm "$ROOT/etc/protonvpn-manager.conf"
out=$(from_utils warn_setup_not_run)
check "connect from install.sh's copy: names ./install.sh" "$out" has "$out" "./install.sh"
check "both ways to connect say it" "$(grep -n warn_setup_not_run "$PROJECT_ROOT/src/vpn-connector")" test "$(grep -c '^ *warn_setup_not_run$' "$PROJECT_ROOT/src/vpn-connector")" -eq 2

echo "The vpn forms"
begin forms package
for f in vpn-kill-switch best-vpn-profile; do printf '#!/bin/bash\necho "%s $*"\nexit "${RC:-0}"\n' "$f" > "$BIN/$f"; done
while IFS='|' read -r form old; do
    # shellcheck disable=SC2086  # split on purpose
    out=$(vpn $form)
    check "vpn $form" "$out" test "$out" = "$old"
done << 'F'
kill-switch refresh|vpn-kill-switch refresh
kill-switch dns-guard on|vpn-kill-switch dns-guard on
kill-switch dns-guard status|vpn-kill-switch dns-guard status
kill-switch ipv6-guard off|vpn-kill-switch ipv6-guard off
kill-switch off|vpn-kill-switch disable
kill-switch is-enabled|vpn-kill-switch is-enabled
kill-switch emergency|vpn-kill-switch emergency
latency test se|best-vpn-profile test se
latency test|best-vpn-profile test
latency clear|best-vpn-profile clear
F
sed -i 's/"${RC:-0}"/3/' "$BIN/vpn-kill-switch"
vpn kill-switch dns-guard status > /dev/null
check "the exit code of a guard's status comes through" "" test $? -eq 3
vpn kill-switch is-enabled > /dev/null
check "and that of is-enabled" "" test $? -eq 3
out=$(vpn kill-switch is-enable)
rc=$?
check "an unknown kill switch command doesn't answer 'off' (1) (#441)" "rc=$rc $out" bash -c '[[ $0 == 2 && $1 == *Usage*is-enabled* ]]' "$rc" "$out"
mv "$BIN/vpn-kill-switch" "$WORK/away"
vpn kill-switch is-enabled > /dev/null 2>&1
rc=$?
mv "$WORK/away" "$BIN/vpn-kill-switch"
check "nor does an installation without its kill switch" "rc=$rc" test "$rc" -eq 2
# The kill switch itself, with fake firewalls: each is what -S OUTPUT prints,
# or "fails". Every other iptables command fails, as when sudo allows only some
firewall() { # <name> <iptables' answer> <ip6tables' answer>
    local dir="$WORK/fw-$1" tool answer
    mkdir -p "$dir"
    for tool in "iptables=$2" "ip6tables=$3"; do
        answer=${tool#*=}
        {
            echo '#!/bin/bash'
            [[ $answer == fails ]] || printf '[[ $* == "-S OUTPUT" ]] && echo "%s" && exit 0\n' "$answer"
            echo 'echo "no permission" >&2; exit 4'
        } > "$dir/${tool%%=*}"
    done
    printf '#!/bin/bash\n[[ $1 == -n ]] && shift\nexec "$@"\n' > "$dir/sudo"
    chmod +x "$dir"/*
}
on4="-A OUTPUT -j VPN_KILL_SWITCH"
on6="-A OUTPUT -j VPN_KILL_SWITCH_V6"
none="-P OUTPUT ACCEPT"
firewall on "$on4" "$on6"
firewall off "$none" "$none"
firewall other-rules "-A OUTPUT -j VPN_KILL_SWITCH_OTHER" "-A OUTPUT -j VPN_IPV6_GUARD"
firewall ipv6-half "$none" "$on6"
firewall ipv4-on-ipv6-unreadable "$on4" fails
firewall unreadable fails fails
cases="on=0 off=1 other-rules=1 ipv6-half=0 ipv4-on-ipv6-unreadable=0 unreadable=2"
# Where the kernel has no IPv6, ip6tables' failure says nothing
if [[ -e /proc/net/if_inet6 ]]; then
    firewall ipv6-unreadable "$none" fails
    cases+=" ipv6-unreadable=2"
fi
for want in $cases; do
    name=${want%=*}
    code=${want#*=}
    out=$(env -i PATH="$WORK/fw-$name:/usr/bin:/bin" HOME="$ROOT/home" VPN_SESSION_DIR="$WORK/no-session" \
        bash "$PROJECT_ROOT/src/vpn" kill-switch is-enabled 2> "$WORK/err")
    rc=$?
    check "firewall $name: is-enabled exits with $code, and prints nothing on stdout" "rc=$rc $out $(cat "$WORK/err")" \
        test "$rc" = "$code" -a -z "$out"
    check "firewall $name: a message only when it can't tell" "$(cat "$WORK/err")" \
        bash -c '[[ $0 == 2 && -n $1 || $0 != 2 && -z $1 ]]' "$code" "$(cat "$WORK/err")"
done
out=$(env -i PATH="$WORK/fw-on:/usr/bin:/bin" HOME="$ROOT/home" VPN_INTERFACE='a b' bash "$PROJECT_ROOT/src/vpn" kill-switch is-enabled 2>&1)
rc=$?
check "an invalid VPN_INTERFACE doesn't answer 'off'" "rc=$rc $out" test "$rc" -eq 2
out=$(vpn latency other)
rc=$?
check "vpn latency with something else: usage" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *Usage* ]]' "$rc" "$out"
out=$(vpn help)
check "vpn help names is-enabled" "$out" has "$out" "is-enabled"
check "vpn help names latency and setup's options" "$out" bash -c '[[ $0 == *"latency "* && $0 == *"setup "*status* ]]' "$out"
if unshare -r true 2> /dev/null; then
    for form in "on|enable" "off|disable" "emergency|emergency"; do
        out=$(unshare -r env ROOT="$ROOT" PATH="$FAKES:/usr/bin:/bin" HOME="$ROOT/home" NO_COLOR=1 bash "$BIN/vpn" kill-switch "${form%|*}" 2>&1)
        check "as root: vpn kill-switch ${form%|*}" "$out" grep -qE "^vpn-kill-switch ${form#*|} ?$" <<< "$out"
    done
fi
old='(^|[^/A-Za-z-])(vpn-kill-switch (enable|disable|on|off|status|emergency|refresh|is-enabled|dns-guard|ipv6-guard)|best-vpn-profile (test|clear|best|fresh))'
bad=$(cd "$PROJECT_ROOT" && grep -nE "$old" README.md docs/*.md | grep -v '^docs/VALIDATION-REPORT' | cut -c1-140)
check "the documents use the vpn forms" "$bad" test -z "$bad"
bad=$(cd "$PROJECT_ROOT" && grep -nE "$old" src/* | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#' | cut -c1-140)
check "so do the messages" "$bad" test -z "$bad"

check "nothing outside the sandbox was asked of sudo" "$(cat "$WORK/outside" 2> /dev/null)" test ! -e "$WORK/outside"

echo ""
echo "Results: $((TESTS_RUN - TESTS_FAILED))/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  - %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
