#!/bin/bash
# ABOUTME: Unit tests for shared VPN utility functions (src/vpn-utils)
# ABOUTME: Tests notify_event and log_message functions

set -euo pipefail

# Source the utilities to test
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
source "$PROJECT_ROOT/src/vpn-utils"

# Test counters
TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

# Test helper functions
assert_equals() {
    local expected="$1"
    local actual="$2"
    local test_name="$3"

    TESTS_RUN=$((TESTS_RUN + 1))

    if [[ "$expected" == "$actual" ]]; then
        echo "✓ PASS: $test_name"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        echo "✗ FAIL: $test_name"
        echo "  Expected: $expected"
        echo "  Got: $actual"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

assert_contains() {
    local substring="$1"
    local text="$2"
    local test_name="$3"

    TESTS_RUN=$((TESTS_RUN + 1))

    if [[ "$text" == *"$substring"* ]]; then
        echo "✓ PASS: $test_name"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        echo "✗ FAIL: $test_name"
        echo "  Expected substring: $substring"
        echo "  In text: $text"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

assert_file_exists() {
    local filepath="$1"
    local test_name="$2"

    TESTS_RUN=$((TESTS_RUN + 1))

    if [[ -f "$filepath" ]]; then
        echo "✓ PASS: $test_name"
        TESTS_PASSED=$((TESTS_PASSED + 1))
    else
        echo "✗ FAIL: $test_name"
        echo "  File not found: $filepath"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

# Setup test environment
# A private directory, not a predictable name in the shared /tmp
TEST_WORK_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_WORK_DIR"' EXIT

setup_test_env() {
    export TEST_LOG_FILE="$TEST_WORK_DIR/vpn_utils.log"
    rm -f "$TEST_LOG_FILE"
}

teardown_test_env() {
    rm -f "$TEST_LOG_FILE"
}

# Test: notify_event with all parameters
test_notify_event_full() {
    local output
    output=$(notify_event "TEST_EVENT" "arg1" "arg2" 2>&1)
    assert_contains "[INFO] TEST_EVENT: arg1 arg2" "$output" "notify_event with 3 parameters"
}

# Test: notify_event with two parameters
test_notify_event_two_args() {
    local output
    output=$(notify_event "CONNECT" "server.ovpn" 2>&1)
    assert_contains "[INFO] CONNECT: server.ovpn" "$output" "notify_event with 2 parameters"
}

# Test: notify_event with one parameter
test_notify_event_one_arg() {
    local output
    output=$(notify_event "STATUS" 2>&1)
    assert_contains "[INFO] STATUS:" "$output" "notify_event with 1 parameter"
}

# Test: log_message creates log file
test_log_message_creates_file() {
    setup_test_env

    log_message "Test message" "$TEST_LOG_FILE"

    assert_file_exists "$TEST_LOG_FILE" "log_message creates log file"

    teardown_test_env
}

# Test: log_message formats correctly
test_log_message_format() {
    setup_test_env

    log_message "Test message" "$TEST_LOG_FILE"
    local content
    content=$(cat "$TEST_LOG_FILE")

    # Check for timestamp pattern [YYYY-MM-DD HH:MM:SS]
    assert_contains "[20" "$content" "log_message includes timestamp"
    assert_contains "Test message" "$content" "log_message includes message"

    teardown_test_env
}

# Test: log_message handles missing log file
test_log_message_fallback() {
    local output
    # Try to write to a location that cannot exist (should fallback to stderr)
    output=$(log_message "Fallback test" "$TEST_WORK_DIR/missing-dir/impossible.log" 2>&1)

    assert_contains "Fallback test" "$output" "log_message fallback to stderr"
}

# Test: log_message appends to existing file
test_log_message_append() {
    setup_test_env

    log_message "First message" "$TEST_LOG_FILE"
    log_message "Second message" "$TEST_LOG_FILE"

    local line_count
    line_count=$(wc -l < "$TEST_LOG_FILE")

    assert_equals "2" "$line_count" "log_message appends to existing file"

    teardown_test_env
}

# Run all tests
echo "=================================="
echo "VPN Utils Test Suite"
echo "=================================="
echo

# --- vpn_config_value: the one reader of ~/.config/vpn/config (#298) ---
test_config_value() {
    local dir
    dir=$(mktemp -d)
    printf 'BLOCK_IPV6=false\nQUOTED="keep"\nSINGLE='"'"'one'"'"'\nTWICE=first\nTWICE=second\n# COMMENTED=yes\nCRLF=dos\r\nSPACES=trail   \nAXB=regex\nCTRL=a\033b\nEMPTY=\n' > "$dir/config"
    assert_equals "false" "$(vpn_config_value BLOCK_IPV6 true "$dir")" "config: a plain value"
    assert_equals "keep" "$(vpn_config_value QUOTED x "$dir")" "config: double quotes stripped"
    assert_equals "one" "$(vpn_config_value SINGLE x "$dir")" "config: single quotes stripped"
    assert_equals "second" "$(vpn_config_value TWICE x "$dir")" "config: the last value wins (one line, not two)"
    assert_equals "dflt" "$(vpn_config_value COMMENTED dflt "$dir")" "config: a commented-out key is not read"
    assert_equals "dos" "$(vpn_config_value CRLF x "$dir")" "config: a CRLF line has no trailing CR"
    assert_equals "trail" "$(vpn_config_value SPACES x "$dir")" "config: trailing spaces trimmed"
    assert_equals "dflt" "$(vpn_config_value A.B dflt "$dir")" "config: an invalid key name is never a pattern"
    assert_equals "dflt" "$(vpn_config_value CTRL dflt "$dir")" "config: a value with control characters is refused"
    assert_equals "dflt" "$(vpn_config_value EMPTY dflt "$dir")" "config: an empty value gives the default"
    assert_equals "dflt" "$(vpn_config_value MISSING dflt "$dir")" "config: a missing key gives the default"
    mv "$dir/config" "$dir/real"
    ln -s "$dir/real" "$dir/config"
    assert_equals "dflt" "$(vpn_config_value BLOCK_IPV6 dflt "$dir")" "config: a symlinked config is ignored"
    rm -f "$dir/config"
    assert_equals "dflt" "$(vpn_config_value BLOCK_IPV6 dflt "$dir")" "config: no config file gives the default"
    rm -rf "$dir"
}

# --- one lifetime for the fastest-server cache (#192) ---
test_perf_cache_max_age() {
    local src="$PROJECT_ROOT/src" best_age literals
    best_age=$(sed -n 's/^FAST_MAX_AGE=\([0-9]*\).*/\1/p' "$src/best-vpn-profile")
    assert_equals "$best_age" "${PERF_CACHE_MAX_AGE:-unset}" "cache age: vpn-utils and best-vpn-profile agree"
    literals=$(grep -nE '\b7200\b' "$src/vpn-connector" | grep -v '^[0-9]*:[[:space:]]*#' || true)
    assert_equals "" "$literals" "cache age: vpn-connector uses the constant, not 7200"
}

test_perf_cache_max_age
# --- vpn_lock_dir: the private lock directory, shared by vpn-manager and
#     vpn-connector (#178) ---
test_vpn_lock_dir() {
    local base out rc
    base=$(mktemp -d)
    out=$(XDG_RUNTIME_DIR="$base/run" TMPDIR="$base/tmp" bash -c 'mkdir -p "$XDG_RUNTIME_DIR"; source "$0/src/vpn-utils"; vpn_lock_dir' "$PROJECT_ROOT" 2> /dev/null) || true
    assert_equals "$base/run/vpn 700" "$out $(stat -c %a "$base/run/vpn" 2> /dev/null)" "lock dir: created private under XDG_RUNTIME_DIR"

    mkdir -p "$base/loose/vpn" && chmod 755 "$base/loose/vpn"
    rc=0
    out=$(XDG_RUNTIME_DIR="$base/loose" bash -c 'source "$0/src/vpn-utils"; vpn_lock_dir' "$PROJECT_ROOT" 2>&1) || rc=$?
    assert_equals "1 insecure" "$rc $([[ $out == *"insecure permissions"* ]] && echo insecure)" "lock dir: a group/other-readable one is refused"

    mkdir -p "$base/elsewhere" "$base/linked" && chmod 700 "$base/elsewhere"
    ln -s "$base/elsewhere" "$base/linked/vpn"
    rc=0
    out=$(XDG_RUNTIME_DIR="$base/linked" bash -c 'source "$0/src/vpn-utils"; vpn_lock_dir' "$PROJECT_ROOT" 2>&1) || rc=$?
    assert_equals "1" "$rc" "lock dir: a symlink is refused"

    mkdir -p "$base/ro" "$base/tmp" && chmod 500 "$base/ro"
    out=$(XDG_RUNTIME_DIR="$base/ro" TMPDIR="$base/tmp" bash -c 'source "$0/src/vpn-utils"; vpn_lock_dir' "$PROJECT_ROOT" 2> /dev/null) || true
    assert_equals "fallback 700" "$([[ $out == "$base/tmp/vpn."* ]] && echo fallback) $(stat -c %a "$out" 2> /dev/null)" "lock dir: falls back to a private mktemp directory"
    chmod 700 "$base/ro"
    rm -rf "$base"
}

test_vpn_lock_dir
test_config_value
test_notify_event_full
test_notify_event_two_args
test_notify_event_one_arg
test_log_message_creates_file
test_log_message_format
test_log_message_fallback
test_log_message_append

# Summary
echo
echo "=================================="
echo "Test Results"
echo "=================================="
echo "Tests run: $TESTS_RUN"
echo "Passed: $TESTS_PASSED"
echo "Failed: $TESTS_FAILED"
echo

if [[ $TESTS_FAILED -eq 0 ]]; then
    echo "✓ All tests passed!"
    exit 0
else
    echo "✗ Some tests failed!"
    exit 1
fi
