#!/bin/bash
# ABOUTME: Tests that root, acting for a user, never writes into the user's files by name (#372)
# ABOUTME: Log appends, log setup, log rotation and caches go through the user or are skipped
# shellcheck disable=SC2319  # `report $?` deliberately reports the [[ ]] check above it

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

test_pass() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_PASSED=$((TESTS_PASSED + 1))
    echo -e "  ${T_GREEN}✓${T_NC} $1"
}

test_fail() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_FAILED=$((TESTS_FAILED + 1))
    FAILED_TESTS+=("$1")
    echo -e "  ${T_RED}✗${T_NC} $1"
    [[ -n "${2:-}" ]] && echo -e "    $2"
}

# report <exit-code> <name> [detail]
report() {
    if [[ $1 -eq 0 ]]; then
        test_pass "$2"
    else
        test_fail "$2" "${3:-}"
    fi
}

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

# Nothing here touches the real system: a private home, and root only ever
# inside a user namespace (unshare -r), where run_as_user is recorded and
# runs the command unchanged (the namespace has no other user to switch to)
export HOME="$WORK_DIR/home"
export XDG_STATE_HOME="$HOME/.local/state"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_CONFIG_HOME="$HOME/.config"
export VPN_LOG_DIR="$XDG_STATE_HOME/vpn"
CALLS="$WORK_DIR/calls.log"
LOGS="$VPN_LOG_DIR"
VICTIM="$WORK_DIR/victim" # a file the user must never reach through root
export CALLS
mkdir -p "$LOGS" "$XDG_CACHE_HOME/vpn"

HAVE_USERNS=0
unshare -r true 2> /dev/null && HAVE_USERNS=1

