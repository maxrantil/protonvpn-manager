#!/bin/bash
# ABOUTME: Compares what install.sh and uninstall.sh do with tests/fixtures/install-record.txt (#167, PDR-AUR-PACKAGE §8)
# ABOUTME: Files, modes, contents, output, exit codes and sudo calls; every path is in a sandbox. UPDATE_RECORD=1 writes the record anew

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
RECORD="$PROJECT_ROOT/tests/fixtures/install-record.txt"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
FAKES="$WORK/fakes"
mkdir -p "$FAKES"
umask 022
export LC_ALL=C

# sudo writes its call down and runs it as this user. A path outside the
# sandbox ends the test: nothing on this machine may change
cat > "$FAKES/sudo" << 'EOF'
#!/bin/bash
echo "sudo $*" >> "$SANDBOX/../calls"
for arg in "$@"; do
    case "$arg" in
        /dev/stdin | "$SANDBOX"/*) ;;
        /*) echo "OUTSIDE THE SANDBOX: $*" >> "$SANDBOX/../outside"; exit 99 ;;
    esac
done
[[ $1 == -v ]] && exit "${SUDO_REFUSED:-0}"
[[ $1 == rm && -n ${KEEP:-} && ${!#} == */"$KEEP" ]] && exit 1
exec "$@"
EOF
# The owner and the group are in the recorded call. Piped text goes through a
# file: Ubuntu's install (CI) can't put /dev/stdin over a file that exists
cat > "$FAKES/install" << 'EOF'
#!/bin/bash
args=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o | -g) shift 2 ;;
        /dev/stdin) cat > "$SANDBOX/../stdin"; args+=("$SANDBOX/../stdin"); shift ;;
        *) args+=("$1"); shift ;;
    esac
