#!/bin/bash
# ABOUTME: Tests for the release archive (#167, PDR-AUR-PACKAGE §6): its content, the same bytes twice, installing from it
# ABOUTME: Builds in a throwaway repository; install.sh runs with fake system commands and every path in a sandbox

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
RELEASE_YML="$PROJECT_ROOT/.github/workflows/release.yml"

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

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
REPO="$WORK/repo"
V=9.8.7
NAME="protonvpn-manager-$V"

# The tracked files as they are now, in a repository of their own: builds
# must not depend on this checkout's history, and tests may add files to it
mkdir -p "$REPO"
(cd "$PROJECT_ROOT" && git -c safe.directory="*" ls-files -z -- src etc packaging scripts docs .github '*.sh' '*.md' LICENSE |
    while IFS= read -r -d '' f; do [[ -e $f ]] && printf '%s\0' "$f"; done |
    xargs -0 cp --parents -t "$REPO")
# Not tracked yet while it is being written
[[ -f $PROJECT_ROOT/scripts/build-archive.sh ]] && cp "$PROJECT_ROOT/scripts/build-archive.sh" "$REPO/scripts/"
git_repo() { git -C "$REPO" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
git_repo init -q
git_repo add -A
GIT_COMMITTER_DATE="@1700000000 +0000" git_repo commit -qm "all" --date "@1700000000 +0000"

# build <outdir> [version]
build() { "$REPO/scripts/build-archive.sh" "${2:-$V}" "$1" 2>&1; }

echo "Building"
out=$(build "$WORK/a")
check "the archive and its checksum are made" "$out" test -s "$WORK/a/$NAME.tar.gz" -a -s "$WORK/a/$NAME.tar.gz.sha256"
check "the checksum file fits the archive, from its own directory" "$(cat "$WORK/a/$NAME.tar.gz.sha256" 2> /dev/null)" \
    bash -c 'cd "$0" && sha256sum -c --quiet ./*.sha256' "$WORK/a"
check "the build leaves the checkout as it was" "$(git_repo status --short)" test -z "$(git_repo status --porcelain)"
out=$(umask 077 && TZ=Asia/Tokyo LC_ALL=C.UTF-8 TAR_OPTIONS=--verbose GZIP=-1 build "$WORK/b")
check "a second build gives the same bytes, whatever the umask, time zone and tar options" "$out" \
    cmp "$WORK/a/$NAME.tar.gz" "$WORK/b/$NAME.tar.gz"
# Not left to the clock: a second build in the same second would match anyway
check "every entry has the commit's time" "$(tar -tvzf "$WORK/a/$NAME.tar.gz" --utc 2> /dev/null | head -2)" \
    bash -c '[[ $(tar -tvzf "$0" --utc --full-time | awk "{print \$4, \$5}" | sort -u) == "2023-11-14 22:13:20" ]]' "$WORK/a/$NAME.tar.gz"
check "the gzip header has no name and no time" "$(head -c 10 "$WORK/a/$NAME.tar.gz" | od -An -tx1)" \
    bash -c '[[ $(head -c 8 "$0" | od -An -tx1 | tr -d " ") == 1f8b080000000000 ]]' "$WORK/a/$NAME.tar.gz"
check "the entries are sorted by name" "" \
    bash -c 'l=$(tar -tzf "$0" | sed "s,/\$,,") && [[ -n $l ]] && LC_ALL=C sort -c <<< "$(tr / "\001" <<< "$l")"' "$WORK/a/$NAME.tar.gz"
printf '[tar]\n\tumask = 0077\n[core]\n\tautocrlf = true\n\tattributesFile = %s\n' "$WORK/attributes" > "$WORK/gitconfig"
echo 'README.md export-ignore' > "$WORK/attributes"
out=$(GIT_CONFIG_GLOBAL="$WORK/gitconfig" build "$WORK/g")
check "the builder's own git settings don't change the archive" "$out" cmp "$WORK/a/$NAME.tar.gz" "$WORK/g/$NAME.tar.gz"
out=$(cd "$WORK" && mkdir -p elsewhere/d && CDPATH="$WORK/elsewhere" build d)
check "a relative output directory is taken from here, whatever CDPATH is" "$out" test -s "$WORK/d/$NAME.tar.gz"
out=$(build "$WORK/a")
rc=$?
check "an archive that is already there is not replaced" "rc=$rc $out" bash -c '[[ $0 != 0 && $1 == *"already"* ]]' "$rc" "$out"
for bad in "" 1.0 v1.2.3 1.2.3-rc_1 '1.2.3;x' '1.2.3/../x'; do
    out=$(build "$WORK/bad" "$bad ")
    rc=$?
    check "version '$bad' with a space is refused" "rc=$rc $out" test "$rc" -ne 0
    [[ $bad == "" ]] && continue
    out=$(build "$WORK/bad" "$bad")
    rc=$?
    check "version '$bad' is refused, and nothing is made" "rc=$rc $out" test "$rc" -ne 0 -a ! -e "$WORK/bad"
done

echo "Content"
echo junk > "$REPO/src/not-tracked"
echo junk > "$REPO/RELEASE_CHANGELOG.md"
out=$(build "$WORK/c")
check "files git doesn't know are left out" "$out" cmp "$WORK/a/$NAME.tar.gz" "$WORK/c/$NAME.tar.gz"
# As after a download that unpacks over the checkout, or a link to a secret
echo "someone else's" > "$REPO/README.md"
echo secret > "$WORK/secret"
ln -sf "$WORK/secret" "$REPO/LICENSE"
out=$(build "$WORK/e")
check "changes that are not committed are left out, with a warning" "$out" \
    bash -c 'cmp "$0" "$1" && [[ $2 == *Warning* ]]' "$WORK/a/$NAME.tar.gz" "$WORK/e/$NAME.tar.gz" "$out"
git_repo checkout -q -- README.md LICENSE
git_repo switch -qc with-link
ln -sf /etc/hostname "$REPO/CONTRIBUTING.md"
git_repo commit -qam "a link"
out=$(build "$WORK/f")
rc=$?
check "a committed link is refused" "rc=$rc $out" test "$rc" -ne 0 -a ! -e "$WORK/f/$NAME.tar.gz"
git_repo switch -q -
mkdir -p "$WORK/x"
tar -xzf "$WORK/a/$NAME.tar.gz" -C "$WORK/x" 2> /dev/null
U="$WORK/x/$NAME"
missing=$(cd "$REPO" && git ls-files -- src etc packaging install.sh uninstall.sh README.md LICENSE SECURITY.md CHANGELOG.md |
    while IFS= read -r f; do [[ -f $U/$f ]] || echo "$f"; done)
check "all of src and etc, both installers, the licence and the documents are in it" "missing: $missing" \
    test -z "$missing" -a -f "$U/etc/NetworkManager/dispatcher.d/41-vpn-server-route" -a -f "$U/docs/CONTRIBUTING.md"
listing=$(tar -tvzf "$WORK/a/$NAME.tar.gz" --numeric-owner 2> /dev/null)
check "everything is under one directory" "$(awk '{print $NF}' <<< "$listing" | grep -v "^$NAME/")" \
    bash -c '[[ -n $0 ]] && ! awk "{print \$NF}" <<< "$0" | grep -qv "^$1/"' "$listing" "$NAME"
check "no tests, workflows or implementation notes" "$(grep -E '/(tests|\.github|implementation)/' <<< "$listing" | head -3)" \
    bash -c '[[ -n $0 ]] && ! grep -qE "/(tests|\.github|implementation)/" <<< "$0"' "$listing"
check "owner root, modes 755 and 644 only" "$(grep -vE '^(drwxr-xr-x|-rwxr-xr-x|-rw-r--r--) 0/0 ' <<< "$listing" | head -3)" \
    bash -c '[[ -n $0 ]] && ! grep -qvE "^(drwxr-xr-x|-rwxr-xr-x|-rw-r--r--) 0/0 " <<< "$0"' "$listing"
check "programs are executable" "$(ls -l "$U/install.sh" 2>&1)" \
    test -x "$U/install.sh" -a -x "$U/src/vpn" -a -x "$U/etc/NetworkManager/dispatcher.d/40-vpn-dns-repair"

echo "Version"
out=$(HOME="$WORK/home" bash "$U/src/vpn" --version 2>&1)
check "vpn --version gives the archive's version" "$out" grep -qx "VPN Manager v$V" <<< "$out"
for f in vpn vpn-manager vpn-connector; do
    check "$f: the version is written once" "$(grep -n '^VERSION=' "$U/src/$f")" test "$(grep -c "^VERSION=\"$V\"\$" "$U/src/$f")" = 1
    check "$f: its two description lines stay together" "$(sed -n 1,6p "$U/src/$f")" \
        bash -c '[[ $(grep -m1 -A1 "^# ABOUTME:" "$0" | grep -c "^# ABOUTME:") == 2 ]]' "$U/src/$f"
