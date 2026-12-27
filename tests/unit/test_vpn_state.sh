#!/bin/bash
# ABOUTME: Tests for vpn state (src/vpn-state, #186): the catalogue, the scan, problems, clean and its safety rules
# ABOUTME: Each case builds a fresh tree in its own temp folder (only the exit trap deletes); never root (except unshare -r)
# shellcheck disable=SC2016  # snippets are expanded by the inner bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_DIR="$PROJECT_ROOT/src"
LIB="$SRC_DIR/vpn-state"

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
declare -a FAILED_TESTS=()

T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_BLUE='\033[1;34m'
T_NC='\033[0m'

# check <name> <detail> <command...>: passes when the command succeeds
check() {
    local name=$1 detail=$2
    shift 2
    TESTS_RUN=$((TESTS_RUN + 1))
    if "$@"; then
        TESTS_PASSED=$((TESTS_PASSED + 1))
        echo -e "  ${T_GREEN}✓${T_NC} $name"
    else
        TESTS_FAILED=$((TESTS_FAILED + 1))
        FAILED_TESTS+=("$name")
        echo -e "  ${T_RED}✗${T_NC} $name"
        [[ -n $detail ]] && echo -e "    $detail"
    fi
    return 0
}

skip() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_PASSED=$((TESTS_PASSED + 1))
    echo -e "  ${T_GREEN}✓${T_NC} $1 (skipped: $2)"
}

finish() {
    echo ""
    echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
    if [[ $TESTS_FAILED -gt 0 ]]; then
        for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
        exit 1
    fi
    exit 0
}

if [[ ! -f $LIB ]]; then
    check "the library exists at src/vpn-state" "" false
    finish
fi

WORK=$(mktemp -d)
HOLDER_PID=""
LIVE_PID=""
trap '[[ -n $HOLDER_PID ]] && kill "$HOLDER_PID" 2> /dev/null; [[ -n $LIVE_PID ]] && kill "$LIVE_PID" 2> /dev/null; rm -rf "$WORK"' EXIT
NOW=1800000000 # the clock the library sees (STATE_NOW)
TREE_N=0

