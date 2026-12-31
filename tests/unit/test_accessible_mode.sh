#!/bin/bash
# ABOUTME: Tests for accessible output (#174 stage 2): the global --accessible flag, one decision in vpn-colors, words for symbols
# ABOUTME: A copy of src/ with the connector, manager and kill switch stubbed; pgrep and gsettings stubbed; never root but in unshare -r
# shellcheck disable=SC2016  # snippets are expanded by the inner bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_DIR="$PROJECT_ROOT/src"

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
        [[ -n $detail ]] && echo -e "    $(cat -v <<< "$detail" | head -8)"
    fi
    return 0
}

skip() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_PASSED=$((TESTS_PASSED + 1))
    echo -e "  ${T_GREEN}✓${T_NC} $1 (skipped: $2)"
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
BIN="$WORK/bin"     # a copy of src/, with stubs for the scripts vpn dispatches to
STUBS="$WORK/stubs" # first on PATH: pgrep, gsettings, timeout, sudo
CALLS="$WORK/calls"
mkdir -p "$BIN" "$STUBS" "$WORK/home/.config/vpn/locations" "$WORK/run"
chmod 700 "$WORK/run"
command cp -f "$SRC_DIR"/* "$BIN/"
for s in vpn-connector vpn-manager vpn-kill-switch; do
    cat > "$BIN/$s" << 'EOF'
#!/bin/bash
echo "$(basename "$0") ARGS:$* RESOLVED=${VPN_ACCESSIBLE_RESOLVED:-} NO_COLOR=${NO_COLOR:-} MODE=${VPN_ACCESSIBLE_MODE:-} KS=${VPN_KILL_SWITCH:-}"
[[ ${1:-} == health ]] && exit 0
exit 0
EOF
    chmod +x "$BIN/$s"
done
# pgrep says orca runs when $WORK/orca exists; every stub records its call
cat > "$STUBS/pgrep" << EOF
#!/bin/sh
echo "pgrep \$*" >> "$CALLS"
[ -f "$WORK/orca" ] && case "\$*" in *orca*) exit 0 ;; esac
exit 1
EOF
cat > "$STUBS/gsettings" << EOF
#!/bin/sh
echo "gsettings \$*" >> "$CALLS"
[ -f "$WORK/gnome-sr" ] && echo true || echo false
EOF
cat > "$STUBS/timeout" << EOF
#!/bin/sh
echo "timeout \$1" >> "$CALLS"
shift
exec "\$@"
EOF
cat > "$STUBS/sudo" << EOF
#!/bin/sh
echo "sudo \$*" >> "$CALLS"
exit 1
EOF
chmod +x "$STUBS"/*

# The environment every run uses; extra NAME=value words may follow
envv() {
    env -i PATH="$STUBS:/usr/bin:/bin" HOME="$WORK/home" XDG_RUNTIME_DIR="$WORK/run" \
        XDG_STATE_HOME="$WORK/home/.local/state" XDG_CACHE_HOME="$WORK/home/.cache" \
        VPN_CONFIG_DIR="$WORK/home/.config/vpn" VPN_TUNNEL_WATCH="$WORK/none" VPN_TUNNEL_WATCH_PID="$WORK/none.pid" \
        TERM=xterm LC_ALL=C.UTF-8 SRC_DIR="$SRC_DIR" WORK="$WORK" "$@"
}

# resolve [NAME=value...]: what vpn-colors decides, sourced in a fresh shell
resolve() {
    envv "$@" "$BASH" -c 'source "$SRC_DIR/vpn-colors"; set +e
        printf "%s|%s|%s|%s\n" "${VPN_ACCESSIBLE_RESOLVED:-}" "${NO_COLOR:-}" "$MARK_OK" "${BOLD_RED:-}"' 2> /dev/null
}

reset() {
    : > "$CALLS"
    rm -f "$WORK/orca" "$WORK/gnome-sr"
}

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}Accessible output (#174 stage 2)${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

# --- 4. Stripping the flag -----------------------------------------------------
strip() { # args... -> the kept arguments, one per line, and FLAG=
    envv "$BASH" -c 'eval "$(sed -n "/^vpn_strip_accessible_flag() {/,/^}/p" "$SRC_DIR/vpn")"
        _VPN_ACCESSIBLE_FLAG_HERE=""
        vpn_strip_accessible_flag "$@"
        printf "[%s]" "${VPN_ARGS[@]}"; echo " FLAG=$_VPN_ACCESSIBLE_FLAG_HERE"' _ "$@"
}
check "--accessible first, middle and last is removed" "$(strip --accessible connect se --accessible)" \
    test "$(strip --accessible connect se --accessible)" == "[connect][se] FLAG=1"
check "after --, --accessible is kept" "$(strip connect -- --accessible)" test "$(strip connect -- --accessible)" == "[connect][--][--accessible] FLAG="
check "--accessible=1 and -a are arguments, not the flag" "$(strip connect --accessible=1 -a)" \
    test "$(strip connect --accessible=1 -a)" == "[connect][--accessible=1][-a] FLAG="
out=$(envv "$BASH" "$BIN/vpn" --accessible 2>&1)
check "vpn --accessible alone gives the usage" "$out" grep -q 'Usage: vpn' <<< "$out"

# --- 5. Routing --------------------------------------------------------------
reset
out=$(envv "$BASH" "$BIN/vpn" connect se --accessible 2>&1)
check "vpn connect se --accessible gives the connector se, with the mode on" "$out" \
    grep -q 'vpn-connector ARGS:connect se RESOLVED=1 NO_COLOR=1 MODE=1' <<< "$out"
out=$(envv "$BASH" "$BIN/vpn" connect se --kill-switch --accessible 2>&1)
check "vpn connect se --kill-switch --accessible keeps the kill switch" "$out" grep -q 'vpn-connector ARGS:connect se .*KS=1' <<< "$out"
out=$(envv "$BASH" "$BIN/vpn" kill-switch --accessible on 2>&1)
check "vpn kill-switch --accessible on calls the kill switch with enable" "$out" grep -q 'vpn-kill-switch ARGS:enable' <<< "$out"
for cmd in status s; do
    out=$(envv "$BASH" "$BIN/vpn" "$cmd" --accessible 2>&1)
    check "vpn $cmd --accessible runs status with the mode on" "$out" grep -q 'vpn-manager ARGS:status RESOLVED=1' <<< "$out"
done
out=$(envv "$BASH" "$BIN/vpn" status 2>&1)
check "vpn status alone: mode off" "$out" grep -q 'vpn-manager ARGS:status RESOLVED=0' <<< "$out"
out=$(envv "$BASH" "$BIN/vpn" state --accessible locations 2>&1)
check "vpn state --accessible locations: state never sees the flag" "$out" bash -c '[[ $0 == config* && $0 != *accessible* ]]' "$out"

# --- 6. Values ---------------------------------------------------------------
bad=""
for var in VPN_ACCESSIBLE_MODE SCREEN_READER SCREEN_READER_MODE; do
    for val in 1 yes; do
        [[ $(resolve "$var=$val") == "1|1|[SUCCESS]|" ]] || bad+=" [$var=$val: $(resolve "$var=$val")]"
    done
    for val in 0 false FALSE no; do
        reset
        touch "$WORK/orca"
        [[ $(resolve "$var=$val") == "0||✓|"* ]] || bad+=" [$var=$val: $(resolve "$var=$val")]"
        grep -q pgrep "$CALLS" && bad+=" [$var=$val ran detection]"
    done
done
check "each variable: 1 and yes are on; 0, false, FALSE and no are off and skip detection" "$bad" test -z "$bad"
reset
touch "$WORK/orca"
check "an empty variable decides nothing: detection runs" "$(resolve SCREEN_READER=)" \
    bash -c '[[ $(cut -d"|" -f1 <<< "$0") == 1 ]] && grep -q pgrep "$1"' "$(resolve SCREEN_READER=)" "$CALLS"
reset
check "any variable on wins over one that is off" "$(resolve VPN_ACCESSIBLE_MODE=0 SCREEN_READER=1)" \
    bash -c '[[ $0 == 1\|* ]]' "$(resolve VPN_ACCESSIBLE_MODE=0 SCREEN_READER=1)"
check "nothing set and no screen reader: off, colours on" "$(resolve)" bash -c '[[ $0 == "0||✓|"* && $0 != *"||" ]]' "$(resolve)"

# --- 7. Root -----------------------------------------------------------------
if unshare -r true 2> /dev/null; then
    reset
    touch "$WORK/orca"
    out=$(unshare -r "$BASH" -c "$(declare -f envv resolve); STUBS='$STUBS' WORK='$WORK' SRC_DIR='$SRC_DIR'; resolve SCREEN_READER=1")
    check "as root, a variable and a running screen reader are ignored" "$out" bash -c '[[ $0 == 0\|* ]]' "$out"
    out=$(unshare -r "$BASH" -c "$(declare -f envv resolve); STUBS='$STUBS' WORK='$WORK' SRC_DIR='$SRC_DIR'
        resolve VPN_ACCESSIBLE_RESOLVED=1 VPN_ACCESSIBLE_MODE=1 _VPN_ACCESSIBLE_FLAG_HERE=1 VPN_ACCESSIBLE_PARENT=1")
    check "as root, inherited decision variables are ignored" "$out" bash -c '[[ $0 == 0\|* ]]' "$out"
    out=$(unshare -r "$BASH" -c "$(declare -f envv); STUBS='$STUBS' WORK='$WORK'; envv \"\$BASH\" '$BIN/vpn' status --accessible" 2>&1)
    check "as root, vpn status --accessible: on, handed to its root child" "$out" grep -q 'vpn-manager ARGS:status RESOLVED=1' <<< "$out"
    out=$(unshare -r "$BASH" -c "$(declare -f envv); STUBS='$STUBS' WORK='$WORK'; envv SCREEN_READER=1 \"\$BASH\" '$BIN/vpn' status" 2>&1)
    check "as root, vpn status with SCREEN_READER=1: off (hooks print as today)" "$out" grep -q 'vpn-manager ARGS:status RESOLVED=0' <<< "$out"
    # Three levels as root: vpn --accessible -> a child -> its child (e.g. the
    # connector calling vpn-manager): the decision reaches the grandchild
    printf 'source "$SRC_DIR/vpn-colors"; echo "R=$VPN_ACCESSIBLE_RESOLVED M=$MARK_OK"\n' > "$WORK/child.sh"
    printf 'source "$SRC_DIR/vpn-colors"; "$BASH" "$WORK/child.sh"\n' > "$WORK/mid.sh"
    printf '_VPN_ACCESSIBLE_FLAG_HERE=1; source "$SRC_DIR/vpn-colors"; "$BASH" "$WORK/mid.sh"\n' > "$WORK/top.sh"
    out=$(unshare -r "$BASH" -c "$(declare -f envv); STUBS='$STUBS' WORK='$WORK' SRC_DIR='$SRC_DIR'; envv \"\$BASH\" '$WORK/top.sh'" 2>&1)
    check "as root, a grandchild of vpn --accessible keeps the decision" "$out" grep -q 'R=1 M=\[SUCCESS\]' <<< "$out"
else
    skip "root rules" "no user namespace"
fi

# --- 8. Detection ------------------------------------------------------------
reset
touch "$WORK/orca"
out=$(envv "$BASH" -c 'source "$SRC_DIR/vpn-colors"; echo "R=$VPN_ACCESSIBLE_RESOLVED"' 2>&1)
check "a running screen reader turns it on, with a one-line notice on stderr" "$out" \
    bash -c '[[ $0 == *"R=1"* && $(grep -c "Accessible output is on" <<< "$0") -eq 1 ]]' "$out"
reset
resolve > /dev/null
check "without a session bus, gsettings isn't run" "$(cat "$CALLS")" bash -c '! grep -q gsettings "$0"' "$CALLS"
reset
touch "$WORK/gnome-sr"
out=$(resolve DBUS_SESSION_BUS_ADDRESS=unix:path=/x)
check "with a session bus, GNOME's setting counts, under timeout" "$out $(cat "$CALLS")" \
    bash -c '[[ $0 == 1\|* ]] && grep -q "^timeout 1" "$1" && grep -q "^gsettings" "$1"' "$out" "$CALLS"
out=$(env -i PATH="$STUBS:/usr/bin:/bin" SRC_DIR="$SRC_DIR" "$BASH" -c 'set -u; source "$SRC_DIR/vpn-colors"; echo "R=$VPN_ACCESSIBLE_RESOLVED"' 2>&1)
check "no TERM under set -u: fine" "$out" grep -q 'R=0' <<< "$out"
reset
envv "$BASH" -c 'source "$SRC_DIR/vpn-colors"; source "$SRC_DIR/vpn-colors"; "$BASH" -c "source \"$SRC_DIR/vpn-colors\""' > /dev/null 2>&1
check "one run, the library sourced twice and a child: one detection (pgrep once)" "$(cat "$CALLS")" \
    test "$(grep -c pgrep "$CALLS")" -eq 1

# --- 9. Agreement ------------------------------------------------------------
out=$(envv SCREEN_READER=1 "$BASH" -c 'source "$SRC_DIR/vpn-colors"; set +e
    eval "$(sed -n "/^detect_accessibility_mode() {/,/^}/p" "$SRC_DIR/vpn-connector")"
    detect_accessibility_mode && echo "connector:on"; vpn_accessible_mode && echo "mode:on"
    printf "[%s][%s][%s]\n" "$MARK_OK" "${BOLD_RED}" "${GREEN}"' 2>&1)
check "a script run directly with SCREEN_READER=1: words, no colour, the connector agrees" "$out" \
    bash -c '[[ $0 == *connector:on* && $0 == *mode:on* && $0 == *"[[SUCCESS]][][]"* ]]' "$out"
out=$(envv VPN_ACCESSIBLE_RESOLVED=1 "$BASH" "$BIN/vpn" status 2>&1)
check "a VPN_ACCESSIBLE_RESOLVED=1 left in the environment is ignored by vpn" "$out" grep -q 'RESOLVED=0' <<< "$out"
out=$(resolve NO_COLOR=1)
check "NO_COLOR alone: no colour, the symbols stay (Q1)" "$out" bash -c '[[ $0 == "0|1|✓|" ]]' "$out"
out=$(envv "$BASH" -c 'source "$SRC_DIR/vpn-colors"; echo "[${NO_COLOR-unset}]"')
check "with the mode off, NO_COLOR isn't set by vpn-colors" "$out" test "$out" == "[unset]"

# --- 10. Accessible output -----------------------------------------------------
# deny <file>: what accessible output must never hold, on raw bytes
deny() {
    local f=$1 hits=""
    LC_ALL=C grep -q $'\x1b' "$f" && hits+=" ESC"
    LC_ALL=C grep -q $'\r' "$f" && hits+=" CR"
    LC_ALL=C grep -qP '\xe2\x94[\x80-\xbf]|\xe2\x95[\x80-\xbf]' "$f" && hits+=" box"
    grep -qE '✓|✗|⟳|⚠|ℹ|○|⊘|•|→|…|—' "$f" && hits+=" symbol"
    LC_ALL=C grep -q $'\xef\xb8\x8f' "$f" && hits+=" FE0F"
    grep -qE '(====|----|____|\*\*\*\*)' "$f" && hits+=" separator"
    printf '%s' "$hits"
}
printf 'ok \033[1;31m✓ ====\r\n' > "$WORK/control"
check "the deny check finds ESC, CR, a symbol and a separator (positive control)" "$(deny "$WORK/control")" \
    test "$(deny "$WORK/control")" == " ESC CR symbol separator"
A="$WORK/acc"
mkdir -p "$A"
envv "$BASH" "$SRC_DIR/vpn" --accessible help > "$A/help.out" 2>&1
envv VPN_ACCESSIBLE_MODE=1 "$BASH" -c 'source "$SRC_DIR/vpn-colors"; set +e +u
    eval "$(sed -n -E "/^(announce_connection_status|detect_accessibility_mode)\(\) \{\$/,/^\}\$/p" "$SRC_DIR/vpn-connector")"
    for st in initializing establishing configuring verifying connected failed; do announce_connection_status "$st" "stage $st"; done
    eval "$(sed -n -E "/^(handle_config_auto_reconnect|handle_config_dead_peer_recovery)\(\) \{\$/,/^\}\$/p" "$SRC_DIR/vpn-manager")"
    VPN_DIR=$WORK/none; declare -A CFG=()
    set_config_value() { CFG[$1]=$2; }; get_config_value() { echo "${CFG[$1]:-$2}"; }
    handle_config_auto_reconnect on; handle_config_auto_reconnect status; handle_config_dead_peer_recovery off
    eval "$(sed -n -E "/^(display_check_result|generate_summary)\(\) \{\$/,/^\}\$/p" "$SRC_DIR/vpn-doctor")"
    declare -A CHECK_RESULTS=([a]=PASS [b]=WARN [c]=FAIL [d]=INFO [e]=SKIP) CHECK_DETAILS=([a]=x [b]=y [c]=z [d]=w [e]=v) CHECK_NAMES=([a]=A [b]=B [c]=C [d]=D [e]=E)
    CHECKS=(a b c d e) JSON_OUTPUT=false QUIET=false VERBOSE=false CRITICAL_COUNT=1 WARNING_COUNT=1 INFO_COUNT=1
    for c in a b c d e; do display_check_result "$c" 1 5; done
    eval "$(sed -n -E "/^(list_profiles|is_secure_core|secure_core_name|shown_name)\(\) \{\$/,/^\}\$/p" "$SRC_DIR/vpn-connector")"
    LOCATIONS_DIR=$WORK/loc; mkdir -p "$LOCATIONS_DIR"; printf "remote 192.0.2.1 1194\n" > "$LOCATIONS_DIR/ch-se-1.ovpn"
    find_profiles_by_country() { printf "%s\n" "$LOCATIONS_DIR"/*.ovpn; }; quarantine_mark() { :; }
    list_profiles ch detailed
    generate_summary
    print_title "A title"' > "$A/functions.out" 2>&1
envv "$BASH" "$SRC_DIR/vpn" --accessible state > "$A/state.out" 2>&1
for f in "$A"/*.out; do
    check "accessible output has no colour, CR, box, symbol or separator: ${f##*/}" "$(deny "$f")" test -z "$(deny "$f")"