done
bad=$(find "$U/src" "$U/etc" "$U/install.sh" "$U/uninstall.sh" -type f -perm -u+x 2> /dev/null |
    while IFS= read -r f; do bash -n "$f" 2>&1; done)
check "every program has valid syntax" "$bad" test -z "$bad" -a -d "$U/src"

out=$("$U/packaging/build-tree.sh" "$U" "$WORK/tree" 2>&1)
check "the package's files can be made from it, with its version" "$out" \
    grep -qx "VPN Manager v$V" <<< "$(HOME="$WORK/home" "$WORK/tree/usr/bin/vpn" --version 2>&1)"

echo "Installing from the archive"
ROOT="$WORK/root"
FAKES="$WORK/fakes"
mkdir -p "$FAKES" "$WORK/home" "$ROOT/usr/local/bin" "$ROOT/etc/NetworkManager/conf.d" "$ROOT/etc/NetworkManager/dispatcher.d"
printf '[main]\nplugins=keyfile\n' > "$ROOT/etc/NetworkManager/NetworkManager.conf"
printf 'nameserver 192.0.2.53\n' > "$ROOT/etc/resolv.conf"
# sudo runs the command as this user; install drops the owner and the group
printf '#!/bin/bash\n[[ $1 == -n ]] && shift\nexec "$@"\n' > "$FAKES/sudo"
cat > "$FAKES/install" << 'EOF'
#!/bin/bash
args=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o | -g) shift 2 ;;
        *) args+=("$1"); shift ;;
    esac