# fresh: a new, empty tree in its own folder under WORK; sets the paths and
# the environment every snippet runs in (nothing of the real user's)
fresh() {
    TREE_N=$((TREE_N + 1))
    T="$WORK/t$TREE_N"
    H="$T/home"
    K="$H/.config/vpn"
    S="$H/.local/state/vpn"
    C="$H/.cache/vpn"
    RT="$T/run-user"
    R="$RT/vpn"
    SYS="$T/sysrun"
    case $H in "$WORK"/*) ;; *)
        echo "refusing: the test home isn't under its work directory" >&2
        exit 1
        ;;
    esac
    mkdir -p "$K/locations" "$S" "$C" "$R" "$SYS/protonvpn-manager-watch"
    chmod 700 "$K" "$K/locations" "$S" "$C" "$R" "$RT"
    ENVV=(env -i PATH=/usr/bin:/bin HOME="$H" XDG_STATE_HOME="$H/.local/state"
        XDG_CACHE_HOME="$H/.cache" XDG_RUNTIME_DIR="$RT" VPN_CONFIG_DIR="$K"
        VPN_STATE_TEST=1 VPN_STATE_SYSTEM_ROOT="$SYS" STATE_NOW="$NOW" LIB="$LIB" LANG=C)
}

# s <snippet>: runs it with the library sourced, under set -uo pipefail
# (test 12 adds -e itself); prints its output and stderr, keeps its status
s() {
    local code=$1
    shift
    "${ENVV[@]}" "$BASH" -c '
        set -uo pipefail
        # shellcheck disable=SC1090
        source "$LIB"
        '"$code" _ "$@" 2>&1
}

# age <seconds> <path>...: sets the mtime to NOW - seconds
age() {
    local secs=$1
    shift
    touch -h -d "@$((NOW - secs))" -- "$@"
}

# A fresh tree with every current file, aged 2 h, modes as the tool makes them
tree() {
    fresh
    printf 'client\nremote 192.0.2.1 1194\n' > "$K/locations/se-1.ovpn"
    printf 'KEY=1\n' > "$K/config"
    printf 'u\np\n' > "$K/vpn-credentials.txt"
    printf '%s\n' "$K/locations/se-1.ovpn" > "$S/last_profile"
    sha256sum "$K/locations/se-1.ovpn" | cut -d' ' -f1 > "$S/last_profile.sha256"
    printf 'status=enabled\n' > "$S/kill_switch.state"
    printf 'mode=direct\n' > "$S/tailscale-dns-paused"
    printf 'se-2\n' > "$S/quarantine"
    printf '1766000000\tse-1\t87.5\t12.3\t41\n' > "$S/throughput.tsv"
    local f
    for f in vpn_connect.log vpn_manager.log vpn_errors.log reconnect.log sleep-hook.log; do
        echo "[log] line" > "$S/$f"
    done
    printf '# VPN Profile Cache\n# CACHE_MTIME=1\n# CACHE_DIR=%s\n' "$K/locations" > "$S/vpn_profiles.cache"
    echo "se-1 12" > "$S/vpn_performance.cache"
    echo 198.51.100.7 > "$C/external_ip.cache"
    for f in "$S/vpn_profiles.cache.lock" "$S/vpn_performance.cache.lock" "$S/throughput.tsv.lock" \
        "$S/quarantine.lock" "$R/vpn_manager.lock" "$R/vpn_connect.lock" "$R/vpn_speedtest.lock"; do
        : > "$f"
    done
    echo "connected" > "$SYS/protonvpn-manager-watch/state"
    find "$K" "$S" "$C" "$R" -type f -exec chmod 600 {} +
    age 7200 "$K"/* "$K/locations/se-1.ovpn" "$S"/* "$C"/* "$R"/*
}

# Older versions' files, as found on Doctor Hubert's machine
add_old() {
    echo old > "$S/openvpn.log"
    echo 1 > "$S/reconnect.attempts"
    : > "$S/reconnect.lock"
    local d
    for d in credentials sessions locks migration-backup; do
        mkdir -p "$C/$d"
        echo secret > "$C/$d/file"
    done
    echo 1 > "$C/totp-used-codes"
    echo 1 > "$C/rate-limit-state"
    echo 1 > "$C/rate-limit.log"
    chmod 644 "$S/openvpn.log" "$C/rate-limit.log"
    age 86400 "$S/openvpn.log" "$S/reconnect.attempts" "$S/reconnect.lock" "$C"/*
}

# snap: the whole tree, for before/after comparisons
snap() {
    find "$H" "$RT" -printf '%p %y %m %s %T@\n' | sort
}

# classify <key> <name>: "group remover" of an entry, as the scan records it
classify() {
    s 'state_scan; for i in "${!ST_NAME[@]}"; do
        [[ ${ST_KEY[i]} == "$1" && ${ST_NAME[i]} == "$2" ]] && echo "${ST_GROUP[i]} ${ST_REMOVER[i]}"
    done; true' "$1" "$2" | tail -1
}

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}vpn state Test Suite${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

# --- 1. Classification -------------------------------------------------------
tree
add_old
wanted=(
    "K config=settings never" "K vpn-credentials.txt=settings never" "K locations=settings never"
    "S last_profile=connection never" "S last_profile.sha256=connection never"
    "S kill_switch.state=connection never" "S tailscale-dns-paused=connection never"
    "S quarantine=history never" "S throughput.tsv=history never"
    "S vpn_connect.log=logs all" "S reconnect.log=logs all" "S sleep-hook.log=logs all"
    "S vpn_profiles.cache=caches clean" "S vpn_performance.cache=caches clean" "C external_ip.cache=caches clean"
    "S quarantine.lock=locks never" "S throughput.tsv.lock=locks never" "R vpn_speedtest.lock=locks never"
    "S openvpn.log=old all" "S reconnect.lock=old all" "S reconnect.attempts=old all"
    "C credentials=old all" "C migration-backup=old all" "C rate-limit.log=old all"
)
bad=""
for w in "${wanted[@]}"; do
    kn=${w%%=*}
    got=$(classify "${kn%% *}" "${kn#* }")
    [[ $got == "${w#*=}" ]] || bad+=" [$kn: $got]"
done
check "every catalogue name lands in its group" "$bad" test -z "$bad"

# Temp leftovers: the base, the suffix, mode, owner and age
tree
for n in kill_switch.state.AbC123XyZ0 vpn_profiles.cache.8PRRkrVoYU vpn_manager.log.Xy9ab1 quarantine.backup \
    kill_switch.state.bak123 foo.AbC123 vpn_manager.log.Ab1cD vpn_manager.log.Ab1cDeF \
    vpn_manager.log.Ab1cD2345 vpn_manager.log.Ab1cD234567; do
    echo x > "$S/$n"
    chmod 600 "$S/$n"
    age 700 "$S/$n"
done
got=""
for n in kill_switch.state.AbC123XyZ0 vpn_profiles.cache.8PRRkrVoYU vpn_manager.log.Xy9ab1; do
    got+="$(classify S "$n")|"
done
check "an old mktemp-like file of a known base is a leftover (clean)" "$got" \
    test "$got" == "leftovers clean|leftovers clean|leftovers clean|"
got=""
for n in quarantine.backup kill_switch.state.bak123 foo.AbC123 vpn_manager.log.Ab1cD \
    vpn_manager.log.Ab1cDeF vpn_manager.log.Ab1cD2345 vpn_manager.log.Ab1cD234567; do
    got+="$(classify S "$n")|"
done
check "backups, unknown bases and wrong suffix lengths are unknown, never removed" "$got" \
    test "$got" == "unknown never|unknown never|unknown never|unknown never|unknown never|unknown never|unknown never|"
age 300 "$S/kill_switch.state.AbC123XyZ0"
got=$(classify S kill_switch.state.AbC123XyZ0)
check "a leftover younger than 600 s is being written (never)" "$got" test "$got" == "leftovers never"
age 700 "$S/kill_switch.state.AbC123XyZ0"
chmod 644 "$S/kill_switch.state.AbC123XyZ0"
got=$(classify S kill_switch.state.AbC123XyZ0)
check "a leftover-shaped file at mode 644 is unknown" "$got" test "$got" == "unknown never"
got=$(classify S last_profile.sha256)
check "last_profile.sha256 is connection state, not a leftover" "$got" test "$got" == "connection never"

# Unusual names
tree
for n in "with space" $'new\nline' 'star*' 'br[ack' '-dash'; do
    echo x > "$S/$n"
    age 7200 "$S/$n"
done
out=$(s 'state_scan; for i in "${!ST_NAME[@]}"; do [[ ${ST_KEY[i]} == S ]] && printf "%q=%s/%s\n" "${ST_NAME[i]}" "${ST_GROUP[i]}" "${ST_REMOVER[i]}"; done; true')
bad=""
for n in "with space" $'new\nline' 'star*' 'br[ack' '-dash'; do
    grep -qxF -e "$(printf '%q' "$n")=unknown/never" <<< "$out" || bad+=" [$n]"
done
check "names with a space, newline, glob or leading dash are unknown, never removed" "$out" test -z "$bad"
check "unusual names don't disturb other rows" "$out" grep -qx 'vpn_connect.log=logs/all' <<< "$out"
s 'state_clean --all --yes' > /dev/null
bad=""
for n in "with space" $'new\nline' 'star*' 'br[ack' '-dash'; do
    [[ -f $S/$n ]] || bad+=" [$n]"
done
check "clean --all leaves the unusual names alone" "$bad" test -z "$bad"

# Runtime leftovers
tree
sleep 300 &
live=$!
LIVE_PID=$live
(exit 0) &
dead=$!
wait "$dead"
for p in "$live" "$dead"; do
    : > "$R/temp-registry-$p"
    : > "$R/temp-registry-$p.lock"
done
: > "$R/temp-registry-$dead.AbC123"
echo x > "$R/measure.AbC123"
mkdir "$R/speedtest.XyZ789" "$R/measure.DeF456"
echo y > "$R/speedtest.XyZ789/last_profile"
echo z > "$R/speedtest.QrS012"
chmod 600 "$R/measure.AbC123" "$R/speedtest.XyZ789/last_profile" "$R/speedtest.QrS012"
age 700 "$R"/*
got="$(classify R "temp-registry-$live")|$(classify R "temp-registry-$dead")|$(classify R "temp-registry-$dead.lock")|$(classify R "temp-registry-$dead.AbC123")"
check "a dead pid's registry and lock are leftovers; a live one and its temp files stay" "$got" \
    test "$got" == "unknown never|leftovers clean|leftovers clean|unknown never"
kill "$live" 2> /dev/null
LIVE_PID=""
got="$(classify R measure.AbC123)|$(classify R speedtest.XyZ789)|$(classify R measure.DeF456)|$(classify R speedtest.QrS012)"
check "speedtest leftovers of the right type are leftovers; the wrong type is unknown" "$got" \
    test "$got" == "leftovers clean|leftovers clean|unknown never|unknown never"

tree
(exit 0) &
dead=$!
wait "$dead"
: > "$R/temp-registry-$dead"
: > "$R/temp-registry-$dead.lock"
mkdir "$R/speedtest.Emp7ty" "$R/speedtest.DoT1fs"
: > "$R/speedtest.DoT1fs/.hidden"
chmod 600 "$R/speedtest.DoT1fs/.hidden"
age 700 "$R"/*
out=$(s 'state_clean; echo rc=$?')
check "clean removes a dead registry and empty or dotfile-only speedtest leftovers" "$out" \
    bash -c '[[ ! -e $1 && ! -e $2 && ! -e $3 && ! -e $4 && $0 == *rc=0 ]]' "$out" \
    "$R/temp-registry-$dead" "$R/temp-registry-$dead.lock" "$R/speedtest.Emp7ty" "$R/speedtest.DoT1fs"
tree
mkdir "$S/vpn_connect.log.d" "$C/external_ip.cache.d"
mv "$S/vpn_connect.log" "$T/aside-log"
mkdir "$S/vpn_connect.log"
echo keep > "$S/vpn_connect.log/inside"
age 7200 "$S/vpn_connect.log"
out=$(s 'state_list; state_clean --all --yes; echo rc=$?')
check "a directory where the tool keeps a file is a problem and never removed" "$out" \
    bash -c '[[ -f $1/inside && $0 == *"not a regular file"* ]]' "$out" "$S/vpn_connect.log"
tree
echo stray > "$K/notes.txt"
cp "$K/vpn-credentials.txt" "$K/vpn-credentials.txt.backup"
got="$(classify K notes.txt)|$(classify K vpn-credentials.txt.backup)"
check "anything else in the config directory is unknown, never removed" "$got" test "$got" == "unknown never|unknown never"

# --- 2. Table and guard ------------------------------------------------------
out=$(s 'state_table_check && echo ok')
check "the catalogue is well formed (4 fields, known groups and removers, no duplicate)" "$out" test "$out" == ok
out=$(s 'for k in "${!_STATE_CAT_GROUP[@]}"; do case ${_STATE_CAT_GROUP[$k]} in settings|connection|history|locks) [[ ${_STATE_CAT_REMOVER[$k]} == never ]] || echo "$k";; esac; done')
check "settings, connection state, history and locks are never removable in the table" "$out" test -z "$out"
tree
out=$(s '_STATE_TABLE+=$'"'"'\nS|last_profile|connection|all'"'"'; _state_load_table
    state_clean --all --yes > /dev/null || true; [[ -f $XDG_STATE_HOME/vpn/last_profile ]] && echo kept')
check "a wrong table row can't make connection state removable (the group guard)" "$out" grep -q kept <<< "$out"

# Every name the writers put in the user's directories (literal paths under
# their state, cache and lock directory variables), plus the names built
# from variables (the locks beside the caches and histories)
writers=()
for f in "$PROJECT_ROOT"/src/* "$PROJECT_ROOT"/etc/*/*/*; do
    [[ $f == */src/vpn-state ]] || writers+=("$f")
