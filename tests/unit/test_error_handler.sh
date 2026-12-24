#!/bin/bash
# ABOUTME: Unit tests for vpn-error-handler module
# ABOUTME: Tests error severity, templates, color stripping, log failures, and recursive errors

# Test framework setup
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
VPN_DIR="$PROJECT_ROOT/src"

# Test counters
TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

# Color codes for test output
T_GREEN='\033[1;32m'
T_RED='\033[1;31m'
T_BLUE='\033[1;34m'
T_NC='\033[0m'

declare -a FAILED_TESTS=()

# Simple test runner - run command in subshell, capture output
run_test() {
	local cmd="$1"
	local temp_log
	temp_log=$(mktemp -d)
	bash -c "
        set +e
        export VPN_LOG_DIR='$temp_log'
        cd '$PROJECT_ROOT'
        source src/vpn-colors 2>/dev/null
        source src/vpn-error-handler 2>/dev/null
        $cmd
    " 2>&1
	rm -rf "$temp_log"
}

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

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}VPN Error Handler Unit Test Suite${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

#############################################
# Test Suite 1: Error Severity Levels
#############################################

echo -e "\n${T_BLUE}Testing Error Severity Levels (12 tests)${T_NC}"

output=$(run_test "vpn_error 1 'TEST' 'PROCESS' 'Critical test'")
if [[ "$output" == *"[CRITICAL]"* ]]; then test_pass "Critical shows [CRITICAL] marker"; else test_fail "Critical shows [CRITICAL] marker"; fi
if [[ "$output" == *"Critical test"* ]]; then test_pass "Critical shows message"; else test_fail "Critical shows message"; fi

output=$(run_test "vpn_error 2 'TEST' 'FILE_ACCESS' 'High error'")
if [[ "$output" == *"[ERROR]"* ]]; then test_pass "High shows [ERROR] marker"; else test_fail "High shows [ERROR] marker"; fi
if [[ "$output" == *"High error"* ]]; then test_pass "High shows message"; else test_fail "High shows message"; fi

output=$(run_test "vpn_error 3 'TEST' 'NETWORK' 'Medium warning'")
if [[ "$output" == *"[WARNING]"* ]]; then test_pass "Medium shows [WARNING] marker"; else test_fail "Medium shows [WARNING] marker"; fi
if [[ "$output" == *"Medium warning"* ]]; then test_pass "Medium shows message"; else test_fail "Medium shows message"; fi

output=$(run_test "vpn_error 4 'TEST' 'CONFIG' 'Info message'")
if [[ "$output" == *"[INFO]"* ]]; then test_pass "Info shows [INFO] marker"; else test_fail "Info shows [INFO] marker"; fi
if [[ "$output" == *"Info message"* ]]; then test_pass "Info shows message"; else test_fail "Info shows message"; fi

output=$(run_test "vpn_error 99 'TEST' 'PROCESS' 'Unknown'")
if [[ "$output" == *"[ERROR]"* ]]; then test_pass "Unknown severity defaults to [ERROR]"; else test_fail "Unknown severity defaults to [ERROR]"; fi

# The component goes to the log only, never on screen (#191)
output=$(run_test "set +e; vpn_error 1 'COMP-X' 'PROCESS' 'Test' '' 'Step'; cat \"\$VPN_LOG_DIR/vpn_errors.log\" | sed 's/^/LOG: /'")
if grep -q '^LOG: .*\[COMP-X\]' <<< "$output"; then test_pass "Component name in the log"; else test_fail "Component name in the log"; fi
if ! grep -v '^LOG: ' <<< "$output" | grep -q 'COMP-X'; then test_pass "Component name not on screen"; else test_fail "Component name not on screen"; fi

output=$(run_test "vpn_error 1 'TEST' 'NETWORK' 'Test'")
if [[ "$output" == *"NETWORK"* ]]; then test_pass "Category displayed"; else test_fail "Category displayed"; fi

#############################################
# Test Suite 2: Template Lookups (6 tests)
#############################################

echo -e "\n${T_BLUE}Testing Error Templates & Actions (6 tests)${T_NC}"

output=$(run_test "file_not_found_error 'TEST' 'The test file' '/missing/file' 'Create it'")
if [[ "$output" == *"The test file not found"* ]]; then test_pass "file_not_found_error names what is missing"; else test_fail "file_not_found_error names what is missing"; fi
if [[ "$output" == *"DETAILS: /missing/file"* ]]; then test_pass "File path shown"; else test_fail "File path shown"; fi
if [[ "$output" == *"NEXT STEPS: Create it"* ]]; then test_pass "file_not_found_error shows the caller's step"; else test_fail "file_not_found_error shows the caller's step"; fi

output=$(run_test "declare -F permission_error || echo removed")
if [[ "$output" == *"removed"* ]]; then test_pass "permission_error is removed (no caller)"; else test_fail "permission_error is removed (no caller)"; fi

output=$(run_test "network_error 'TEST' 'DNS failed'")
if [[ "$output" == *"Network connection not available"* ]]; then test_pass "NETWORK template used"; else test_fail "NETWORK template used"; fi
if [[ "$output" == *"DNS failed"* ]]; then test_pass "Network details shown"; else test_fail "Network details shown"; fi

#############################################
# Test Suite 3: Color Handling (6 tests)
#############################################

echo -e "\n${T_BLUE}Testing Color Output & Accessibility (6 tests)${T_NC}"

output=$(run_test "vpn_error 1 'TEST' 'PROCESS' 'Test'")
if [[ "$output" == *$'\033['* ]]; then test_pass "ANSI color codes present"; else test_fail "ANSI color codes present"; fi
if [[ "$output" == *"[CRITICAL]"* ]]; then test_pass "Text marker [CRITICAL] present"; else test_fail "Text marker [CRITICAL] present"; fi

# Test NO_COLOR in a separate subshell with explicit export
no_color_output=$(bash -c "
    set +e
    export NO_COLOR=1
    cd '$PROJECT_ROOT'
    source src/vpn-colors 2>/dev/null
    source src/vpn-error-handler 2>/dev/null
    vpn_error 1 'TEST' 'PROCESS' 'Test' 2>&1
")
# Check for absence of escape sequence start
if [[ ! "$no_color_output" =~ \033\[ ]]; then test_pass "NO_COLOR strips ANSI codes"; else test_fail "NO_COLOR strips ANSI codes"; fi
if [[ "$no_color_output" == *"[CRITICAL]"* ]]; then test_pass "Text markers preserved with NO_COLOR"; else test_fail "Text markers preserved with NO_COLOR"; fi

output=$(run_test "vpn_info 'TEST' 'Info test'")
if [[ "$output" == *"[INFO]"* ]]; then test_pass "vpn_info shows [INFO]"; else test_fail "vpn_info shows [INFO]"; fi

output=$(run_test "vpn_warn 'TEST' 'Warn test'")
if [[ "$output" == *"[WARNING]"* ]]; then test_pass "vpn_warn shows [WARNING]"; else test_fail "vpn_warn shows [WARNING]"; fi

#############################################
# Test Suite 4: Logging Functionality (7 tests)
#############################################

echo -e "\n${T_BLUE}Testing Error Logging (7 tests)${T_NC}"

# Normal logging
temp_log=$(mktemp -d)
bash -c "
    set +e
    export VPN_LOG_DIR='$temp_log'
    source '$VPN_DIR/vpn-colors' 2>/dev/null
    source '$VPN_DIR/vpn-error-handler' 2>/dev/null
    vpn_error 2 'TEST-LOG' 'PROCESS' 'Logged error' 'Extra context' 2>&1 >/dev/null
"
if [[ -f "$temp_log/vpn_errors.log" ]]; then test_pass "Log file created"; else test_fail "Log file created"; fi

log_content=$(cat "$temp_log/vpn_errors.log" 2>/dev/null || echo "")
if [[ "$log_content" == *"Logged error"* ]]; then test_pass "Log contains error message"; else test_fail "Log contains error message"; fi
if [[ "$log_content" == *"Extra context"* ]]; then test_pass "Log contains context"; else test_fail "Log contains context"; fi
if [[ "$log_content" == *"TEST-LOG"* ]]; then test_pass "Log contains component"; else test_fail "Log contains component"; fi
if [[ "$log_content" == *"["*"]"* ]]; then test_pass "Log contains timestamp"; else test_fail "Log contains timestamp"; fi
rm -rf "$temp_log"

# Logging failure handling
readonly_dir=$(mktemp -d)
chmod 555 "$readonly_dir"
output=$(bash -c "
    set +e
    export VPN_LOG_DIR='$readonly_dir'
    source '$VPN_DIR/vpn-colors' 2>/dev/null
    source '$VPN_DIR/vpn-error-handler' 2>/dev/null
    vpn_error 2 'TEST' 'PROCESS' 'Test message' 2>&1
")
if [[ "$output" == *"Test message"* ]]; then test_pass "Error displayed despite log failure"; else test_fail "Error displayed despite log failure"; fi
if [[ "$output" == *"[ERROR]"* ]]; then test_pass "Error marker shown despite log failure"; else test_fail "Error marker shown despite log failure"; fi
chmod 755 "$readonly_dir"
rm -rf "$readonly_dir"

#############################################
# Test Suite 5: Input Validation (5 tests)
#############################################

echo -e "\n${T_BLUE}Testing Input Validation & Recursive Errors (5 tests)${T_NC}"

output=$(run_test "vpn_error '' '' '' ''")
if [[ "$output" == *"[INTERNAL ERROR]"* ]]; then test_pass "Empty parameters trigger internal error"; else test_fail "Empty parameters trigger internal error"; fi
if [[ "$output" == *"insufficient parameters"* ]]; then test_pass "Internal error explains issue"; else test_fail "Internal error explains issue"; fi

output=$(run_test "vpn_error 2 '' '' ''")
if [[ "$output" == *"[INTERNAL ERROR]"* ]]; then test_pass "Partial parameters trigger internal error"; else test_fail "Partial parameters trigger internal error"; fi

# Test unknown category (bug we fixed)
output=$(run_test "vpn_error 1 'TEST' 'UNKNOWN_CATEGORY' 'Test'")
if [[ "$output" == *"[CRITICAL]"* ]]; then test_pass "Unknown category handled gracefully"; else test_fail "Unknown category handled gracefully"; fi
if [[ "$output" != *"unbound variable"* ]]; then test_pass "No unbound variable error"; else test_fail "No unbound variable error"; fi

#############################################
# Test Suite 6: Specialized Functions (5 tests)
#############################################

echo -e "\n${T_BLUE}Testing Specialized Error Functions (5 tests)${T_NC}"

output=$(run_test "process_error 'TEST' 'The process did not stop' 'PID 7' 'vpn kill'")
if [[ "$output" == *"PROCESS: The process did not stop"* ]]; then test_pass "process_error shows the caller's message"; else test_fail "process_error shows the caller's message"; fi

output=$(run_test "declare -F config_error || echo removed")
if [[ "$output" == *"removed"* ]]; then test_pass "config_error is removed (no caller)"; else test_fail "config_error is removed (no caller)"; fi

output=$(run_test "dependency_error 'TEST' openvpn curl")
if [[ "$output" == *"Required programs missing"* && "$output" == *"Missing: openvpn curl"* ]]; then test_pass "dependency_error names the programs"; else test_fail "dependency_error names the programs"; fi

output=$(run_test "critical_process_error 'TEST' 3 'data leak'")
if [[ "$output" == *"[CRITICAL]"* ]]; then test_pass "critical_process_error is CRITICAL"; else test_fail "critical_process_error is CRITICAL"; fi
if [[ "$output" == *"vpn cleanup"* ]]; then test_pass "critical_process_error suggests cleanup"; else test_fail "critical_process_error suggests cleanup"; fi

#############################################
# Test Suite 7: Additional Features (3 tests)
#############################################

echo -e "\n${T_BLUE}Testing Additional Features (3 tests)${T_NC}"

output=$(run_test "vpn_error 2 'TEST' 'PROCESS' 'Msg' 'Context' 'Suggestion'")
if [[ "$output" == *"DETAILS: Context"* ]]; then test_pass "Optional context shown"; else test_fail "Optional context shown"; fi
if [[ "$output" == *"NEXT STEPS: Suggestion"* ]]; then test_pass "Next step shown"; else test_fail "Next step shown"; fi

# The next step is required: without one, the error still prints, and
# the missing step is reported as a bug (#191)
output=$(run_test "vpn_error 2 'TEST' 'PROCESS' 'Msg'")
if [[ "$output" == *"Msg"* && "$output" == *"NEXT STEPS: none given (a bug: please report it)"* ]]; then test_pass "A call without a step says none given"; else test_fail "A call without a step says none given"; fi

#############################################
# Test Suite: the error log file (#170)
#############################################
echo -e "\n${T_BLUE}Testing the error log file${T_NC}"

# A message with a newline must stay one log line: otherwise any text that
# reaches a message can write a forged-looking entry of its own
output=$(run_test "set +e; vpn_error 2 'TEST' 'PROCESS' \$'first line\n[2026-01-01 00:00:00] [CRITICAL] [FAKE] [X] forged' > /dev/null 2>&1; cat \"\$VPN_LOG_DIR/vpn_errors.log\"")
lines=$(grep -c '^\[' <<< "$(grep -E '^\[[0-9]{4}-' <<< "$output")")
if [[ $lines == 1 ]]; then test_pass "A message with a newline is one log line"; else test_fail "A message with a newline is one log line"; fi

output=$(run_test "set +e; unset NO_COLOR; vpn_error 2 'TEST' 'PROCESS' 'Colourless'; cat \"\$VPN_LOG_DIR/vpn_errors.log\"")
if [[ $(grep 'Colourless' <<< "$output" | grep -E '^\[[0-9]{4}-') != *$'\033'* ]]; then test_pass "The log file holds no colour codes"; else test_fail "The log file holds no colour codes"; fi

output=$(run_test "set +e; ln -s \"\$VPN_LOG_DIR/target\" \"\$VPN_LOG_DIR/vpn_errors.log\"; vpn_error 2 'TEST' 'PROCESS' 'via link'; [[ -e \"\$VPN_LOG_DIR/target\" ]] && echo WROTE-THROUGH-LINK || echo refused")
if [[ $output == *refused* ]]; then test_pass "A symlinked error log is never written through"; else test_fail "A symlinked error log is never written through"; fi

output=$(run_test "set +e; for i in \$(seq 1 20); do vpn_error 2 'TEST' 'PROCESS' \"parallel-\$i\" > /dev/null 2>&1 & done; wait; grep -c 'parallel-' \"\$VPN_LOG_DIR/vpn_errors.log\"; grep -cvE '^\[[0-9]{4}-[0-9]{2}-[0-9]{2} ' \"\$VPN_LOG_DIR/vpn_errors.log\"")
if [[ $output == $'20\n0' ]]; then test_pass "20 concurrent errors give 20 intact log lines"; else test_fail "20 concurrent errors give 20 intact log lines"; fi

#############################################
# Summary
#############################################

echo -e "\n${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}Test Summary${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"
echo -e "Total tests run:    $TESTS_RUN"
echo -e "${T_GREEN}Tests passed:       $TESTS_PASSED${T_NC}"

if [[ $TESTS_FAILED -gt 0 ]]; then
	echo -e "${T_RED}Tests failed:       $TESTS_FAILED${T_NC}"
	echo -e "\n${T_RED}Failed tests:${T_NC}"
	for test in "${FAILED_TESTS[@]}"; do
		echo -e "  ${T_RED}✗${T_NC} $test"
	done
	exit 1
else
	echo -e "${T_GREEN}All tests passed!${T_NC}"
	exit 0
fi