done
exec /usr/bin/install "${args[@]}"
EOF
cat > "$FAKES/nmcli" << 'EOF'
#!/bin/bash
[[ $* == "-t general status" ]] && exit "${NM_DOWN:-0}"
[[ $* == "general reload conf" ]] && exit "${NM_RELOAD_FAILS:-0}"
exit 0
EOF
printf '#!/bin/bash\n[[ $1 == --version ]] && echo "openresolv 3.17.4"\nexit 0\n' > "$FAKES/resolvconf"
printf '#!/bin/bash\n[[ $1 == -un ]] && echo tester\n' > "$FAKES/id"
# The settings file in /etc is root's
cat > "$FAKES/stat" << 'EOF'
#!/bin/bash
[[ $* == "-c %u "*/etc/protonvpn-manager.conf ]] && { echo 0; exit; }
exec /usr/bin/stat "$@"
EOF
printf '#!/bin/bash\nexit "${OPENVPN_RUNS:-1}"\n' > "$FAKES/pgrep"
# Refuses everything: nothing here may end a process
printf '#!/bin/bash\necho "KILL: $*" >> "$SANDBOX/../outside"\nexit 99\n' > "$FAKES/kill"
# Every package is installed; this tool's own only with PACKAGE=1
printf '#!/bin/bash\n[[ $* != *protonvpn-manager* || ${PACKAGE:-0} == 1 ]]\n' > "$FAKES/pacman"
for f in openvpn curl ip; do printf '#!/bin/bash\nexit 0\n' > "$FAKES/$f"; done
chmod +x "$FAKES"/*

# A sandbox of its own for each case: begin <name>
begin() {
    CASE="$WORK/$1"
    SANDBOX="$CASE/root"
    COPY="$CASE/copy"
    mkdir -p "$COPY" "$SANDBOX/home" "$SANDBOX/tmp" "$SANDBOX/usr/local/bin" \
        "$SANDBOX/etc/NetworkManager/conf.d" "$SANDBOX/etc/NetworkManager/dispatcher.d"
    printf '[main]\nplugins=keyfile\n' > "$SANDBOX/etc/NetworkManager/NetworkManager.conf"
    printf 'nameserver 192.0.2.53\n' > "$SANDBOX/etc/resolv.conf"
    cp -R "$PROJECT_ROOT/src" "$PROJECT_ROOT/etc" "$PROJECT_ROOT/install.sh" "$PROJECT_ROOT/uninstall.sh" "$COPY/"
    if [[ -d $PROJECT_ROOT/packaging ]]; then cp -R "$PROJECT_ROOT/packaging" "$COPY/"; fi
    # Only the paths are changed
    local file
    for file in "$COPY/install.sh" "$COPY/uninstall.sh" "$COPY/src/vpn-setup" "$COPY"/packaging/*; do
        [[ -f $file ]] || continue
        sed -i -E "s#(^|[\"(= [:space:]])/(usr/local|usr/lib|usr/bin|usr/share|etc|run|var/run|tmp)/#\1$SANDBOX/\2/#g" "$file"
    done
    echo
    echo "##### $1"
}

# Paths and times that differ from run to run
plain() {
    sed -E -e "s#$SANDBOX##g" -e "s#$COPY#<source>#g" -e 's#vpn-backup-[0-9]{8}-[0-9]{6}#vpn-backup-<time>#g' \
        -e $'s/\x1b\\[[0-9;]*m//g' -e 's/[[:space:]]+$//'
}

# run <script> [args...]: its output, exit code and sudo calls
run() {
    : > "$CASE/calls"
    echo "\$ $*"
    (cd "$COPY" && env -i PATH="$FAKES:/usr/bin:/bin" HOME="$SANDBOX/home" USER=tester LC_ALL=C SANDBOX="$SANDBOX" \
        VPN_PID_FILE="$SANDBOX/run/openvpn.pid" NM_DOWN="${NM_DOWN:-0}" NM_RELOAD_FAILS="${NM_RELOAD_FAILS:-0}" PACKAGE="${PACKAGE:-0}" \
        OPENVPN_RUNS="${OPENVPN_RUNS:-1}" KEEP="${KEEP:-}" \
        SUDO_REFUSED="${SUDO_REFUSED:-0}" \
        bash "./$1" "${@:2}" > "$CASE/out" 2>&1)
    RC=$?
    echo "exit code $RC"
    plain < "$CASE/out" | sed -e 's/^/  | /' -e 's/ *$//'
    plain < "$CASE/calls" | sed 's/^/  > /'
}

# Every file and directory in the sandbox: mode, path, and what is in it
state() {
    echo "files:"
    local path rel src
    while IFS= read -r path; do
        rel=${path#"$SANDBOX"}
        src=""
        if [[ -L $path ]]; then
            src=" -> $(readlink "$path")"
        elif [[ -f $path ]]; then
            for src in "$PROJECT_ROOT"/src/"${path##*/}" "$PROJECT_ROOT"/etc/*/*/"${path##*/}" "$COPY"/src/"${path##*/}"; do
                cmp -s "$src" "$path" && break
                src=""
            done
            if [[ -n $src ]]; then
                src=${src#"$PROJECT_ROOT"/}
                src=" = ${src#"$COPY"/}"
            else
                src=$'\n'$(sed 's/^/      /' "$path")
            fi
        fi
        printf '  %s %s%s\n' "$(stat -c '%A' "$path")" "$rel" "$src" | plain
    done < <(find "$SANDBOX" -mindepth 1 | sort)
}

# After an uninstall that was answered with y (#431): it ran to the end, with
# exit code 0, and none of the programs is left
finished() {
    local left
    left=$(find "$SANDBOX/usr/local" -type f ! -name other)
    [[ $RC -eq 0 ]] || echo "$1: exit code $RC" >> "$WORK/unfinished"
    grep -q "has been uninstalled successfully" "$CASE/out" || echo "$1: no closing message" >> "$WORK/unfinished"
    [[ -z $left ]] || echo "$1: $(wc -l <<< "$left") programs left" >> "$WORK/unfinished"
    grep -q "Kill switch disabled" "$CASE/out" || echo "$1: hides what disconnecting did" >> "$WORK/unfinished"
    sed '/Do you want/q' "$CASE/out" | grep -qi "kill switch" ||
        echo "$1: doesn't say beforehand that the kill switch goes off" >> "$WORK/unfinished"
    if grep -q "directory still exists" "$CASE/out"; then
        echo "$1: the source directory, kept on purpose, is an error" >> "$WORK/unfinished"
    fi
    grep -qiE "configuration and cache files|system settings of install.sh" "$CASE/out" &&
        echo "$1: says that settings are removed which stay" >> "$WORK/unfinished"
    grep -q "Your profiles.*and logs" "$CASE/out" || echo "$1: doesn't say that the logs stay" >> "$WORK/unfinished"
    if compgen -G "$SANDBOX/tmp/vpn_*" > /dev/null &&
        sed -n '/What was removed/,$p' "$CASE/out" | grep -q "• Temporary files"; then
        echo "$1: says that temporary files are removed which stay" >> "$WORK/unfinished"
    fi
    if [[ -e $SANDBOX/etc/NetworkManager/conf.d/protonvpn-manager-dns.conf && ${PACKAGE_CASE:-0} == 0 ]]; then
        grep -q "install.sh --uninstall-nm-dns" "$CASE/out" || echo "$1: doesn't say that the DNS setup stays" >> "$WORK/unfinished"
    fi
}

fault() { echo "${CASE##*/}: $1" >> "$WORK/unfinished"; }

stub_vpn() {
    printf '#!/bin/bash\necho "vpn $*" >> "$SANDBOX/../calls"\necho "Kill switch disabled"\n' > "$COPY/src/vpn"
}

record() {
    begin fresh-install
    run install.sh
    state

    begin installed-twice
    run install.sh > /dev/null
    run install.sh
    state

    begin without-the-dns-setup
    run install.sh > /dev/null
    run install.sh --no-nm-dns
    state

    begin undo-the-dns-setup
    run install.sh > /dev/null
    run install.sh --uninstall-nm-dns
    state

    begin undo-the-dns-setup-from-another-directory
    run install.sh > /dev/null
    (cd / && env -i PATH="$FAKES:/usr/bin:/bin" HOME="$SANDBOX/home" SANDBOX="$SANDBOX" bash "$COPY/install.sh" --uninstall-nm-dns) > "$CASE/out" 2>&1
    echo "exit code $?"
    plain < "$CASE/out"

    begin undo-the-dns-setup-with-another-user
    echo "VPN_USER=other" > "$SANDBOX/etc/protonvpn-manager.conf"
    run install.sh --uninstall-nm-dns
    state

    begin another-user-in-the-settings-file
    echo "VPN_USER=other" > "$SANDBOX/etc/protonvpn-manager.conf"
    run install.sh
    state

    begin networkmanager-not-running
    NM_DOWN=1 run install.sh
    state

    begin older-and-foreign-files
    echo "older" > "$SANDBOX/etc/NetworkManager/conf.d/protonvpn-manager-dns.conf"
    echo "foreign" > "$SANDBOX/etc/NetworkManager/dispatcher.d/10-other"
    echo "foreign" > "$SANDBOX/usr/local/bin/other"
    echo "older" > "$SANDBOX/usr/local/bin/vpn"
    mkdir -p "$SANDBOX/home/.config/vpn"
    echo "mine" > "$SANDBOX/home/.config/vpn/vpn-credentials.txt"
    run install.sh
    state

    begin networkmanager-refuses-to-reload
    echo "older" > "$SANDBOX/etc/NetworkManager/conf.d/protonvpn-manager-dns.conf"
    NM_RELOAD_FAILS=1 run install.sh
    state

    begin a-component-is-missing
    mv "$COPY/src/vpn-state" "$COPY/src/moved"
    run install.sh
    state

    begin options
    run install.sh --help
    run install.sh --wrong
    run install.sh --no-nm-dns --help

    begin uninstall
    run install.sh > /dev/null
    echo "foreign" > "$SANDBOX/usr/local/bin/other"
    stub_vpn
    run uninstall.sh <<< y
    finished uninstall
    state

    begin uninstall-with-temporary-files
    run install.sh > /dev/null
    echo "log" > "$SANDBOX/tmp/vpn_tester.log"
    echo "lock" > "$SANDBOX/tmp/vpn_connect.lock"
    # As another user's file: rm can't remove it
    printf '#!/bin/bash\n[[ $* == *vpn_tester.log* ]] && exit 1\nexec /usr/bin/rm "$@"\n' > "$FAKES/rm"
    chmod +x "$FAKES/rm"
    stub_vpn
    run uninstall.sh <<< y
    finished uninstall-with-temporary-files
    if compgen -G "$SANDBOX/home/vpn-backup-*" > /dev/null; then fault "a file from /tmp is in the backup"; fi
    state

    mv "$FAKES/rm" "$WORK/rm.done"

    begin uninstall-with-profiles-in-the-source-directory
    run install.sh > /dev/null
    mkdir "$COPY/locations"
    echo "remote 192.0.2.1" > "$COPY/locations/se-1.ovpn"
    echo "mine" > "$COPY/vpn-credentials.txt"
    stub_vpn
    run uninstall.sh <<< y
    finished uninstall-with-profiles-in-the-source-directory
    if [[ -n $(find "$SANDBOX"/home/vpn-backup-* -perm /077) ]]; then fault "others can read the backup"; fi
    state

    begin uninstall-with-openvpn-left-running
    run install.sh > /dev/null
    stub_vpn
    OPENVPN_RUNS=0 run uninstall.sh <<< y
    finished uninstall-with-openvpn-left-running
    state

    # No success is claimed when a file could not be removed
    local keep
    for keep in vpn-doctor protonvpn-manager.conf 41-vpn-server-route; do
        begin "uninstall-cannot-remove-$keep"
        run install.sh > /dev/null
        stub_vpn
        KEEP=$keep run uninstall.sh <<< y
        if [[ $RC -eq 0 ]] || grep -q "successfully" "$CASE/out" || ! grep -q "Still installed: .*/$keep" "$CASE/out"; then
            fault "claims success, or doesn't name $keep"
        fi
        state
    done

    # The kill switch stays on then: without the programs nobody could turn it off
    begin uninstall-cannot-disconnect
    run install.sh > /dev/null
    stub_vpn
    echo 'echo "OpenVPN does not stop" >&2; exit 1' >> "$COPY/src/vpn"
    run uninstall.sh <<< y
    if [[ $RC -eq 0 || ! -f $SANDBOX/usr/local/bin/vpn || ! -f $SANDBOX/etc/protonvpn-manager.conf ]] ||
        ! grep -q "OpenVPN does not stop" "$CASE/out"; then
        fault "goes on, or hides why"
    fi
    state

    begin uninstall-with-profiles-in-a-subdirectory-only
    run install.sh > /dev/null
    mkdir -p "$COPY/locations/se" "$SANDBOX/home/vpn-backup-20200101-000000"
    echo "remote 192.0.2.1" > "$COPY/locations/se/se-1.ovpn"
    stub_vpn
    run uninstall.sh <<< y
    finished uninstall-with-profiles-in-a-subdirectory-only
    compgen -G "$SANDBOX/home/vpn-backup-*/locations/se/se-1.ovpn" > /dev/null || fault "the profile is not in the backup"
    state

    # Nobody could turn the kill switch off, or see that it is on
    begin uninstall-without-the-password
    run install.sh > /dev/null
    stub_vpn
    SUDO_REFUSED=1 run uninstall.sh <<< y
    if [[ $RC -eq 0 || ! -f $SANDBOX/usr/local/bin/vpn ]] || grep -q "vpn disconnect" "$CASE/calls"; then
        fault "goes on"
    fi

    begin uninstall-with-profiles-that-cannot-be-read
    run install.sh > /dev/null
    mkdir "$COPY/locations"
    echo "remote 192.0.2.1" > "$COPY/locations/se-1.ovpn"
    chmod 000 "$COPY/locations/se-1.ovpn"
    stub_vpn
    run uninstall.sh <<< y
    finished uninstall-with-profiles-that-cannot-be-read
    if grep -q "backed up to" "$CASE/out"; then fault "names a backup with nothing in it"; fi
    state

    begin uninstall-with-an-older-backup
    run install.sh > /dev/null
    mkdir "$SANDBOX/home/vpn-backup-20200101-000000"
    stub_vpn
    run uninstall.sh <<< y
    finished uninstall-with-an-older-backup
    if grep -q "have been backed up" "$CASE/out"; then fault "names an older backup as its own"; fi
    state

    begin uninstall-nothing-installed
    stub_vpn
    run uninstall.sh <<< y
    finished uninstall-nothing-installed
    state

    begin install-beside-the-package
    PACKAGE=1 run install.sh
    PACKAGE=1 run install.sh --uninstall-nm-dns
    PACKAGE=1 run install.sh --help
    state

    # Old copies from install.sh go; the package's link and settings stay
    begin uninstall-beside-the-package
    run install.sh > /dev/null
    ln -sf /usr/share/protonvpn-manager/hook "$SANDBOX/etc/NetworkManager/dispatcher.d/41-vpn-server-route"
    stub_vpn
    PACKAGE=1 run uninstall.sh <<< y
    PACKAGE_CASE=1 finished uninstall-beside-the-package
    grep -q "WARNING.*40-vpn-dns-repair" "$CASE/out" || echo "NO WARNING about the hook that is left" >> "$CASE/outside"
    state

    begin the-file-list-is-damaged
    echo "file src/vpn 755 /usr/local/bin/vpn" >> "$COPY/packaging/files"
    run install.sh
    run uninstall.sh <<< y
    state

    begin uninstall-answered-no
    run install.sh > /dev/null
    stub_vpn
    run uninstall.sh <<< n
    state
}

record > "$WORK/record"

echo "What install.sh and uninstall.sh do"
outside=$(cat "$WORK"/*/outside 2> /dev/null)
if [[ -n $outside ]]; then
    echo "  ✗ nothing outside the sandbox is touched"
    echo "$outside" | sed 's/^/    /'
    exit 1
fi
echo "  ✓ nothing outside the sandbox is touched"
if [[ -s $WORK/unfinished ]]; then
    echo "  ✗ every uninstall runs to the end and removes the programs"
    sed 's/^/    /' "$WORK/unfinished"
    exit 1
fi
echo "  ✓ every uninstall runs to the end and removes the programs"
if [[ ${UPDATE_RECORD:-} == 1 ]]; then
    cp "$WORK/record" "$RECORD"
    echo "  written: $RECORD"
    exit 0
fi
if ! diff -u "$RECORD" "$WORK/record" > "$WORK/diff"; then
    echo "  ✗ the same as the record"
    head -60 "$WORK/diff" | sed 's/^/    /'
    exit 1
fi
echo "  ✓ the same as the record"