done
written=$(grep -ohE '(\$LOG_DIR|\$STATE_DIR|\$state_dir|\$CACHE_DIR|\$LOCK_DIR|\$VPN_LOG_DIR|\$\{XDG_STATE_HOME:-\$HOME/\.local/state\}/vpn|\$\{XDG_CACHE_HOME:-\$HOME/\.cache\}/vpn)/[A-Za-z0-9_.-]+' \
    "${writers[@]}" | sed 's|.*/||' | sort -u)
written+=$'\n'$(cd "$PROJECT_ROOT" && grep -ohE '\$RUN_DIR/[A-Za-z0-9_.-]+\.lock' src/vpn-speedtest | sed 's|.*/||')
written+=$'\nvpn_profiles.cache.lock\nvpn_performance.cache.lock\nthroughput.tsv.lock\nquarantine.lock'
missing=""
while IFS= read -r n; do
    [[ -n $n ]] || continue
    grep -qF -- "|$n|" "$LIB" || missing+=" [$n]"
done <<< "$written"
check "the table names every file the writers use ($(wc -l <<< "$written") names, from src/ and etc/)" \
    "not in the table:$missing" test -z "$missing"

# --- 3. clean and clean --all ------------------------------------------------
tree
add_old
echo x > "$S/kill_switch.state.AbC123XyZ0"
echo x > "$S/kill_switch.state.DeF456UvW1"
echo unknown > "$S/mine.txt"
echo unknown > "$C/mine.txt"
echo stray > "$K/notes.txt"
mkdir -p "$T/outside"
echo precious > "$T/outside/keep"
ln -s "$T/outside" "$C/locks/link"
chmod 600 "$S/kill_switch.state.AbC123XyZ0" "$S/kill_switch.state.DeF456UvW1"
age 700 "$S/kill_switch.state.AbC123XyZ0" "$S/mine.txt" "$C/mine.txt"
age 300 "$S/kill_switch.state.DeF456UvW1"
out=$(s 'state_clean > /dev/null; echo rc=$?')
ok=1
[[ -e $S/vpn_profiles.cache || -e $S/vpn_performance.cache || -e $C/external_ip.cache ]] && ok=0
[[ -e $S/kill_switch.state.AbC123XyZ0 ]] && ok=0
[[ -f $S/vpn_connect.log && -f $S/openvpn.log && -d $C/credentials && -f $S/kill_switch.state.DeF456UvW1 ]] || ok=0
check "clean removes the caches and old leftovers only" "$out" test "$ok$out" == "1rc=0"