done
exec /usr/bin/install "${args[@]}"
EOF
printf '#!/bin/bash\n[[ $1 == --version ]] && echo "openresolv 3.17.4"\nexit 0\n' > "$FAKES/resolvconf"
printf '#!/bin/bash\nexit 1\n' | tee "$FAKES/pgrep" > "$FAKES/pacman"
for f in nmcli openvpn curl ip chown; do printf '#!/bin/bash\nexit 0\n' > "$FAKES/$f"; done
chmod +x "$FAKES"/*
if [[ -f $U/install.sh ]]; then
    # Only the paths are changed
    sed -i -E "s#([\"(= ])/(usr/local|usr/lib|etc|run)/#\1$ROOT/\2/#g" "$U/install.sh" "$U/src/vpn-setup" "$U/packaging/files"
    out=$(cd "$U" && env -i PATH="$FAKES:/usr/bin:/bin" HOME="$WORK/home" USER=tester bash ./install.sh 2>&1)
    rc=$?
else
    rc=99
fi
check "install.sh runs to the end" "rc=$rc $(tail -5 <<< "$out")" bash -c '[[ $0 == 0 && $1 == *"Installation complete"* ]]' "$rc" "$out"
for f in usr/local/bin/vpn usr/local/lib/protonvpn-manager/vpn-tunnel-watch \
    etc/NetworkManager/dispatcher.d/40-vpn-dns-repair etc/NetworkManager/dispatcher.d/41-vpn-server-route \
    etc/NetworkManager/conf.d/protonvpn-manager-dns.conf; do
    check "installed: /$f" "$(grep -iE 'warn|could not|cannot' <<< "$out" | head -3)" test -s "$ROOT/$f"
done

echo "The release workflow"
# The body of the first `run: |` block in the workflow: the tag check
tag_check() {
    local script
    script=$(awk '
        in_run && /[^ ]/ { match($0, /^ */); if (RLENGTH <= indent) exit }
        in_run { print; next }
        /^ *run: \|/ { match($0, /^ */); indent = RLENGTH; in_run = 1 }
    ' "$RELEASE_YML")
    : > "$WORK/output"
    (cd "$WORK" && GITHUB_REF="refs/tags/$1" GITHUB_OUTPUT="$WORK/output" bash -e -c "$script") > /dev/null 2>&1 || return 1
    cat "$WORK/output"
}
out=$(tag_check v1.2.3)
check "tag v1.2.3: a release" "$out" bash -c '[[ $0 == *version=1.2.3* && $0 == *is_prerelease=false* ]]' "$out"
for t in v1.2.3-rc.1 v1.2.3-test.1; do
    out=$(tag_check "$t")
    check "tag $t: a prerelease" "$out" bash -c '[[ $0 == *is_prerelease=true* ]]' "$out"
