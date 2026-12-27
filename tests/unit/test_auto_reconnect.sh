#!/bin/bash
# ABOUTME: Unit tests for VPN auto-reconnect security hardening (Issue #227)
# ABOUTME: Tests dispatcher hook, config management, state management, and security checks

# Source the test framework
TEST_DIR="$(dirname "$(realpath "$0")")"
source "$TEST_DIR/../test_framework.sh"

# PROJECT_DIR is set by test_framework.sh to project root
DISPATCHER_HOOK="$PROJECT_DIR/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"
# The recovery code 50 shares with the dead-peer watcher (#376)
RECOVERY_LIB="$PROJECT_DIR/src/vpn-recovery"
VPN_UTILS="$PROJECT_DIR/src/vpn-utils"
VPN_MANAGER="$PROJECT_DIR/src/vpn-manager"
VPN_CONNECTOR="$PROJECT_DIR/src/vpn-connector"
# shellcheck disable=SC2034  # KILL_SWITCH used by test functions for reference
KILL_SWITCH="$PROJECT_DIR/src/vpn-kill-switch"

# Test temp directory
TEST_STATE_DIR=""
TEST_CONFIG_DIR=""

setup_test_dirs() {
    TEST_STATE_DIR=$(mktemp -d)
    TEST_CONFIG_DIR=$(mktemp -d)
    export XDG_STATE_HOME="$TEST_STATE_DIR"
    export XDG_CONFIG_HOME="$TEST_CONFIG_DIR"
    mkdir -p "$TEST_CONFIG_DIR/vpn"
    mkdir -p "$TEST_STATE_DIR/vpn"
}

cleanup_test_dirs() {
    [[ -d "$TEST_STATE_DIR" ]] && rm -rf "$TEST_STATE_DIR"
    [[ -d "$TEST_CONFIG_DIR" ]] && rm -rf "$TEST_CONFIG_DIR"
    unset XDG_STATE_HOME
    unset XDG_CONFIG_HOME
}

# ============================================================================
# DISPATCHER HOOK TESTS
# ============================================================================