out=$(s 'state_clean --all --yes > /dev/null; echo rc=$?')
ok=1
for f in "$S/last_profile" "$S/last_profile.sha256" "$S/kill_switch.state" "$S/tailscale-dns-paused" \
    "$S/quarantine" "$S/throughput.tsv" "$K/config" "$K/vpn-credentials.txt" "$K/locations/se-1.ovpn" \
    "$S/vpn_profiles.cache.lock" "$S/vpn_performance.cache.lock" "$S/throughput.tsv.lock" "$S/quarantine.lock" \
    "$R/vpn_manager.lock" "$R/vpn_connect.lock" "$R/vpn_speedtest.lock" "$S/mine.txt" "$C/mine.txt" \
    "$K/notes.txt" "$S/kill_switch.state.DeF456UvW1"; do
    [[ -e $f ]] || {
        ok=0
        echo "    gone: $f"
    }
done
check "clean --all keeps settings, connection state, history, locks, unknown files and young leftovers" "" test $ok -eq 1
ok=1
for f in "$S/vpn_connect.log" "$S/vpn_manager.log" "$S/vpn_errors.log" "$S/reconnect.log" "$S/sleep-hook.log" \
    "$S/openvpn.log" "$S/reconnect.attempts" "$S/reconnect.lock" "$C/credentials" "$C/sessions" "$C/locks" \
    "$C/migration-backup" "$C/totp-used-codes" "$C/rate-limit-state" "$C/rate-limit.log"; do
    [[ -e $f ]] && {
        ok=0
        echo "    kept: $f"
    }
done
check "clean --all removes the logs and the older versions' files" "$out" test "$ok$out" == "1rc=0"
check "a symlink inside an old directory is unlinked; its target is untouched" "" \
    test "$(cat "$T/outside/keep" 2> /dev/null)" == precious

# --- 4. Refusals and the CLI -------------------------------------------------
tree
add_old
before=$(snap)
# The question is vpn_ask_yes_no's, from vpn-colors, which vpn sources first
# (it sets -e); 0: no screen reader detection
COLORS='VPN_ACCESSIBLE_MODE=0; source "${LIB%/*}/vpn-colors"; set +e;'
out=$(s "$COLORS"' state_clean --all < /dev/null; echo rc=$?')
check "clean --all without --yes and without a terminal removes nothing and returns 1" "$out" \
    bash -c '[[ $0 == *"use --yes"* && $0 == *rc=1 && $1 == "$2" ]]' "$out" "$before" "$(snap)"
out=$(s 'state_main clean --yes --dry-run > /dev/null; echo rc=$?')
check "--yes --dry-run removes nothing and returns 0" "$out" bash -c '[[ $0 == rc=0 && $1 == "$2" ]]' "$out" "$before" "$(snap)"
out=$(s 'state_main bogus; echo rc=$?')
check "an unknown subcommand returns 2 with the usage" "$out" bash -c '[[ $0 == *rc=2 && $0 == *Usage* ]]' "$out"
out=$(s 'state_main clean --force; echo rc=$?')
check "an unknown option returns 2" "$out" bash -c '[[ $0 == *rc=2 ]]' "$out"
if command -v script > /dev/null; then
    asked=""
    for answer in n ""; do
        asked+=$({
            printf '%s\n' "$answer"
            sleep 1
        } | "${ENVV[@]}" script -qec "$BASH -c '$COLORS source \"\$LIB\"; state_main clean --all'" /dev/null 2>&1)
    done
    check "answering n or nothing at the prompt removes nothing" "$asked" \
        bash -c '[[ $(grep -c "Remove these" <<< "$0") -eq 2 && $1 == "$2" ]]' "$asked" "$before" "$(snap)"
    asked=$({
        printf 'y\n'
        sleep 1
    } | "${ENVV[@]}" script -qec "$BASH -c '$COLORS source \"\$LIB\"; state_main clean --all'" /dev/null 2>&1)
    check "answering y at the prompt removes the plan" "$asked" \
        bash -c '[[ $0 == *"Remove these"* && ! -e $1 ]]' "$asked" "$S/openvpn.log"
else
    skip "the prompt" "no script(1)"
fi
if unshare -r true 2> /dev/null; then
    tree
    add_old
    before=$(snap)
    out=$(unshare -r "${ENVV[@]}" "$BASH" -c 'source "$LIB"; state_main clean --all --yes 2> /dev/null; echo rc=$?')
    check "as root, vpn state refuses before any scan and prints nothing" "$out" \
        bash -c '[[ $0 == rc=1 && $1 == "$2" ]]' "$out" "$before" "$(snap)"
    out=$(unshare -r "${ENVV[@]}" "$BASH" -c 'source "$LIB"; state_main list 2>&1; echo rc=$?')
    check "as root, list refuses too, saying why" "$out" bash -c '[[ $0 == *"not as root"* && $0 == *rc=1 ]]' "$out"
else
    skip "the root refusal" "no user namespace"
fi

# --- 5. Places ---------------------------------------------------------------
tree
mv "$S" "$T/real-state"
ln -s "$T/real-state" "$S"
out=$(s 'state_list; echo rc=$?')
s 'state_clean --all --yes' > /dev/null
check "a symlinked state directory is a problem, and clean leaves it alone" "$out" \
    bash -c '[[ $0 == *"a symlink or not a directory"* && $0 == *rc=1 && -f $1/vpn_connect.log && -f $1/vpn_profiles.cache ]]' "$out" "$T/real-state"