done
for t in 'v1.2.3$(touch${IFS}ran)' v1.2.3.4 'v1.2.3-a;b'; do
    tag_check "$t" > /dev/null
    rc=$?
    check "tag $t is refused" "rc=$rc" test "$rc" -ne 0 -a ! -e "$WORK/ran"
done
check "the workflow builds with build-archive.sh, and not in another way" "$(grep -n 'tar -c\|build-archive' "$RELEASE_YML")" \
    bash -c 'grep -q "scripts/build-archive.sh" "$0" && ! grep -q "tar -c" "$0"' "$RELEASE_YML"
# The lines of every run: block
run_lines() {
    awk '
        in_run && /[^ ]/ { match($0, /^ */); if (RLENGTH <= indent) in_run = 0 }
        in_run { print FNR ": " $0; next }
        /^ *(- )?run: *[|>]/ { match($0, /^ */); indent = RLENGTH; in_run = 1; next }
        /^ *(- )?run:/ { print FNR ": " $0 }
    ' "$RELEASE_YML"
}
pasted=$(run_lines | grep -F '${{')
check "no version and no secret goes into shell code as text" "$pasted" test -z "$pasted"
# job <name>: that job's part of the workflow
job() { awk -v j="  $1:" '$0 == j { on = 1; print; next } on && /^  [a-z]/ { exit } on { print }' "$RELEASE_YML"; }
check "nothing is published before the archive has been checked" "$(grep -nE '^  [a-z-]+:|needs:|gh release create' "$RELEASE_YML")" \
    bash -c '[[ $0 == *"needs: [validate-tag, validate-release]"* && $0 == *"gh release create"* && $1 != *"gh release create"* ]]' \
    "$(job publish-release)" "$(job build-release)$(job validate-release)"
check "only a commit on master is released" "" bash -c '[[ $0 == *"git merge-base --is-ancestor HEAD origin/master"* ]]' "$(job run-tests)"
check "only the job that publishes may write" "$(grep -n 'contents:' "$RELEASE_YML")" \
    bash -c '[[ $(grep -c "contents: write" "$0") == 1 && $1 == *"contents: write"* ]] && grep -A1 "^permissions:" "$0" | grep -q "contents: read"' \
    "$RELEASE_YML" "$(job publish-release)"
check "a published file is never replaced" "$(grep -n 'clobber\|overwrite\|action-gh-release' "$RELEASE_YML")" \
    bash -c '! grep -q "clobber\|overwrite_files: true\|action-gh-release\|gh release upload" "$0"' "$RELEASE_YML"
check "the downloaded changelog tool is checked, and not unpacked over the checkout" "$(grep -n 'chglog.*tar\|tar .*chglog\|sha256sum' "$RELEASE_YML")" \
    bash -c 'grep -q "03cbeedbd1317289295e75016fa0acd26baeb2fc7810ed287361dd9bd8bc33a8" "$0" && grep -qE "tar -xzf .*-C " "$0"' "$RELEASE_YML"
check "the changelog template uses fields git-chglog has" "$(grep -n References "$PROJECT_ROOT/scripts/chglog-template.tpl")" \
    bash -c '! grep -q "\.References" "$0"' "$PROJECT_ROOT/scripts/chglog-template.tpl"
check "the workflow stops without notes before it runs the tests" "$(grep -n 'release-notes.sh' "$RELEASE_YML")" \
    bash -c 'grep -qxE " *run: \./scripts/release-notes\.sh \"\\\$RELEASE_VERSION\"" <<< "${0%%run_tests.sh*}"' "$(job run-tests)"
loose=$(grep -E '^ *(- )?uses:' "$RELEASE_YML" | grep -vE '@[0-9a-f]{40}( |$)')
check "outside actions are pinned by commit" "$loose" test -z "$loose"
check "the local release test builds with build-archive.sh too" "" \
    bash -c 'grep -q "build-archive.sh" "$0" && ! grep -q "tar -c" "$0"' "$PROJECT_ROOT/scripts/test-release-workflow.sh"

