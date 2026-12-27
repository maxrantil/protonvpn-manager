#!/bin/bash
# ABOUTME: Tests for packaging/files, the list both installers and the package read, and for the package's file tree (#167, PDR-AUR-PACKAGE §2)
# ABOUTME: The tree is built in a temp folder; programs run from it in a namespace without this machine's network, processes, /run and home

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
LIST="$PROJECT_ROOT/packaging/files"
READER="$PROJECT_ROOT/packaging/file-list.sh"
BUILDER="$PROJECT_ROOT/packaging/build-tree.sh"
RECORD="$PROJECT_ROOT/tests/fixtures/install-record.txt"
LIB=/usr/lib/protonvpn-manager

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
        [[ -n $detail ]] && echo "    $detail"
    fi
}
has() { [[ $1 == *"$2"* ]]; }
hasnt() { [[ $1 != *"$2"* ]]; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
umask 022
export LC_ALL=C
entries() { grep -vE '^[[:space:]]*(#|$)' "$LIST" 2> /dev/null; }

echo "The list"
bad=$(entries | awk 'NF != 6')
check "every entry has six fields" "$bad" test -z "$bad" -a -n "$(entries)"
want=$(cd "$PROJECT_ROOT" && find src etc -type f | sort)
have=$(entries | awk '$1 == "file" && $2 ~ "^(src|etc)/" {print $2}' | sort)
check "every file in src/ and etc/ is listed, once" "$(diff <(echo "$want") <(echo "$have"))" test "$want" = "$have"
bad=$(entries | awk '$1 == "file"' | while read -r _ src mode _; do
    [[ $(stat -c %a "$PROJECT_ROOT/$src") == "$mode" ]] || echo "$src"
done)
check "the modes are those in the repository" "$bad" test -z "$bad"
bad=$(entries | awk '{print $4; print "p" $5}' | grep -vE '^p?-$' | sort | uniq -d)
check "no target is used twice" "$bad" test -z "$bad"
bad=$(entries | awk '$4 != "-" && $4 !~ "^/(usr/local/bin|usr/local/lib/protonvpn-manager|etc/NetworkManager/(dispatcher|conf).d)/[^/]+$"')
check "install.sh's targets are in its own directories" "$bad" test -z "$bad"
bad=$(entries | awk '$5 !~ "^/usr/(bin/vpn$|lib/|share/)" || $5 ~ "local"')
check "the package's targets are under /usr, not /usr/local" "$bad" test -z "$bad"
bad=$(entries | awk '$5 ~ "^/usr/lib/NetworkManager" && $2 !~ "/41-vpn-server-route$"')
check "only 41-vpn-server-route is active in the package by itself" "$bad" test -z "$bad"
# The hooks' modes and sources are in install.sh too: here they have to agree
want=$(entries | awk '$4 != "-" {print ($3 == 755 ? "-rwxr-xr-x" : "-rw-r--r--"), $4, "=", $2}' | sort)
have=$(sed -n '/^##### fresh-install$/,/^##### installed-twice$/p' "$RECORD" | sed -nE 's/^  (-[rwx-]{9} [^ ]+ = .*)/\1/p' | sort)
check "what install.sh installs is what the list says: modes, targets and sources" "$(diff <(echo "$want") <(echo "$have"))" test "$want" = "$have"

echo "Reading the list"
# read_list <content>: what the reader makes of it
read_list() {
    printf '%s\n' "$1" > "$WORK/list"
    # shellcheck disable=SC2016  # expands in the inner bash
    bash -c 'source "$1" && read_file_list "$2" && echo "entries: ${#FILE_SOURCE[@]}"' _ "$READER" "$WORK/list" 2>&1
}
good="file src/vpn 755 /usr/local/bin/vpn $LIB/vpn always"
out=$(read_list $'# a comment\n\n'"$good")
check "comments and empty lines are skipped" "$out" test "$out" = "entries: 1"
while IFS='|' read -r name line; do
    out=$(read_list "$good"$'\n'"$line")
    check "refused, with the line's number: $name" "$out" bash -c '[[ $0 != *"entries:"* && $0 == *"line 2"* ]]' "$out"
done << EOF
a field too many|$good more
a field missing|file src/vpn 755 /usr/local/bin/vpn always
another type|dir src/vpn 755 /usr/local/bin/vpn $LIB/vpn always
a mode others can write|file src/vpn 777 /usr/local/bin/vpn $LIB/vpn always
setuid|file src/vpn 4755 /usr/local/bin/vpn $LIB/vpn always
a relative target|file src/vpn 755 usr/local/bin/vpn $LIB/vpn always
a target that climbs|file src/vpn 755 /usr/local/../bin/vpn $LIB/vpn always
a source that climbs|file ../vpn 755 /usr/local/bin/vpn $LIB/vpn always
an absolute source|file /etc/passwd 755 /usr/local/bin/vpn $LIB/vpn always
a pattern|file src/* 755 /usr/local/bin/vpn $LIB/vpn always
another name than the source's|file LICENSE 755 /usr/local/bin/sudo - always
another name in the package|file src/vpn 755 - /usr/bin/sudo always
the same target twice|file src/other/vpn 755 /usr/local/bin/vpn - always
the same target twice in the package|file src/other/vpn 755 - $LIB/vpn always
unknown installer|file src/vpn 755 /usr/local/bin/vpn $LIB/vpn sometimes
EOF
out=$(read_list "# nothing")
check "an empty list is refused" "$out" bash -c '[[ -n $0 && $0 != *entries:* ]]' "$out"
# shellcheck disable=SC2016
out=$(bash -c 'source "$1" && read_file_list "$2" && echo "entries: ok"' _ "$READER" "$WORK/none" 2>&1)
check "a missing list is refused" "$out" bash -c '[[ $0 == *none* && $0 != *entries:* ]]' "$out"

echo "The package's tree"
TREE="$WORK/tree"
out=$(bash "$BUILDER" "$PROJECT_ROOT" "$TREE" 2>&1)
rc=$?
check "it is built" "rc=$rc $out" test "$rc" -eq 0
want=$(entries | awk '{print ($1 == "link" ? "l" : "f") " " ($1 == "link" ? "777" : $3) " " $5}' | sort)
have=$(cd "$TREE" 2> /dev/null && find . -mindepth 1 ! -type d -printf '%y %m /%P\n' | sort)
check "exactly the listed files, with their modes" "$(diff <(echo "$want") <(echo "$have"))" test -n "$have" -a "$want" = "$have"
bad=$(grep -rn '/usr/local' "$TREE" 2>&1)
check "nothing names /usr/local" "$bad" test -d "$TREE" -a -z "$bad"
bad=$(grep -rhoE "$LIB/[a-z-]+" "$TREE" 2> /dev/null | sort -u | while IFS= read -r f; do [[ -x $TREE$f ]] || echo "$f"; done)
check "every program that is named by its path is there" "$bad" test -d "$TREE" -a -z "$bad"
bad=$(grep -rnE '^(export )?[A-Z_]*PATH=' "$TREE$LIB/vpn-tunnel-watch" "$TREE/usr/lib/NetworkManager" "$TREE/usr/share/protonvpn-manager" 2>&1 | grep -v '=/usr/sbin:/usr/bin:/sbin:/bin$' | grep -v 'export PATH$')
check "root's PATH has the system's directories only" "$bad" test -d "$TREE" -a -z "$bad"
bad=$(find "$TREE" -type f -perm -u+x 2> /dev/null | while IFS= read -r f; do bash -n "$f" 2>&1; done)
check "every program has valid syntax" "$bad" test -d "$TREE" -a -z "$bad"
check "the vpn link runs the program next to its libraries" "$(readlink "$TREE/usr/bin/vpn" 2>&1)" \
    test "$(realpath "$TREE/usr/bin/vpn" 2> /dev/null)" = "$(realpath "$TREE")$LIB/vpn"
out=$(env -i HOME="$WORK" PATH=/usr/bin:/bin "$TREE/usr/bin/vpn" help 2>&1)
check "vpn help, through the link" "$out" grep -q "kill-switch" <<< "$out"

# with <name>: a copy of the sources to change
with() {
    CHANGED="$WORK/$1"
    mkdir -p "$CHANGED"
    cp -R "$PROJECT_ROOT/src" "$PROJECT_ROOT/etc" "$PROJECT_ROOT/LICENSE" "$CHANGED/"
    [[ -d $PROJECT_ROOT/packaging ]] && cp -R "$PROJECT_ROOT/packaging" "$CHANGED/"
}
with leftover
echo '# see /usr/local/share/other' >> "$CHANGED/src/vpn-state"
out=$(bash "$BUILDER" "$CHANGED" "$WORK/t1" 2>&1)
rc=$?
check "a path under /usr/local that is left fails the build, and is named" "rc=$rc $out" \
    bash -c '[[ $0 != 0 && $1 == *vpn-state*"/usr/local/share/other"* ]]' "$rc" "$out"
with missing
mv "$CHANGED/src/vpn-state" "$CHANGED/moved"
out=$(bash "$BUILDER" "$CHANGED" "$WORK/t2" 2>&1)
rc=$?
check "a missing file fails the build, and is named" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *src/vpn-state* ]]' "$rc" "$out"
with linked
ln -sf /etc/hostname "$CHANGED/src/vpn-state"
out=$(bash "$BUILDER" "$CHANGED" "$WORK/t3" 2>&1)
rc=$?
check "a source that is a link fails the build" "rc=$rc $out" test "$rc" -ne 0
# Never run as root here: / would be this machine
for dest in "" / // /.; do
    out=$(sed 's/^for i in .*/echo "WOULD WRITE"; exit 0; &/' "$BUILDER" | bash -s -- "$PROJECT_ROOT" "$dest" 2>&1)
    rc=$?
    check "destination \"$dest\": refused" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *Usage* ]]' "$rc" "$out"