tree
out=$(env -i PATH=/usr/bin:/bin HOME="$H" XDG_STATE_HOME=relative/state LIB="$LIB" "$BASH" -c 'source "$LIB"; cd "$1"; state_main list; echo rc=$?' _ "$T" 2>&1)
check "a relative XDG directory is a problem, never used" "$out" bash -c '[[ $0 == *"not an absolute path"* && $0 == *rc=1 ]]' "$out"
tree
chmod 755 "$S"
out=$(s 'state_clean --yes; echo rc=$?')
check "a state directory at 755 is skipped by clean, naming chmod 700" "$out" \
    bash -c '[[ $0 == *"chmod 700"* && -f $1/vpn_profiles.cache ]]' "$out" "$S"
out=$(env -i PATH=/usr/bin:/bin HOME="$H" LIB="$LIB" "$BASH" -c 'source "$LIB"; state_main locations' | grep '^runtime')
check "XDG_RUNTIME_DIR unset means /run/user/<uid>/vpn" "$out" test "$out" == "$(printf 'runtime\t/run/user/%s/vpn' "$UID")"

# --- 6. The removal-time re-check --------------------------------------------
tree
add_old
echo precious > "$T/victim"
mkdir -p "$T/victim-dir" "$T/aside"
echo precious > "$T/victim-dir/f"
out=$(s '_state_before_remove() {
        _state_before_remove() { return 0; }
        local c=$XDG_CACHE_HOME/vpn a="'"$T/aside"'"
        mv "$c/external_ip.cache" "$a/"; ln -s "'"$T/victim"'" "$c/external_ip.cache"
        mv "$c/sessions" "$a/"; ln -s "'"$T/victim-dir"'" "$c/sessions"
        mv "$c/totp-used-codes" "$a/"; mkdir "$c/totp-used-codes"
    }
    state_clean --all --yes; echo rc=$?')
check "a cache swapped for a symlink after the plan is refused; link and target untouched" "$out" \
    bash -c '[[ -L $1 && $(cat "$2") == precious && $0 == *rc=1 ]]' "$out" "$C/external_ip.cache" "$T/victim"
check "an old directory swapped for a symlink is refused; the target's files untouched" "" \
    bash -c '[[ -L $0 && $(cat "$1") == precious ]]' "$C/sessions" "$T/victim-dir/f"
check "a file swapped for a directory is refused" "" test -d "$C/totp-used-codes"
check "the other entries are still removed" "" bash -c '[[ ! -e $0 && ! -e $1 ]]' "$S/vpn_profiles.cache" "$C/credentials"
tree
out=$(s '_state_before_remove() {
        _state_before_remove() { return 0; }
        mv "$XDG_STATE_HOME/vpn" "'"$T/state-moved"'"; ln -s "'"$T/state-moved"'" "$XDG_STATE_HOME/vpn"
    }
    state_clean --yes; echo rc=$?')
check "a state directory swapped for a symlink after the plan: nothing in it is removed" "$out" \
    bash -c '[[ -f $0/vpn_profiles.cache && $1 == *rc=1 ]]' "$T/state-moved" "$out"