# Fresh state: an empty log directory and a victim with known content and mode
reset_state() {
    : > "$CALLS"
    rm -rf "${LOGS:?}"/* "${LOGS:?}"/.[!.]* "$XDG_CACHE_HOME/vpn"/* 2> /dev/null
    echo untouched > "$VICTIM"
    chmod 644 "$VICTIM"
}

victim_untouched() {
    [[ $(cat "$VICTIM") == untouched && $(stat -c %a "$VICTIM") == 644 ]]
}

# Shell code that loads vpn-utils as root acting for alice (run in unshare -r)
as_root_for_alice() {
    cat << EOF
source "$SRC_DIR/vpn-utils" > /dev/null 2>&1
set +e
run_as_user() { echo "as:\$1:\$2" >> "\$CALLS"; shift; "\$@"; }
REAL_USER=alice REAL_GROUP=staff
EOF
}

# run_root <code>: runs code as root for alice; prints its stdout
run_root() {
    unshare -r bash -c "$(as_root_for_alice)
        $1" 2> /dev/null
}

# run_user <code>: the same code, unprivileged
run_user() {
    bash -c "source '$SRC_DIR/vpn-utils' > /dev/null 2>&1
        set +e
        run_as_user() { echo \"as:\$1:\$2\" >> \"\$CALLS\"; shift; \"\$@\"; }
        REAL_USER=alice
        $1" 2> /dev/null
}

skip_without_userns() { # $1 = test name
    ((HAVE_USERNS)) && return 1
    test_pass "$1 (skipped: no user namespace)"
    return 0
}

test_root_for_user() {
    skip_without_userns "root_for_user is true only for root acting for a user" && return
    local out
    out=$(run_root 'root_for_user && echo yes; REAL_USER=root; root_for_user || echo no-root; REAL_USER=; root_for_user || echo no-user' | tr '\n' ' ')
    out+=$(run_user 'root_for_user || echo no-unprivileged')
    [[ $out == "yes no-root no-user no-unprivileged" ]]
    report $? "root_for_user is true only for root acting for a known, non-root user" "got: $out"
}

test_append_user_line() {
    skip_without_userns "append_user_line runs as the user" && return
    local f="$LOGS/test.log" rc
    reset_state
    run_root "append_user_line '$f' 'line one' && append_user_line '$f' 'line two'"
    [[ $(cat "$f") == $'line one\nline two' && $(stat -c %a "$f") == 600 ]]
    report $? "append_user_line appends each line to a private (600) file" "$(cat "$f" 2> /dev/null) $(stat -c %a "$f" 2> /dev/null)"
    [[ $(grep -c '^as:alice:timeout$' "$CALLS") -eq 2 ]]
    report $? "as root for a user, append_user_line writes as the user" "$(cat "$CALLS")"

    reset_state
    ln -s "$VICTIM" "$f"
    run_root "append_user_line '$f' evil"
    rc=$?
    [[ $rc -ne 0 ]] && victim_untouched && [[ -L $f ]]
    report $? "append_user_line refuses a symlink and fails" "rc=$rc victim: $(cat "$VICTIM")"

    reset_state
    mkdir "$f"
    run_root "append_user_line '$f' evil"
    [[ $? -ne 0 && -d $f ]]
    report $? "append_user_line refuses anything but a regular file"

    reset_state
    run_user "append_user_line '$f' mine"
    [[ $(cat "$f") == mine ]] && ! grep -q '^as:' "$CALLS"
    report $? "unprivileged, append_user_line appends without switching user" "$(cat "$CALLS")"

    reset_state
    seq 1 10 > "$f"
    run_root "append_user_line '$f' 11 5"
    [[ $(tr '\n' ' ' < "$f") == "7 8 9 10 11 " && $(stat -c %a "$f") == 600 ]]
    report $? "append_user_line with a maximum keeps the last lines" "$(tr '\n' ' ' < "$f")"
    [[ -z $(find "$LOGS" -name 'test.log.*') ]]
    report $? "trimming leaves no temp file behind" "$(ls -A "$LOGS")"
    [[ $(grep -c '^as:' "$CALLS") -eq 1 ]]
    report $? "the append and the trim are one switch to the user" "$(cat "$CALLS")"

    reset_state
    run_root "append_user_line '$f' \$'one\\ntwo\\e[31m'"
    [[ $(wc -l < "$f") -eq 1 && $(cat "$f") == "one two [31m" ]]
    report $? "append_user_line writes one line: control characters become spaces" "$(cat -A "$f")"

    reset_state
    mkfifo "$f"
    timeout 10 unshare -r bash -c "$(as_root_for_alice)
        append_user_line '$f' x" 2> /dev/null
    [[ $? -eq 1 && -p $f ]]
    report $? "append_user_line refuses a FIFO without blocking"

    reset_state
    run_root "append_user_line '$f' x 1x"
    [[ $? -ne 0 && ! -e $f ]]
    report $? "append_user_line refuses a maximum that isn't a number"
}

test_prepare_user_file() {
    skip_without_userns "prepare_user_file runs as the user" && return
    local f="$LOGS/prep.log"
    reset_state
    run_root "prepare_user_file '$f'"
    [[ -f $f && ! -s $f && $(stat -c %a "$f") == 600 ]]
    report $? "prepare_user_file creates an empty private (600) file" "$(stat -c '%F %a' "$f" 2> /dev/null)"
    [[ $(grep -c '^as:alice:timeout$' "$CALLS") -eq 1 ]]
    report $? "as root for a user, prepare_user_file works as the user" "$(cat "$CALLS")"

    reset_state
    ln -s "$VICTIM" "$f"
    run_root "prepare_user_file '$f'" && victim_untouched && [[ -f $f && ! -L $f && $(stat -c %a "$f") == 600 ]]
    report $? "prepare_user_file replaces a symlink, never chmods its target" "victim: $(stat -c %a "$VICTIM")"

    reset_state
    echo keep > "$f"
    chmod 644 "$f"
    run_root "prepare_user_file '$f'"
    [[ $(cat "$f") == keep && $(stat -c %a "$f") == 600 ]]
    report $? "prepare_user_file keeps an existing log and makes it private" "$(cat "$f") $(stat -c %a "$f")"

    reset_state
    mkdir "$f"
    ! run_root "prepare_user_file '$f'"
    report $? "prepare_user_file fails on a directory in the file's place"
}

test_secure_user_dir_as_root() {
    skip_without_userns "secure_user_dir works as the user" && return
    local d="$LOGS/sub" err
    reset_state
    run_root "secure_user_dir '$d'"
    [[ -d $d && $(stat -c %a "$d") == 700 ]] && called "as:alice:bash"
    report $? "as root for a user, secure_user_dir creates and chmods as the user" "$(cat "$CALLS")"

    reset_state
    mkdir -p "$WORK_DIR/victim-dir" && chmod 755 "$WORK_DIR/victim-dir"
    ln -s "$WORK_DIR/victim-dir" "$d"
    err=$(unshare -r bash -c "$(as_root_for_alice)
        secure_user_dir '$d' || echo refused" 2>&1)
    [[ $err == *refused* && $err == *"symlinked directory"* && $(stat -c %a "$WORK_DIR/victim-dir") == 755 ]]
    report $? "secure_user_dir refuses a symlinked directory, its target untouched" "$err"
    rm -f "$d"
}

test_credentials_chmod_as_root() {
    skip_without_userns "the credentials file is chmodded as the user" && return
    local c="$HOME/.config/vpn/vpn-credentials.txt"
    reset_state
    mkdir -p "${c%/*}"
    printf 'user\npass\n' > "$c"
    chmod 644 "$c"
    run_root "source '$SRC_DIR/vpn-validators' > /dev/null 2>&1
        validate_and_secure_credentials '$c' > /dev/null 2>&1"
    [[ $(stat -c %a "$c") == 600 ]] && called "as:alice:chmod"
    report $? "as root for a user, the credentials file is made private as the user" "$(cat "$CALLS") $(stat -c %a "$c")"
}

test_log_message_as_root() {
    skip_without_userns "log_message writes as the user" && return
    local f="$LOGS/msg.log" err
    reset_state
    run_root "log_message hello '$f'"
    grep -q '\] hello$' "$f" && called "as:alice:timeout"
    report $? "log_message as root for a user appends as the user" "$(cat "$CALLS")"

    reset_state
    ln -s "$VICTIM" "$f"
    err=$(unshare -r bash -c "$(as_root_for_alice)
        log_message evil '$f'" 2>&1)
    victim_untouched && [[ $err == *"] evil" ]]
    report $? "log_message never writes through a symlink; the line goes to stderr" "err=$err victim=$(cat "$VICTIM")"

    reset_state
    ln -s "$VICTIM" "$f"
    err=$(run_user "log_message mine '$f' 2>&1")
    victim_untouched && [[ $err == *"] mine" ]]
    report $? "unprivileged, log_message refuses a symlink too; the line goes to stderr" "err=$err"
}

test_log_vpn_event_as_root() {
    skip_without_userns "log_vpn_event writes as the user" && return
    local f="$LOGS/vpn_manager.log" i
    reset_state
    run_root "VPN_LOG_FILE='$f'
        eval \"\$(sed -n '/^log_vpn_event() {/,/^}/p' '$SRC_DIR/vpn-manager')\"
        log_vpn_event INFO hello"
    grep -q '\[INFO\] hello$' "$f" && called "as:alice:timeout"
    report $? "log_vpn_event as root for a user appends as the user" "$(cat "$CALLS")"

    reset_state
    ln -s "$VICTIM" "$f"
    run_root "VPN_LOG_FILE='$f'
        eval \"\$(sed -n '/^log_vpn_event() {/,/^}/p' '$SRC_DIR/vpn-manager')\"
        log_vpn_event INFO evil"
    victim_untouched
    report $? "log_vpn_event never writes through a symlink" "victim: $(cat "$VICTIM")"

    reset_state
    for ((i = 1; i <= 1005; i++)); do echo "old $i"; done > "$f"
    run_root "VPN_LOG_FILE='$f'
        eval \"\$(sed -n '/^log_vpn_event() {/,/^}/p' '$SRC_DIR/vpn-manager')\"
        log_vpn_event INFO newest"
    [[ $(wc -l < "$f") -eq 1000 && $(head -1 "$f") == "old 7" ]] && grep -q 'newest$' "$f"
    report $? "log_vpn_event keeps the last 1000 lines, rotated as the user" "$(wc -l < "$f") lines, first: $(head -1 "$f")"
    [[ $(grep -c '^as:' "$CALLS") -eq 1 ]]
    report $? "the log line and its rotation are one switch to the user" "$(cat "$CALLS")"
}

test_error_log_as_root() {
    skip_without_userns "the error log is written as the user" && return
    local f="$LOGS/vpn_errors.log"
    reset_state
    run_root "source '$SRC_DIR/vpn-error-handler' > /dev/null 2>&1
        log_error ERROR test GENERAL 'boom' 2> /dev/null || true"
    grep -q 'boom' "$f" && called "as:alice:timeout"
    report $? "the error log as root for a user is appended as the user" "$(cat "$CALLS") / $(cat "$f" 2> /dev/null)"

    reset_state
    ln -s "$VICTIM" "$f"
    run_root "source '$SRC_DIR/vpn-error-handler' > /dev/null 2>&1
        log_error ERROR test GENERAL 'evil' 2> /dev/null || true"
    victim_untouched
    report $? "the error log is never written through a symlink" "victim: $(cat "$VICTIM")"

    # A log its writer can't append to (a root hook's leftover before #372;
    # here a read-only file, as root in a namespace writes anything) is made
    # safe once and the line written
    reset_state
    echo old > "$f"
    chmod 400 "$f"
    run_user "source '$SRC_DIR/vpn-error-handler' > /dev/null 2>&1
        log_error ERROR test GENERAL 'again' 2> /dev/null || true"
    [[ $(head -1 "$f") == old && $(stat -c %a "$f") == 600 ]] && grep -q 'again' "$f"
    report $? "an error log the user can't write is repaired and the line written" "$(stat -c %a "$f") $(cat "$f")"
}

test_profile_cache_skipped_as_root() {
    skip_without_userns "root never rebuilds the user's profile cache" && return
    local out
    reset_state
    ln -s "$VICTIM" "$LOGS/vpn_profiles.cache.lock"
    out=$(run_root "PROFILE_CACHE='$LOGS/vpn_profiles.cache' LOCATIONS_DIR='$HOME/.config/vpn/locations'
        eval \"\$(sed -n '/^rebuild_cache() {/,/^}/p' '$SRC_DIR/vpn-connector')\"
        rebuild_cache; echo rc=\$?")
    [[ $out == rc=1 ]] && victim_untouched && [[ ! -e $LOGS/vpn_profiles.cache ]]
    report $? "as root for a user, rebuild_cache writes nothing (callers scan directly)" "out=$out victim=$(cat "$VICTIM") mode=$(stat -c %a "$VICTIM")"
}

test_external_ip_cache_skipped_as_root() {
    skip_without_userns "root never writes the user's external IP cache" && return
    local out stubs="$WORK_DIR/curl-stub" cache="$XDG_CACHE_HOME/vpn/external_ip.cache"
    mkdir -p "$stubs"
    printf '#!/bin/sh\necho 198.51.100.7\n' > "$stubs/curl"
    chmod +x "$stubs/curl"
    reset_state
    echo 192.0.2.99 > "$VICTIM.ip"
    ln -s "$VICTIM.ip" "$cache"
    out=$(run_root "PATH='$stubs':\$PATH CACHE_DIR='$XDG_CACHE_HOME/vpn'
        eval \"\$(sed -n '/^is_ip_address() {/,/^}/p; /^lookup_external_ip() {/,/^}/p; /^get_cached_external_ip() {/,/^}/p' '$SRC_DIR/vpn-manager')\"
        get_cached_external_ip")
    [[ $out == 198.51.100.7 && $(cat "$VICTIM.ip") == 192.0.2.99 && -L $cache ]] &&
        [[ -z $(find "$XDG_CACHE_HOME/vpn" -name 'external_ip.cache.*') ]]
    report $? "as root for a user, the external IP is looked up, never cached or read by name" "out=$out $(ls -A "$XDG_CACHE_HOME/vpn")"
}

# No root-run script appends to, or sets up, a user's file by name: every
# such write goes through append_user_line or prepare_user_file
test_no_append_by_name() {
    local hits
    # (the error handler's one exception runs only unprivileged, without vpn-utils)
    hits=$(grep -nE '[^0-9&]>> ?"\$(log_file|CONNECTION_LOG|ERROR_LOG|VPN_LOG_FILE)"' \
        "$SRC_DIR/vpn-utils" "$SRC_DIR/vpn-connector" "$SRC_DIR/vpn-manager" "$SRC_DIR/vpn-error-handler" |
        grep -v 'vpn-error-handler:[0-9]*:            (umask 077 && printf' )
    [[ -z $hits ]]
    report $? "no direct appends to the user's logs in the root-run scripts" "$hits"
    grep -q 'prepare_user_file "\$logfile"' "$SRC_DIR/vpn-connector" &&
        grep -q 'prepare_user_file "\$VPN_LOG_FILE"' "$SRC_DIR/vpn-manager"
    report $? "the connector's and the manager's log setup go through prepare_user_file"
}

# curl reads ~/.curlrc unless -q is its first option, and that file can name
# files to write, also for `curl --version` (#449). Prints "<file>: curl <first
# argument>" for each call without it: lines ending in \ are joined, and every
# curl on a line counts. The speed test's options array is checked by itself
curl_calls_without_q() {
    local f
    for f in "$@"; do
        sed -e ':a' -e '/\\$/{N;s/\\\n[[:space:]]*/ /;ba' -e '}' "$f" | grep -v '^[[:space:]]*#' |
            grep -oE '(^|[^[:alnum:]_.-])(curl"?|"?\$\{?[A-Z_]*CURL[A-Z_]*\}?"?)[[:space:]]+[^[:space:]]+' |
            grep -vE '[[:space:]]-q$' | sed "s|^|${f##*/}: |"
    done | grep -vxE 'vpn-speedtest: +curl "\$\{opts\[@\]\}"|vpn-doctor: +"curl" "ip"\)'
}
test_curl_ignores_curlrc() {
    local hits sample="$WORK_DIR/curl-sample"
    local -a files
    mapfile -t files < <(find "$SRC_DIR" "$PROJECT_ROOT/etc" "$PROJECT_ROOT/packaging" -type f ! -name dependencies)
    hits=$(curl_calls_without_q "${files[@]}")
    [[ ${#files[@]} -gt 20 && -z $hits ]]
    report $? "every curl call starts with -q: root never follows the user's ~/.curlrc" "$hits"
    [[ $(grep -c 'opts=(' "$SRC_DIR/vpn-speedtest") == 1 ]] && grep -q 'opts=(-q ' "$SRC_DIR/vpn-speedtest"
    report $? "the speed test's curl options start with -q"

    local call
    for call in 'x=$(curl -s https://a.example)' 'timeout 3 curl --version' 'curl "$url"' \
        'curl https://a.example' "curl 'https://a.example'" $'curl \\\n    -s https://a.example' \
        'curl -q -s https://a.example || curl -s https://b.example' '/usr/bin/curl -s "$url"' \
        '"curl" -s "$url"' '"$CURL_BIN" -s "$url"' 'curl "${opts[@]}" "$url"'; do
        printf '%s\n' "$call" > "$sample"
        [[ $(curl_calls_without_q "$sample" | wc -l) == 1 ]]
        report $? "a new call would be found: ${call//$'\n'/ }" "$(curl_calls_without_q "$sample")"
    done
    printf '%s\n' 'y=$(curl -q -s https://a.example)' '# curl -s in a comment' $'curl \\\n    -q -s "$url"' > "$sample"
    [[ -z $(curl_calls_without_q "$sample") ]]
    report $? "calls with -q, and comments, are fine" "$(curl_calls_without_q "$sample")"
}

called() { grep -qxF "$1" "$CALLS"; }

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}Root Writes to User Files Test Suite${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

test_root_for_user
test_append_user_line
test_prepare_user_file
test_secure_user_dir_as_root
test_credentials_chmod_as_root
test_log_message_as_root
test_log_vpn_event_as_root
test_error_log_as_root
test_profile_cache_skipped_as_root
test_external_ip_cache_skipped_as_root
test_no_append_by_name
test_curl_ignores_curlrc

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
    exit 1
fi
exit 0
