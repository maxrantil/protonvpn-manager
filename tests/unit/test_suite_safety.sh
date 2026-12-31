#!/bin/bash
# ABOUTME: Tests that the test suite itself is safe on a developer machine
# ABOUTME: No real VPN connections, sudo, credentials or logs unless VPN_LIVE_TESTS=1
# shellcheck disable=SC2319  # `report $?` deliberately reports the [[ ]] check above it

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TESTS_DIR="$PROJECT_ROOT/tests"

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
FAKE_VPN_PID=""
teardown() {
    if [[ -n $FAKE_VPN_PID ]]; then
        kill "$FAKE_VPN_PID" 2> /dev/null
    fi
    rm -rf "$WORK_DIR"
}
trap teardown EXIT
trap 'exit 130' INT TERM HUP
REAL_HOME="$HOME"
REAL_PATH="$PATH"

# Stubs that record privileged or VPN-related calls instead of running them
STUBS="$WORK_DIR/stubs"
CALLS="$WORK_DIR/calls.log"
mkdir -p "$STUBS"
cat > "$STUBS/sudo" << 'EOF'
#!/bin/bash
echo "sudo $*" >> "$CALLS"
exit 0
EOF
# pgrep reports a running OpenVPN, as on a machine with an active session
cat > "$STUBS/pgrep" << 'EOF'
#!/bin/bash
[[ $* == *openvpn* ]] && { echo 4242; exit 0; }
exit 1
EOF
chmod +x "$STUBS"/*
export CALLS

# ---------------------------------------------------------------------------
# test_exit_codes.sh connects with the real profiles and credentials
# ---------------------------------------------------------------------------
test_exit_codes_skipped_by_default() {
    : > "$CALLS"
    local out rc=0
    out=$(env -u VPN_LIVE_TESTS HOME="$WORK_DIR/home" PATH="$STUBS:$REAL_PATH" \
        timeout 60 bash "$TESTS_DIR/test_exit_codes.sh" 2>&1) || rc=$?
    [[ $rc -eq 0 ]] && grep -q "VPN_LIVE_TESTS=1" <<< "$out"
    report $? "test_exit_codes.sh skips (exit 0) unless VPN_LIVE_TESTS=1, and says how to run it" \
        "exit $rc: $(tail -3 <<< "$out")"
    [[ ! -s $CALLS ]]
    report $? "skipped run makes no sudo calls (no pkill of a running VPN)" "$(cat "$CALLS")"
}

test_exit_codes_refuses_with_running_vpn() {
    : > "$CALLS"
    local out rc=0
    out=$(VPN_LIVE_TESTS=1 HOME="$WORK_DIR/home" PATH="$STUBS:$REAL_PATH" \
        timeout 60 bash "$TESTS_DIR/test_exit_codes.sh" 2>&1) || rc=$?
    [[ $rc -ne 0 ]] && grep -qi "disconnect" <<< "$out"
    report $? "VPN_LIVE_TESTS=1 with a VPN running: refuses (non-zero) and asks to disconnect" \
        "exit $rc: $(tail -3 <<< "$out")"
    [[ ! -s $CALLS ]]
    report $? "refusing touches nothing (no stop, no pkill)" "$(cat "$CALLS")"
}

# process_safety_tests.sh runs the real `vpn cleanup`, which stops any
# running OpenVPN and removes its tunnel (a kill switch would stay on)
test_process_safety_skipped_with_running_vpn() {
    : > "$CALLS"
    local out
    out=$(cd "$TESTS_DIR" && HOME="$WORK_DIR/home" PATH="$STUBS:$REAL_PATH" \
        timeout 120 bash "$TESTS_DIR/process_safety_tests.sh" 2>&1)
    grep -qi "skip.*vpn is running" <<< "$out" && ! grep -q "Starting test:" <<< "$out"
    report $? "process_safety_tests.sh skips (runs no test) while a VPN is running" "$(tail -3 <<< "$out")"
    [[ ! -s $CALLS ]]
    report $? "skipping process safety tests touches nothing" "$(cat "$CALLS")"
}

# A process the scripts take for a running OpenVPN (argv[0] ends in
# "openvpn", "--config" in the command line). It is ours, so a plain kill
# ends it: a suite that runs an unguarded `vpn cleanup` or `vpn kill` kills
# it, where a real root OpenVPN would only survive thanks to the blocked sudo.
# The pattern the scripts use to find a running OpenVPN (src/vpn-validators);
# empty if that definition changed shape, which the test reports
OPENVPN_PATTERN=$(sed -n "s/^OPENVPN_PGREP_PATTERN='\(.*\)'$/\1/p" "$PROJECT_ROOT/src/vpn-validators")

start_fake_openvpn() {
    local dir="$WORK_DIR/fake-vpn" i
    [[ -n $OPENVPN_PATTERN ]] || return 1
    mkdir -p "$dir" && : > "$dir/profile.ovpn"
    bash -c 'exec -a "$0 --config $1" sleep 120' "$dir/openvpn" "$dir/profile.ovpn" &
    FAKE_VPN_PID=$!
    # Ready once the scripts' own pattern finds it (before the exec, the
    # command line is bash's and does not match)
    for ((i = 0; i < 50; i++)); do
        pgrep -f "$OPENVPN_PATTERN" | grep -qx "$FAKE_VPN_PID" && return 0
        sleep 0.1
    done
    return 1
}

stop_fake_openvpn() {
    if [[ -n $FAKE_VPN_PID ]]; then
        kill "$FAKE_VPN_PID" 2> /dev/null
    fi
    FAKE_VPN_PID=""
}

# The suites that run the real scripts (#250: they used to run `vpn cleanup`
# and `vpn kill` with the user's HOME and sudo, and on top of a live session
# that killed OpenVPN with the kill switch still up). Each suite runs
# standalone with stand-ins for the user's HOME, runtime directory and TMPDIR,
# and a sudo that only records.
USER_HOME="$WORK_DIR/user-home"
RUN_DIR="$WORK_DIR/user-run"
TMP_DIR="$WORK_DIR/tmp"
SUDO_ONLY="$WORK_DIR/sudo-only"
RUN_RC=0
RUN_OUT=""
run_suite_isolated() { # $1 = suite file
    rm -rf "$USER_HOME" "$RUN_DIR" "$TMP_DIR"
    mkdir -p "$USER_HOME" "$RUN_DIR" "$TMP_DIR" && chmod 700 "$RUN_DIR"
    : > "$CALLS"
    RUN_RC=0
    RUN_OUT=$(cd "$TESTS_DIR" && env -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_CACHE_HOME -u VPN_LIVE_TESTS \
        HOME="$USER_HOME" XDG_RUNTIME_DIR="$RUN_DIR" TMPDIR="$TMP_DIR" PATH="$SUDO_ONLY:$REAL_PATH" \
        timeout 120 bash "$TESTS_DIR/$1" 2>&1) || RUN_RC=$?
}

check_suite_left_alone() { # $1 = suite file, $2 = situation
    local why="exit $RUN_RC"
    [[ $RUN_RC -eq 124 ]] && why="timeout (exit 124)"
    [[ ! -s $CALLS ]]
    report $? "$1 $2: reaches no real sudo" "$(head -3 "$CALLS")"
    [[ -z $(find "$USER_HOME" "$RUN_DIR" -mindepth 1 -print -quit) ]]
    report $? "$1 $2: writes nothing into the user's HOME or runtime directory" \
        "$(find "$USER_HOME" "$RUN_DIR" -mindepth 1 | head -5)"
    [[ -z $(find "$TMP_DIR" -mindepth 1 -print -quit) ]]
    report $? "$1 $2: leaves nothing behind in TMPDIR" "$(find "$TMP_DIR" -mindepth 1 -maxdepth 1 | head -5)"
    [[ $RUN_RC -eq 0 ]]
    report $? "$1 $2: passes" "$why: $(grep -E 'FAIL|✗' <<< "$RUN_OUT" | head -5)"
}

test_suites_leave_running_vpn_and_home_alone() {
    local suite real_vpn=""
    [[ -n $OPENVPN_PATTERN ]]
    report $? "the OpenVPN pattern is read from src/vpn-validators" "OPENVPN_PGREP_PATTERN not found in the expected shape"
    # A real session on this machine would turn the no-VPN pass into another
    # VPN-running one; that pass is then skipped instead of proving nothing
    [[ -n $OPENVPN_PATTERN ]] && pgrep -f "$OPENVPN_PATTERN" > /dev/null 2>&1 && real_vpn=1
    mkdir -p "$SUDO_ONLY" && cp "$STUBS/sudo" "$SUDO_ONLY/"
    for suite in simple_regression_tests.sh integration_tests.sh e2e_tests.sh process_safety_tests.sh \
        cleanup_tests.sh health_command_functionality_tests.sh command_completion_tests.sh \
        emergency_reset_vs_cleanup_tests.sh unit/test_profile_cache.sh \
        test_vpn_utils.sh security/test_pid_validation.sh; do
        # With a VPN running: the guards must hold
        if start_fake_openvpn; then
            run_suite_isolated "$suite"
            kill -0 "$FAKE_VPN_PID" 2> /dev/null
            report $? "$suite (VPN running): leaves the running VPN alone" \
                "$(grep -iE 'cleanup|terminat' <<< "$RUN_OUT" | head -3)"
            stop_fake_openvpn
            check_suite_left_alone "$suite" "(VPN running)"
        else
            test_fail "$suite: fake OpenVPN did not start"
        fi
        # Without one, the real cleanup and kill run: the isolation alone must hold
        if [[ -n $real_vpn ]]; then
            test_pass "$suite (no VPN): skipped, a real VPN session is running on this machine"
            continue
        fi
        run_suite_isolated "$suite"
        check_suite_left_alone "$suite" "(no VPN)"
    done
}

# ---------------------------------------------------------------------------
# test_framework.sh: mocks must work, the environment must be isolated
# ---------------------------------------------------------------------------
# Runs shell code with the framework sourced, from the tests directory
with_framework() {
    (
        cd "$TESTS_DIR" || exit 1
        # shellcheck disable=SC1091
        source "$TESTS_DIR/test_framework.sh" > /dev/null 2>&1
        set +e
        eval "$1"
    )
}

test_mock_command_takes_effect() {
    local out
    out=$(with_framework '
        mock_command sudo "mocked sudo" 0 > /dev/null 2>&1
        echo "resolves=$(command -v sudo)"
        echo "output=$(sudo anything)"
        case ":$PATH:" in *:/tmp:*) echo "tmp_on_path=yes" ;; *) echo "tmp_on_path=no" ;; esac
    ')
    grep -q "^output=mocked sudo$" <<< "$out" && ! grep -q "^resolves=/usr" <<< "$out"
    report $? "mock_command sudo: \`sudo\` runs the mock" "$out"
    grep -q "tmp_on_path=no" <<< "$out"
    report $? "mocks live in a private directory, not /tmp on PATH" "$out"

    out=$(with_framework '
        mock_command echo-test "it'"'"'s \$HOME \"quoted\"" 3 > /dev/null 2>&1
        echo-test; echo "rc=$?"
    ')
    grep -qxF "it's \$HOME \"quoted\"" <<< "$out" && grep -q "^rc=3$" <<< "$out"
    report $? "mock output and exit code are kept exactly (quotes, \$, no expansion)" "$out"

    out=$(with_framework '
        before=$PATH
        mock_command ip "x" 0 > /dev/null 2>&1
        cleanup_mocks > /dev/null 2>&1
        [[ $PATH == "$before" ]] && echo "restored" || echo "PATH=$PATH"
    ')
    # (the framework's EXIT trap may log after the result line)
    grep -qx "restored" <<< "$out"
    report $? "cleanup_mocks restores PATH" "$out"
}

# This machine may have the tool's own WireGuard (#422) or an OpenVPN tunnel
# (#466) up
test_framework_hides_own_tunnels() {
    local out
    cat > "$WORK_DIR/machine-ip" << 'EOF'
#!/bin/bash
echo "1: lo: <LOOPBACK,UP>"
[[ $* == *" lo" ]] || echo "9: wgproton0: <POINTOPOINT,UP>
10: tun0: <POINTOPOINT,UP>
11: tun12: <POINTOPOINT,UP>
12: tunl0@NONE: <NOARP>"
EOF
    chmod +x "$WORK_DIR/machine-ip"
    out=$(
        export TEST_REAL_IP="$WORK_DIR/machine-ip"
        with_framework '
        setup_test_env > /dev/null 2>&1
        echo "resolves=$(command -v ip)"
        ip link show wgproton0 > /dev/null 2>&1; echo "own_rc=$?"
        echo "listed=$(ip -o link show | grep -c wgproton0)"
        ip link show tun0 > /dev/null 2>&1; echo "tun_rc=$?"
        echo "tuns=$(ip -o link show up | grep -cE "tun[0-9]")"
        echo "others=$(ip -o link show | grep -c "tunl0@")"
        ip -o link show lo | grep -q LOOPBACK; echo "lo_rc=$?"
    '
    )
    grep -q "^resolves=.*mocks" <<< "$out" && grep -qx "own_rc=1" <<< "$out" &&
        grep -qx "listed=0" <<< "$out" && grep -qx "lo_rc=0" <<< "$out"
    report $? "setup_test_env: ip hides this machine's wgproton0 and shows the rest" "$out"
    grep -qx "tun_rc=1" <<< "$out" && grep -qx "tuns=0" <<< "$out" && grep -qx "others=1" <<< "$out"
    report $? "setup_test_env: ip hides this machine's OpenVPN tunnels, and only those" "$out"
}

test_setup_test_env_isolated() {
    local out
    out=$(with_framework '
        setup_test_env > /dev/null 2>&1
        echo "home=$HOME"
        echo "state=${XDG_STATE_HOME:-}"
        echo "config=${XDG_CONFIG_HOME:-}"
        echo "tmp=$TEST_TEMP_DIR"
        echo "runtime_vpn=$(stat -c %a "$XDG_RUNTIME_DIR/vpn" 2> /dev/null)"
        sudo -n true 2> /dev/null && echo "sudo=ran" || echo "sudo=blocked"
        cleanup_test_env > /dev/null 2>&1
    ')
    local tmp
    tmp=$(sed -n 's/^tmp=//p' <<< "$out")
    [[ -n $tmp ]] && grep -q "^home=$tmp/" <<< "$out" && grep -q "^state=$tmp/" <<< "$out" &&
        grep -q "^config=$tmp/" <<< "$out" && ! grep -q "^home=$REAL_HOME$" <<< "$out"
    report $? "setup_test_env points HOME and XDG dirs into the test directory" "$out"
    grep -q "^sudo=blocked$" <<< "$out"
    report $? "setup_test_env blocks sudo unless a test mocks it" "$out"
    # Like a real session: the connector refuses a lock directory that is not 700
    grep -qx "runtime_vpn=700" <<< "$out"
    report $? "setup_test_env provides \$XDG_RUNTIME_DIR/vpn with mode 700" "$out"
}

# run_tests.sh sources every suite into one shell: a suite that leaves its
# isolated HOME, sudo guard or mocks behind changed the next suite's results
test_suites_do_not_leak_environment() {
    local fake_suite="$WORK_DIR/fake_suite.sh"
    cat > "$fake_suite" << 'EOF'
run_fake_suite() {
    setup_test_env
    mock_command ping "mocked" 0
}
EOF
    local out
    out=$(with_framework '
        VERBOSE=0
        eval "$(sed -n "/^run_test_suite() {/,/^}/p" "$TESTS_DIR/run_tests.sh")"
        before_home=$HOME before_path=$PATH
        run_test_suite "Fake" "'"$fake_suite"'" run_fake_suite > /dev/null 2>&1
        [[ $HOME == "$before_home" ]] && echo "home=restored" || echo "home=$HOME"
        [[ $PATH == "$before_path" ]] && echo "path=restored" || echo "path=$PATH"
    ')
    grep -qx "home=restored" <<< "$out" && grep -qx "path=restored" <<< "$out"
    report $? "run_test_suite restores HOME and PATH after each suite" "$out"

    out=$(with_framework '
        setup_test_env > /dev/null 2>&1; first=$TEST_TEMP_DIR
        setup_test_env > /dev/null 2>&1
        [[ -d $first ]] && echo "first=left" || echo "first=removed"
        cleanup_test_env > /dev/null 2>&1
    ')
    grep -qx "first=removed" <<< "$out"
    report $? "setup_test_env removes the test directory of the previous call" "$out"
}

# The unmocked e2e concurrent test ran the real connector against fixtures
test_fixture_connect_never_reaches_real_sudo() {
    local real_log="$REAL_HOME/.local/state/vpn/vpn_connect.log" before=0 after=0
    [[ -f $real_log ]] && before=$(wc -l < "$real_log")
    local out
    # Only run the connector once the framework guards sudo and isolates HOME;
    # otherwise this test would itself start a real OpenVPN
    out=$(REAL_HOME="$REAL_HOME" with_framework '
        setup_test_env > /dev/null 2>&1
        if [[ -z ${MOCK_DIR:-} || $(command -v sudo) != "$MOCK_DIR"/* || $HOME == "$REAL_HOME" ]]; then
            echo "openvpn=not-run (framework does not guard sudo / isolate HOME)"
            cleanup_test_env > /dev/null 2>&1
            exit 0
        fi
        LOCATIONS_DIR="$TEST_LOCATIONS_DIR" timeout 10 "$PROJECT_DIR/src/vpn-connector" connect se > /dev/null 2>&1
        echo "guard_log=$(cat "$MOCK_DIR/blocked.log" 2> /dev/null | tr "\n" ";")"
        pgrep -af "openvpn --config $TEST_TEMP_DIR" > /dev/null && echo "openvpn=started" || echo "openvpn=none"
        cleanup_test_env > /dev/null 2>&1
    ')
    [[ -f $real_log ]] && after=$(wc -l < "$real_log")
    grep -q "^openvpn=none$" <<< "$out" && ! grep -q "guard_log=.*openvpn" <<< "$out"
    report $? "connect against fixtures starts no OpenVPN" "$out"
    [[ $after -eq $before ]]
    report $? "fixture runs do not write to the real ~/.local/state/vpn logs" "real log: $before -> $after lines"
}

# Scripts in src/ preferred /usr/local/bin whenever the tool was installed,
# so on a developer machine the suite tested the installed release instead
# of the branch. Decoy libraries mounted over /usr/local/bin (user + mount +
# network namespace: nothing on the host changes) record any use.
test_src_scripts_never_load_installed_copy() {
    if [[ ! -d /usr/local/bin ]] || ! unshare -rmn true 2> /dev/null; then
        test_pass "src/ scripts load their own libraries (skipped: no /usr/local/bin or no user namespace)"
        return
    fi
    local decoys="$WORK_DIR/decoys" marker="$WORK_DIR/installed-used.log" f out
    mkdir -p "$decoys" "$WORK_DIR/home"
    for f in "$PROJECT_ROOT"/src/*; do
        printf '#!/bin/bash\necho "%s" >> "%s"\n' "$(basename "$f")" "$marker" > "$decoys/$(basename "$f")"
        chmod +x "$decoys/$(basename "$f")"
    done
    : > "$marker"
    out=$(HOME="$WORK_DIR/home" PATH="$STUBS:$REAL_PATH" unshare -rmn bash -c '
        mount -t tmpfs tmpfs /usr/local/bin && cp -a "$1"/. /usr/local/bin/ || exit 1
        for s in vpn vpn-manager vpn-connector vpn-kill-switch vpn-doctor; do
            timeout 10 "$2/$s" help > /dev/null 2>&1 < /dev/null
        done
        (unset VPN_DIR; source "$2/vpn-error-handler") > /dev/null 2>&1
        echo ran' _ "$decoys" "$PROJECT_ROOT/src" 2>&1)
    [[ $out == *ran* && ! -s $marker ]]
    report $? "src/ scripts load their own libraries, never the installed copy" \
        "out=$out; installed files used: $(sort -u "$marker" | tr '\n' ' ')"
}

# A failing sub-script must fail the unit suite and must not stop the
# sub-scripts after it (#287: with a live VPN, test_hardening.sh failed, the
# rest never ran and the summary still said 0 failed)
test_failed_sub_script_is_counted() {
    local proj="$WORK_DIR/runner_proj" rel
    mkdir -p "$proj/tests"
    cp "$TESTS_DIR/unit_tests.sh" "$TESTS_DIR/test_framework.sh" "$proj/tests/"
    ln -s "$PROJECT_ROOT/src" "$proj/src"
    # Every script unit_tests.sh runs becomes a stub that logs its own name;
    # only the hardening stub fails
    local -a subs=()
    # The list unit_tests.sh loops over, as the registration tests read it
    mapfile -t subs < <(sed -n '/local -a focused_suites=(/,/^    )/p' "$TESTS_DIR/unit_tests.sh" |
        grep -oE '^[[:space:]]+[A-Za-z0-9_/]+\.sh$' | tr -d ' ')
    for rel in "${subs[@]}"; do
        mkdir -p "$proj/tests/$(dirname "$rel")"
        printf '#!/bin/bash\necho %q >> "%s"\n' "$rel" "$WORK_DIR/sub_ran.log" > "$proj/tests/$rel"
    done
    printf 'echo "the-failing-check-FAIL-MARKER"\nexit 1\n' >> "$proj/tests/unit/test_hardening.sh"
    rm -f "$WORK_DIR/sub_ran.log"

    local out
    out=$(with_framework '
        VERBOSE=0 FAIL_FAST=0
        eval "$(sed -n "/^run_test_suite() {/,/^}/p" "$TESTS_DIR/run_tests.sh")"
        # Called as run_tests.sh calls it, in a condition
        if run_test_suite "Unit Tests" "'"$proj"'/tests/unit_tests.sh" run_unit_tests 2> /dev/null; then
            echo "suite_exit=0"
        else
            echo "suite_exit=1"
        fi
    ')
    grep -qx "suite_exit=1" <<< "$out"
    report $? "run_test_suite fails the unit suite when a sub-script fails" "$(tail -3 <<< "$out")"
    grep -qE "results: [0-9]+ passed, 1 failed" <<< "$out"
    report $? "the failing sub-script is counted in the suite's results" \
        "$(grep -E 'results:' <<< "$out")"
    local ran
    ran=$(sort -u "$WORK_DIR/sub_ran.log" 2> /dev/null | wc -l)
    [[ $ran -eq ${#subs[@]} ]]
    report $? "the sub-scripts after a failing one still run" "ran $ran of ${#subs[@]}"
    # Without VERBOSE the suite's output goes nowhere: what failed must still
    # show, or a CI failure can't be told apart from a flake (#327)
    grep -q "the-failing-check-FAIL-MARKER" <<< "$out"
    report $? "a failing sub-script's output is shown, also without VERBOSE" "$(tail -5 <<< "$out")"
}

# Suites that run the real scripts are only safe as long as something runs
# them: a file nothing runs drifts until it is unsafe or broken (#271)
test_isolated_suites_are_registered() {
    local suite focused
    # The list unit_tests.sh loops over, not any line that names the file
    focused=$(sed -n '/local -a focused_suites=(/,/^    )/p' "$TESTS_DIR/unit_tests.sh")
    for suite in cleanup_tests.sh health_command_functionality_tests.sh command_completion_tests.sh \
        emergency_reset_vs_cleanup_tests.sh unit/test_profile_cache.sh \
        test_vpn_utils.sh security/test_pid_validation.sh; do
        grep -qE "^[[:space:]]+${suite//./\\.}\$" <<< "$focused"
        report $? "$suite is run by unit_tests.sh" "not in the focused_suites list"
    done
}

# Every script under tests/ is run by the suite or CI, or is listed here as
# something run by hand on purpose. A new test file that nothing runs fails
# this test instead of quietly rotting (#273: 17 such files had piled up).
test_no_test_script_is_run_by_nothing() {
    # Library sourced by the suites; benchmark that prints timings (#272);
    # workflow check that runs the unit suite and pre-commit itself; Docker
    # runs (tests/smoke/README.md); the live WireGuard gate (#361, it brings
    # up a real tunnel)
    local -a by_hand=(
        live/wireguard-gate.sh
        live/dead-peer-gate.sh
        test_framework.sh
        benchmark_profile_cache.sh
        test_github_workflows.sh
        smoke/docker/run_docker_tests.sh
    )
    local focused file rel name f orphans="" missing=""
    focused=$(sed -n '/local -a focused_suites=(/,/^    )/p' "$TESTS_DIR/unit_tests.sh")
    # What each runner and CI names, comment lines left out. A runner naming
    # itself (usage text) does not count: its name must be in another one.
    local -A names_in=()
    for f in run_tests.sh unit_tests.sh integration_tests.sh smoke/run_smoke_tests.sh; do
        names_in[$f]=$(grep -vE '^[[:space:]]*#' "$TESTS_DIR/$f")
    done
    names_in[ci]=$(cat "$PROJECT_ROOT"/.github/workflows/*.yml 2> /dev/null | grep -vE '^[[:space:]]*#')
    while IFS= read -r file; do
        rel=${file#"$TESTS_DIR"/}
        name=$(basename "$file")
        [[ " ${by_hand[*]} " == *" $rel "* ]] && continue
        grep -qE "^[[:space:]]+${rel//./\\.}\$" <<< "$focused" && continue
        for f in "${!names_in[@]}"; do
            [[ $f == "$rel" ]] && continue
            grep -qE "/${name//./\\.}([\"' ]|\$)" <<< "${names_in[$f]}" && continue 2
        done
        orphans+=" $rel"
    done < <(find "$TESTS_DIR" -name '*.sh' -type f | sort)
    [[ -z $orphans ]]
    report $? "every script under tests/ is run by the suite or CI, or listed as run by hand" \
        "run by nothing:$orphans"
    for rel in "${by_hand[@]}"; do
        [[ -f $TESTS_DIR/$rel ]] || missing+=" $rel"
    done
    [[ -z $missing ]]
    report $? "the run-by-hand list names existing files only" "missing:$missing"
}

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}Test Suite Safety Tests${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

test_exit_codes_skipped_by_default
test_exit_codes_refuses_with_running_vpn
test_process_safety_skipped_with_running_vpn
test_suites_leave_running_vpn_and_home_alone
test_failed_sub_script_is_counted
test_isolated_suites_are_registered
test_no_test_script_is_run_by_nothing
test_mock_command_takes_effect
test_framework_hides_own_tunnels
test_setup_test_env_isolated
test_fixture_connect_never_reaches_real_sudo
test_suites_do_not_leak_environment
test_src_scripts_never_load_installed_copy

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
    exit 1
fi
exit 0