tree
mkdir -p "$T/aside"
out=$(s 'GONE=1; _state_before_stat() { if [[ $1 == S && -n $GONE ]]; then mv "$XDG_STATE_HOME/vpn/vpn_connect.log" "'"$T/aside"'/"; GONE=; fi; return 0; }
    state_scan; for i in "${!ST_NAME[@]}"; do [[ ${ST_KEY[i]} == S ]] && echo "${ST_NAME[i]}=${ST_GROUP[i]}=${ST_SIZE[i]}"; done; true')
check "an entry gone between the glob and stat: rescanned, no record misaligned" "$out" \
    bash -c '[[ $0 != *vpn_connect.log* && $0 == *"vpn_manager.log=logs=11"* && $0 == *"last_profile=connection"* ]]' "$out"

# --- 7. The speedtest lock ---------------------------------------------------
tree
echo x > "$R/measure.AbC123"
mkdir "$R/speedtest.XyZ789"
echo y > "$R/speedtest.XyZ789/last_profile"
chmod 600 "$R/measure.AbC123" "$R/speedtest.XyZ789/last_profile"
age 700 "$R/measure.AbC123" "$R/speedtest.XyZ789"
(
    exec 9>> "$R/vpn_speedtest.lock"
    flock 9
    touch "$T/held"
    exec sleep 30
) &
HOLDER_PID=$!
for _ in $(seq 50); do
    [[ -f $T/held ]] && break
    sleep 0.1
done
out=$(s 'state_clean; echo rc=$?')
check "while a speedtest holds its lock, its leftovers stay, with the reason; the rest goes" "$out" \
    bash -c '[[ -e $1 && -d $2 && $0 == *"speedtest is running"* && $0 == *rc=0 && ! -e $3 ]]' \
    "$out" "$R/measure.AbC123" "$R/speedtest.XyZ789" "$S/vpn_profiles.cache"
kill "$HOLDER_PID" 2> /dev/null
wait "$HOLDER_PID" 2> /dev/null
HOLDER_PID=""
out=$(s 'state_clean; echo rc=$?')
check "without a holder they go" "$out" bash -c '[[ ! -e $0 && ! -e $1 ]]' "$R/measure.AbC123" "$R/speedtest.XyZ789"
check "the lock is free right after clean" "" flock -n "$R/vpn_speedtest.lock" true
tree
mkdir -p "$T/fshim"
printf '#!/bin/sh\necho flock >> "%s/flock-calls"\nexec /usr/bin/flock "$@"\n' "$T" > "$T/fshim/flock"
chmod +x "$T/fshim/flock"
"${ENVV[@]}" PATH="$T/fshim:/usr/bin:/bin" "$BASH" -c 'source "$LIB"; state_clean' > /dev/null 2>&1
check "with no speedtest leftover planned, the lock isn't taken" "" test ! -e "$T/flock-calls"
echo x > "$R/measure.AbC123"
chmod 600 "$R/measure.AbC123"
age 700 "$R/measure.AbC123"
"${ENVV[@]}" PATH="$T/fshim:/usr/bin:/bin" "$BASH" -c 'source "$LIB"; state_clean' > /dev/null 2>&1
check "with one planned, it is (the shim sees the flock)" "" test -s "$T/flock-calls"

# --- 8. --dry-run and list change nothing ------------------------------------
tree
add_old
before=$(snap)
s 'state_clean --dry-run; state_clean --all --dry-run; state_list' > /dev/null
check "--dry-run (with and without --all) and list change nothing" "" test "$before" == "$(snap)"

# --- 9. Problems and exit status ---------------------------------------------
tree
add_old
out=$(s 'state_list > /dev/null; echo rc=$?')
check "older versions' files at 644 are no problem (list returns 0)" "$out" test "$out" == rc=0
chmod 644 "$S/vpn_profiles.cache"
out=$(s 'state_list; echo rc=$?')
check "a cache at 644 is a problem naming chmod 600 (list returns 1)" "$out" \
    bash -c '[[ $0 == *"chmod 600"* && $0 == *rc=1 ]]' "$out"
tree
chmod 755 "$S"
out=$(s 'state_list; echo rc=$?')
check "the state directory at 755 names chmod 700" "$out" bash -c '[[ $0 == *"chmod 700"* && $0 == *rc=1 ]]' "$out"
tree
mv "$S/vpn_performance.cache" "$T/perf"
ln -s "$T/perf" "$S/vpn_performance.cache"
out=$(s 'state_list; echo rc=$?')
check "a symlinked cache is a type problem" "$out" bash -c '[[ $0 == *symlink* && $0 == *rc=1 ]]' "$out"

# lp <path>: the current tree's last_profile names <path>, and the hash
# matches it, so only the problem under test can show
lp() {
    printf '%s\n' "$1" > "$S/last_profile"
    if [[ -f $1 && -s $1 ]]; then
        sha256sum "$1" | cut -d' ' -f1 > "$S/last_profile.sha256"
    fi
}
tree
lp "$K/locations/gone.ovpn"
out=$(s 'state_list; echo rc=$?')
check "last_profile naming a missing profile is a problem naming vpn connect" "$out" \
    bash -c '[[ $0 == *"names a profile that isn'"'"'t there"* && $0 == *"vpn connect"* && $0 == *rc=1 ]]' "$out"
tree
mkfifo "$K/locations/fifo.ovpn"
lp "$K/locations/fifo.ovpn"
out=$(timeout 20 "${ENVV[@]}" "$BASH" -c 'source "$LIB"; state_list; echo rc=$?' 2>&1)
check "last_profile naming a FIFO is a problem, and nothing blocks" "$out" \
    bash -c '[[ $0 == *"names a profile that isn'"'"'t there"* && $0 == *rc=1 ]]' "$out"
tree
echo client > "$T/outside.ovpn"
lp "$T/outside.ovpn"
out=$(s 'state_list; echo rc=$?')
check "last_profile outside the locations directory is a problem" "$out" \
    bash -c '[[ $0 == *"outside the locations directory"* && $0 == *rc=1 ]]' "$out"
tree
lp "$K/locations/../locations/se-1.ovpn"
out=$(s 'state_list; echo rc=$?')
check "last_profile with a .. component is a problem" "$out" bash -c '[[ $0 == *"names no usable profile"* && $0 == *rc=1 ]]' "$out"
tree
lp "locations/se-1.ovpn"
out=$(cd "$K" && s 'state_list; echo rc=$?')
check "a relative last_profile is a problem, wherever vpn state runs" "$out" \
    bash -c '[[ $0 == *"names no usable profile"* && $0 == *rc=1 ]]' "$out"
tree
head -c 1100000 /dev/zero > "$K/locations/se-1.ovpn"
lp "$K/locations/se-1.ovpn"
out=$(s 'state_list; echo rc=$?')
check "a profile over 1 MiB isn't hashed: a problem" "$out" bash -c '[[ $0 == *"over 1 MiB"* && $0 == *rc=1 ]]' "$out"
tree
echo nothex > "$S/last_profile.sha256"
out=$(s 'state_list; echo rc=$?')
check "a hash that isn't 64 hex is a problem" "$out" bash -c '[[ $0 == *last_profile.sha256* && $0 == *rc=1 ]]' "$out"
tree
printf '%064d\n' 0 > "$S/last_profile.sha256"
out=$(s 'state_list; echo rc=$?')
check "a hash that doesn't match is a problem" "$out" bash -c '[[ $0 == *rc=1 ]]' "$out"
tree
printf 'SE-2\r\nse-3' > "$S/quarantine"
out=$(s 'state_list; echo rc=$?')
check "CRLF, uppercase and a last line without newline aren't quarantine problems" "$out" test "${out##*$'\n'}" == rc=0
printf 'se-2\nbad name!\nse-3\n../x\n' > "$S/quarantine"
out=$(s 'state_list; echo rc=$?')
check "bad quarantine lines are named by number, their text not shown" "$out" \
    bash -c '[[ $0 == *"2, 4"* && $0 != *"bad name"* && $0 == *rc=1 ]]' "$out"
tree
printf '1766000000\tse-1\t87.5\t12.3\t41\nnot a line\n' > "$S/throughput.tsv"
out=$(s 'state_list; echo rc=$?')
check "a bad throughput line is a problem, named by number" "$out" bash -c '[[ $0 == *"line 2"* && $0 == *rc=1 ]]' "$out"
tree
echo "se-1" > "$S/vpn_profiles.cache"
out=$(s 'state_list; echo rc=$?')
check "a profile cache without its header is a problem naming vpn state clean" "$out" \
    bash -c '[[ $0 == *"vpn state clean"* && $0 == *rc=1 ]]' "$out"
tree
out=$(s 'state_scan; _state_add S fake.log 1 $((STATE_NOW - 7200)) 600 99999 1 f logs all "" "" ""
    _state_owner_check $((${#ST_NAME[@]} - 1)); echo "${ST_PROBLEM[-1]}|${ST_FIX[-1]}"')
check "a file of another user, older than 60 s, is an owner problem naming chown" "$out" \
    bash -c '[[ $0 == *owner* && $0 == *chown* ]]' "$out"
out=$(s 'state_scan; _state_add S fake.log 1 $((STATE_NOW - 10)) 600 99999 1 f logs all "" "" ""
    _state_owner_check $((${#ST_NAME[@]} - 1)); echo "[${ST_PROBLEM[-1]}]"')
check "a young file of another user isn't (a hook may be giving it over)" "$out" test "$out" == "[]"
tree
chmod 644 "$S/vpn_connect.log" "$S/quarantine"
out=$(s 'state_problem_count')
check "state_problem_count counts the problems list shows" "$out" test "$out" == 2
chmod 755 "$K"
chmod 644 "$K/config"
out=$(s 'state_problem_count; state_problem_count --no-config')
check "--no-config leaves out the config directory and its files (vpn doctor checks them)" "$out" \
    test "$out" == $'4\n2'
tree
chmod 750 "$K/locations"
out=$(s 'state_list > /dev/null; echo rc=$?')
check "the locations directory at 750 is no problem (no access for others, as vpn doctor says)" "$out" test "$out" == rc=0
chmod 755 "$K/locations"
out=$(s 'state_list; echo rc=$?')
check "the locations directory open to others names chmod 700" "$out" bash -c '[[ $0 == *"chmod 700"* && $0 == *rc=1 ]]' "$out"

# --- 10. throughput_count_invalid parity -------------------------------------
corpus="$WORK/corpus.tsv"
{
    printf '1766000000\tse-1\t87.5\t12.3\t41\n'
    printf '1766000000\tse-1\t87.5\t\t\n'
    printf '1766000000\tse-1.tcp\t100\t\t7\n'
    printf '1766000000\tse-1\t87.55\t12.3\t41\n'
    printf '0766000000\tse-1\t87.5\t12.3\t41\n'
    printf '1766000000\tse..1\t87.5\t12.3\t41\n'
    printf '1766000000\t-se\t87.5\t12.3\t41\n'
    printf '1766000000\tse-1\t1234567\t12.3\t41\n'
    printf '1766000000\tse-1\t87.5\t12.3\t1234567\n'
    printf '1766000000\tse-1\t87.5\t12.3\n'
    printf '1766000000\tse-1\t87.5\t12.3\t41\textra\n'
    printf '1766000000\ts\xc3\xa9-1\t87.5\t12.3\t41\n'
    printf '1766000000\tse-1\t87.5\t12.3\t41\r\n'
    printf '\r\n'
    printf '1766000000\tse-1\t.5\t12.3\t41\n'
    printf '17660000000000\tse-1\t87.5\t12.3\t41\n'
    printf 'x\n'
    printf '1766000000\t%s\t87.5\t\t\n' "$(printf 'a%.0s' $(seq 121))"
    printf '1766000000\t%s\t87.5\t\t\n' "$(printf 'a%.0s' $(seq 122))"
    printf '1766000000\tse-1\t87.5\t12.3\t41'
} > "$corpus"
out=$(env -i PATH=/usr/bin:/bin LANG=C "$BASH" -c '
    source "$2/vpn-throughput"
    n=0 bad="" i=0
    while IFS= read -r l || [[ -n $l ]]; do
        i=$((i + 1))
        l=${l%$'"'"'\r'"'"'}
        [[ -z $l ]] && continue
        throughput_valid_line "$l" || { n=$((n + 1)); [[ $n -le 5 ]] && bad+=" $i"; }
    done < "$1"
    echo "bash: $n$bad"
    echo "awk: $(throughput_count_invalid "$1")"' _ "$corpus" "$SRC_DIR")
b=$(sed -n 's/^bash: //p' <<< "$out")
a=$(sed -n 's/^awk: //p' <<< "$out")
check "throughput_count_invalid agrees with throughput_valid_line (count, first 5 line numbers)" "$out" \
    test -n "$a" -a "$b" == "$a"

# --- 11. Paths ---------------------------------------------------------------
tree
out=$(s 'state_main locations')
want=$(printf 'config\t%s\nstate\t%s\ncache\t%s\nruntime\t%s\nsystem-run\t%s\nsystem-session\t%s\nsystem-watch\t%s' \
    "$K" "$S" "$C" "$R" "$SYS/protonvpn-manager" "$SYS/protonvpn-manager-session" "$SYS/protonvpn-manager-watch")
check "locations prints label<TAB>path in order" "$out" test "$out" == "$want"
out=$(env -i PATH=/usr/bin:/bin HOME="$H" LIB="$LIB" "$BASH" -c 'source "$LIB"; state_main locations')
want=$(printf 'config\t%s\nstate\t%s\ncache\t%s' "$H/.config/vpn" "$H/.local/state/vpn" "$H/.cache/vpn")
check "with nothing set, the defaults are the scripts'" "$out" test "$(head -3 <<< "$out")" == "$want"
out=$(env -i PATH=/usr/bin:/bin HOME="$H" XDG_CONFIG_HOME=/elsewhere LIB="$LIB" "$BASH" -c 'source "$LIB"; state_main locations' | head -1)
check "XDG_CONFIG_HOME doesn't move the config directory (as in the scripts)" "$out" \
    test "$out" == "$(printf 'config\t%s' "$H/.config/vpn")"
out=$(env -i PATH=/usr/bin:/bin HOME="$H" VPN_STATE_SYSTEM_ROOT=/x LIB="$LIB" "$BASH" -c 'source "$LIB"; state_main locations' | grep system-run)
check "without VPN_STATE_TEST the system paths are the real ones" "$out" \
    test "$out" == "$(printf 'system-run\t/run/protonvpn-manager')"
out=$(s 'echo "$QUARANTINE_FILE|$THROUGHPUT_FILE"')
check "the quarantine and history files are the state directory's" "$out" test "$out" == "$S/quarantine|$S/throughput.tsv"
out=$(cd / && s 'declare -F quarantine_valid_name throughput_count_invalid > /dev/null && echo ok')
check "the library finds its dependencies from another working directory" "$out" test "$out" == ok

# --- 12. Errexit, 13. arrays -------------------------------------------------
tree
add_old
chmod 644 "$S/vpn_connect.log"
printf 'bad name!\n' > "$S/quarantine"
out=$(s 'set -e; state_list > /dev/null || echo "list=$?"; state_problem_count; state_clean --all --yes > /dev/null || echo "clean=$?"; echo end')
check "under set -euo pipefail, list, problem_count and clean return their statuses" "$out" \
    bash -c '[[ $0 == *list=1* && $0 == *end ]]' "$out"
tree
add_old
out=$(s 'state_scan; n=${#ST_KEY[@]}; for a in ST_NAME ST_SIZE ST_MTIME ST_MODE ST_UID ST_DEV ST_TYPE ST_GROUP ST_REMOVER ST_PROBLEM ST_FIX ST_NOTE; do declare -n arr=$a; [[ ${#arr[@]} -eq $n ]] || echo "$a ${#arr[@]} != $n"; done; echo "n=$n"')
check "after a scan every record array has the same length" "$out" bash -c '[[ $0 == n=* ]]' "$out"

# --- 14. Doctor --------------------------------------------------------------
DOC="$WORK/doctor"
mkdir -p "$DOC"
sed '/^main "\$@"$/d' "$SRC_DIR/vpn-doctor" > "$DOC/vpn-doctor"
for f in vpn-colors vpn-error-handler vpn-utils vpn-wireguard vpn-state vpn-quarantine vpn-throughput; do
    cp "$SRC_DIR/$f" "$DOC/"
done
doctor_line() {
    "${ENVV[@]}" "$BASH" -c 'source "$1"; check_state_files; echo "${CHECK_RESULTS[state_files]}|${CHECK_DETAILS[state_files]}"' \
        _ "$DOC/vpn-doctor" 2>&1
}
tree
out=$(doctor_line)
check "doctor: no problems is PASS" "$out" bash -c '[[ $0 == PASS* ]]' "$out"
chmod 644 "$S/vpn_connect.log" "$S/quarantine"
out=$(doctor_line)
check "doctor: problems are WARN, 'state files: 2 problems, see vpn state'" "$out" \
    bash -c '[[ $0 == "WARN|state files: 2 problems, see vpn state"* ]]' "$out"
if unshare -r true 2> /dev/null; then
    out=$(unshare -r "${ENVV[@]}" "$BASH" -c 'source "$1"; check_state_files; echo "${CHECK_RESULTS[state_files]}|${CHECK_DETAILS[state_files]}"' _ "$DOC/vpn-doctor" 2>&1)
    check "doctor as root: INFO skipped (root)" "$out" bash -c '[[ $0 == INFO*root* ]]' "$out"
else
    skip "doctor as root" "no user namespace"
fi
mv "$DOC/vpn-state" "$WORK/vpn-state.aside"
out=$(doctor_line)
check "doctor: without vpn-state installed, INFO skipped" "$out" bash -c '[[ $0 == INFO*"not installed"* ]]' "$out"

# --- 15. CLI and install -----------------------------------------------------
tree
a=$("${ENVV[@]}" "$BASH" "$SRC_DIR/vpn" state 2>&1)
b=$("${ENVV[@]}" "$BASH" "$SRC_DIR/vpn" state list 2>&1)
check "vpn state equals vpn state list" "" test "$a" == "$b"
check "vpn state lists the groups" "$a" bash -c '[[ $0 == *Settings* && $0 == *Logs* ]]' "$a"
out=$("${ENVV[@]}" "$BASH" "$SRC_DIR/vpn" help 2>&1)
check "vpn help lists state" "" grep -q '^  state' <<< "$out"
check "install.sh and uninstall.sh both have vpn-state" "" \
    bash -c 'grep -qE "^file +src/vpn-state +755 +/usr/local/bin/vpn-state " "$0/packaging/files" && grep -qxF "  > sudo rm -f /usr/local/bin/vpn-state" "$0/tests/fixtures/install-record.txt"' "$PROJECT_ROOT"

# --- Mounts ------------------------------------------------------------------
out=$(s '_state_is_mount /proc && echo proc-yes; _state_is_mount /proc/self || echo self-no')
check "a mount point is found from /proc/self/mountinfo (no mountpoint(1) needed)" "$out" test "$out" == $'proc-yes\nself-no'

# --- 16. Speed ---------------------------------------------------------------
tree
add_old
for i in $(seq 200); do echo x > "$S/unknown-$i"; done
for i in $(seq 200); do
    f="$S/vpn_manager.log.Ab$(printf '%04d' "$i")"
    echo x > "$f"
    chmod 600 "$f"
done
for ((i = 0; i < 5000; i++)); do printf '%s\tse-%d\t87.5\t12.3\t41\n' $((1766000000 + i)) $((i % 300)); done > "$S/throughput.tsv"
for i in $(seq 300); do echo "se-$i"; done > "$S/quarantine"
chmod 600 "$S/throughput.tsv" "$S/quarantine"
age 7200 "$S"/*
shim="$T/shim"
mkdir -p "$shim"
for t in stat find sha256sum awk; do
    printf '#!/bin/sh\necho %s >> "%s/calls"\nexec /usr/bin/%s "$@"\n' "$t" "$T" "$t" > "$shim/$t"
    chmod +x "$shim/$t"
done
: > "$T/calls"
start=$EPOCHREALTIME
"${ENVV[@]}" PATH="$shim:/usr/bin:/bin" "$BASH" -c 'source "$LIB"; state_list > /dev/null' 2> /dev/null
took=$(awk -v a="$start" -v b="$EPOCHREALTIME" 'BEGIN { printf "%.2f", b - a }')
calls=$(sort "$T/calls" | uniq -c | awk '{ printf "%s=%s ", $2, $1 }')
check "list on the worst input: one sha256sum, one awk, at most 5 stat, a find per old directory" "$calls" \
    bash -c '[[ $0 == *"sha256sum=1 "* && $0 == *"awk=1 "* ]] &&
        s=$(grep -o "stat=[0-9]*" <<< "$0" | cut -d= -f2) && ((s <= 5)) &&
        f=$(grep -o "find=[0-9]*" <<< "$0" | cut -d= -f2) && ((f <= 4))' "$calls"
check "list on the worst input takes under 3 s (took ${took} s)" "" awk -v t="$took" 'BEGIN { exit !(t < 3) }'

finish