test_dispatcher_hook_exists() {
    start_test "Dispatcher hook exists in etc/NetworkManager/dispatcher.d/"

    if [[ -f "$DISPATCHER_HOOK" ]]; then
        log_test "PASS" "$CURRENT_TEST: Hook file found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Hook not found at $DISPATCHER_HOOK"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_executable() {
    start_test "Dispatcher hook is executable"

    if [[ -x "$DISPATCHER_HOOK" ]]; then
        log_test "PASS" "$CURRENT_TEST: Hook has executable permissions"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Hook is not executable"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_has_aboutme() {
    start_test "Dispatcher hook has ABOUTME header comments"

    local aboutme_count
    aboutme_count=$(grep -c "^# ABOUTME:" "$DISPATCHER_HOOK" 2>/dev/null || echo 0)

    if [[ $aboutme_count -ge 2 ]]; then
        log_test "PASS" "$CURRENT_TEST: Found $aboutme_count ABOUTME comments"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Expected 2+ ABOUTME comments, found $aboutme_count"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_validates_interface() {
    start_test "Dispatcher hook validates interface name format"

    # Check for interface validation regex
    if grep -q '\[a-zA-Z0-9_-\]' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST: Interface validation found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Interface validation not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_validates_action() {
    start_test "Dispatcher hook whitelists actions (up|connectivity-change)"

    if grep -q 'up|connectivity-change' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST: Action whitelist found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Action whitelist not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_checks_kill_switch() {
    start_test "Dispatcher hook requires kill switch enabled"

    if grep -q 'is-enabled' "$DISPATCHER_HOOK" && grep -q 'kill.*switch' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST: Kill switch check found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Kill switch check not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_uses_flock() {
    start_test "Dispatcher hook uses flock for exclusive locking"

    if grep -q 'flock' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST: flock usage found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: flock not used"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_checks_cooldown() {
    start_test "Dispatcher hook implements cooldown between attempts"

    if grep -q 'COOLDOWN' "$DISPATCHER_HOOK" && grep -q 'elapsed' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST: Cooldown logic found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Cooldown logic not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_checks_max_attempts() {
    start_test "Dispatcher hook enforces max attempts per window"

    if grep -q 'MAX_ATTEMPTS' "$DISPATCHER_HOOK" && grep -q 'recent_attempts' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST: Max attempts logic found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Max attempts logic not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_rejects_symlinks() {
    start_test "Dispatcher hook rejects symlink profiles (security)"

    if grep -q '\-L.*profile' "$RECOVERY_LIB"; then
        log_test "PASS" "$CURRENT_TEST: Symlink rejection found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Symlink rejection not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_validates_profile_path() {
    start_test "Dispatcher hook validates profile is in allowed directories"

    if grep -q 'allowed.directories\|config_locations\|/etc/openvpn' "$RECOVERY_LIB"; then
        log_test "PASS" "$CURRENT_TEST: Path validation found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Path validation not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_dispatcher_hook_checks_integrity_hash() {
    start_test "Dispatcher hook validates profile integrity (SHA256)"

    if grep -q 'sha256sum' "$RECOVERY_LIB" && grep -q 'LAST_PROFILE_HASH' "$RECOVERY_LIB" &&
        grep -q '^LAST_PROFILE_HASH=' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST: Integrity checking found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Integrity checking not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

# ============================================================================
# CONFIG MANAGEMENT TESTS
# ============================================================================

test_config_command_exists() {
    start_test "vpn-manager config command exists"

    if grep -q '"config"' "$VPN_MANAGER" || grep -q 'config.*cfg' "$VPN_MANAGER"; then
        log_test "PASS" "$CURRENT_TEST: Config command found in vpn-manager"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Config command not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_config_auto_reconnect_on() {
    start_test "vpn config auto-reconnect on enables setting"

    setup_test_dirs

    # Run the config command
    "$VPN_MANAGER" config auto-reconnect on >/dev/null 2>&1

    local config_file="$TEST_CONFIG_DIR/vpn/config"
    if [[ -f "$config_file" ]] && grep -q "AUTO_RECONNECT=true" "$config_file"; then
        log_test "PASS" "$CURRENT_TEST: AUTO_RECONNECT=true set in config"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: AUTO_RECONNECT not set correctly"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi

    cleanup_test_dirs
}

test_config_auto_reconnect_off() {
    start_test "vpn config auto-reconnect off disables setting"

    setup_test_dirs

    # Enable first, then disable
    "$VPN_MANAGER" config auto-reconnect on >/dev/null 2>&1
    "$VPN_MANAGER" config auto-reconnect off >/dev/null 2>&1

    local config_file="$TEST_CONFIG_DIR/vpn/config"
    if [[ -f "$config_file" ]] && grep -q "AUTO_RECONNECT=false" "$config_file"; then
        log_test "PASS" "$CURRENT_TEST: AUTO_RECONNECT=false set in config"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: AUTO_RECONNECT not set correctly"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi

    cleanup_test_dirs
}

test_config_file_has_secure_permissions() {
    start_test "Config file has secure permissions (600)"

    setup_test_dirs

    "$VPN_MANAGER" config auto-reconnect on >/dev/null 2>&1

    local config_file="$TEST_CONFIG_DIR/vpn/config"
    if [[ -f "$config_file" ]]; then
        local perms
        perms=$(stat -c %a "$config_file" 2>/dev/null)
        if [[ "$perms" == "600" ]]; then
            log_test "PASS" "$CURRENT_TEST: Config file has 600 permissions"
            TESTS_PASSED=$((TESTS_PASSED + 1))
        else
            log_test "FAIL" "$CURRENT_TEST: Config file has $perms permissions, expected 600"
            FAILED_TESTS+=("$CURRENT_TEST")
            TESTS_FAILED=$((TESTS_FAILED + 1))
        fi
    else
        log_test "FAIL" "$CURRENT_TEST: Config file not created"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi

    cleanup_test_dirs
}

# ============================================================================
# STATE MANAGEMENT TESTS
# ============================================================================

test_save_reconnect_state_function_exists() {
    start_test "save_reconnect_state function exists in vpn-connector"

    if grep -q 'save_reconnect_state()' "$VPN_CONNECTOR"; then
        log_test "PASS" "$CURRENT_TEST: Function found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Function not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_save_reconnect_state_saves_profile() {
    start_test "save_reconnect_state saves profile path"

    if grep -q 'last_profile' "$VPN_CONNECTOR" && grep -q 'state_dir' "$VPN_CONNECTOR"; then
        log_test "PASS" "$CURRENT_TEST: Profile saving logic found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Profile saving logic not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_save_reconnect_state_saves_hash() {
    start_test "save_reconnect_state saves SHA256 hash"

    if grep -q 'sha256sum' "$VPN_CONNECTOR" && grep -q 'last_profile.sha256' "$VPN_CONNECTOR"; then
        log_test "PASS" "$CURRENT_TEST: Hash saving logic found"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Hash saving logic not found"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_handle_connection_success_calls_save_state() {
    start_test "handle_connection_success calls save_reconnect_state"

    # The whole function body, not a fixed number of lines after its name
    if grep -q 'save_reconnect_state' < <(sed -n '/^handle_connection_success() {/,/^}/p' "$VPN_CONNECTOR"); then
        log_test "PASS" "$CURRENT_TEST: State saving called on success"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: State saving not called on success"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

# ============================================================================
# SECURITY REQUIREMENTS TESTS
# ============================================================================

test_security_auto_reconnect_disabled_by_default() {
    start_test "Auto-reconnect is disabled by default"

    if grep -q 'AUTO_RECONNECT.*false\|AUTO_RECONNECT="false"' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST: Default is disabled"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Default should be disabled"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_security_default_cooldown_30s() {
    start_test "Default cooldown is 30 seconds"

    if grep -q 'DEFAULT_COOLDOWN=30' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST: Default cooldown is 30s"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Default cooldown not 30s"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_security_default_max_attempts_3() {
    start_test "Default max attempts is 3"

    if grep -q 'DEFAULT_MAX_ATTEMPTS=3' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST: Default max attempts is 3"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Default max attempts not 3"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_security_logs_security_events() {
    start_test "Dispatcher hook logs security events"

    local security_logs
    security_logs=$(grep -c 'SECURITY' "$DISPATCHER_HOOK" 2>/dev/null || echo 0)

    if [[ $security_logs -ge 3 ]]; then
        log_test "PASS" "$CURRENT_TEST: Found $security_logs security log statements"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: Expected 3+ security logs, found $security_logs"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

# Run the hook's real check_kill_switch with a stubbed kill switch, VPN health
# check and logger. Prints "rc=<status>", then every logged event, then
# "health-checked" if vpn_is_healthy was called.
# $1: kill switch is-enabled exit status, $2: vpn_is_healthy exit status
run_check_kill_switch() {
    local ks_status="$1" healthy_status="$2"
    local work
    work=$(mktemp -d)
    printf '#!/bin/sh\nexit %s\n' "$ks_status" > "$work/kill-switch"
    chmod +x "$work/kill-switch"

    if ! grep -q '^check_kill_switch() {$' "$DISPATCHER_HOOK"; then
        echo "check_kill_switch() not found in $DISPATCHER_HOOK"
        rm -rf "$work"
        return
    fi

    (
        # shellcheck disable=SC1090  # function extracted from the hook under test
        source <(sed -n '/^check_kill_switch() {$/,/^}$/p' "$DISPATCHER_HOOK")
        # shellcheck disable=SC2034  # read by the sourced check_kill_switch
        KILL_SWITCH="$work/kill-switch"
        # shellcheck disable=SC2034
        REAL_HOME="$work"
        log_event() { printf '%s %s\n' "$1" "$2" >> "$work/events"; }
        # The test's kill switch is the user's own file; trusted_exec has its
        # own tests (test_dispatcher_trust_checks)
        trusted_exec() { [[ -x $1 ]]; }
        vpn_is_healthy() {
            touch "$work/health-checked"
            return "$healthy_status"
        }
        rc=0
        check_kill_switch || rc=$?
        echo "rc=$rc"
        cat "$work/events" 2> /dev/null || true
        [[ -e "$work/health-checked" ]] && echo "health-checked"
    )
    rm -rf "$work"
}

assert_check_kill_switch() {
    local name="$1" ks_status="$2" healthy_status="$3" expected="$4"
    start_test "$name"

    local output
    output=$(run_check_kill_switch "$ks_status" "$healthy_status")

    if [[ "$output" == "$expected" ]]; then
        log_test "PASS" "$CURRENT_TEST"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: expected '$expected', got '$output'"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_kill_switch_off_vpn_healthy_logs_info() {
    assert_check_kill_switch "Kill switch off, VPN healthy: no reconnect, INFO not SECURITY" \
        1 0 $'rc=1\nINFO Kill switch not enabled; VPN up, no reconnect needed\nhealth-checked'
}

test_kill_switch_off_vpn_down_logs_refusal() {
    assert_check_kill_switch "Kill switch off, VPN down: refusal logged" \
        1 1 $'rc=1\nSECURITY Auto-reconnect blocked: kill switch not enabled\nhealth-checked'
}

test_kill_switch_on_passes_silently() {
    assert_check_kill_switch "Kill switch on: passes, nothing logged, health not checked" \
        0 1 "rc=0"
}

# Run the real vpn_is_healthy (vpn-utils, shared by the dispatcher hooks)
# against a fake /proc, PID file and
# interface list; prints "rc=<status>". Nothing real is inspected, so the
# result does not depend on a VPN this machine may have up.
# $1: PID file ("trusted", "missing", "user-owned", "symlink")
# $2: the PID's process ("ours", "stale" (none), "other-config", "not-openvpn",
#     "user-run" (ours, but not running as root))
# $3: tun0 ("up", "down", "missing")
# $4: WireGuard ("none", "foreign")
# HEALTH_FN (optional): the function to call instead, e.g. openvpn_is_ours
run_vpn_is_healthy() {
    local pidfile_state="$1" process="$2" tun0="$3" wg="$4"
    local work
    work=$(mktemp -d)
    mkdir -p "$work/bin" "$work/proc"

    local fn="${HEALTH_FN:-vpn_is_healthy}"
    if ! grep -q "^$fn() {\$" "$VPN_UTILS"; then
        echo "$fn() not found in $VPN_UTILS"
        rm -rf "$work"
        return
    fi

    local pid=4242 profile="/run/protonvpn-manager-session/profile.ovpn"
    case "$pidfile_state" in
        trusted | user-owned) echo "$pid" > "$work/openvpn.pid" ;;
        symlink)
            echo "$pid" > "$work/elsewhere.pid"
            ln -s "$work/elsewhere.pid" "$work/openvpn.pid"
            ;;
    esac
    # stat -c %u: the PID file's owner, or the process's (its /proc dir)
    local owner=0 proc_owner=0
    [[ $pidfile_state == user-owned ]] && owner=1000
    [[ $process == user-run ]] && proc_owner=1000
    cat > "$work/bin/stat" << STUB
#!/bin/bash
[[ \$* == *"$work/proc/"* ]] && echo $proc_owner || echo $owner
STUB

    case "$process" in
        ours | other-config | not-openvpn | user-run)
            mkdir -p "$work/proc/$pid"
            local comm=openvpn config="$profile"
            [[ $process == not-openvpn ]] && comm="sleep"
            [[ $process == other-config ]] && config=/etc/openvpn/client/work.conf
            echo "$comm" > "$work/proc/$pid/comm"
            printf '/usr/bin/openvpn\0--config\0%s\0--daemon\0' "$config" > "$work/proc/$pid/cmdline"
            ;;
    esac

    # ip: tun0's state, and any WireGuard interface
    local tun_line="" wg_line=""
    [[ $tun0 == up ]] && tun_line="28: tun0: <POINTOPOINT,NOARP,UP,LOWER_UP> mtu 1500"
    [[ $tun0 == down ]] && tun_line="28: tun0: <POINTOPOINT,NOARP> mtu 1500"
    [[ $wg == foreign ]] && wg_line="9: wg0: <POINTOPOINT,NOARP,UP,LOWER_UP> mtu 1420"
    cat > "$work/bin/ip" << STUB
#!/bin/bash
args="\$*"
if [[ \$args == *"type wireguard"* ]]; then
    [[ -n "$wg_line" ]] && echo "$wg_line"
    exit 0
fi
if [[ \$args == *tun0* ]]; then
    [[ -z "$tun_line" ]] && exit 1
    # "up" lists the interface only when it is administratively up
    [[ \$args == *" up"* && "$tun_line" != *",UP,"* ]] && exit 0
    echo "$tun_line"
    exit 0
fi
exit 0
STUB
    # wg and pgrep: a foreign WireGuard tunnel, and an openvpn running somewhere
    printf '#!/bin/sh\n[ "%s" = foreign ] && echo "interface: wg0"\nexit 0\n' "$wg" > "$work/bin/wg"
    printf '#!/bin/sh\necho 999\nexit 0\n' > "$work/bin/pgrep"
    chmod +x "$work/bin/"*

    (
        # The hook's own shell options
        set -euo pipefail
        # As the hooks do: source the library, then set the fixed constants
        # shellcheck source=src/vpn-utils
        source "$VPN_UTILS"
        # shellcheck disable=SC2034  # read by the sourced vpn_is_healthy
        VPN_PID_FILE="$work/openvpn.pid"
        # shellcheck disable=SC2034
        VPN_PROC_DIR="$work/proc"
        # shellcheck disable=SC2034
        VPN_SESSION_PROFILE="$profile"
        # shellcheck disable=SC2034
        VPN_TUNNEL_INTERFACE=tun0
        PATH="$work/bin:$PATH"
        # Called as the hook calls it: as an if condition
        if "$fn" > /dev/null 2>&1; then
            echo "rc=0"
        else
            echo "rc=1"
        fi
    )
    rm -rf "$work"
}

assert_vpn_is_healthy() {
    local name="$1" expected="$2"
    shift 2
    start_test "$name"

    local output
    output=$(run_vpn_is_healthy "$@")

    if [[ "$output" == "rc=$expected" ]]; then
        log_test "PASS" "$CURRENT_TEST"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: expected 'rc=$expected', got '$output'"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_vpn_is_healthy_only_for_this_tools_vpn() {
    assert_vpn_is_healthy "Healthy: this tool's openvpn (root PID file) and tun0 up" 0 \
        trusted ours up none
    assert_vpn_is_healthy "Not healthy: stale openvpn PID file, no process, no tun0" 1 \
        trusted stale missing none
    assert_vpn_is_healthy "Not healthy: this tool's openvpn alive but no tun0" 1 \
        trusted ours missing none
    assert_vpn_is_healthy "Not healthy: tun0 exists but is down" 1 \
        trusted ours down none
    assert_vpn_is_healthy "Not healthy: a foreign tun0 and some openvpn, no PID file" 1 \
        missing stale up none
    assert_vpn_is_healthy "Not healthy: the PID is an openvpn with another config" 1 \
        trusted other-config up none
    assert_vpn_is_healthy "Not healthy: the PID is not openvpn" 1 \
        trusted not-openvpn up none
    assert_vpn_is_healthy "Not healthy: a PID file not owned by root" 1 \
        user-owned ours up none
    assert_vpn_is_healthy "Not healthy: a symlinked PID file" 1 \
        symlink ours up none
    assert_vpn_is_healthy "Not healthy: only a foreign WireGuard interface" 1 \
        missing stale missing foreign
    assert_vpn_is_healthy "Not healthy: a foreign WireGuard interface and no tun0" 1 \
        trusted ours missing foreign
    assert_vpn_is_healthy "Not healthy: tun0 up but the PID file's process is gone" 1 \
        trusted stale up none
    assert_vpn_is_healthy "Not healthy: the PID is an openvpn a user runs (reused PID)" 1 \
        trusted user-run up none
}

# openvpn_is_ours: vpn_is_healthy without its "tunnel is up" step (#294).
# After a resume tun0 is DOWN while this tool's OpenVPN still runs, which is
# exactly when the server route hook must act.
test_openvpn_is_ours() {
    HEALTH_FN=openvpn_is_ours assert_vpn_is_healthy "Ours: this tool's openvpn, tun0 up" 0 \
        trusted ours up none
    HEALTH_FN=openvpn_is_ours assert_vpn_is_healthy "Ours: this tool's openvpn, tun0 down (after resume)" 0 \
        trusted ours down none
    HEALTH_FN=openvpn_is_ours assert_vpn_is_healthy "Ours: this tool's openvpn, no tun0" 0 \
        trusted ours missing none
    HEALTH_FN=openvpn_is_ours assert_vpn_is_healthy "Not ours: stale PID file" 1 \
        trusted stale down none
    HEALTH_FN=openvpn_is_ours assert_vpn_is_healthy "Not ours: no PID file" 1 \
        missing stale up none
    HEALTH_FN=openvpn_is_ours assert_vpn_is_healthy "Not ours: openvpn with another config" 1 \
        trusted other-config down none
    HEALTH_FN=openvpn_is_ours assert_vpn_is_healthy "Not ours: the PID is not openvpn" 1 \
        trusted not-openvpn down none
    HEALTH_FN=openvpn_is_ours assert_vpn_is_healthy "Not ours: PID file not owned by root" 1 \
        user-owned ours down none
    HEALTH_FN=openvpn_is_ours assert_vpn_is_healthy "Not ours: symlinked PID file" 1 \
        symlink ours down none
    HEALTH_FN=openvpn_is_ours assert_vpn_is_healthy "Not ours: an openvpn a user runs" 1 \
        trusted user-run down none

    start_test "a WireGuard setup in progress stops the hook before any reconnect step (#360)"
    local main_body
    main_body=$(sed -n '/^main() {$/,/^}$/p' "$DISPATCHER_HOOK")
    if grep -q 'session_setup_in_progress' <<< "$main_body" &&
        [[ $(grep -n 'session_setup_in_progress' <<< "$main_body" | head -1 | cut -d: -f1) -lt $(grep -n 'check_kill_switch' <<< "$main_body" | head -1 | cut -d: -f1) ]]; then
        log_test "PASS" "$CURRENT_TEST"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi

    start_test "vpn_is_healthy is the ownership check plus the tunnel check"
    local body owner
    body=$(sed -n '/^vpn_is_healthy() {$/,/^}$/p' "$VPN_UTILS")
    # vpn_is_ours: openvpn_is_ours for OpenVPN, wg_is_ours for WireGuard (#360)
    owner=$(sed -n '/^vpn_is_ours() {$/,/^}$/p' "$VPN_UTILS")
    if grep -q 'vpn_is_ours || return 1' <<< "$body" && grep -q 'openvpn_is_ours' <<< "$owner" &&
        grep -q 'export -f openvpn_is_ours' "$VPN_UTILS" && grep -q 'export -f vpn_is_ours' "$VPN_UTILS"; then
        log_test "PASS" "$CURRENT_TEST"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: vpn_is_healthy must call vpn_is_ours (openvpn_is_ours for OpenVPN), and they must be exported"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

# The health check lives in vpn-utils, shared with 40-vpn-dns-repair; the
# reconnect hook keeps its fixed constants and uses the shared function
test_vpn_is_healthy_shared() {
    start_test "vpn_is_healthy is shared from vpn-utils, not defined in the hook"
    if ! grep -q '^vpn_is_healthy() {$' "$DISPATCHER_HOOK" &&
        grep -q '^vpn_is_healthy() {$' "$VPN_UTILS" &&
        grep -q '^VPN_PID_FILE="/var/run/openvpn.pid"$' "$DISPATCHER_HOOK"; then
        log_test "PASS" "$CURRENT_TEST"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

# The hook runs as root: it sources only the installed, root-owned
# vpn-utils, never a development checkout found next to it (#299)
test_dispatcher_no_dev_fallback() {
    local name ok source_line check_line
    for name in "no development-mode fallback (no realpath, no src/ next to the hook)" \
        "VPN_DIR is fixed to /usr/local/bin" \
        "vpn-utils is sourced once, from VPN_DIR, after a root-ownership check" \
        "missing installed files: the hook exits quietly"; do
        start_test "Dispatcher: $name"
        ok=1
        case "$name" in
            "no development-mode fallback"*)
                ! grep -qE 'realpath|/src"?$|Development mode' "$DISPATCHER_HOOK" || ok=0
                ;;
            "VPN_DIR is fixed"*)
                [[ $(grep -c '^ *VPN_DIR=' "$DISPATCHER_HOOK") -eq 1 ]] &&
                    grep -qx 'VPN_DIR=/usr/local/bin' "$DISPATCHER_HOOK" || ok=0
                ;;
            "vpn-utils is sourced once"*)
                source_line=$(grep -nx 'source "$VPN_DIR/vpn-utils"' "$DISPATCHER_HOOK" | cut -d: -f1)
                check_line=$(grep -nx 'root_owned_safe "$VPN_DIR" && root_owned_safe "$VPN_DIR/vpn-utils" || exit 0' "$DISPATCHER_HOOK" | cut -d: -f1)
                [[ $(grep -c '^source .*vpn-utils' "$DISPATCHER_HOOK") -eq 1 ]] &&
                    grep -qx 'source "$VPN_DIR/vpn-utils"' "$DISPATCHER_HOOK" &&
                    grep -q '^root_owned_safe() {$' "$DISPATCHER_HOOK" &&
                    [[ -n $check_line && -n $source_line && $check_line -lt $source_line ]] || ok=0
                ;;
            "missing installed files"*)
                grep -qx '\[\[ -f $VPN_DIR/vpn-utils \]\] || exit 0' "$DISPATCHER_HOOK" || ok=0
                ;;
        esac
        if [[ $ok -eq 1 ]]; then
            log_test "PASS" "$CURRENT_TEST"
            TESTS_PASSED=$((TESTS_PASSED + 1))
        else
            log_test "FAIL" "$CURRENT_TEST"
            FAILED_TESTS+=("$CURRENT_TEST")
            TESTS_FAILED=$((TESTS_FAILED + 1))
        fi
    done
}

# root_owned_safe and trusted_exec: what the root hook trusts enough to
# source or run (#299). Each case: "<stat says: uid mode>:<path kind>:<expected y/n>"
test_dispatcher_trust_checks() {
    local work fn spec out
    work=$(mktemp -d)
    mkdir -p "$work/bin"
    # stat reports the owner and mode from $work/owner_mode
    printf '#!/bin/bash\ncat "%s/owner_mode"\n' "$work" > "$work/bin/stat"
    chmod +x "$work/bin/stat"
    touch "$work/file" "$work/plain"
    chmod 755 "$work/file"
    chmod 644 "$work/plain"
    mkdir "$work/dir"
    ln -s "$work/file" "$work/link"
    for fn in root_owned_safe trusted_exec; do
        for spec in "0 755:file:y" "0 700:file:y" "0 644:file:y" "0 775:file:n" "0 757:file:n" \
            "0 777:file:n" "1000 755:file:n" "0 755:link:n" "0 755:missing:n" \
            "0 755:dir:dirres" "0 755:plain:plainres"; do
            local expect=${spec##*:}
            if [[ $expect == dirres ]]; then
                [[ $fn == root_owned_safe ]] && expect=y || expect=n
            elif [[ $expect == plainres ]]; then
                [[ $fn == root_owned_safe ]] && expect=y || expect=n
            elif [[ $fn == trusted_exec && $spec == "0 644:file:y" ]]; then
                expect=y # the mode stat reports; the file itself is executable
            fi
            out=$(env PATH="$work/bin:/usr/bin:/bin" bash -c '
                hook=$1 work=$2 fn=$3 owner_mode=$4 kind=$5
                # shellcheck disable=SC1090
                source <(sed -n "/^root_owned_safe() {\$/,/^}\$/p; /^trusted_exec() {\$/,/^}\$/p" "$hook")
                echo "$owner_mode" > "$work/owner_mode"
                if "$fn" "$work/$kind"; then echo y; else echo n; fi
            ' _ "$DISPATCHER_HOOK" "$work" "$fn" "${spec%%:*}" "$(cut -d: -f2 <<< "$spec")" 2> /dev/null)
            start_test "Dispatcher: $fn with stat '${spec%%:*}' on a $(cut -d: -f2 <<< "$spec") -> $expect"
            if [[ $out == "$expect" ]]; then
                log_test "PASS" "$CURRENT_TEST"
                TESTS_PASSED=$((TESTS_PASSED + 1))
            else
                log_test "FAIL" "$CURRENT_TEST: got '$out'"
                FAILED_TESTS+=("$CURRENT_TEST")
                TESTS_FAILED=$((TESTS_FAILED + 1))
            fi
        done
    done
    rm -rf "$work"

    # Every program the hook runs as root goes through trusted_exec
    local var bare
    start_test "Dispatcher: vpn-kill-switch, vpn-manager and vpn-connector are run only after trusted_exec"
    bare=$(grep -nE '\-x "?\$(KILL_SWITCH|VPN_MANAGER|VPN_CONNECTOR)' "$DISPATCHER_HOOK" "$RECOVERY_LIB" || true)
    local ok=1
    [[ -z $bare ]] || ok=0
    # The kill switch is run by 50; vpn-manager and vpn-connector by the
    # reconnect in vpn-recovery (#376)
    grep -q 'trusted_exec "\$KILL_SWITCH"' "$DISPATCHER_HOOK" || ok=0
    for var in VPN_MANAGER VPN_CONNECTOR; do
        grep -q "trusted_exec \"\\\$$var\"" "$RECOVERY_LIB" || ok=0
    done
    if [[ $ok -eq 1 ]]; then
        log_test "PASS" "$CURRENT_TEST"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: bare -x checks: $bare"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

# --- #308: tell a wedged tunnel from a recovering one -----------------------
# Run the hook's flow functions with stubs; every stub appends to a trace.
# Args: $1 = shell code run after the stubs (e.g. "reconnect_after_check down")
# Env knobs (files in $W): healthy, probe_rc, ours, grace, busy_lock, cooldown_ok
run_flow() {
    local W=$1
    shift
    env -i PATH=/usr/bin:/bin W="$W" HOOK="$DISPATCHER_HOOK" LIB="$RECOVERY_LIB" CODE="$1" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source <(sed -n "/^[a-z_]*() {\$/,/^}\$/p" "$HOOK" "$LIB")
        RUN_DIR=$W/run
        SERVER_ROUTE_LOCK=$RUN_DIR/server-route.lock
        RESTORED_FILE=$RUN_DIR/server-route.restored
        VPN_PID_FILE=$W/openvpn.pid
        VPN_TUNNEL_INTERFACE=tun0
        GRACE=90
        trace() { echo "$*" >> "$W/trace"; }
        log_event() { trace "log $1 $2"; }
        vpn_is_healthy() { trace health; [[ -e $W/healthy ]]; }
        tunnel_gateway_probe() { trace "probe $1"; return "$(cat "$W/probe_rc" 2> /dev/null || echo 0)"; }
        openvpn_is_ours() { [[ -e $W/ours ]]; }
        openvpn_pid_read() { tr -cd "0-9" < "$1"; }
        restore_grace_active() { trace "grace-check $1 $2 $3"; [[ -e $W/grace ]]; }
        acquire_lock() { trace lock; }
        check_cooldown() { trace cooldown; [[ ! -e $W/cooldown_blocks ]]; }
        validate_profile() { trace validate; echo /p.ovpn; }
        attempt_reconnect() { trace "reconnect $1"; }
        eval "$CODE"
    ' 2>&1
}

new_flow() {
    local W
    W=$(mktemp -d)
    mkdir -p "$W/run"
    echo 4242 > "$W/openvpn.pid"
    touch "$W/ours"
    echo "$W"
}

assert_flow() {
    local name=$1 ok=$2 detail=$3
    start_test "$name"
    if [[ $ok == yes ]]; then
        log_test "PASS" "$CURRENT_TEST"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: $detail"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

test_reconnect_decision() {
    local W out
    W=$(new_flow)
    touch "$W/healthy"
    out=$(run_flow "$W" 'reconnect_decision')
    assert_flow "#308 decision: healthy tunnel, probe answers -> healthy" "$([[ $out == healthy ]] && echo yes)" "$out"
    echo 2 > "$W/probe_rc"
    out=$(run_flow "$W" 'reconnect_decision')
    assert_flow "#308 decision: healthy tunnel, probe inconclusive -> healthy (never reconnect on doubt)" "$([[ $out == healthy ]] && echo yes)" "$out"
    echo 1 > "$W/probe_rc"
    out=$(run_flow "$W" 'reconnect_decision')
    assert_flow "#308 decision: tunnel up but the probe fails -> wedged" "$([[ $out == wedged ]] && echo yes)" "$out"
    rm -f "$W/healthy" "$W/trace"
    out=$(run_flow "$W" 'reconnect_decision')
    assert_flow "#308 decision: unhealthy -> down, without probing" \
        "$([[ $out == down ]] && ! grep -q probe "$W/trace" && echo yes)" "$out; $(cat "$W/trace")"
    touch "$W/healthy"
    rm -f "$W/probe_rc"
    out=$(run_flow "$W" 'unset -f tunnel_gateway_probe; reconnect_decision')
    assert_flow "#308 decision: an older vpn-utils without the probe -> today's rule (healthy)" "$([[ $out == healthy ]] && echo yes)" "$out"
    rm -f "$W/trace"
    run_flow "$W" 'unset -f openvpn_pid_read; touch "$W/grace"; reconnect_after_check down' > /dev/null
    out=$(tr '\n' '|' < "$W/trace")
    assert_flow "#308 flow: an older vpn-utils without openvpn_pid_read -> no grace, reconnects as before" \
        "$([[ $out == *"reconnect /p.ovpn"* ]] && echo yes)" "$out"
    rm -f "$W/grace"
    rm -rf "$W"
}

test_reconnect_after_check_order() {
    local W out
    W=$(new_flow)
    run_flow "$W" 'reconnect_after_check down' > /dev/null
    out=$(tr '\n' '|' < "$W/trace")
    assert_flow "#308 flow: lock, grace check, cooldown, validate, reconnect - in that order" \
        "$([[ $out == "lock|grace-check $W/run/server-route.restored 90 4242|cooldown|validate|reconnect /p.ovpn|" ]] && echo yes)" "$out"

    # With a session record (#356) the grace is keyed on the session's
    # start, as 41 writes it, for either protocol
    : > "$W/trace"
    run_flow "$W" 'source <(sed -n "/^vpn_is_ours() {/,/^}/p; /^session_token() {/,/^}/p" "${HOOK%/etc/*}/src/vpn-utils"); declare -gA SESSION_RECORD=([version]=1 [protocol]=openvpn [interface]=tun0 [started]=1797400000 [state]=up); reconnect_after_check down' > /dev/null
    out=$(tr '\n' '|' < "$W/trace")
    assert_flow "#356 flow: with a session record the grace check uses the session's start" \
        "$([[ $out == *"grace-check $W/run/server-route.restored 90 1797400000|"* ]] && echo yes)" "$out"

    : > "$W/trace"
    touch "$W/grace"
    run_flow "$W" 'reconnect_after_check down' > /dev/null
    out=$(tr '\n' '|' < "$W/trace")
    assert_flow "#308 flow: within the grace after a restore -> logged, no reconnect" \
        "$([[ $out == *"Recovering after a server route restore"* && $out != *reconnect\ /p* && $out != *cooldown* ]] && echo yes)" "$out"

    : > "$W/trace"
    rm -f "$W/ours"
    run_flow "$W" 'reconnect_after_check down' > /dev/null
    out=$(tr '\n' '|' < "$W/trace")
    assert_flow "#308 flow: a grace record but not this tool's OpenVPN -> reconnects" \
        "$([[ $out == *"reconnect /p.ovpn"* ]] && echo yes)" "$out"

    : > "$W/trace"
    touch "$W/ours"
    rm -f "$W/grace"
    run_flow "$W" 'reconnect_after_check wedged' > /dev/null
    out=$(tr '\n' '|' < "$W/trace")
    assert_flow "#308 flow: wedged and no grace -> says so, then reconnects" \
        "$([[ $out == *"not passing traffic"* && $out == *"reconnect /p.ovpn"* ]] && echo yes)" "$out"

    # 41 holds its lock (mid-restore): 50 waits at most 1 s, then does not reconnect
    : > "$W/trace"
    touch "$W/run/server-route.lock"
    local start elapsed
    start=$(date +%s%N)
    (
        exec 7> "$W/run/server-route.lock"
        flock 7
        sleep 3
    ) &
    local holder=$!
    sleep 0.2
    run_flow "$W" 'reconnect_after_check down' > /dev/null
    elapsed=$((($(date +%s%N) - start) / 1000000))
    kill "$holder" 2> /dev/null
    wait "$holder" 2> /dev/null
    out=$(tr '\n' '|' < "$W/trace")
    assert_flow "#308 flow: 41 still restoring after 1 s -> no reconnect, logged" \
        "$([[ $out == *"still being restored"* && $out != *"reconnect /p"* ]] && echo yes)" "$out"
    assert_flow "#308 flow: the wait on 41 is bounded (about 1 s)" \
        "$([[ $elapsed -lt 2500 ]] && echo yes)" "${elapsed} ms"

    : > "$W/trace"
    rm -f "$W/run/server-route.lock"
    mkfifo "$W/run/server-route.lock"
    DISPATCHER_HOOK="$DISPATCHER_HOOK" RECOVERY_LIB="$RECOVERY_LIB" timeout 5 bash -c "$(declare -f run_flow); run_flow '$W' 'reconnect_after_check down'" > /dev/null 2>&1
    out=$(tr '\n' '|' < "$W/trace")
    assert_flow "#308 flow: a FIFO planted as 41's lock is not opened (no hang)" \
        "$([[ $out == *"reconnect /p.ovpn"* ]] && echo yes)" "$out"
    rm -rf "$W"
}

test_reconnect_grace_config() {
    local value expected out
    for pair in "120:120" "0:0" "600:600" "601:90" "abc:90" "090:90" "1;id:90" ":90"; do
        value=${pair%%:*}
        expected=${pair#*:}
        # shellcheck disable=SC2034,SC2153  # read and set by the extracted load_config
        out=$(
            DEFAULT_COOLDOWN=30
            DEFAULT_MAX_ATTEMPTS=3
            DEFAULT_GRACE=90
            CONFIG_FILE=$(mktemp)
            printf 'AUTO_RECONNECT=true\nAUTO_RECONNECT_GRACE=%s\n' "$value" > "$CONFIG_FILE"
            user_cat() { cat "$1"; }
            eval "$(sed -n '/^load_config() {/,/^}/p' "$DISPATCHER_HOOK")"
            load_config
            rm -f "$CONFIG_FILE"
            echo "$GRACE"
        )
        assert_flow "#308 config: AUTO_RECONNECT_GRACE='$value' -> $expected" "$([[ $out == "$expected" ]] && echo yes)" "got '$out'"
    done
}

# #297: while a vpn speedtest holds its lock, auto-reconnect pauses
test_speedtest_pause() {
    local W out holder
    W=$(mktemp -d)
    mkdir -p "$W/run/1000/vpn"
    pause_says() {
        env -i PATH=/usr/bin:/bin W="$W" LIB="$RECOVERY_LIB" "$BASH" -c '
            # shellcheck disable=SC1090
            source <(sed -n "/^speedtest_running() {\$/,/^}\$/p" "$LIB")
            USER_RUNTIME_BASE=$W/run
            REAL_USER=tester
            id() { echo 1000; }
            as_user() { "$@"; }
            if speedtest_running; then echo paused; else echo active; fi
        ' 2>&1
    }
    out=$(pause_says)
    assert_flow "#297 pause: no speedtest lock -> active" "$([[ $out == active ]] && echo yes)" "$out"
    touch "$W/run/1000/vpn/vpn_speedtest.lock"
    out=$(pause_says)
    assert_flow "#297 pause: a lock nobody holds (a finished run) -> active" "$([[ $out == active ]] && echo yes)" "$out"
    (exec 7>> "$W/run/1000/vpn/vpn_speedtest.lock"; flock 7; sleep 3) &
    holder=$!
    sleep 0.3
    out=$(pause_says)
    kill "$holder" 2> /dev/null
    wait "$holder" 2> /dev/null
    assert_flow "#297 pause: a speedtest holds its lock -> paused" "$([[ $out == paused ]] && echo yes)" "$out"
    rm -f "$W/run/1000/vpn/vpn_speedtest.lock"
    mkfifo "$W/run/1000/vpn/vpn_speedtest.lock"
    out=$(timeout 5 bash -c "$(declare -f pause_says); W='$W' RECOVERY_LIB='$RECOVERY_LIB' pause_says")
    assert_flow "#297 pause: a FIFO planted as the lock is not opened -> active" "$([[ $out == active ]] && echo yes)" "$out"
    rm -f "$W/run/1000/vpn/vpn_speedtest.lock"
    ln -s /etc/passwd "$W/run/1000/vpn/vpn_speedtest.lock"
    out=$(pause_says)
    assert_flow "#297 pause: a symlinked lock is not followed -> active" "$([[ $out == active ]] && echo yes)" "$out"
    start_test "#297 pause: checked before the kill switch refresh"
    local pause_line refresh_line
    pause_line=$(grep -n 'if speedtest_running; then' "$DISPATCHER_HOOK" | cut -d: -f1)
    refresh_line=$(grep -n '"$KILL_SWITCH" refresh' "$DISPATCHER_HOOK" | cut -d: -f1)
    if [[ -n $pause_line && -n $refresh_line && $pause_line -lt $refresh_line ]]; then
        log_test "PASS" "$CURRENT_TEST"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        log_test "FAIL" "$CURRENT_TEST: pause=$pause_line refresh=$refresh_line"
        FAILED_TESTS+=("$CURRENT_TEST")
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
    rm -rf "$W"
}

test_connectivity_change_passes() {
    local out
    # shellcheck disable=SC2034  # read by the extracted validate_inputs
    out=$(
        INTERFACE="" ACTION=connectivity-change
        eval "$(sed -n '/^validate_inputs() {/,/^}/p' "$DISPATCHER_HOOK")"
        validate_inputs
        echo passed
    )
    assert_flow "#308: connectivity-change (no interface) reaches the hook's logic" "$([[ $out == passed ]] && echo yes)" "$out"
    # shellcheck disable=SC2034  # read by the extracted validate_inputs
    out=$(
        INTERFACE="" ACTION=up
        eval "$(sed -n '/^validate_inputs() {/,/^}/p' "$DISPATCHER_HOOK")"
        validate_inputs
        echo passed
    )
    assert_flow "#308: up with no interface is still ignored" "$([[ $out != passed ]] && echo yes)" "$out"
}

# --- #376: the recovery code lives in src/vpn-recovery ----------------------
# 50 and the dead-peer watcher (#373) share it. Sourcing it only defines
# functions; 50 trusts it as it trusts vpn-utils, and says so when it can't.
RECOVERY_FUNCTIONS=(as_user user_cat log_event validate_profile speedtest_running
    wait_for_server_route in_restore_grace attempt_reconnect recovery_setting_enabled)

# A sandbox for 50's load_recovery: VPN_DIR is $W/lib, stat reports
# $W/owner_mode, runuser and setpriv record their calls in $W/calls, and
# PATH holds only what the functions use
new_recovery_sandbox() {
    local W tool
    W=$(mktemp -d)
    mkdir -p "$W/bin" "$W/lib" "$W/state"
    echo "0 755" > "$W/owner_mode"
    for tool in date sh mkdir dirname cat; do
        ln -s "$(command -v "$tool")" "$W/bin/$tool"
    done
    printf '#!/bin/bash\ncat "%s/owner_mode"\n' "$W" > "$W/bin/stat"
    printf '#!/bin/bash\nexit 0\n' > "$W/bin/logger"
    printf '#!/bin/bash\necho 1000\n' > "$W/bin/id"
    printf '#!/bin/bash\necho "runuser $*" >> "%s/calls"\nshift 3\nexec "$@"\n' "$W" > "$W/bin/runuser"
    printf '#!/bin/bash\necho "setpriv $*" >> "%s/calls"\nwhile [[ $1 != -- ]]; do shift; done\nshift\nexec "$@"\n' "$W" > "$W/bin/setpriv"
    chmod +x "$W/bin"/*
    echo "$W"
}

# Run load_recovery in the sandbox; prints "loaded" when the library's
# functions exist afterwards, then "rc=<status>"
recovery_load_says() {
    env -i PATH="$1/bin" W="$1" HOOK="$DISPATCHER_HOOK" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source <(/usr/bin/sed -n "/^root_owned_safe() {\$/,/^}\$/p; /^recovery_missing() {\$/,/^}\$/p; /^load_recovery() {\$/,/^}\$/p" "$HOOK")
        REAL_USER=tester
        VPN_DIR=$W/lib
        LOG_FILE=$W/state/reconnect.log
        rc=0
        (
            load_recovery
            if declare -F attempt_reconnect > /dev/null; then echo loaded; fi
        ) || rc=$?
        echo "rc=$rc"
    ' 2>&1
}

test_recovery_library() {
    local fn defined lib_fns expected out W

    assert_flow "#376: src/vpn-recovery exists, is executable and has two ABOUTME lines" \
        "$([[ -x $RECOVERY_LIB && $(grep -c '^# ABOUTME:' "$RECOVERY_LIB" 2> /dev/null) -eq 2 ]] && echo yes)" \
        "missing, not executable, or not two ABOUTME lines"

    # Sourced with nothing set, it defines exactly the shared functions and
    # runs nothing (no output, no error under set -euo pipefail)
    lib_fns=$(env -i PATH=/usr/bin:/bin LIB="$RECOVERY_LIB" "$BASH" -c '
        set -euo pipefail
        # shellcheck disable=SC1090
        source "$LIB"
        declare -F | cut -d" " -f3 | sort
    ' 2>&1)
    expected=$(printf '%s\n' "${RECOVERY_FUNCTIONS[@]}" | sort)
    assert_flow "#376: sourcing vpn-recovery defines only the shared functions and runs nothing" \
        "$([[ $lib_fns == "$expected" ]] && echo yes)" "got: $(tr '\n' ' ' <<< "$lib_fns")"

    for fn in "${RECOVERY_FUNCTIONS[@]}"; do
        defined=$(grep -c "^$fn() {\$" "$DISPATCHER_HOOK" "$RECOVERY_LIB" 2> /dev/null | tr '\n' ' ')
        assert_flow "#376: $fn is defined once, in vpn-recovery and not in 50" \
            "$([[ $(grep -c "^$fn() {\$" "$RECOVERY_LIB" 2> /dev/null) -eq 1 &&
                $(grep -c "^$fn() {\$" "$DISPATCHER_HOOK") -eq 0 ]] && echo yes)" "$defined"
    done

    # main loads it after the event filter (an ignored event logs nothing)
    # and before anything that uses it (load_config reads the user's file)
    local main_order
    main_order=$(sed -n '/^main() {$/,/^}$/p' "$DISPATCHER_HOOK" |
        grep -oxE ' *(validate_inputs|load_recovery|load_config)' | tr -d ' ' | tr '\n' ' ')
    assert_flow "#376: main runs validate_inputs, then load_recovery, then load_config" \
        "$([[ $main_order == "validate_inputs load_recovery load_config " ]] && echo yes)" "order: $main_order"
    assert_flow "#376: 50 sources vpn-recovery in one place, from VPN_DIR" \
        "$([[ $(grep -c 'source .*vpn-recovery' "$DISPATCHER_HOOK") -eq 1 ]] &&
            grep -q 'source "$VPN_DIR/vpn-recovery"' "$DISPATCHER_HOOK" && echo yes)" "not exactly one source line"

    # load_recovery, run: it sources only a trusted regular file, and
    # otherwise logs an ERROR as the user and exits 0 (never aborts)
    local case_name
    for case_name in trusted missing directory not-root fails-to-source no-runuser runuser-fails; do
        W=$(new_recovery_sandbox)
        case $case_name in
            trusted | not-root | no-runuser | runuser-fails) command cp -f "$RECOVERY_LIB" "$W/lib/vpn-recovery" ;;
            directory) mkdir "$W/lib/vpn-recovery" ;;
            fails-to-source) echo false > "$W/lib/vpn-recovery" ;;
        esac
        [[ $case_name == not-root ]] && echo "1000 755" > "$W/owner_mode"
        [[ $case_name == no-runuser ]] && rm -f "$W/bin/runuser" && echo false > "$W/lib/vpn-recovery"
        [[ $case_name == runuser-fails ]] && printf '#!/bin/bash\nexit 1\n' > "$W/bin/runuser" &&
            echo false > "$W/lib/vpn-recovery"
        out=$(recovery_load_says "$W")
        if [[ $case_name == trusted ]]; then
            assert_flow "#376: load_recovery with a trusted library loads it and logs nothing" \
                "$([[ $out == *loaded*"rc=0"* && ! -e $W/state/reconnect.log ]] && echo yes)" "$out"
        elif [[ $case_name == runuser-fails ]]; then
            assert_flow "#376: load_recovery when the log write fails still exits 0, loading nothing" \
                "$([[ $out == "rc=0" ]] && echo yes)" "$out"
        else
            assert_flow "#376: load_recovery with a library that is $case_name: ERROR logged, exit 0, nothing loaded" \
                "$([[ $out == "rc=0" ]] && grep -q '\[ERROR\].*/vpn-recovery' "$W/state/reconnect.log" 2> /dev/null &&
                    echo yes)" "$out / log: $(cat "$W/state/reconnect.log" 2> /dev/null)"
        fi
        case $case_name in
            missing)
                assert_flow "#376: the ERROR is written as the user (runuser)" \
                    "$(grep -q '^runuser -u tester -- ' "$W/calls" 2> /dev/null && echo yes)" "$(cat "$W/calls" 2> /dev/null)"
                ;;
            no-runuser)
                assert_flow "#376: without runuser the ERROR is written with setpriv, as the user" \
                    "$(grep -q '^setpriv --reuid=tester ' "$W/calls" 2> /dev/null && echo yes)" "$(cat "$W/calls" 2> /dev/null)"
                ;;
        esac
        rm -rf "$W"
    done

    assert_flow "#376: install.sh installs vpn-recovery with the core components" \
        "$(grep -qE '^file +src/vpn-recovery +755 +/usr/local/bin/vpn-recovery ' "$PROJECT_DIR/packaging/files" && echo yes)" \
        "vpn-recovery not in packaging/files"
}

# ============================================================================
# RUN ALL TESTS
# ============================================================================

main() {
    echo ""
    echo "=============================================="
    echo "  Auto-Reconnect Security Tests (Issue #227)"
    echo "=============================================="
    echo ""

    # Dispatcher hook tests
    test_dispatcher_hook_exists
    test_dispatcher_hook_executable
    test_dispatcher_hook_has_aboutme
    test_dispatcher_hook_validates_interface
    test_dispatcher_hook_validates_action
    test_dispatcher_hook_checks_kill_switch
    test_dispatcher_hook_uses_flock
    test_dispatcher_hook_checks_cooldown
    test_dispatcher_hook_checks_max_attempts
    test_dispatcher_hook_rejects_symlinks
    test_dispatcher_hook_validates_profile_path
    test_dispatcher_hook_checks_integrity_hash
    test_kill_switch_off_vpn_healthy_logs_info
    test_kill_switch_off_vpn_down_logs_refusal
    test_kill_switch_on_passes_silently
    test_vpn_is_healthy_only_for_this_tools_vpn
    test_openvpn_is_ours
    test_vpn_is_healthy_shared

    # Config management tests
    test_config_command_exists
    test_config_auto_reconnect_on
    test_config_auto_reconnect_off
    test_config_file_has_secure_permissions

    # State management tests
    test_save_reconnect_state_function_exists
    test_save_reconnect_state_saves_profile
    test_save_reconnect_state_saves_hash
    test_handle_connection_success_calls_save_state

    # Security requirements tests
    test_security_auto_reconnect_disabled_by_default
    test_security_default_cooldown_30s
    test_security_default_max_attempts_3
    test_security_logs_security_events
    test_dispatcher_no_dev_fallback
    test_dispatcher_trust_checks
    test_reconnect_decision
    test_reconnect_after_check_order
    test_reconnect_grace_config
    test_connectivity_change_passes
    test_speedtest_pause

    test_recovery_library

    # Print summary
    show_test_summary

    # Return appropriate exit code
    [[ ${#FAILED_TESTS[@]} -eq 0 ]]
}

main "$@"