done

echo "Advice that fits the layout"
# shellcheck disable=SC2016
advice='source "$0"; reinstall_advice'
out=$(bash -c "$advice" "$PROJECT_ROOT/src/vpn-utils" 2>&1)
check "from a checkout or install.sh: ./install.sh" "$out" has "$out" "./install.sh"
out=$(bash -c "$advice" "$TREE$LIB/vpn-utils" 2>&1)
check "from the package: reinstall the package" "$out" has "$out" "protonvpn-manager package"
check "from the package: not ./install.sh" "$out" hasnt "$out" "install.sh"
bad=$(grep -nE '\./install\.sh|re-run install\.sh|until install\.sh' "$PROJECT_ROOT"/src/* "$PROJECT_ROOT"/etc/NetworkManager/dispatcher.d/* |
    grep -vE '/src/(vpn-utils|vpn-setup):')
check "no other place in the programs says to run install.sh" "$bad" test -z "$bad"

echo "Programs run from the package's paths"
if [[ -d $TREE ]] && unshare -rmnp --fork bash -c 'mount -t overlay -o "lowerdir=$0/usr:/usr" none /usr' "$TREE" 2> /dev/null; then
    # shellcheck disable=SC2016  # expands in the inner bash
    out=$(unshare -rmnp --fork --mount-proc env -i TREE="$TREE" PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp/home bash -c '
        mount -t overlay -o "lowerdir=$TREE/usr:/usr" none /usr || exit 1
        # Only the package: no copy of install.sh, session or home of this machine
        for d in /usr/local /run /home /tmp; do mount -t tmpfs none "$d" || exit 1; done
        mkdir -p /run/protonvpn-manager-session /tmp/home
        echo "$$" > /run/openvpn.pid
        lib=/usr/lib/protonvpn-manager
        echo "command: $(realpath "$(command -v vpn)")"
        vpn help > /tmp/help 2>&1; echo "help: $? $(grep -c . /tmp/help)"
        nm=NetworkManager/dispatcher.d
        for hook in "/usr/lib/$nm/41-vpn-server-route eth0 connectivity-change" \
            "/usr/share/protonvpn-manager/etc/$nm/40-vpn-dns-repair eth0 dns-change" \
            "/usr/share/protonvpn-manager/etc/$nm/50-vpn-reconnect eth0 up"; do
            read -ra args <<< "$hook"
            timeout 10 bash -x "${args[@]}" > /tmp/trace 2>&1
            echo "hook ${args[0]##*/}: $? $(grep -cx "+ source $lib/vpn-utils" /tmp/trace)"
        done
        timeout 10 bash -x "$lib/vpn-tunnel-watch" run > /tmp/trace 2>&1
        echo "watcher: $(grep -cE "^\++ source $lib/(vpn-utils|vpn-recovery)$" /tmp/trace)"
    ' 2>&1)
    check "vpn is the package's" "$out" grep -qx "command: $LIB/vpn" <<< "$out"
    check "vpn help works" "$out" grep -qE '^help: 0 [1-9][0-9]' <<< "$out"
    for hook in 41-vpn-server-route 40-vpn-dns-repair 50-vpn-reconnect; do
        check "$hook trusts and loads the package's library" "$out" grep -qx "hook $hook: 0 1" <<< "$out"
    done
    check "the watcher trusts and loads both of its libraries" "$out" grep -qx "watcher: 2" <<< "$out"
elif [[ ${REQUIRE_NAMESPACES:-} == 1 ]]; then
    check "user namespaces with overlay mounts are there, as asked" "" false
else
    echo "  - skipped: no user namespaces with overlay mounts here"
fi

echo ""
echo "Results: $((TESTS_RUN - TESTS_FAILED))/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  - %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
