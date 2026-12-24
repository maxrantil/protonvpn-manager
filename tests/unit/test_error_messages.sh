#!/bin/bash
# ABOUTME: Tests that error messages say what to do next (#191, PDR-ACTIONABLE-ERRORS D1-D5, D11): vpn_error, its helpers, their callers
# ABOUTME: Runs a temp copy of src/ with fakes and stubs (no root, no network, no live VPN); static checks read src/ itself
# shellcheck disable=SC2016  # snippets are expanded by the inner bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC="$PROJECT_ROOT/src"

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

# has <text> <pattern>: the text contains the fixed string
has() { [[ $1 == *"$2"* ]]; }
lacks() { [[ $1 != *"$2"* ]]; }

# plain <text>: no ESC byte, none of the symbols, no blank line (PDR §5,
# accessible)
plain() {
    local line
    [[ $1 != *$'\033'* ]] || return 1
    [[ $1 != *✓* && $1 != *✗* && $1 != *⚠* && $1 != *⟳* ]] || return 1
    while IFS= read -r line; do
        [[ $line =~ [^[:space:]] ]] || return 1
    done <<< "$1"
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# A temp copy of src/, with vpn_error wrapped to record each call's
# argument count and 6th argument (D11 item 1). Helpers call vpn_error by
# name, so their calls are recorded too.
COPY="$WORK/src"
mkdir -p "$COPY"
command cp -a "$SRC/." "$COPY/"
CALLS="$WORK/vpn_error.calls"
: > "$CALLS"
cat >> "$COPY/vpn-error-handler" << 'EOF'

# test_error_messages.sh: record every call (count, 6th argument)
if [[ -n ${VPN_ERROR_CALLS:-} ]] && declare -F vpn_error > /dev/null; then
    eval "_recorded_$(declare -f vpn_error)"
    vpn_error() {
        printf '%s\t%s\n' "$#" "${6:-}" >> "$VPN_ERROR_CALLS"
        _recorded_vpn_error "$@"
    }
fi
EOF

FAKES="$WORK/fakes"
mkdir -p "$FAKES"
# sudo, pgrep, kill: never reach the real ones
printf '#!/bin/bash\nexit 1\n' > "$FAKES/sudo"
printf '#!/bin/bash\nexit 1\n' > "$FAKES/pgrep"
printf '#!/bin/bash\nexit 0\n' > "$FAKES/ping"
# openvpn: only for the dependency check, so ip is the one program missing
# (Ubuntu keeps it in /usr/sbin, outside this test's PATH)
printf '#!/bin/bash\nexit 0\n' > "$FAKES/openvpn"
chmod +x "$FAKES"/*

CASE_N=0
# fresh: a new home under WORK for one case
fresh() {
    CASE_N=$((CASE_N + 1))
    T="$WORK/c$CASE_N"
    mkdir -p "$T/home/.config/vpn/locations" "$T/home/.local/state/vpn" "$T/run" "$T/session"
    chmod 700 "$T/run"
}

# in_env <src dir> <shell code> [VAR=value...]: run with a clean environment
# in the case's home; prints stdout and stderr, then "rc=<status>"
in_env() {
    local dir=$1 code=$2
    shift 2
    env -i PATH="$FAKES:/usr/bin:/bin" HOME="$T/home" XDG_RUNTIME_DIR="$T/run" \
        XDG_STATE_HOME="$T/home/.local/state" XDG_CACHE_HOME="$T/home/.cache" \
        XDG_CONFIG_HOME="$T/home/.config" VPN_LOG_DIR="$T/home/.local/state/vpn" \
        VPN_SESSION_DIR="$T/session" LOCATIONS_DIR="$T/home/.config/vpn/locations" \
        VPN_PID_FILE="$T/openvpn.pid" VPN_ERROR_CALLS="$CALLS" D="$dir" \
        VPN_TUNNEL_WATCH="$T/no-tunnel-watch" VPN_TUNNEL_WATCH_PID="$T/no-watch.pid" \
        "$@" "$BASH" -c "$code" 2>&1
}

# handler <shell code> [VAR=value...]: the handler alone (no vpn-utils)
handler() {
    in_env "$COPY" 'source "$D/vpn-colors"; source "$D/vpn-error-handler"; set +e
        '"$1"'
        echo "rc=$?"' NO_COLOR=1 "${@:2}"
}

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}Error messages say what to do next (#191)${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

#############################################
echo -e "\n${T_BLUE}vpn_error (D1)${T_NC}"
#############################################

fresh
out=$(handler 'vpn_error 2 TEST-COMP PROCESS "It broke" "the context" "do this: vpn doctor"')
check "a call with a step prints the message" "$out" has "$out" "[ERROR] PROCESS: It broke"
check "DETAILS is printed" "$out" has "$out" "DETAILS: the context"
check "the step is printed" "$out" has "$out" "NEXT STEPS: do this: vpn doctor"
check "no COMPONENT: line on screen" "$out" lacks "$out" "COMPONENT:"
check "the component isn't on screen at all" "$out" lacks "$out" "TEST-COMP"
log=$(cat "$T/home/.local/state/vpn/vpn_errors.log" 2> /dev/null)
check "the component is in the log" "$log" has "$log" "[TEST-COMP]"

fresh
out=$(handler 'vpn_error 2 TEST PROCESS "Msg" "" "Step" "ERR-001"')
check "no ERROR ID line, even with a 7th argument" "$out" lacks "$out" "ERROR ID"
check "no vpn help error" "$out" lacks "$out" "vpn help error"
check "no DETAILS line for an empty context" "$out" lacks "$out" "DETAILS"

fresh
out=$(handler 'vpn_error 2 TEST CONFIG "No step given" "ctx"')
check "a call without a step still prints the message" "$out" has "$out" "No step given"
check "... and its details" "$out" has "$out" "DETAILS: ctx"
check "... and says no step was given" "$out" has "$out" "NEXT STEPS: none given (a bug: please report it)"
check "... returns 1 for an error" "$out" has "$out" "rc=1"
check "the category's old default step is gone" "$out" lacks "$out" "Check configuration file syntax"
out=$(handler 'vpn_error 3 TEST NETWORK "Warned"')
check "a warning without a step returns 2" "$out" has "$out" "rc=2"
check "... and says none given" "$out" has "$out" "none given"
out=$(handler 'vpn_error 4 TEST NETWORK "Info"')
check "an info without a step returns 0" "$out" has "$out" "rc=0"
out=$(handler 'vpn_error 1 TEST PROCESS "Crit"')
check "a critical without a step returns 1" "$out" has "$out" "rc=1"
out=$(handler 'vpn_error 2 TEST PROCESS ""')
check "a missing message is still an internal error" "$out" has "$out" "[INTERNAL ERROR]"

#############################################
echo -e "\n${T_BLUE}Helpers (D1, D3)${T_NC}"
#############################################

fresh
out=$(handler 'file_not_found_error TEST "The profiles directory" /no/such/dir "Make it"')
check "file_not_found_error: <what> not found" "$out" has "$out" "[ERROR] FILE_ACCESS: The profiles directory not found"
check "file_not_found_error: the path in DETAILS" "$out" has "$out" "DETAILS: /no/such/dir"
check "file_not_found_error: the caller's step" "$out" has "$out" "NEXT STEPS: Make it"
check "file_not_found_error: no 'Configuration file not found'" "$out" lacks "$out" "Configuration file not found"

out=$(handler 'process_error TEST "Could not stop it" "PID 42" "Check it: ps -p 42"')
check "process_error: the caller's message" "$out" has "$out" "[ERROR] PROCESS: Could not stop it"
check "process_error: the details" "$out" has "$out" "DETAILS: PID 42"
check "process_error: the step" "$out" has "$out" "NEXT STEPS: Check it: ps -p 42"
check "process_error: no 'Process operation failed'" "$out" lacks "$out" "Process operation failed"

out=$(handler 'network_error TEST "DNS failed"')
check "network_error: unchanged message" "$out" has "$out" "Network connection not available"
check "network_error: its default step" "$out" has "$out" "NEXT STEPS: Check network connection"

out=$(handler 'dependency_error TEST ip flock')
check "dependency_error: Required programs missing" "$out" has "$out" "[ERROR] DEPENDENCY: Required programs missing"
check "dependency_error: the programs in DETAILS" "$out" has "$out" "DETAILS: Missing: ip flock"
check "dependency_error without vpn-utils: program names" "$out" has "$out" "NEXT STEPS: sudo pacman -S ip flock"

out=$(handler 'source "$D/vpn-utils"; dependency_error TEST ip flock wg resolvconf iptables ip6tables curl')
check "dependency_error with vpn-utils: the packages, each once" "$out" \
    has "$out" "NEXT STEPS: sudo pacman -S iproute2 util-linux wireguard-tools openresolv iptables curl"
check "dependency_error with vpn-utils: the programs in DETAILS" "$out" \
    has "$out" "DETAILS: Missing: ip flock wg resolvconf iptables ip6tables curl"

out=$(handler 'dependency_error TEST')
check "dependency_error with no program never prints an empty pacman command" "$out" lacks "$out" "pacman -S "$'\n'
out=$(handler 'set -u; file_not_found_error; process_error; dependency_error; network_error; echo survived')
check "helpers without arguments don't abort under set -u" "$out" has "$out" "survived"
check "... and print no unbound variable" "$out" lacks "$out" "unbound variable"

out=$(handler 'declare -F permission_error config_error || echo none')
check "permission_error and config_error are removed" "$out" has "$out" "none"

# From here on every vpn_error call must have a step: the step-less calls
# above were on purpose
: > "$CALLS"

#############################################
echo -e "\n${T_BLUE}package_for_program (D3)${T_NC}"
#############################################

fresh
out=$(in_env "$COPY" 'source "$D/vpn-utils"; set +e
    for p in openvpn ip flock wg resolvconf iptables ip6tables curl bc; do
        printf "%s=%s:%s\n" "$p" "$(package_for_program "$p")" "$?"
    done')
for row in openvpn=openvpn ip=iproute2 flock=util-linux wg=wireguard-tools resolvconf=openresolv \
    iptables=iptables ip6tables=iptables curl=curl bc=bc; do
    check "package_for_program ${row%%=*} → ${row#*=} (returns 0)" "$out" has "$out" "$row:0"
done

#############################################
echo -e "\n${T_BLUE}vpn: unknown command, install incomplete (D2, D4)${T_NC}"
#############################################

fresh
out=$(in_env "$COPY" 'bash "$D/vpn" frobnicate; echo "rc=$?"' NO_COLOR=1)
check "vpn frobnicate: Unknown command" "$out" has "$out" "Unknown command 'frobnicate'"
check "vpn frobnicate: the step names vpn help" "$out" has "$out" "NEXT STEPS: Run 'vpn help' for the list of commands"
check "vpn frobnicate: exit status 1" "$out" has "$out" "rc=1"
check "vpn frobnicate: no COMPONENT:" "$out" lacks "$out" "COMPONENT:"
check "vpn frobnicate, NO_COLOR: plain text" "$(cat -A <<< "$out" | head -5)" plain "$out"
out=$(in_env "$COPY" 'bash "$D/vpn" --accessible frobnicate; echo "rc=$?"')
check "vpn frobnicate, --accessible: plain text" "$(cat -A <<< "$out" | head -5)" plain "$out"

# A copy without vpn-manager: vpn resolves its siblings from its own
# directory
INCOMPLETE="$WORK/incomplete"
mkdir -p "$INCOMPLETE"
command cp -a "$COPY/." "$INCOMPLETE/"
mv "$INCOMPLETE/vpn-manager" "$WORK/vpn-manager.aside"
for mode in NO_COLOR --accessible; do
    fresh
    if [[ $mode == NO_COLOR ]]; then
        out=$(in_env "$INCOMPLETE" 'bash "$D/vpn" status; echo "rc=$?"' NO_COLOR=1)
    else
        out=$(in_env "$INCOMPLETE" 'bash "$D/vpn" --accessible status; echo "rc=$?"')
    fi
    check "install incomplete ($mode): says a component is missing" "$out" has "$out" "A component of vpn not found"
    check "install incomplete ($mode): the path" "$out" has "$out" "DETAILS: $INCOMPLETE/vpn-manager"
    check "install incomplete ($mode): reinstall with ./install.sh" "$out" has "$out" "./install.sh"
    check "install incomplete ($mode): then vpn doctor" "$out" has "$out" "Then: vpn doctor"
    check "install incomplete ($mode): exit status 1" "$out" has "$out" "rc=1"
    check "install incomplete ($mode): plain text" "$(cat -A <<< "$out" | head -5)" plain "$out"
done

#############################################
echo -e "\n${T_BLUE}Connector: programs, session files (D3, D5)${T_NC}"
#############################################

# connector <shell code> [VAR=value...]: the connector sourced from the copy
connector() {
    in_env "$COPY" 'source "$D/vpn-connector" > /dev/null 2>&1; set +e
        '"$1"'
        echo "rc=$?"' "${@:2}"
}

for mode in NO_COLOR VPN_ACCESSIBLE_MODE; do
    fresh
    # ip missing: command -v answers for it as if it weren't on the PATH
    out=$(connector 'command() { if [[ $1 == -v && $2 == ip ]]; then return 1; fi; builtin command "$@"; }
        check_dependencies' "$mode=1")
    check "missing ip ($mode): DETAILS names the program" "$out" has "$out" "DETAILS: Missing: ip"
    check "missing ip ($mode): the step installs iproute2" "$out" has "$out" "NEXT STEPS: sudo pacman -S iproute2"
    check "missing ip ($mode): returns 1" "$out" has "$out" "rc=1"
    check "missing ip ($mode): plain text" "$(cat -A <<< "$out" | head -5)" plain "$out"

    fresh
    printf 'client\nremote 192.0.2.1 1194\n' > "$T/home/.config/vpn/locations/se-1.ovpn"
    printf 'user\npass\n' > "$T/home/.config/vpn/vpn-credentials.txt"
    chmod 600 "$T/home/.config/vpn/vpn-credentials.txt"
    out=$(connector 'validate_profile_content() { return 0; }; prepare_session_dir() { return 1; }
        start_openvpn_daemon "$LOCATIONS_DIR/se-1.ovpn"' "$mode=1")
    check "session files ($mode): the message" "$out" has "$out" "Cannot prepare root-owned session files in $T/session"
    check "session files ($mode): sudo -v" "$out" has "$out" "sudo -v"
    check "session files ($mode): then vpn doctor" "$out" has "$out" "vpn doctor"
    check "session files ($mode): returns 1" "$out" has "$out" "rc=1"
    check "session files ($mode): plain text" "$(cat -A <<< "$out" | head -5)" plain "$out"
done

#############################################
echo -e "\n${T_BLUE}vpn-manager: stopping a process (D4)${T_NC}"
#############################################

# manager <shell code>: vpn-manager sourced from the copy, an OpenVPN
# process 4242 that is "running"
manager() {
    in_env "$COPY" 'source "$D/vpn-manager" > /dev/null 2>&1; set +e
        is_vpn_running() { return 0; }; get_vpn_pid() { echo 4242; }
        log_vpn_event() { :; }; cleanup_files() { :; }
        '"$1"'
        echo "rc=$?"' NO_COLOR=1
}

fresh
out=$(manager 'signal_openvpn_process() { return 1; }; stop_vpn_process')
check "no signal sent: check it with ps -p <pid>" "$out" has "$out" "ps -p 4242"
check "no signal sent: then vpn kill" "$out" has "$out" "vpn kill"
check "no signal sent: returns 1" "$out" has "$out" "rc=1"
fresh
out=$(manager 'signal_openvpn_process() { return 0; }; wait_for_pids_exit() { return 0; }; stop_vpn_process')
check "process still running: vpn kill" "$out" has "$out" "vpn kill"
check "process still running: never vpn kill-all" "$out" lacks "$out" "vpn kill-all"
check "process still running: returns 1" "$out" has "$out" "rc=1"

#############################################
echo -e "\n${T_BLUE}Every vpn_error call above had a next step (D11 item 1)${T_NC}"
#############################################

calls=$(wc -l < "$CALLS")
bad=$(awk -F'\t' '$1 < 6 || $2 == ""' "$CALLS")
check "vpn_error was called (the wrapper records)" "$calls calls" test "$calls" -gt 0
check "every recorded call had 6 arguments and a step" "$bad" test -z "$bad"

#############################################
echo -e "\n${T_BLUE}Static checks of src/ (D11 items 2-8)${T_NC}"
#############################################

# calls_of <name> <file...>: each call of the function at a command
# position, continued lines joined, as <file>:<line> TAB <words> TAB
# <word1>\x1f<word2>... An awk that honours quotes counts the words
# ("" is one word). Comment lines are skipped; a call whose line above
# is "# no next step: <why>" is marked with words = "ok".
calls_of() {
    local name=$1
    shift
    awk -v name="$name" '
    function tokenize(s, words,   i, c, n, w, inw, sq, dq, dep, stop) {
        n = 0; w = ""; inw = 0; sq = 0; dq = 0; dep = 0; stop = ""
        for (i = 1; i <= length(s); i++) {
            c = substr(s, i, 1)
            if (sq) { if (c == "\047") sq = 0; else w = w c; continue }
            if (dq) {
                if (c == "\\") { w = w substr(s, i + 1, 1); i++; continue }
                if (c == "$" && substr(s, i + 1, 1) == "(") { dep++; w = w "$("; i++; continue }
                if (c == ")" && dep > 0) dep--
                if (c == "\"" && dep == 0) { dq = 0; continue }
                w = w c; continue
            }
            if (dep > 0) { if (c == "(") dep++; if (c == ")") dep--; w = w c; continue }
            if (c == "\\") { w = w substr(s, i + 1, 1); i++; inw = 1; continue }
            if (c == "\047") { sq = 1; inw = 1; continue }
            if (c == "\"") { dq = 1; inw = 1; continue }
            if (c == "$" && substr(s, i + 1, 1) == "(") { dep = 1; w = w "$("; i++; inw = 1; continue }
            if (c == " " || c == "\t") { if (inw) { words[++n] = w; w = ""; inw = 0 }; continue }
            if (c ~ /[;|&<>)}]/) { stop = c; break }
            if (c == "#" && !inw) break
            w = w c; inw = 1
        }
        if (inw) {
            # "2>" ends the call: the 2 is a file descriptor, not a word
            if (!(stop == ">" && w ~ /^[0-9]$/)) words[++n] = w
        }
        return n
    }
    FNR == 1 { prev = ""; joined = ""; start = 0 }
    {
        line = $0
        if (joined == "") start = FNR
        if (line ~ /\\$/) { joined = joined substr(line, 1, length(line) - 1) " "; next }
        line = joined line; joined = ""
        if (line ~ /^[[:space:]]*#/) { prev = line; next }
        re = "(^[[:space:]]*|[;&|{!()][[:space:]]*|(then|do|else|elif|if)[[:space:]]+)" name "([[:space:]]|$)"
        if (match(line, re) && line !~ (name "[[:space:]]*\\(\\)")) {
            rest = substr(line, RSTART + RLENGTH)
            delete words
            n = tokenize(rest, words)
            out = ""
            for (k = 1; k <= n; k++) out = out (k > 1 ? "\037" : "") words[k]
            marked = (prev ~ /#[[:space:]]*no next step:/) ? "ok" : n
            printf "%s:%d\t%s\t%s\n", FILENAME, start, marked, out
        }
        prev = line
    }' "$@"
}

# The files that call the handler (helper bodies, in the handler itself,
# are skipped: their arguments are variables)
mapfile -t CALLERS < <(grep -lE '\b(vpn_error|file_not_found_error|process_error|dependency_error|network_error)\b' "$SRC"/* |
    grep -v '/vpn-error-handler$')

# lint_vpn_error <file...>: prints each call without a step (fewer than 6
# arguments, or an empty 6th), unless marked
lint_vpn_error() {
    local where n words
    while IFS=$'\t' read -r where n words; do
        [[ $n == ok ]] && continue
        local -a w=()
        IFS=$'\037' read -ra w <<< "$words"
        if ((n < 6)) || [[ -z ${w[5]:-} ]]; then echo "$where ($n arguments)"; fi
    done < <(calls_of vpn_error "$@")
}

bad=$(lint_vpn_error "${CALLERS[@]}")
check "every vpn_error call in src/ has a next step (lint)" "$bad" test -z "$bad"
n=$(calls_of vpn_error "${CALLERS[@]}" | wc -l)
# Every line that names a function at all (comments and definitions left
# out) is a call the parser finds: none slips past the lint
for name in vpn_error file_not_found_error process_error dependency_error network_error; do
    found=$(calls_of "$name" "${CALLERS[@]}" | wc -l)
    named=$(cat "${CALLERS[@]}" | grep -vE '^[[:space:]]*#' | grep -E "(^|[^a-z_])$name([[:space:]]|\$)" |
        grep -cvE "${name}[[:space:]]*\(\)" || true)
    check "the parser finds every $name call ($named named)" "found $found" test "$found" -eq "$named"
done
check "the lint finds the vpn_error calls (≥ 10)" "found $n" test "$n" -ge 10
planted="$WORK/planted"
printf '#!/bin/bash\nf() {\n    vpn_error "$ERROR_HIGH" "$C" "$ERR_X" "msg" ""\n    echo vpn_errors.log\n    vpn_error "$ERROR_HIGH" "$C" \\\n        "$ERR_X" "msg" "" "a step"\n}\n' > "$planted"
bad=$(lint_vpn_error "$planted")
check "positive control: the lint catches a planted call without a step" "$bad" has "$bad" "planted:3 (5 arguments)"
check "positive control: a continued call with a step passes" "$bad" lacks "$bad" "planted:5"
check "positive control: vpn_errors.log isn't a call" "$bad" test "$(wc -l <<< "$bad")" -eq 1

# arity <name> <min> <max> <file...>: prints each call whose argument count
# is outside the range
arity() {
    local name=$1 min=$2 max=$3 where n words
    shift 3
    while IFS=$'\t' read -r where n words; do
        [[ $n == ok ]] && continue
        if ((n < min || n > max)); then echo "$where: $name with $n arguments"; fi
    done < <(calls_of "$name" "$@")
}
bad=$(
    arity file_not_found_error 4 4 "${CALLERS[@]}"
    arity process_error 4 4 "${CALLERS[@]}"
    arity dependency_error 2 99 "${CALLERS[@]}"
    arity network_error 2 3 "${CALLERS[@]}"
)
check "every helper call has the arguments of D1" "$bad" test -z "$bad"
# A helper's step is never given as an empty literal
bad=$(for spec in file_not_found_error:4 process_error:4 network_error:3; do
    calls_of "${spec%%:*}" "${CALLERS[@]}" | while IFS=$'\t' read -r where n words; do
        IFS=$'\037' read -ra w <<< "$words"
        idx=${spec##*:}
        if ((n >= idx)) && [[ -z ${w[idx - 1]} ]]; then echo "$where: ${spec%%:*} with an empty step"; fi
    done
done)
check "no helper call passes an empty step" "$bad" test -z "$bad"
# dependency_error takes program names, never a command or a sentence
bad=$(calls_of dependency_error "${CALLERS[@]}" | while IFS=$'\t' read -r where n words; do
    IFS=$'\037' read -ra w <<< "$words"
    for arg in "${w[@]:1}"; do
        [[ $arg =~ ^[a-z0-9._-]+$ || $arg == \$* ]] || echo "$where: '$arg'"
    done
done)
check "dependency_error is given program names only" "$bad" test -z "$bad"
printf '#!/bin/bash\nfile_not_found_error "$C" "$f" "Check it"\n' > "$planted"
bad=$(arity file_not_found_error 4 4 "$planted")
check "positive control: an old-form file_not_found_error call is caught" "$bad" test -n "$bad"

# The commands vpn help lists: the first word of each line indented by
# exactly two spaces, in the sections before "Global options"
fresh
help_commands=$(in_env "$SRC" 'bash "$D/vpn" help' NO_COLOR=1 | sed '/^Global options/,$d' |
    grep -E '^  [a-z]' | awk '{print $1}' | sort -u)
check "vpn help lists commands (connect, kill, doctor)" "$help_commands" \
    eval 'grep -qx connect <<< "$help_commands" && grep -qx kill <<< "$help_commands" && grep -qx doctor <<< "$help_commands"'

# Prose that matches "vpn <word>" without naming a command. Kept short.
IGNORED_WORDS=" " # none needed today

# step_texts <file...>: the text of every next step: NEXT STEPS and Fix:
# lines, and the step arguments of vpn_error and the helpers
step_texts() {
    local where n words
    grep -hoE '(NEXT STEPS|Fix:).*' "$@" 2> /dev/null
    # Steps built by a function (session_files_step): its body
    awk '/^[a-z_]+_step\(\) \{/,/^}/' "$@" 2> /dev/null
    local spec name idx
    for spec in vpn_error:6 file_not_found_error:4 process_error:4 network_error:3; do
        name=${spec%%:*} idx=${spec##*:}
        while IFS=$'\t' read -r where n words; do
            local -a w=()
            IFS=$'\037' read -ra w <<< "$words"
            echo "${w[idx - 1]:-}"
        done < <(calls_of "$name" "$@")
    done
}

# unknown_commands <file...>: the vpn <word> in steps that vpn help
# doesn't list
unknown_commands() {
    step_texts "$@" | grep -oE '\bvpn [a-z][a-z-]*' | awk '{print $2}' | sort -u |
        while IFS= read -r word; do
            grep -qx -- "$word" <<< "$help_commands" && continue
            [[ $IGNORED_WORDS == *" $word "* ]] && continue
            echo "vpn $word"
        done
}
mapfile -t ALL_SRC < <(find "$SRC" -maxdepth 1 -type f)
bad=$(unknown_commands "${ALL_SRC[@]}")
check "every vpn command in a next step is one vpn help lists" "$bad" test -z "$bad"
printf '#!/bin/bash\nprocess_error "$C" "msg" "details" "Try vpn kill-all"\necho "  Fix: vpn frobnicate"\n' > "$planted"
bad=$(unknown_commands "$planted")
check "positive control: a planted vpn kill-all is caught" "$bad" has "$bad" "vpn kill-all"
check "positive control: a planted Fix: vpn frobnicate is caught" "$bad" has "$bad" "vpn frobnicate"

bad=$(grep -nE 'COMPONENT:|vpn help error' "${ALL_SRC[@]}")
check "nothing on screen says COMPONENT: or vpn help error" "$bad" test -z "$bad"

# Root code stays off the user's log (#179)
ROOT_CODE=("$SRC/vpn-validators" "$SRC/vpn-kill-switch" "$SRC/vpn-utils" "$PROJECT_ROOT"/etc/NetworkManager/dispatcher.d/* "$PROJECT_ROOT"/etc/elogind/system-sleep/*)
bad=$(for name in vpn_error file_not_found_error process_error dependency_error network_error critical_process_error; do
    calls_of "$name" "${ROOT_CODE[@]}"
done)
check "root code calls no vpn_error or helper (#179)" "$bad" test -z "$bad"

bad=$(grep -n 'Check installation and file permissions' "$SRC/vpn")
check "src/vpn has no 'Check installation and file permissions'" "$bad" test -z "$bad"
n=$(grep -cE '^component_missing\(\) \{' "$SRC/vpn")
check "component_missing is defined once" "defined $n times" test "$n" -eq 1
n=$(calls_of component_missing "$SRC/vpn" | wc -l)
check "the 18 component checks use component_missing" "$n calls" test "$n" -eq 18
n=$(calls_of file_not_found_error "$SRC/vpn" | wc -l)
check "src/vpn calls file_not_found_error only in component_missing and for the profiles directory" "$n calls" test "$n" -eq 2

# Every key of ERROR_TEMPLATES and ERROR_ACTIONS is read somewhere
keys=$(sed -n '/^declare -A ERROR_\(TEMPLATES\|ACTIONS\)=(/,/^)/p' "$SRC/vpn-error-handler" |
    grep -oE '^\s*\["[A-Z_]+"\]' | tr -d ' []"' | sort -u)
bad=""
for array in ERROR_TEMPLATES ERROR_ACTIONS; do
    for key in $(sed -n "/^declare -A $array=(/,/^)/p" "$SRC/vpn-error-handler" | grep -oE '^\s*\["[A-Z_]+"\]' | tr -d ' []"'); do
        grep -qF -- "${array}[$key]" "${ALL_SRC[@]}" || bad+=" ${array}[$key]"
    done
done
check "the templates have keys" "$keys" test -n "$keys"
check "every ERROR_TEMPLATES and ERROR_ACTIONS key is read in src/" "unread:$bad" test -z "$bad"

# vpn-doctor: the package names (D3) and the reinstall step (D2)
bad=$(grep -n 'pacman -S \${missing\[\*\]}' "$SRC/vpn-doctor")
check "vpn-doctor's Install with: maps programs to packages" "$bad" test -z "$bad"
check "vpn-doctor's component lines say how to reinstall" "" \
    grep -qF 'Fix: reinstall (./install.sh from the source directory)' "$SRC/vpn-doctor"
check "the connector's OpenVPN-path step uses package_for_program" "" \
    grep -qF 'package_for_program openvpn' "$SRC/vpn-connector"

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
    exit 1
fi
exit 0
