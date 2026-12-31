#!/bin/bash
# ABOUTME: Behavioural regression tests for the security/robustness hardening pass
# ABOUTME: Covers set -e exit-code handling, log spoofing, profile directive checks, cleanup and hooks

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

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

# report <exit-code> <pass-name> <fail-name> [detail]
report() {
	if [[ $1 -eq 0 ]]; then
		test_pass "$2"
	else
		test_fail "$3" "${4:-}"
	fi
}

# Isolated environment for every sourced/executed script
export HOME="$WORK_DIR/home"
export XDG_RUNTIME_DIR="$WORK_DIR/run"
export XDG_STATE_HOME="$HOME/.local/state"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_CONFIG_HOME="$HOME/.config"
export VPN_SESSION_DIR="$WORK_DIR/session"
export VPN_DNS_HELPER="$WORK_DIR/no-dns-helper"
export VPN_LOG_DIR="$XDG_STATE_HOME/vpn"
mkdir -p "$HOME/.config/vpn/locations" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}Hardening Regression Test Suite${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

# ---------------------------------------------------------------------------
# 1. `vpn connect` must auto-clean when health reports multiple processes.
#    Previously `set -e` aborted the script on the non-zero health exit code.
# ---------------------------------------------------------------------------
test_connect_runs_cleanup_on_unhealthy() {
	local stub_dir="$WORK_DIR/stub_bin"
	mkdir -p "$stub_dir"
	cp "$SRC_DIR/vpn" "$SRC_DIR/vpn-error-handler" "$SRC_DIR/vpn-colors" "$SRC_DIR/vpn-utils" "$stub_dir/"
	cat > "$stub_dir/vpn-manager" << 'EOF'
#!/bin/bash
echo "manager:$1" >> "$(dirname "$0")/calls.log"
[[ $1 == health ]] && exit 1
exit 0
EOF
	cat > "$stub_dir/vpn-connector" << 'EOF'
#!/bin/bash
echo "connector:$*" >> "$(dirname "$0")/calls.log"
EOF
	chmod +x "$stub_dir"/*
	: > "$stub_dir/calls.log"

	# Only meaningful in dev mode (installed copies would be picked up instead)
	if [[ -f /usr/local/bin/vpn-manager && -f /usr/local/bin/vpn-error-handler ]]; then
		test_pass "connect auto-cleanup (skipped: installed copy present)"
		return
	fi

	bash "$stub_dir/vpn" connect se > /dev/null 2>&1
	if grep -q "manager:cleanup" "$stub_dir/calls.log" && grep -q "connector:connect se" "$stub_dir/calls.log"; then
		test_pass "vpn connect runs cleanup then connects when health reports multiple processes"
	else
		test_fail "vpn connect runs cleanup then connects when health reports multiple processes" \
			"calls: $(tr '\n' ' ' < "$stub_dir/calls.log")"
	fi
}

# Helper: source vpn-connector in a subshell-friendly way
source_connector() {
	# shellcheck disable=SC1091
	source "$SRC_DIR/vpn-connector" > /dev/null 2>&1
	set +e
}

# ---------------------------------------------------------------------------
# 2. A timed-out attempt must lead to a retry, not an abort (set -e bug).
# ---------------------------------------------------------------------------
test_connect_retries_after_timeout() {
	local result
	result=$(
		source_connector
		set -euo pipefail
		validate_connection_prerequisites() { return 0; }
		initialize_connection_attempt() { echo "prof"; }
		start_openvpn_daemon() { return 0; }
		cleanup_failed_connection_processes() { return 0; }
		notify_event() { :; }
		sleep() { :; }
		attempts=0
		monitor_connection_establishment_with_backoff() {
			attempts=$((attempts + 1))
			echo "ATTEMPT" >&2
			return 2
		}
		connect_openvpn_profile "/x.ovpn" 3 2>&1 > /dev/null || true
	)
	local count
	count=$(grep -c "ATTEMPT" <<< "$result")
	if [[ $count -eq 3 ]]; then
		test_pass "connect retries all attempts after a timeout"
	else
		test_fail "connect retries all attempts after a timeout" "attempts made: $count (expected 3)"
	fi
}

# ---------------------------------------------------------------------------
# 2b. A failed attempt keeps OpenVPN's reason (#374): the next attempt
#     overwrites openvpn.log, so the error lines go to vpn_connect.log
# ---------------------------------------------------------------------------
test_failed_attempt_keeps_openvpn_reason() {
	mkdir -p "$VPN_SESSION_DIR"
	cat > "$VPN_SESSION_DIR/openvpn.log" << 'LOG'
2026-12-20 11:20:01 OpenVPN 2.6.12 x86_64-pc-linux-gnu
2026-12-20 11:20:01 TCP/UDP: Preserving recently used remote address: [AF_INET]10.0.0.1:1194
2026-12-20 11:20:02 write UDPv4 []: Network is unreachable (fd=3,code=101)
2026-12-20 11:20:04 write UDPv4 []: Network is unreachable (fd=3,code=101)
2026-12-20 11:20:05 Auth username: secretuser password: hunter2
2026-12-20 11:20:30 TLS Error: TLS key negotiation failed to occur within 60 seconds (check your network connectivity)
2026-12-20 11:20:30 TLS Error: TLS handshake failed
2026-12-20 11:20:30 SIGUSR1[soft,tls-error] received, process restarting
LOG
	local reason
	reason=$(
		source_connector
		openvpn_failure_reason
	)
	local expected="TLS Error: TLS key negotiation failed to occur within 60 seconds (check your network connectivity)
TLS Error: TLS handshake failed
SIGUSR1[soft,tls-error] received, process restarting"
	local rc=0
	[[ $reason == "$expected" ]] || rc=1
	report "$rc" "OpenVPN's error lines are extracted, deduplicated, without timestamps" \
		"OpenVPN's error lines are extracted, deduplicated, without timestamps" "$reason"
	rc=0
	grep -qiE 'hunter2|secretuser' <<< "$reason" && rc=1
	report "$rc" "the extracted reason carries no credentials" "the extracted reason carries no credentials" "$reason"

	# The reason shown is the newest specific line, not a restart notice;
	# a host name that contains "user" is not taken for a credential
	reason=$(
		source_connector
		printf '%s\n' "$(openvpn_failure_reason)" | openvpn_reason_headline
		printf '2026-12-20 11:21:00 RESOLVE: Cannot resolve host address: user1.example.net:1194 (Name or service not known)\n' > "$OPENVPN_LOG"
		openvpn_failure_reason
	)
	expected="TLS Error: TLS handshake failed
RESOLVE: Cannot resolve host address: user1.example.net:1194 (Name or service not known)"
	rc=0
	[[ $reason == "$expected" ]] || rc=1
	report "$rc" "the reason is the newest specific line and keeps host names" \
		"the reason is the newest specific line and keeps host names" "$reason"

	# A log with no error line gives no reason, also under set -euo pipefail
	reason=$(
		source_connector
		set -euo pipefail
		printf '2026-12-20 11:22:00 OpenVPN 2.6.12 x86_64-pc-linux-gnu\n' > "$OPENVPN_LOG"
		openvpn_failure_reason
		printf '%s' "" | openvpn_reason_headline
		echo "survived"
	)
	rc=0
	[[ $reason == "survived" ]] || rc=1
	report "$rc" "no reason and no abort for a log without errors" "no reason and no abort for a log without errors" "$reason"
	cat > "$VPN_SESSION_DIR/openvpn.log" << 'LOG'
2026-12-20 11:20:02 write UDPv4 []: Network is unreachable (fd=3,code=101)
2026-12-20 11:20:30 TLS Error: TLS handshake failed
2026-12-20 11:20:30 SIGUSR1[soft,tls-error] received, process restarting
LOG

	# A symlinked log is never read; a missing log gives no reason
	printf 'TLS Error: secret target\n' > "$WORK_DIR/target.log"
	ln -sf "$WORK_DIR/target.log" "$WORK_DIR/link.log"
	reason=$(
		source_connector
		OPENVPN_LOG="$WORK_DIR/link.log"
		openvpn_failure_reason
		# shellcheck disable=SC2034  # read by the sourced connector
		OPENVPN_LOG="$WORK_DIR/missing.log"
		openvpn_failure_reason
	)
	rc=0
	[[ -z $reason ]] || rc=1
	report "$rc" "no reason from a symlinked or missing log" "no reason from a symlinked or missing log" "$reason"

	# Each timed-out attempt records the reason in vpn_connect.log and shows it
	local out
	rm -f "$VPN_LOG_DIR/vpn_connect.log"
	out=$(
		source_connector
		validate_connection_prerequisites() { return 0; }
		initialize_connection_attempt() { echo "prof"; }
		start_openvpn_daemon() { return 0; }
		cleanup_failed_connection_processes() { return 0; }
		monitor_connection_establishment_with_backoff() { return 2; }
		notify_event() { :; }
		sleep() { :; }
		connect_openvpn_profile "/x.ovpn" 2 2>&1 || true
	)
	rc=0
	[[ $(grep -c 'Connection attempt [12] failed for OpenVPN prof: TLS Error: TLS handshake failed' "$VPN_LOG_DIR/vpn_connect.log" 2> /dev/null) -eq 2 ]] || rc=1
	grep -q 'OpenVPN: write UDPv4 \[\]: Network is unreachable' "$VPN_LOG_DIR/vpn_connect.log" 2> /dev/null || rc=1
	report "$rc" "a failed attempt writes OpenVPN's reason to vpn_connect.log" \
		"a failed attempt writes OpenVPN's reason to vpn_connect.log" "$(cat "$VPN_LOG_DIR/vpn_connect.log" 2> /dev/null)"
	rc=0
	grep -q 'Reason: TLS Error: TLS handshake failed' <<< "$out" || rc=1
	report "$rc" "a failed attempt shows the reason on screen" "a failed attempt shows the reason on screen" "$out"
	rm -f "$VPN_SESSION_DIR/openvpn.log" "$WORK_DIR/link.log" "$WORK_DIR/target.log"
}

# ---------------------------------------------------------------------------
# 3. Connection success must not be spoofable through a shared /tmp file.
# ---------------------------------------------------------------------------
test_tmp_log_cannot_spoof_success() {
	local result
	result=$(
		source_connector
		mkdir -p "$VPN_SESSION_DIR"
		rm -f "$VPN_SESSION_DIR/openvpn.log"
		: > "$VPN_SESSION_DIR/openvpn.log"
		check_connection_progress "initializing" 0
	)
	if grep -rq '/tmp/openvpn.log' "$SRC_DIR/vpn-connector"; then
		test_fail "connector never reads /tmp/openvpn.log" "reference to /tmp/openvpn.log still present"
	elif [[ $result == "in_progress" ]]; then
		test_pass "connector never reads /tmp/openvpn.log"
	else
		test_fail "connector never reads /tmp/openvpn.log" "status was '$result' with an empty private log"
	fi

	result=$(
		source_connector
		echo "Initialization Sequence Completed" > "$VPN_SESSION_DIR/openvpn.log"
		check_connection_progress "initializing" 0
	)
	if [[ $result == "connected" ]]; then
		test_pass "private OpenVPN log success line is detected"
	else
		test_fail "private OpenVPN log success line is detected" "got '$result'"
	fi
}

# ---------------------------------------------------------------------------
# 4. Stage tracking works without eval (state owned by caller).
# ---------------------------------------------------------------------------
test_progress_stage_transitions() {
	local r1 r2
	r1=$(
		source_connector
		echo "Peer Connection Initiated" > "$VPN_SESSION_DIR/openvpn.log"
		check_connection_progress "initializing" 0
	)
	r2=$(
		source_connector
		echo "Peer Connection Initiated" > "$VPN_SESSION_DIR/openvpn.log"
		check_connection_progress "configuring" 2
	)
	if [[ $r1 == "configuring" && $r2 == "verifying" ]]; then
		test_pass "connection stage transitions (configuring -> verifying)"
	else
		test_fail "connection stage transitions (configuring -> verifying)" "got '$r1' then '$r2'"
	fi
	if grep -qE '(^|[^a-z])eval ' "$SRC_DIR/vpn-connector"; then
		test_fail "vpn-connector contains no eval"
	else
		test_pass "vpn-connector contains no eval"
	fi
}

# ---------------------------------------------------------------------------
# 5. Profiles that would run commands / write files as root are rejected.
# ---------------------------------------------------------------------------
test_profile_content_validation() {
	local d="$WORK_DIR/profiles"
	mkdir -p "$d"
	printf 'client\ndev tun\nremote 1.2.3.4 1194\nauth-user-pass\n# up /etc/openvpn/update-resolv-conf\n<ca>\nup AAAA\n</ca>\n' > "$d/ok.ovpn"
	printf 'client\nscript-security 2\nup /bin/evil\n' > "$d/up.ovpn"
	printf 'client\nplugin /tmp/x.so\n' > "$d/plugin.ovpn"
	printf 'client\n--log /etc/passwd\n' > "$d/log.ovpn"
	printf '[Interface]\nPrivateKey = k\nPostUp = id\n[Peer]\n' > "$d/hook.conf"
	printf '[Interface]\nPrivateKey = k\n[Peer]\nEndpoint = 1.2.3.4:51820\n' > "$d/ok.conf"

	(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-validators"
		validate_profile_content "$d/ok.ovpn" 2> /dev/null
	)
	report $? "stock-style .ovpn profile accepted" "stock-style .ovpn profile accepted"
	(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-validators"
		validate_profile_content "$d/ok.conf" 2> /dev/null
	)
	report $? "plain WireGuard profile accepted" "plain WireGuard profile accepted"

	local f
	for f in up.ovpn plugin.ovpn log.ovpn hook.conf; do
		if (
			# shellcheck disable=SC1091
			source "$SRC_DIR/vpn-validators"
			validate_profile_content "$d/$f" 2> /dev/null
		); then
			test_fail "dangerous profile rejected: $f"
		else
			test_pass "dangerous profile rejected: $f"
		fi
	done

	# Explicit opt-in allows it
	echo "ALLOW_PROFILE_SCRIPTS=true" > "$XDG_CONFIG_HOME/vpn/config"
	(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-validators"
		validate_profile_content "$d/up.ovpn" 2> /dev/null
	)
	report $? "ALLOW_PROFILE_SCRIPTS=true opts in" "ALLOW_PROFILE_SCRIPTS=true opts in"
	rm -f "$XDG_CONFIG_HOME/vpn/config"
}

# ---------------------------------------------------------------------------
# 6. OpenVPN is started with --script-security 1 and our private log.
# ---------------------------------------------------------------------------
# Emulate `sudo`: run `install` for real (without chown), print openvpn args
# shellcheck disable=SC2329  # used by the sourced connector
fake_sudo_body='
sudo() {
	if [[ $1 == install ]]; then
		shift
		local mode="" dir=0 args=()
		while [[ $# -gt 0 ]]; do
			case "$1" in
				-d) dir=1 ;;
				-m) mode="$2"; shift ;;
				-o | -g) shift ;;
				*) args+=("$1") ;;
			esac
			shift
		done
		if [[ $dir -eq 1 ]]; then mkdir -p "${args[0]}"; return; fi
		rm -f -- "${args[1]}" # like install: replace the file, never write through a link
		cat "${args[0]}" > "${args[1]}" && chmod "$mode" "${args[1]}"
	elif [[ $1 == "$OPENVPN_BINARY" ]]; then
		shift
		printf "%s\n" "$@" > "$WORK_DIR/openvpn.args"
	fi
}'

run_daemon_start() {
	local profile="$1"
	rm -f "$WORK_DIR/openvpn.args"
	(
		source_connector
		eval "$fake_sudo_body"
		start_openvpn_daemon "$profile"
	) > /dev/null 2>&1
}

test_openvpn_invocation() {
	local loc="$HOME/.config/vpn/locations"
	mkdir -p "$loc"
	printf 'client\ndev tun\nremote 10.0.0.1 1194\n' > "$loc/se-1.ovpn"
	printf 'user\npass\n' > "$HOME/.config/vpn/vpn-credentials.txt"
	chmod 600 "$HOME/.config/vpn/vpn-credentials.txt"

	run_daemon_start "$loc/se-1.ovpn"
	local args
	args=$(cat "$WORK_DIR/openvpn.args" 2> /dev/null)
	if grep -qx 1 < <(grep -A1 -x -- "--script-security" <<< "$args"); then
		test_pass "openvpn started with --script-security 1 (no DNS helper)"
	else
		test_fail "openvpn started with --script-security 1 (no DNS helper)" "args: $(tr '\n' ' ' <<< "$args")"
	fi
	if grep -qx "$VPN_SESSION_DIR/profile.ovpn" < <(grep -A1 -x -- "--config" <<< "$args") &&
		grep -qx "$VPN_SESSION_DIR/credentials" < <(grep -A1 -x -- "--auth-user-pass" <<< "$args") &&
		grep -qx "$VPN_SESSION_DIR/openvpn.log" < <(grep -A1 -x -- "--log" <<< "$args"); then
		test_pass "openvpn only uses the session copies (profile, credentials, log)"
	else
		test_fail "openvpn only uses the session copies (profile, credentials, log)" "args: $(tr '\n' ' ' <<< "$args")"
	fi
	if cmp -s "$loc/se-1.ovpn" "$VPN_SESSION_DIR/profile.ovpn"; then
		test_pass "session profile is the validated text"
	else
		test_fail "session profile is the validated text"
	fi
	if grep -q "^/tmp/openvpn" <<< "$args"; then
		test_fail "openvpn invocation uses no /tmp paths"
	else
		test_pass "openvpn invocation uses no /tmp paths"
	fi

	# A profile swapped for a malicious one after the early checks is caught
	# at the point of use (the text handed to root is re-validated)
	printf 'client\nscript-security 2\nup /bin/evil\n' > "$loc/se-1.ovpn"
	if run_daemon_start "$loc/se-1.ovpn" || [[ -f "$WORK_DIR/openvpn.args" ]]; then
		test_fail "swapped-in malicious profile is rejected before openvpn starts"
	else
		test_pass "swapped-in malicious profile is rejected before openvpn starts"
	fi
	printf 'client\ndev tun\nremote 10.0.0.1 1194\n' > "$loc/se-1.ovpn"

	# A connect starts a fresh openvpn.log; the previous session's log is
	# kept as openvpn.log.1 (the last 1 MB), so a dropped session can still
	# be diagnosed after the reconnect
	printf 'previous session line\n' > "$VPN_SESSION_DIR/openvpn.log"
	run_daemon_start "$loc/se-1.ovpn"
	if [[ $(cat "$VPN_SESSION_DIR/openvpn.log.1" 2> /dev/null) == "previous session line" &&
		! -s "$VPN_SESSION_DIR/openvpn.log" ]]; then
		test_pass "the previous session's log is kept as openvpn.log.1"
	else
		test_fail "the previous session's log is kept as openvpn.log.1"
	fi
	head -c 3000000 /dev/zero | tr '\0' 'x' > "$VPN_SESSION_DIR/openvpn.log"
	run_daemon_start "$loc/se-1.ovpn"
	if [[ $(stat -c %s "$VPN_SESSION_DIR/openvpn.log.1" 2> /dev/null) -eq 1048576 ]]; then
		test_pass "openvpn.log.1 keeps at most the last 1 MB"
	else
		test_fail "openvpn.log.1 keeps at most the last 1 MB" "$(stat -c %s "$VPN_SESSION_DIR/openvpn.log.1" 2>&1)"
	fi
	rm -f "$VPN_SESSION_DIR/openvpn.log.1"
	ln -s "$HOME/.config/vpn/vpn-credentials.txt" "$VPN_SESSION_DIR/openvpn.log.lnk"
	rm -f "$VPN_SESSION_DIR/openvpn.log"
	mv "$VPN_SESSION_DIR/openvpn.log.lnk" "$VPN_SESSION_DIR/openvpn.log"
	run_daemon_start "$loc/se-1.ovpn"
	if [[ ! -e $VPN_SESSION_DIR/openvpn.log.1 ]]; then
		test_pass "a symlinked openvpn.log is never copied (nothing read through a link)"
	else
		test_fail "a symlinked openvpn.log is never copied (nothing read through a link)"
	fi
}

# When root runs the connector (the reconnect and sleep hooks), the session
# files must still belong to the user's group, or the user can no longer
# read openvpn.log after an auto-reconnect
test_session_files_user_group() {
	local groups
	groups=$(
		source_connector
		# shellcheck disable=SC2034  # read by the sourced connector
		REAL_GROUP="vpnusergrp"
		sudo() {
			local prev=""
			for a in "$@"; do
				[[ $prev == -g ]] && echo "$a"
				prev=$a
			done
			[[ $1 == install && $2 == -d ]] || cat > /dev/null
		}
		prepare_session_dir
		printf 'x' | write_session_file probe.txt 640
	) 2> /dev/null
	if [[ $(sort -u <<< "$groups") == vpnusergrp ]]; then
		test_pass "session files use the real user's group when root connects"
	else
		test_fail "session files use the real user's group when root connects" "groups: $(tr '\n' ' ' <<< "$groups")"
	fi
}

# The session record (#355, PDR-WIREGUARD D1): written root-owned with the
# other session files when OpenVPN starts (state=pending), rewritten once
# connected (state=up, the real interface), and gone after a disconnect
test_session_record_openvpn() {
	local loc="$HOME/.config/vpn/locations" rec="$VPN_SESSION_DIR/vpn.state"
	mkdir -p "$loc"
	printf 'client\ndev tun\nremote 10.0.0.1 1194\n' > "$loc/se-1.ovpn"
	printf 'user\npass\n' > "$HOME/.config/vpn/vpn-credentials.txt"
	chmod 600 "$HOME/.config/vpn/vpn-credentials.txt"
	rm -f "$rec"
	run_daemon_start "$loc/se-1.ovpn"
	if grep -qx 'version=1' "$rec" 2> /dev/null && grep -qx 'protocol=openvpn' "$rec" &&
		grep -qx 'interface=tun0' "$rec" && grep -qx 'state=pending' "$rec" &&
		grep -qE '^started=[1-9][0-9]{9,}$' "$rec" && [[ $(stat -c %a "$rec") == 640 ]]; then
		test_pass "OpenVPN start writes the session record (pending, 640)"
	else
		test_fail "OpenVPN start writes the session record (pending, 640)" "$(tr '\n' ' ' < "$rec" 2> /dev/null) mode=$(stat -c %a "$rec" 2> /dev/null)"
	fi
	local started
	started=$(sed -n 's/^started=//p' "$rec" 2> /dev/null)
	(
		source_connector
		eval "$fake_sudo_body"
		apply_leak_protection() { :; }
		notify_event() { :; }
		save_reconnect_state() { :; }
		pkill() { :; }
		session_tunnel_interface() { echo tun3; }
		# shellcheck disable=SC2034  # read by the sourced connector
		SESSION_STARTED=$started
		handle_connection_success "se-1" 1 1 "$loc/se-1.ovpn"
	) > /dev/null 2>&1
	if grep -qx 'state=up' "$rec" 2> /dev/null && grep -qx 'interface=tun3' "$rec" && grep -qx "started=$started" "$rec"; then
		test_pass "once connected the record says up, with the real interface and the same session"
	else
		test_fail "once connected the record says up, with the real interface and the same session" "$(tr '\n' ' ' < "$rec" 2> /dev/null)"
	fi
	(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-manager" > /dev/null 2>&1
		set +e
		sudo() { "$@"; }
		cleanup_files
	) > /dev/null 2>&1
	# The interface comes from OpenVPN's own log, not the first tunN on the
	# system (another program's tunnel)
	mkdir -p "$VPN_SESSION_DIR"
	printf '2026-12-17 10:00:00 ovpn-dco device [tun2] opened\n' > "$VPN_SESSION_DIR/openvpn.log"
	local from_log
	from_log=$(
		source_connector
		ip() { echo "5: tun0: <POINTOPOINT,UP> mtu 1500"; }
		session_tunnel_interface
	) 2> /dev/null
	if [[ $from_log == tun2 ]]; then
		test_pass "the record's interface is the one OpenVPN logged opening"
	else
		test_fail "the record's interface is the one OpenVPN logged opening" "got '$from_log'"
	fi
	# A start that fails after the record was written leaves no record
	rm -f "$rec"
	(
		source_connector
		eval "$fake_sudo_body"
		eval "$(declare -f sudo | sed '1s/sudo/real_fake_sudo/')"
		sudo() { [[ $1 == "$OPENVPN_BINARY" ]] && return 1; [[ $1 == rm ]] && { shift; command rm "$@"; return; }; real_fake_sudo "$@"; }
		start_openvpn_daemon "$loc/se-1.ovpn"
	) > /dev/null 2>&1
	if [[ ! -e $rec ]]; then
		test_pass "a failed OpenVPN start leaves no session record"
	else
		test_fail "a failed OpenVPN start leaves no session record" "$(tr '\n' ' ' < "$rec")"
	fi
	if [[ ! -e $rec ]]; then
		test_pass "a disconnect or cleanup removes the session record"
	else
		test_fail "a disconnect or cleanup removes the session record"
	fi
}

# ---------------------------------------------------------------------------
# 6b. DNS helper is only handed to root OpenVPN when it is root-owned and safe
# ---------------------------------------------------------------------------
# A failed `sudo openvpn` (sudo denied, invalid profile) used to go unnoticed:
# the connector then waited the whole connect timeout, on every attempt.
test_openvpn_start_failure_detected() {
	local loc="$HOME/.config/vpn/locations"
	mkdir -p "$loc"
	printf 'client\ndev tun\nremote 10.0.0.1 1194\n' > "$loc/se-1.ovpn"
	printf 'user\npass\n' > "$HOME/.config/vpn/vpn-credentials.txt"
	chmod 600 "$HOME/.config/vpn/vpn-credentials.txt"
	local out
	out=$(
		source_connector
		eval "$fake_sudo_body"
		# The privileged start itself fails
		eval "$(declare -f sudo | sed '1s/sudo/real_fake_sudo/')"
		sudo() { [[ $1 == "$OPENVPN_BINARY" ]] && return 1; real_fake_sudo "$@"; }
		notify_event() { :; }
		cleanup_failed_connection_processes() { :; }
		validate_connection_prerequisites() { return 0; }
		initialize_connection_attempt() { echo "se-1"; }
		monitor_connection_establishment_with_backoff() { echo "MONITORED"; return 2; }
		start_openvpn_daemon "$loc/se-1.ovpn" > /dev/null 2>&1
		echo "start_rc=$?"
		rc=0
		connect_openvpn_profile "$loc/se-1.ovpn" 3 > "$WORK_DIR/connect.out" 2>&1 || rc=$?
		echo "connect_rc=$rc"
		grep -c MONITORED "$WORK_DIR/connect.out"
	)
	# ...and lands in the error log too, not only on screen (#179)
	if grep -q "OpenVPN could not be started" "$VPN_LOG_DIR/vpn_errors.log" 2> /dev/null; then
		test_pass "a failed OpenVPN start is written to the error log"
	else
		test_fail "a failed OpenVPN start is written to the error log" "$(tail -2 "$VPN_LOG_DIR/vpn_errors.log" 2> /dev/null)"
	fi
	if grep -q "^start_rc=[1-9]" <<< "$out"; then
		test_pass "a failed sudo openvpn start is reported (non-zero)"
	else
		test_fail "a failed sudo openvpn start is reported (non-zero)" "$out"
	fi
	if grep -q "^connect_rc=1$" <<< "$out" && [[ $(tail -1 <<< "$out") == 0 ]]; then
		test_pass "connect stops at once instead of waiting for a daemon that never started"
	else
		test_fail "connect stops at once instead of waiting for a daemon that never started" "$out"
	fi
}

test_dns_helper_trust() {
	local loc="$HOME/.config/vpn/locations" args
	mkdir -p "$WORK_DIR/rcbin"
	printf '#!/bin/sh\nexit 0\n' > "$WORK_DIR/rcbin/resolvconf"
	chmod +x "$WORK_DIR/rcbin/resolvconf"

	# A helper in a world-writable / user-owned location must never be used
	printf '#!/bin/sh\n' > "$WORK_DIR/user-helper"
	chmod 755 "$WORK_DIR/user-helper"
	PATH="$WORK_DIR/rcbin:$PATH" VPN_DNS_HELPER="$WORK_DIR/user-helper" run_daemon_start "$loc/se-1.ovpn"
	args=$(cat "$WORK_DIR/openvpn.args" 2> /dev/null)
	if grep -qx -- "--up" <<< "$args"; then
		test_fail "user-writable DNS helper is not passed to root openvpn"
	else
		test_pass "user-writable DNS helper is not passed to root openvpn"
	fi

	# A root-owned, non-writable helper (stand-in: /usr/bin/true) is used
	if [[ "$(stat -c %u /usr/bin/true 2> /dev/null)" == "0" && ! -L /usr/bin/true ]]; then
		PATH="$WORK_DIR/rcbin:$PATH" VPN_DNS_HELPER=/usr/bin/true run_daemon_start "$loc/se-1.ovpn"
		args=$(cat "$WORK_DIR/openvpn.args" 2> /dev/null)
		if grep -qx /usr/bin/true < <(grep -A1 -x -- "--up" <<< "$args") &&
			grep -qx /usr/bin/true < <(grep -A1 -x -- "--down" <<< "$args") &&
			grep -qx 2 < <(grep -A1 -x -- "--script-security" <<< "$args"); then
			test_pass "root-owned DNS helper is used for --up/--down"
		else
			test_fail "root-owned DNS helper is used for --up/--down" "args: $(tr '\n' ' ' <<< "$args")"
		fi
		echo "DNS_MODE=none" > "$HOME/.config/vpn/config"
		PATH="$WORK_DIR/rcbin:$PATH" VPN_DNS_HELPER=/usr/bin/true run_daemon_start "$loc/se-1.ovpn"
		: > "$HOME/.config/vpn/config"
		if grep -qx -- "--up" "$WORK_DIR/openvpn.args" 2> /dev/null; then
			test_fail "DNS_MODE=none disables the DNS helper"
		else
			test_pass "DNS_MODE=none disables the DNS helper"
		fi
	else
		test_pass "root-owned DNS helper test (skipped: /usr/bin/true not root-owned)"
	fi
}

# ---------------------------------------------------------------------------
# 6c. DNS helper applies only valid pushed values via resolvconf
# ---------------------------------------------------------------------------
test_dns_helper_script() {
	local helper="$SRC_DIR/vpn-dns-update" rc="$WORK_DIR/rc2"
	mkdir -p "$rc"
	cat > "$rc/resolvconf" << 'EOF'
#!/bin/sh
echo "ARGS: $*" >> "$RC_LOG"
case "$*" in *-a*) cat >> "$RC_LOG" ;; esac
EOF
	chmod +x "$rc/resolvconf"
	local log="$WORK_DIR/rc.log"

	: > "$log"
	env -i PATH="$rc:/usr/bin:/bin" RC_LOG="$log" script_type=up dev=tun0 \
		'foreign_option_1=dhcp-option DNS 10.2.0.1' 'foreign_option_2=dhcp-option DOMAIN example.net' sh "$helper"
	if grep -q "ARGS: -x -a tun0.protonvpn" "$log" && grep -qx "nameserver 10.2.0.1" "$log" && grep -qx "search example.net" "$log"; then
		test_pass "DNS helper registers pushed DNS with resolvconf (exclusive)"
	else
		test_fail "DNS helper registers pushed DNS with resolvconf (exclusive)" "$(cat "$log")"
	fi

	: > "$log"
	env -i PATH="$rc:/usr/bin:/bin" RC_LOG="$log" script_type=up dev=tun0 \
		'foreign_option_1=dhcp-option DNS 1.2.3.4;touch /tmp/x' 'foreign_option_2=dhcp-option DNS $(id)' sh "$helper"
	if [[ ! -s $log ]]; then
		test_pass "DNS helper ignores invalid pushed values"
	else
		test_fail "DNS helper ignores invalid pushed values" "$(cat "$log")"
	fi

	if env -i PATH="$rc:/usr/bin:/bin" RC_LOG="$log" script_type=up 'dev=tun0;id' sh "$helper" 2> /dev/null; then
		test_fail "DNS helper rejects an invalid device name"
	else
		test_pass "DNS helper rejects an invalid device name"
	fi

	# Without syslog its messages still reach OpenVPN's log: OpenVPN runs it
	# with stderr going there (#300)
	local err
	err=$(env -i PATH="$rc:/usr/bin:/bin" RC_LOG="$log" script_type=up 'dev=tun0;id' sh "$helper" 2>&1 > /dev/null)
	if [[ $err == *"vpn-dns-update: refusing invalid device name"* ]]; then
		test_pass "DNS helper also writes its messages to stderr (OpenVPN's log)"
	else
		test_fail "DNS helper also writes its messages to stderr (OpenVPN's log)" "stderr: $err"
	fi

	: > "$log"
	env -i PATH="$rc:/usr/bin:/bin" RC_LOG="$log" script_type=down dev=tun0 sh "$helper"
	if grep -q "ARGS: -f -d tun0.protonvpn" "$log"; then
		test_pass "DNS helper removes the VPN DNS on down"
	else
		test_fail "DNS helper removes the VPN DNS on down" "$(cat "$log")"
	fi
}

# ---------------------------------------------------------------------------
# 7. Cleanup must not delete a lock file that is currently held.
# ---------------------------------------------------------------------------
test_cleanup_keeps_held_lock() {
	local lock_dir="$XDG_RUNTIME_DIR/vpn"
	mkdir -p "$lock_dir" && chmod 700 "$lock_dir"
	local lock="$lock_dir/vpn_connect.lock"
	(
		exec 200> "$lock"
		flock -n 200
		sleep 5
	) &
	local holder=$!
	sleep 0.3
	(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-manager" > /dev/null 2>&1
		set +e
		sudo() { :; }
		cleanup_files
	)
	if [[ -f $lock ]]; then
		test_pass "cleanup keeps a lock file that is held"
	else
		test_fail "cleanup keeps a lock file that is held"
	fi
	kill "$holder" 2> /dev/null
	wait "$holder" 2> /dev/null
	(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-manager" > /dev/null 2>&1
		set +e
		sudo() { :; }
		cleanup_files
	)
	if [[ -f $lock ]]; then
		test_fail "cleanup removes a stale lock file"
	else
		test_pass "cleanup removes a stale lock file"
	fi
}

# Scope pgrep to processes this script started, so a live OpenVPN on the
# machine running the suite is never discovered (or signalled) by a test.
# The fake daemons are direct children of this script ($$).
only_test_children() {
	pgrep() { command pgrep -P "$$" "$@"; }
}

# ---------------------------------------------------------------------------
# 8. Process matching: only real openvpn command lines, never lookalikes.
# ---------------------------------------------------------------------------
test_process_matching() {
	bash -c 'exec -a "openvpn --config /x/se-1.ovpn --daemon" sleep 30' &
	local fake=$!
	bash -c 'exec -a "grep openvpn --config" sleep 30' &
	local grep_like=$!
	bash -c 'exec -a "less /var/log/openvpn --config" sleep 30' &
	local less_like=$!
	sleep 0.3

	(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-validators"
		validate_openvpn_process "$fake"
	)
	report $? "openvpn command line is recognised" "openvpn command line is recognised"

	local p
	for p in "$grep_like" "$less_like"; do
		if (
			# shellcheck disable=SC1091
			source "$SRC_DIR/vpn-validators"
			validate_openvpn_process "$p"
		); then
			test_fail "lookalike process not matched: $(ps -p "$p" -o args=)"
		else
			test_pass "lookalike process not matched: $(ps -p "$p" -o args=)"
		fi
	done

	if (
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-validators"
		is_real_openvpn_process "$fake"
	); then
		test_fail "forged argv does not qualify for sudo escalation"
	else
		test_pass "forged argv does not qualify for sudo escalation"
	fi

	local found
	found=$(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-validators"
		only_test_children
		find_openvpn_pids
	)
	if [[ $found == "$fake" ]]; then
		test_pass "find_openvpn_pids returns only the daemon"
	else
		test_fail "find_openvpn_pids returns only the daemon" "got: $(tr '\n' ' ' <<< "$found")"
	fi

	kill "$fake" "$grep_like" "$less_like" 2> /dev/null
	wait 2> /dev/null
}

# ---------------------------------------------------------------------------
# 9. A stale PID file pointing at an unrelated process is ignored.
# ---------------------------------------------------------------------------
test_stale_pid_file_ignored() {
	sleep 30 &
	local victim=$!
	echo "$victim" > "$WORK_DIR/openvpn.pid"
	local got
	got=$(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-manager" > /dev/null 2>&1
		set +e
		# shellcheck disable=SC2034  # read by get_vpn_pid
		VPN_PID_FILE="$WORK_DIR/openvpn.pid"
		pgrep() { return 1; }
		get_vpn_pid
	)
	if [[ -z $got ]]; then
		test_pass "stale PID file (reused PID) is not treated as the VPN"
	else
		test_fail "stale PID file (reused PID) is not treated as the VPN" "got pid $got"
	fi
	kill "$victim" 2> /dev/null
	wait "$victim" 2> /dev/null
}

# ---------------------------------------------------------------------------
# 10. Cleanup terminates with TERM promptly (no fixed multi-second sleeps).
# ---------------------------------------------------------------------------
test_cleanup_fast_and_graceful() {
	local marker="$WORK_DIR/term_received"
	rm -f "$marker"
	# Fake daemon: records TERM, then exits
	bash -c "exec -a 'openvpn --config /x/se-2.ovpn' bash -c 'trap \"touch $marker; exit 0\" TERM; while :; do sleep 0.1; done'" &
	local fake=$!
	sleep 0.3

	local start end
	start=$(date +%s%N)
	(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-manager" > /dev/null 2>&1
		set +e
		sudo() { :; }
		only_test_children
		hierarchical_process_cleanup false > /dev/null 2>&1
	)
	end=$(date +%s%N)
	local ms=$(((end - start) / 1000000))

	if [[ -f $marker ]] && ! kill -0 "$fake" 2> /dev/null; then
		test_pass "cleanup stops the daemon with TERM"
	else
		test_fail "cleanup stops the daemon with TERM"
		kill -9 "$fake" 2> /dev/null
	fi
	if [[ $ms -lt 2000 ]]; then
		test_pass "cleanup completes quickly (${ms}ms)"
	else
		test_fail "cleanup completes quickly" "took ${ms}ms"
	fi
	wait "$fake" 2> /dev/null
}

# 10b. A PID reused between escalation stages is never signalled (#181):
#      cleanup records each process's start time when it first lists it;
#      TERM, KILL and sudo KILL skip a PID whose start time has changed
test_pid_reuse_between_stages() {
	local log="$WORK_DIR/pid_reuse.log" start_file="$WORK_DIR/pid_start"
	: > "$log"
	(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-manager" > /dev/null 2>&1
		set +e
		validate_openvpn_process() { return 0; }
		is_real_openvpn_process() { return 0; }
		wait_for_pids_exit() { return 0; }
		process_start_time() { cat "$start_file"; }
		kill() { echo "kill $*" >> "$log"; }
		sudo() { echo "sudo $*" >> "$log"; }
		echo 100 > "$start_file"
		remember_pid_starts "4242"
		attempt_forceful_termination "4242" > /dev/null 2>&1
		echo "-- reused" >> "$log"
		echo 200 > "$start_file"
		attempt_forceful_termination "4242" > /dev/null 2>&1
		attempt_sudo_termination "4242" > /dev/null 2>&1
		attempt_graceful_termination "4242" > /dev/null 2>&1
	)
	if [[ $(sed -n '1p' "$log") == "kill -KILL 4242" && $(sed -n '/-- reused/,$p' "$log" | grep -c 'kill') == 0 ]]; then
		test_pass "a PID reused between cleanup stages is never signalled"
	else
		test_fail "a PID reused between cleanup stages is never signalled" "$(tr '\n' '|' < "$log")"
	fi
}

# ---------------------------------------------------------------------------
# 11. Shared libs: no guessable /tmp paths, symlinked dirs refused.
# ---------------------------------------------------------------------------
test_shared_lib_paths() {
	local reg
	reg=$(
		unset TEMP_FILE_REGISTRY TEMP_FILE_LOCK
		# shellcheck disable=SC1091
		source "$SRC_DIR/temp-file-manager"
		echo "$TEMP_FILE_REGISTRY"
	)
	if [[ $reg == /tmp/vpn-temp-registry-[0-9]* ]]; then
		test_fail "temp registry is not a guessable /tmp path" "got $reg"
	else
		test_pass "temp registry is not a guessable /tmp path"
	fi

	local elog
	elog=$(
		unset VPN_LOG_DIR
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-colors"
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-error-handler" 2> /dev/null
		echo "$ERROR_LOG"
	)
	if [[ $elog != "$XDG_STATE_HOME/vpn/vpn_errors.log" ]]; then
		test_fail "error log is not in shared /tmp" "got $elog"
	else
		test_pass "error log is not in shared /tmp"
	fi

	local target="$WORK_DIR/elsewhere" link="$WORK_DIR/linked_dir"
	mkdir -p "$target"
	ln -sfn "$target" "$link"
	if (
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-utils"
		secure_user_dir "$link" 2> /dev/null
	); then
		test_fail "secure_user_dir refuses a symlinked directory"
	else
		test_pass "secure_user_dir refuses a symlinked directory"
	fi
}

# ---------------------------------------------------------------------------
# 12. Root must not guess between several logged-in users.
# ---------------------------------------------------------------------------
test_detect_real_user() {
	local r1 r2 r3
	r1=$(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-utils"
		SUDO_USER=nobody VPN_SYSTEM_CONF=/nonexistent detect_real_user
	)
	r2=$(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-utils"
		who() { printf 'alice tty1\nbob pts/0\n'; }
		getent() { return 0; }
		SUDO_USER="" VPN_SYSTEM_CONF=/nonexistent detect_real_user
	)
	r3=$(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-utils"
		who() { printf 'alice tty1\nalice pts/0\nroot pts/1\n'; }
		getent() { return 0; }
		SUDO_USER="" VPN_SYSTEM_CONF=/nonexistent detect_real_user
	)
	[[ $r1 == nobody ]]
	report $? "SUDO_USER is preferred" "SUDO_USER is preferred" "got '$r1'"
	[[ -z $r2 ]]
	report $? "ambiguous logins yield no user" "ambiguous logins yield no user" "got '$r2'"
	[[ $r3 == alice ]]
	report $? "single logged-in user is detected" "single logged-in user is detected" "got '$r3'"
}

# ---------------------------------------------------------------------------
# 13. Kill switch applies atomically in an isolated network namespace.
# ---------------------------------------------------------------------------
test_kill_switch_netns() {
	if ! command -v unshare > /dev/null || ! command -v iptables-restore > /dev/null || ! command -v ip > /dev/null ||
		! unshare -n true 2> /dev/null; then
		test_pass "kill switch netns test (skipped: needs unshare/iptables/ip and privileges)"
		return
	fi
	mkdir -p "$VPN_SESSION_DIR"
	echo "UDP link remote: [AF_INET]203.0.113.7:1194" > "$VPN_SESSION_DIR/openvpn.log"
	local out
	out=$(unshare -n bash -c '
		# The suite hides tun0 (test_framework.sh); here it belongs to this namespace
		ip() { PATH=/usr/sbin:/usr/bin:/sbin:/bin command ip "$@"; }; export -f ip
		ip link set lo up
		ip tuntap add dev tun0 mode tun 2>/dev/null && ip link set tun0 up
		# a default gateway, so the (opt-in) gateway DNS rule has a target
		ip link add veth0 type veth peer name veth1 2>/dev/null && ip link set veth0 up &&
			ip addr add 10.9.0.2/24 dev veth0 && ip route add default via 10.9.0.1 2>/dev/null
		bash "$1/vpn-kill-switch" enable > /dev/null 2>&1 || echo "ENABLE_FAILED"
		echo "dns_default=$(iptables -S VPN_KILL_SWITCH | grep -c -- "--dport 53")"
		echo "KILL_SWITCH_ALLOW_LAN_DNS=true" > "$HOME/.config/vpn/config"
		bash "$1/vpn-kill-switch" enable > /dev/null 2>&1 || echo "ENABLE_FAILED"
		echo "dns_optin=$(iptables -S VPN_KILL_SWITCH | grep -c -- "-d 10.9.0.1/32 -p udp -m udp --dport 53")"
		: > "$HOME/.config/vpn/config"
		bash "$1/vpn-kill-switch" refresh > /dev/null 2>&1 || echo "REFRESH_FAILED"
		echo "jumps=$(iptables -S OUTPUT | grep -c VPN_KILL_SWITCH)"
		iptables -S VPN_KILL_SWITCH
		bash "$1/vpn-kill-switch" disable > /dev/null 2>&1
		echo "left=$(iptables -S | grep -c VPN_KILL)$(ip6tables -S | grep -c VPN_KILL)"
	' _ "$SRC_DIR" 2>&1)
	if grep -q "FAILED" <<< "$out"; then
		test_fail "kill switch enable/refresh" "$out"
		return
	fi
	grep -q "jumps=1" <<< "$out"
	report $? "refresh keeps a single OUTPUT jump" "refresh keeps a single OUTPUT jump" "$out"
	grep -q -- "-d 203.0.113.7/32 -j ACCEPT" <<< "$out"
	report $? "VPN server IP taken from OpenVPN log" "VPN server IP taken from OpenVPN log" "$out"
	grep -q -- "--sport 68 --dport 67" <<< "$out"
	report $? "DHCP rule limited to client->server" "DHCP rule limited to client->server" "$out"
	grep -q -- "-A VPN_KILL_SWITCH -j DROP" <<< "$out"
	report $? "chain ends in DROP" "chain ends in DROP" "$out"
	grep -q "left=00" <<< "$out"
	report $? "disable removes all rules" "disable removes all rules" "$out"
	grep -q "dns_default=0" <<< "$out"
	report $? "no DNS-to-gateway exception by default (no DNS leak)" "no DNS-to-gateway exception by default (no DNS leak)" "$out"
	grep -q "dns_optin=1" <<< "$out"
	report $? "KILL_SWITCH_ALLOW_LAN_DNS=true restores gateway DNS" "KILL_SWITCH_ALLOW_LAN_DNS=true restores gateway DNS" "$out"
}

# ---------------------------------------------------------------------------
# 13b. Refresh rebuilds the rules with the tunnel down (the reconnect hook's
#      case); enable still refuses without a tunnel. Stubs only: no firewall.
# ---------------------------------------------------------------------------
test_kill_switch_refresh_without_tunnel() {
	local stubs="$WORK_DIR/ks-stubs" rules="$WORK_DIR/ks-rules"
	mkdir -p "$stubs" "$rules"
	rm -f "${rules:?}"/*
	# sudo runs the (stubbed) command; the kill switch chain reports as enabled
	printf '#!/bin/bash\n[[ $1 == -n ]] && shift\nexec "$@"\n' > "$stubs/sudo"
	printf '#!/bin/bash\n[[ $* != "-S OUTPUT" ]] || echo "-A OUTPUT -j VPN_KILL_SWITCH"\nexit 0\n' > "$stubs/iptables"
	printf '#!/bin/bash\n[[ $* != "-S OUTPUT" ]] || echo "-A OUTPUT -j VPN_KILL_SWITCH_V6"\nexit 0\n' > "$stubs/ip6tables"
	printf '#!/bin/bash\ncat > "%s/v4"\n' "$rules" > "$stubs/iptables-restore"
	printf '#!/bin/bash\ncat > "%s/v6"\n' "$rules" > "$stubs/ip6tables-restore"
	# No tun0, no tailscale0, no routes; no openvpn process
	printf '#!/bin/bash\n[[ $1 == link ]] && exit 1\nexit 0\n' > "$stubs/ip"
	printf '#!/bin/bash\nexit 0\n' > "$stubs/ps"
	# The session fixtures stand in for root-owned files (uid 0 in stat)
	cat > "$stubs/stat" << EOF
#!/bin/bash
out=\$(command -p stat "\$@") || exit
for a in "\$@"; do
	[[ \$a == "$WORK_DIR/ks-session" || \$a == "$WORK_DIR/ks-session"/* ]] && out=\$(sed -E 's/^[0-9]+/0/' <<< "\$out")
done
printf '%s\n' "\$out"
EOF
	chmod +x "$stubs"/*

	mkdir -p "$XDG_STATE_HOME/vpn" "$WORK_DIR/ks-session"
	chmod 750 "$WORK_DIR/ks-session"
	printf 'status=enabled\nserver_ip=203.0.113.9\ntimestamp=0\ninterface=tun0\n' \
		> "$XDG_STATE_HOME/vpn/kill_switch.state"
	printf '203.0.113.9 udp 1194\n' > "$WORK_DIR/ks-session/kill_switch.server"
	chmod 600 "$WORK_DIR/ks-session/kill_switch.server"

	local out rc
	out=$(PATH="$stubs:$PATH" VPN_SESSION_DIR="$WORK_DIR/ks-session" \
		bash "$SRC_DIR/vpn-kill-switch" refresh 2>&1)
	rc=$?
	report "$rc" "refresh succeeds with the tunnel down" \
		"refresh succeeds with the tunnel down" "rc=$rc: $out"
	grep -q -- "-A VPN_KILL_SWITCH -d 203.0.113.9 -p udp -m udp --dport 1194 -j ACCEPT" "$rules/v4" 2> /dev/null
	report $? "refresh keeps the saved VPN server allowed" \
		"refresh keeps the saved VPN server allowed" "$(cat "$rules/v4" 2> /dev/null)"
	grep -q -- "-A VPN_KILL_SWITCH -j DROP" "$rules/v4" 2> /dev/null &&
		grep -q -- "-A VPN_KILL_SWITCH_V6 -j DROP" "$rules/v6" 2> /dev/null
	report $? "refreshed chains still end in DROP" "refreshed chains still end in DROP"

	# No known server at all: the rebuilt chain allows no server but still blocks
	rm -f "${rules:?}"/* "${XDG_STATE_HOME:?}/vpn/kill_switch.state" "${WORK_DIR:?}/ks-session/kill_switch.server"
	PATH="$stubs:$PATH" VPN_SESSION_DIR="$WORK_DIR/ks-session" \
		bash "$SRC_DIR/vpn-kill-switch" refresh > /dev/null 2>&1
	grep -q -- "-A VPN_KILL_SWITCH -j DROP" "$rules/v4" 2> /dev/null &&
		! grep -qE -- "-A VPN_KILL_SWITCH -d [0-9.]+ " "$rules/v4"
	report $? "refresh without a known server still ends in DROP" \
		"refresh without a known server still ends in DROP" "$(cat "$rules/v4" 2> /dev/null)"

	rm -f "${rules:?}"/*
	if out=$(PATH="$stubs:$PATH" VPN_SESSION_DIR="$WORK_DIR/ks-session" \
		bash "$SRC_DIR/vpn-kill-switch" enable 2>&1) || [[ -e $rules/v4 ]] ||
		! grep -q "VPN interface (tun0) not found" <<< "$out"; then
		test_fail "enable still refuses without a tunnel" "$out"
	else
		test_pass "enable still refuses without a tunnel"
	fi
	rm -f "$XDG_STATE_HOME/vpn/kill_switch.state"
}

# ---------------------------------------------------------------------------
# 13c. The allowed VPN server comes from trusted sources only (#288): the
#      root-owned session first, the route table only while tun0 is up, never
#      another process's argv, and the state file only if no one else can
#      write it. The ACCEPT is limited to the profile's protocol and ports.
#      Stubs only: no firewall.
# ---------------------------------------------------------------------------
KS_STUBS="$WORK_DIR/ks288-stubs"
KS_RULES="$WORK_DIR/ks288-rules"
KS_SESSION="$WORK_DIR/ks288-session"
KS_STATE="$XDG_STATE_HOME/vpn/kill_switch.state"

ks_setup() {
	rm -rf "$KS_STUBS" "$KS_RULES" "$KS_SESSION"
	mkdir -p "$KS_STUBS" "$KS_RULES" "$KS_SESSION" "$XDG_STATE_HOME/vpn"
	rm -f "$KS_STATE"
	# sudo runs the (stubbed) command; with $KS_RULES/nocat it cannot read
	# the profile
	printf '#!/bin/bash\n[[ $1 == -n ]] && shift\n[[ -e "%s/nocat" && $1 == cat && $* == *profile.ovpn ]] && exit 1\nexec "$@"\n' \
		"$KS_RULES" > "$KS_STUBS/sudo"
	printf '#!/bin/bash\n[[ $* != "-S OUTPUT" ]] || echo "-A OUTPUT -j VPN_KILL_SWITCH"\nexit 0\n' > "$KS_STUBS/iptables"
	printf '#!/bin/bash\n[[ $* != "-S OUTPUT" ]] || echo "-A OUTPUT -j VPN_KILL_SWITCH_V6"\nexit 0\n' > "$KS_STUBS/ip6tables"
	printf '#!/bin/bash\ncat > "%s/v4"\n' "$KS_RULES" > "$KS_STUBS/iptables-restore"
	printf '#!/bin/bash\ncat > "%s/v6"\n' "$KS_RULES" > "$KS_STUBS/ip6tables-restore"
	# tun0 exists only if $KS_RULES/tun0 does; a host route via wlan0 only
	# if $KS_RULES/route does
	cat > "$KS_STUBS/ip" << EOF
#!/bin/bash
case "\$*" in
	"link show tun0") [[ -e "$KS_RULES/tun0" ]] ;;
	"link show wgproton0") [[ -e "$KS_RULES/wgproton0" ]] ;;
	"link show"*) exit 1 ;;
	"route show default") echo "default via 192.168.1.1 dev wlan0" ;;
	"route show") [[ -e "$KS_RULES/route" ]] && echo "192.0.2.44 via 192.168.1.1 dev wlan0" ;;
esac
EOF
	# Another user's process advertises a server on its command line
	printf '#!/bin/bash\necho "nobody 4242 0.0 0.0 1 1 ? S 00:00 0:00 openvpn --remote 198.51.100.66 1194"\n' \
		> "$KS_STUBS/ps"
	# An unprivileged test cannot create root-owned files: report the
	# session fixtures as owned by uid 0 (first field of stat's output)
	cat > "$KS_STUBS/stat" << EOF
#!/bin/bash
out=\$(command -p stat "\$@") || exit
for a in "\$@"; do
	[[ \$a == "$KS_SESSION" || \$a == "$KS_SESSION"/* ]] && out=\$(sed -E 's/^[0-9]+/0/' <<< "\$out")
done
printf '%s\n' "\$out"
EOF
	chmod +x "$KS_STUBS"/*
}

# ks_session <proto> <log-ip> <log-port> <profile remote lines...>
ks_session() {
	local proto=$1 ip=$2 port=$3 log_proto=UDPv4
	shift 3
	[[ $proto == tcp* ]] && log_proto=TCPv4_CLIENT
	chmod 700 "$KS_SESSION"
	{
		echo "client"
		echo "proto $proto"
		printf 'remote %s\n' "$@"
		echo "remote-random"
	} > "$KS_SESSION/profile.ovpn"
	{
		echo "2026-11-16 10:39:48 $log_proto link remote: [AF_INET]$ip:$port"
		echo "2026-11-16 10:39:49 [node] Peer Connection Initiated with [AF_INET]$ip:$port"
	} > "$KS_SESSION/openvpn.log"
	chmod 600 "$KS_SESSION/profile.ovpn"
	chmod 640 "$KS_SESSION/openvpn.log"
}

# ks_run <vpn-kill-switch args...>: output in $KS_RULES/out, status in rc
ks_run() {
	rm -f "$KS_RULES/v4" "$KS_RULES/v6"
	PATH="$KS_STUBS:$PATH" VPN_SESSION_DIR="$KS_SESSION" \
		bash "$SRC_DIR/vpn-kill-switch" "$@" > "$KS_RULES/out" 2>&1
	echo $? > "$KS_RULES/rc"
}

ks_refresh() {
	ks_run refresh
}

# The expected server rules: one per port, using only the udp/tcp match
# (xt_multiport may be unloadable after a kernel upgrade without a reboot)
ks_port_rules() { # <ip> <proto> <comma list of ports>
	local port
	for port in ${3//,/ }; do
		echo "-A VPN_KILL_SWITCH -d $1 -p $2 -m $2 --dport $port -j ACCEPT"
	done
}

# The server ACCEPT lines of the last refresh (empty if none)
ks_server_rules() {
	grep -E -- "^-A VPN_KILL_SWITCH -d [0-9.]+ " "$KS_RULES/v4" 2> /dev/null
}

ks_expect() { # <expected server rules> <name>
	local got
	got=$(ks_server_rules)
	# The command must succeed: "no server rule" must not mean "crashed"
	if [[ $got == "$1" && $(cat "$KS_RULES/rc" 2> /dev/null) == 0 ]] &&
		grep -q -- "-A VPN_KILL_SWITCH -j DROP" "$KS_RULES/v4" 2> /dev/null; then
		test_pass "$2"
	else
		test_fail "$2" "expected: '$1' got: '$got' rc=$(cat "$KS_RULES/rc" 2> /dev/null) ($(tail -3 "$KS_RULES/out" 2> /dev/null | tr '\n' ' '))"
	fi
}

test_kill_switch_trusted_server_sources() {
	ks_setup
	local udp_rule
	udp_rule=$(ks_port_rules 203.0.113.5 udp 4569,1194,80)

	# Session: root-owned profile and log; the state names another server
	ks_session udp 203.0.113.5 4569 "203.0.113.5 4569" "203.0.113.5 1194" "203.0.113.5 80"
	printf 'status=enabled\nserver_ip=198.51.100.7\ntimestamp=0\ninterface=tun0\n' > "$KS_STATE"
	chmod 600 "$KS_STATE"
	ks_refresh
	ks_expect "$udp_rule" "the root-owned session's server is allowed, limited to its protocol and ports"
	local no_multiport=0
	grep -q -- "multiport" "$KS_RULES/v4" "$KS_RULES/v6" 2> /dev/null && no_multiport=1
	report "$no_multiport" "no rule needs the multiport match module" \
		"no rule needs the multiport match module" "$(grep -h multiport "$KS_RULES/v4" "$KS_RULES/v6" 2> /dev/null)"

	local recorded=1
	[[ $(cat "$KS_SESSION/kill_switch.server" 2> /dev/null) == "203.0.113.5 udp 4569,1194,80 tun0" ]] &&
		[[ $(stat -c %a "$KS_SESSION/kill_switch.server") == 600 ]] && recorded=0
	report "$recorded" "the server, protocol, ports and interface are recorded next to the session (mode 600)" \
		"the server, protocol, ports and interface are recorded next to the session (mode 600)" \
		"record: '$(cat "$KS_SESSION/kill_switch.server" 2> /dev/null)' output: $(cat "$KS_RULES/out")"

	# ...and after a disconnect (profile removed, log kept) the record applies
	rm -f "$KS_SESSION/profile.ovpn"
	ks_refresh
	ks_expect "$udp_rule" "the recorded protocol and ports apply after the profile is removed"
	rm -f "$KS_SESSION/kill_switch.server"

	# TCP profiles
	ks_session tcp-client 203.0.113.6 443 "203.0.113.6 443" "203.0.113.6 7770"
	ks_refresh
	ks_expect "$(ks_port_rules 203.0.113.6 tcp 443,7770)" \
		"a TCP session allows its server over TCP only"

	# Every remote of the profile is allowed (the session's server first):
	# with remote-random, OpenVPN's own restart or a reconnect picks another
	# one, and a kill switch that allowed only the current server blocked it
	# (found live: two 20 s server-poll timeouts per failed reconnect)
	ks_session udp 203.0.113.5 4569 "203.0.113.7 80" "203.0.113.5 4569" "203.0.113.9 1194" "203.0.113.7 1194"
	ks_refresh
	ks_expect "$(ks_port_rules 203.0.113.5 udp 4569; ks_port_rules 203.0.113.7 udp 80,1194; ks_port_rules 203.0.113.9 udp 1194)" \
		"every remote the profile lists is allowed, the session's server first"
	rm -f "$KS_SESSION/kill_switch.server"
	# Hostname, IPv6 and commented-out remotes are never allowed
	ks_session udp 203.0.113.5 4569 "203.0.113.5 4569" "vpn.example.net 1194" "2001:db8::1 1194"
	printf '# remote 203.0.113.66 1194\n;remote 203.0.113.67 1194\n' >> "$KS_SESSION/profile.ovpn"
	ks_refresh
	ks_expect "$(ks_port_rules 203.0.113.5 udp 4569)" \
		"hostname, IPv6 and commented-out remotes are not allowed"
	rm -f "$KS_SESSION/kill_switch.server"
	local many=() i
	for i in $(seq 1 20); do many+=("198.51.100.$i 1194"); done
	ks_session udp 198.51.100.1 1194 "${many[@]}"
	ks_refresh
	local n_rules
	n_rules=$(ks_server_rules | wc -l)
	local capped=1
	[[ $n_rules -eq 16 ]] && capped=0
	report "$capped" "at most 16 remote addresses are allowed" "at most 16 remote addresses are allowed" "$n_rules rules"
	rm -f "$KS_SESSION/kill_switch.server"

	# The tunnel interface comes from the session record (#356, PDR D5)...
	ks_session udp 203.0.113.5 4569 "203.0.113.5 4569"
	printf 'version=1\nprotocol=openvpn\ninterface=tun5\nstarted=1797400000\nstate=up\n' > "$KS_SESSION/vpn.state"
	chmod 640 "$KS_SESSION/vpn.state"
	ks_refresh
	local iface_ok=1
	grep -q -- "-A VPN_KILL_SWITCH -o tun5 -j ACCEPT" "$KS_RULES/v4" 2> /dev/null && ! grep -q -- "-o tun0 " "$KS_RULES/v4" && iface_ok=0
	report "$iface_ok" "the kill switch lets the record's tunnel through (tun5)" \
		"the kill switch lets the record's tunnel through (tun5)" "$(grep -- '-o tun' "$KS_RULES/v4" 2> /dev/null)"
	# A WireGuard session (#359, PDR D5): the record's endpoint on UDP and
	# its port, and wgproton0 let through; nothing from the OpenVPN log
	ks_session udp 203.0.113.5 4569 "203.0.113.5 4569"
	printf 'version=1\nprotocol=wireguard\ninterface=wgproton0\nstarted=1797400000\nstate=up\nendpoint=149.50.216.205\nport=51820\naddress=10.2.0.2/32\ndns=10.2.0.1\n' > "$KS_SESSION/vpn.state"
	chmod 640 "$KS_SESSION/vpn.state"
	touch "$KS_RULES/wgproton0"
	ks_refresh
	local wg_ok=1
	[[ $(ks_server_rules) == "-A VPN_KILL_SWITCH -d 149.50.216.205 -p udp -m udp --dport 51820 -j ACCEPT" ]] &&
		grep -q -- "-A VPN_KILL_SWITCH -o wgproton0 -j ACCEPT" "$KS_RULES/v4" && wg_ok=0
	report "$wg_ok" "a WireGuard session allows exactly its endpoint (UDP, its port) and wgproton0" \
		"a WireGuard session allows exactly its endpoint (UDP, its port) and wgproton0" "$(ks_server_rules); $(grep -- '-o ' "$KS_RULES/v4" 2> /dev/null)"
	rm -f "$KS_SESSION/vpn.state" "$KS_RULES/wgproton0" "$KS_SESSION/kill_switch.server"

	# ...and with no record (a reconnect between disconnect and connect),
	# from what was recorded with the server, not a fixed tun0
	rm -f "$KS_SESSION/vpn.state" "$KS_SESSION/profile.ovpn" "$KS_SESSION/openvpn.log"
	printf '203.0.113.5 udp 4569 tun5\n' > "$KS_SESSION/kill_switch.server"
	chmod 600 "$KS_SESSION/kill_switch.server"
	ks_refresh
	iface_ok=1
	grep -q -- "-A VPN_KILL_SWITCH -o tun5 -j ACCEPT" "$KS_RULES/v4" 2> /dev/null && iface_ok=0
	report "$iface_ok" "with no record, the interface recorded with the server is kept" \
		"with no record, the interface recorded with the server is kept" "$(grep -- '-o tun' "$KS_RULES/v4" 2> /dev/null)"
	# A stale record (its tunnel is gone) loses to a candidate whose link
	# exists: the kill switch must not block the real tunnel
	printf 'version=1\nprotocol=openvpn\ninterface=tun5\nstarted=1797400000\nstate=up\n' > "$KS_SESSION/vpn.state"
	chmod 640 "$KS_SESSION/vpn.state"
	printf '203.0.113.5 udp 4569 tun0\n' > "$KS_SESSION/kill_switch.server"
	chmod 600 "$KS_SESSION/kill_switch.server"
	touch "$KS_RULES/tun0"
	ks_refresh
	iface_ok=1
	grep -q -- "-A VPN_KILL_SWITCH -o tun0 -j ACCEPT" "$KS_RULES/v4" 2> /dev/null && iface_ok=0
	report "$iface_ok" "a stale record's tunnel loses to one that exists" \
		"a stale record's tunnel loses to one that exists" "$(grep -- '-o tun' "$KS_RULES/v4" 2> /dev/null)"
	rm -f "$KS_SESSION/kill_switch.server" "$KS_SESSION/vpn.state" "$KS_RULES/tun0"

	# A log IP the profile does not list is not trusted
	rm -f "$KS_STATE"
	ks_session udp 203.0.113.8 1194 "203.0.113.5 1194"
	ks_refresh
	ks_expect "" "a session server the profile does not list is not allowed"

	# Session files the user owns (VPN_SESSION_DIR pointed elsewhere)
	ks_session udp 203.0.113.5 4569 "203.0.113.5 4569"
	rm -f "$KS_STUBS/stat"
	ks_refresh
	ks_expect "" "session files not owned by root are not trusted"
	ks_setup

	# Nothing trusted names a server: another process's --remote argv (the
	# ps stub's IP) is not a source either
	ks_refresh
	ks_expect "" "another process's openvpn argv does not choose the server"

	# A host route for a server the profile lists: stale while tun0 is
	# down, used while it is up
	touch "$KS_RULES/route"
	chmod 750 "$KS_SESSION"
	printf 'client\nproto udp\nremote 192.0.2.44 1194\n' > "$KS_SESSION/profile.ovpn"
	chmod 600 "$KS_SESSION/profile.ovpn"
	ks_refresh
	ks_expect "" "the route table is ignored while tun0 is down"
	touch "$KS_RULES/tun0"
	ks_refresh
	ks_expect "$(ks_port_rules 192.0.2.44 udp 1194)" \
		"the route table is used while tun0 is up"
	rm -f "$KS_SESSION/kill_switch.server"
	printf 'client\nproto udp\nremote 203.0.113.5 1194\n' > "$KS_SESSION/profile.ovpn"
	ks_refresh
	ks_expect "" "a host route the profile does not list is not allowed"

	# An IP given to enable is deliberate: allowed as is if the profile
	# does not list it
	rm -f "$KS_SESSION/kill_switch.server"
	ks_run enable 198.51.100.9
	ks_expect "-A VPN_KILL_SWITCH -d 198.51.100.9 -j ACCEPT" \
		"an IP given to enable that the profile does not list is allowed as given"
	rm -f "$KS_RULES/tun0" "$KS_RULES/route" "$KS_SESSION/profile.ovpn" "$KS_SESSION/kill_switch.server"

	# A remote's own protocol overrides the profile's: one rule per protocol
	ks_session udp 203.0.113.5 1194 "203.0.113.5 1194" "203.0.113.5 443 tcp-client" "203.0.113.5 1194"
	ks_refresh
	ks_expect "$(ks_port_rules 203.0.113.5 udp 1194)
$(ks_port_rules 203.0.113.5 tcp 443)" \
		"a remote's own protocol gets its own rule (duplicate ports once)"
	rm -f "$KS_SESSION/profile.ovpn" "$KS_SESSION/openvpn.log" "$KS_SESSION/kill_switch.server"

	# The user's own state file never chooses the server, however private
	printf 'status=enabled\nserver_ip=198.51.100.7\ntimestamp=0\ninterface=tun0\n' > "$KS_STATE"
	chmod 600 "$KS_STATE"
	ks_refresh
	ks_expect "" "the user's state file does not choose the server"

	# A record others can write, or a symlinked one, is not trusted
	local record="$KS_SESSION/kill_switch.server"
	printf '198.51.100.7 udp 1194\n' > "$record"
	chmod 666 "$record"
	ks_refresh
	ks_expect "" "a group- or world-writable server record is not trusted"

	local real="$WORK_DIR/ks288-elsewhere"
	printf '198.51.100.7 udp 1194\n' > "$real"
	chmod 600 "$real"
	rm -f "$record"
	ln -s "$real" "$record"
	ks_refresh
	ks_expect "" "a symlinked server record is not trusted"
	rm -f "$record" "$real"

	# Malformed record lines are dropped; valid ones still apply
	printf '198.51.100.7 udp 1194,99999\n198.51.100.7 tcp 0\n198.51.100.7 udp 1194;x\n999.1.1.1 udp 1194\n198.51.100.7 tcp 443\n' > "$record"
	chmod 600 "$record"
	ks_refresh
	ks_expect "$(ks_port_rules 198.51.100.7 tcp 443)" \
		"malformed server record lines are dropped"
	rm -f "$record"

	# Profile parsing: CRLF, comment lines, a trailing comment, a remote
	# without a port (the profile's port applies), an invalid last line
	chmod 750 "$KS_SESSION"
	printf 'client\r\n# remote 203.0.113.5 9999\r\n; remote 203.0.113.5 9998\r\nproto udp\r\nport 4569\r\nremote 203.0.113.5 1194 # nearest\r\nremote 203.0.113.5\r\nport not-a-port\r\n' \
		> "$KS_SESSION/profile.ovpn"
	printf '2026-11-16 10:39:48 UDPv4 link remote: [AF_INET]203.0.113.5:1194\n' > "$KS_SESSION/openvpn.log"
	# Explicit modes: a umask like CI's 0002 would leave them group-writable
	chmod 600 "$KS_SESSION/profile.ovpn"
	chmod 640 "$KS_SESSION/openvpn.log"
	ks_refresh
	ks_expect "$(ks_port_rules 203.0.113.5 udp 1194,4569)" \
		"profiles with CRLF, comments and an invalid last line are parsed"
	rm -f "$KS_SESSION/kill_switch.server"

	# The last line counts even without a newline
	printf 'client\nproto tcp\nremote 203.0.113.5 443' > "$KS_SESSION/profile.ovpn"
	ks_refresh
	ks_expect "$(ks_port_rules 203.0.113.5 tcp 443)" \
		"a profile's last line counts without a trailing newline"
	rm -f "$KS_SESSION/kill_switch.server"

	# More than 15 ports: the first 15, with a warning
	local many=() n
	for n in $(seq 1001 1017); do many+=("203.0.113.5 $n"); done
	ks_session udp 203.0.113.5 1001 "${many[@]}"
	ks_refresh
	ks_expect "$(ks_port_rules 203.0.113.5 udp "$(seq -s, 1001 1015)")" \
		"more than 15 ports: the first 15 are allowed"
	grep -qi "15" "$KS_RULES/out"
	report $? "dropping ports past 15 is reported" "dropping ports past 15 is reported" "$(cat "$KS_RULES/out")"
	rm -f "$KS_SESSION/kill_switch.server"

	# An IPv6-only profile allows nothing here, and says so
	ks_session udp6 203.0.113.5 1194 "203.0.113.5 1194"
	ks_refresh
	ks_expect "" "an IPv6-only profile allows no server"
	grep -q "not in its profile" "$KS_RULES/out"
	report $? "a server the profile cannot allow is reported" \
		"a server the profile cannot allow is reported" "$(cat "$KS_RULES/out")"

	# A session file root cannot read (sudo fails, or it vanished mid-read)
	ks_session udp 203.0.113.5 1194 "203.0.113.5 1194"
	touch "$KS_RULES/nocat"
	ks_refresh
	ks_expect "" "an unreadable session file allows no server and does not abort"
	rm -f "$KS_RULES/nocat"

	# enable with the tunnel up but no server it can allow refuses and
	# changes nothing (#334): such a kill switch would block every reconnect
	touch "$KS_RULES/tun0"
	rm -f "$KS_SESSION/openvpn.log" "$KS_SESSION/profile.ovpn" "$KS_SESSION/kill_switch.server"
	ks_run enable
	local refused=1
	[[ $(cat "$KS_RULES/rc") != 0 && ! -e $KS_RULES/v4 ]] && grep -q "Not enabled" "$KS_RULES/out" && refused=0
	report "$refused" "enable with no VPN server it can allow refuses and changes nothing" \
		"enable with no VPN server it can allow refuses and changes nothing" \
		"rc=$(cat "$KS_RULES/rc") v4=$([[ -e $KS_RULES/v4 ]] && echo written) $(tr '\n' ' ' < "$KS_RULES/out")"

	# An out-of-range IP given to enable is not used: also refused
	ks_run enable 256.1.1.1
	refused=1
	[[ $(cat "$KS_RULES/rc") != 0 && ! -e $KS_RULES/v4 ]] && refused=0
	report "$refused" "an invalid IP given to enable is not allowed (refused)" \
		"an invalid IP given to enable is not allowed (refused)" "rc=$(cat "$KS_RULES/rc")"

	# --force is the deliberate way to block everything without a server
	ks_run enable --force
	ks_expect "" "enable --force with no server still enables (blocks everything)"

	# disable removes the record
	printf '198.51.100.7 udp 1194\n' > "$KS_SESSION/kill_switch.server"
	chmod 600 "$KS_SESSION/kill_switch.server"
	ks_run disable
	local removed=1
	[[ ! -e $KS_SESSION/kill_switch.server && $(cat "$KS_RULES/rc") == 0 ]] && removed=0
	report "$removed" "disable removes the server record" "disable removes the server record" "$(cat "$KS_RULES/out")"
	rm -f "$KS_RULES/tun0"
	rm -rf "$KS_STUBS" "$KS_RULES" "$KS_SESSION" "$KS_STATE"
}

# ---------------------------------------------------------------------------
# 14. Dispatcher (root): config values cannot inject code via arithmetic.
# ---------------------------------------------------------------------------
test_dispatcher_config_injection() {
	local hook="$PROJECT_ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect"
	local marker="$WORK_DIR/injected"
	rm -f "$marker"
	local result
	result=$(
		# shellcheck disable=SC2034  # read by the extracted load_config
		DEFAULT_COOLDOWN=30
		# shellcheck disable=SC2034
		DEFAULT_MAX_ATTEMPTS=3
		CONFIG_FILE="$WORK_DIR/evil.conf"
		printf 'AUTO_RECONNECT=true\nAUTO_RECONNECT_COOLDOWN=a[$(touch %s)]\nAUTO_RECONNECT_MAX_ATTEMPTS=x\n' "$marker" > "$CONFIG_FILE"
		user_cat() { cat "$1"; }
		eval "$(sed -n '/^load_config() {/,/^}/p' "$hook")"
		load_config
		elapsed=5
		[[ $elapsed -lt $COOLDOWN ]] || true
		echo "$COOLDOWN/$MAX_ATTEMPTS"
	)
	if [[ ! -e $marker && $result == "30/3" ]]; then
		test_pass "dispatcher rejects non-numeric cooldown/max-attempts"
	else
		test_fail "dispatcher rejects non-numeric cooldown/max-attempts" "result=$result injected=$([[ -e $marker ]] && echo yes || echo no)"
	fi
}

# ---------------------------------------------------------------------------
# 15. Hooks never run `connect <path>` (connect takes a country code).
# ---------------------------------------------------------------------------
test_hooks_use_custom_for_paths() {
	local f bad=""
	for f in "$PROJECT_ROOT/etc/NetworkManager/dispatcher.d/50-vpn-reconnect" "$SRC_DIR/vpn-recovery" "$PROJECT_ROOT/etc/elogind/system-sleep/50-vpn-sleep"; do
		grep -qE 'vpn-connector"? connect "\$(profile|PROFILE)"' "$f" && bad+=" $(basename "$f")"
		grep -qE 'VPN_CONNECTOR"? connect "\$profile"' "$f" && bad+=" $(basename "$f")"
	done
	[[ -z $bad ]]
	report $? "hooks reconnect via 'custom <profile>'" "hooks reconnect via 'custom <profile>'" "$bad"
}

# ---------------------------------------------------------------------------
# 16. Root accepts only the real user's or root's profiles (#370). Root with
#     no known user accepts only root's own, as for WireGuard profiles.
# ---------------------------------------------------------------------------
test_root_profile_ownership() {
	local dir="$WORK_DIR/owner-locations" results expected
	mkdir -p "$dir"
	: > "$dir/se-1.ovpn"
	results=$(
		# shellcheck disable=SC1091
		source "$SRC_DIR/vpn-validators"
		stat() {
			local a
			for a in "$@"; do
				[[ $a == -c || $a == %U || $a == -- ]] || echo "$T_OWNER"
			done
		}
		whoami() { echo "$T_ME"; }
		for c in "root alice alice" "root alice mallory" "root alice root" "root - alice" "root - root" \
			"alice - alice" "alice - mallory" "alice - root"; do
			read -r T_ME REAL_USER T_OWNER <<< "$c"
			[[ $REAL_USER == - ]] && REAL_USER=""
			single=no batch=no
			validate_profile_path "$dir/se-1.ovpn" "$dir" 2> /dev/null && single=ok
			[[ -n $(filter_valid_profile_paths "$dir" <<< "$dir/se-1.ovpn") ]] && batch=ok
			echo "$c:$single:$batch"
		done
	)
	expected="root alice alice:ok:ok
root alice mallory:no:no
root alice root:ok:ok
root - alice:no:no
root - root:ok:ok
alice - alice:ok:ok
alice - mallory:no:no
alice - root:ok:ok"
	local rc=0
	[[ $results == "$expected" ]] || rc=1
	report "$rc" "root accepts only the real user's or root's profiles" "root accepts only the real user's or root's profiles" \
		"$(diff <(echo "$expected") <(echo "$results") | tr '\n' ' ')"
}

test_connect_runs_cleanup_on_unhealthy
test_connect_retries_after_timeout
test_failed_attempt_keeps_openvpn_reason
test_tmp_log_cannot_spoof_success
test_progress_stage_transitions
test_profile_content_validation
test_openvpn_invocation
test_session_files_user_group
test_session_record_openvpn
test_openvpn_start_failure_detected
test_dns_helper_trust
test_dns_helper_script
test_cleanup_keeps_held_lock
test_process_matching
test_stale_pid_file_ignored
test_cleanup_fast_and_graceful
test_pid_reuse_between_stages
test_shared_lib_paths
test_detect_real_user
test_kill_switch_netns
test_kill_switch_refresh_without_tunnel
test_kill_switch_trusted_server_sources
test_dispatcher_config_injection
test_hooks_use_custom_for_paths
test_root_profile_ownership

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
	for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
	exit 1
fi
exit 0