echo "The release notes"
N="$WORK/notes"
mkdir -p "$N/scripts" "$N/docs/releases"
cp "$PROJECT_ROOT/scripts/release-notes.sh" "$N/scripts/" 2> /dev/null
printf '# Changelog\n\n## [Unreleased]\n\n## [1.2.3] - 2026-01-02\n\n- a\n' > "$N/CHANGELOG.md"
printf 'The summary.\n' > "$N/docs/releases/v1.2.3.md"
printf 'No heading yet.\n' > "$N/docs/releases/v1.2.4.md"
printf ' \n\n' > "$N/docs/releases/v1.2.5.md"
# notes <version>: output and errors, then the exit code
notes() {
    "$N/scripts/release-notes.sh" "$1" 2>&1
    echo "rc=$?"
}
out=$(notes 1.2.3)
check "a release has its summary and a link to its own changelog" "$out" \
    bash -c '[[ $0 == "The summary."* && $0 == *"/blob/v1.2.3/CHANGELOG.md"* && $0 == *rc=0 ]]' "$out"
out=$(notes 1.2.4-rc.1)
check "a prerelease uses the notes of its release, without a changelog heading" "$out" \
    bash -c '[[ $0 == "No heading yet."* && $0 == *"/blob/v1.2.4-rc.1/CHANGELOG.md"* && $0 == *rc=0 ]]' "$out"
out=$(notes 1.2.4)
check "a release without its changelog heading is refused" "$out" bash -c '[[ $0 == *"CHANGELOG.md"*rc=1 && $0 != *"No heading yet"* ]]' "$out"
printf '\n## [1.2.4]\n' >> "$N/CHANGELOG.md"
out=$(notes 1.2.4)
check "a heading without a date is refused" "$out" bash -c '[[ $0 == *"CHANGELOG.md"*rc=1 ]]' "$out"
for v in 1.2.5 1.2.6 1.2.6-rc.1; do
    out=$(notes "$v")
    check "$v: empty or missing notes are refused, and the file is named" "$out" \
        bash -c '[[ $0 == *"docs/releases/v${1%%-*}.md"*rc=1 ]]' "$out" "$v"
done
for v in "" 1.2 v1.2.3 1x2x3 ../1.2.3; do
    out=$(notes "$v")
    check "notes for version '$v' are refused" "$out" bash -c '[[ $0 == *"invalid version"*rc=1 ]]' "$out"
done
sed -i 's/1\.2\.3\]/1x2.3]/' "$N/CHANGELOG.md"
out=$(notes 1.2.3)
check "the version in the changelog heading is not a pattern" "$out" bash -c '[[ $0 == *rc=1 ]]' "$out"
cp "$PROJECT_ROOT/scripts/create-release.sh" "$N/scripts/"
out=$("$N/scripts/create-release.sh" 1.2.6 2>&1)
rc=$?
check "create-release.sh stops when there are no notes" "rc=$rc $out" \
    bash -c '[[ $0 != 0 && ${1##*$'"'\\n'"'} == *"no release notes"* ]]' "$rc" "$out"

# The workflow's own step, run here
step=$(awk '
    in_run && /[^ ]/ { match($0, /^ */); if (RLENGTH <= indent) exit }
    in_run { print; next }
    /- name: Prepare release notes/ { found = 1 }
    found && /^ *run: \|/ { match($0, /^ */); indent = RLENGTH; in_run = 1 }
' "$RELEASE_YML")
mkdir "$N/release"
echo "a commit message" > "$N/RELEASE_CHANGELOG.md"
# prepare <version>: runs the step, prints what it wrote
prepare() {
    : > "$N/release/release-notes.md"
    echo "the-sum  file" > "$N/release/protonvpn-manager-$1.tar.gz.sha256"
    (cd "$N" && RELEASE_VERSION=$1 PRERELEASE=false bash -e -c "$step") > /dev/null 2>&1 || return 1
    cat "$N/release/release-notes.md"
}
out=$(prepare 1.2.4-rc.1)
check "the published notes have the summary, the installation and the checksum, and no commit messages" "$out" \
    bash -c '[[ $0 == *"No heading yet."* && $0 == *"./install.sh"* && $0 == *the-sum* && $0 != *"commit message"* ]]' "$out"
prepare 1.2.6 > /dev/null
rc=$?
check "the step that writes them fails without a summary" "rc=$rc" test "$rc" -ne 0

echo ""
echo "Results: $((TESTS_RUN - TESTS_FAILED))/$TESTS_RUN passed"
if [[ $TESTS_FAILED -gt 0 ]]; then
    printf '  ✗ %s\n' "${FAILED_TESTS[@]}"
    exit 1
fi
exit 0