done
check "the accessible outputs say it in words" "$(cat "$A/functions.out")" \
    bash -c 'grep -q "\[SUCCESS\]" "$0" && grep -q "\[WARNING\]" "$0" && grep -q "\[ERROR\]" "$0" && grep -q "\[PROGRESS\]" "$0"' "$A/functions.out"

# --- 12. Help ----------------------------------------------------------------
out=$(envv "$BASH" "$SRC_DIR/vpn" help 2>&1)
check "vpn help names --accessible and the three variables" "" \
    bash -c 'for w in --accessible VPN_ACCESSIBLE_MODE SCREEN_READER SCREEN_READER_MODE; do grep -q -- "$w" <<< "$0" || exit 1; done' "$out"

# --- 13. Logs ----------------------------------------------------------------
for m in 0 1; do
    envv VPN_ACCESSIBLE_MODE="$m" "$BASH" -c 'source "$SRC_DIR/vpn-colors"; source "$SRC_DIR/vpn-utils" > /dev/null 2>&1; set +e
        log_message "event text" "$WORK/log-$1" 2> /dev/null; sed "s/^\[[^]]*\] //" "$WORK/log-$1"' _ "$m" > "$WORK/logline-$m"
done
check "a log line is the same with the mode on and off" "$(cat "$WORK/logline-0") / $(cat "$WORK/logline-1")" \
    bash -c '[[ -s $0 ]] && cmp -s "$0" "$1"' "$WORK/logline-0" "$WORK/logline-1"

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
    exit 1
fi
exit 0
