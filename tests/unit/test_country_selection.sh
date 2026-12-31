#!/bin/bash
# ABOUTME: Behavioural tests: which profiles a country code selects (vpn connect/best/fast <cc>)
# ABOUTME: Country code as a name token, never a substring; Secure Core never chosen by country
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

export HOME="$WORK_DIR/home"
export XDG_RUNTIME_DIR="$WORK_DIR/run"
export XDG_STATE_HOME="$HOME/.local/state"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_CONFIG_HOME="$HOME/.config"
export VPN_LOG_DIR="$XDG_STATE_HOME/vpn"
export LOCATIONS_DIR="$HOME/.config/vpn/locations"
mkdir -p "$LOCATIONS_DIR" "$XDG_RUNTIME_DIR" "$VPN_LOG_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

# Real ProtonVPN names, older/test names, Secure Core, and look-alikes
for name in \
    se-66.protonvpn.udp.ovpn se-1.ovpn wg-SE-374.conf test-se-2.ovpn se-test.ovpn \
    se-au-01.protonvpn.udp.ovpn is-se-01.protonvpn.udp.ovpn ch-se-1.ovpn \
    dk-120.protonvpn.udp.ovpn us-ca-11.protonvpn.udp.ovpn ca-qc-02.protonvpn.udp.ovpn \
    secure-core-test.ovpn base-1.ovpn chase-2.ovpn; do
    printf 'client\nremote 203.0.113.7 1194\n' > "$LOCATIONS_DIR/$name"
done

# Profiles (basenames, sorted, space-separated) selected for a country code
select_for() {
    bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; set +e
        find_profiles_by_country '$1'" 2> /dev/null | xargs -r -n1 basename | sort | tr '\n' ' '
}

# Args: $1 = country code, $2 = expected basenames (sorted, space-separated + trailing space)
expect_selection() {
    local got
    got=$(select_for "$1")
    [[ $got == "$2" ]]
    report $? "'$1' selects: ${2:-nothing}" "got: ${got:-nothing}"
}

test_country_selection() {
    # se-au-01 (Secure Core: enters SE, exits AU) is the profile that sent
    # `vpn connect se` traffic out through Australia
    # (WireGuard profiles are never candidates until #223: wg-SE-374.conf is left out)
    expect_selection se "se-1.ovpn se-66.protonvpn.udp.ovpn se-test.ovpn test-se-2.ovpn "
    expect_selection SE "se-1.ovpn se-66.protonvpn.udp.ovpn se-test.ovpn test-se-2.ovpn "
    expect_selection dk "dk-120.protonvpn.udp.ovpn "
    # Regular US/Canada servers carry a state/province code: not Secure Core
    expect_selection us "us-ca-11.protonvpn.udp.ovpn "
    expect_selection ca "ca-qc-02.protonvpn.udp.ovpn "
    # Only a Secure Core profile mentions AU: no regular AU server to pick
    expect_selection au ""

    # Callers run under set -e/pipefail and abort on a non-zero status
    # (profiles=$(find_profiles_by_country "$cc") || return 1)
    local cc rc bad=""
    for cc in se dk au; do
        bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1
            find_profiles_by_country '$cc' > /dev/null" 2> /dev/null
        rc=$?
        [[ $rc -eq 0 ]] || bad+=" $cc:$rc"
    done
    [[ -z $bad ]]
    report $? "selection succeeds (exit 0) under set -euo pipefail, also when nothing matches" "exit codes:$bad"
}

# A country code ends up in file name matching: anything but a supported
# two-letter code must be refused before it gets there (path traversal,
# command injection). Through the real command, as a user would type it.
test_malicious_country_codes_rejected() {
    local code out accepted="" outside="$WORK_DIR/outside"
    mkdir -p "$outside" && printf 'client\n' > "$outside/se-outside.ovpn"
    # (a real NUL cannot be passed as an argument; "\n" here is the two
    # characters, $'se\nse' a real newline; the last entry ends in a Cyrillic е)
    local -a codes=(
        "../" ".." "/e" "\\" "\n" "./" "s;" "s|" "s&" "\$(" "\`s"
        "../../etc/passwd" "../../../" "se/../../etc" "../outside/se"
        $'se\nse' "se " " se" "s*" "??" "-h" "--" "sе"
    )
    for code in "${codes[@]}"; do
        out=$("$SRC_DIR/vpn-connector" list "$code" 2>&1)
        if ! grep -aq "security validation failed" <<< "$out" || grep -aq "se-outside" <<< "$out"; then
            accepted+=" $(printf '%q' "$code")"
        fi
    done
    [[ -z $accepted ]]
    report $? "${#codes[@]} malicious country codes are refused by 'vpn-connector list'" "not refused:$accepted"

    # Accepted means: exit 0 and the country's fixture profile is listed
    local rejected="" rc entry
    for entry in se:se-1 SE:se-1 dk:dk-120 us:us-ca-11 ca:ca-qc-02; do
        code=${entry%%:*}
        rc=0
        out=$("$SRC_DIR/vpn-connector" list "$code" 2>&1) || rc=$?
        [[ $rc -eq 0 && $out == *"${entry#*:}"* ]] || rejected+=" $code(exit $rc)"
    done
    [[ -z $rejected ]]
    report $? "supported country codes are still accepted and list their profiles" "refused:$rejected"
}

echo -e "${T_BLUE}========================================${T_NC}"
echo -e "${T_BLUE}Country Selection Test Suite${T_NC}"
echo -e "${T_BLUE}========================================${T_NC}"

# Quarantined profiles (#297) are skipped by every automatic selection path,
# and an empty or missing list changes nothing
quarantine() {
    mkdir -p "$XDG_STATE_HOME/vpn"
    chmod 700 "$XDG_STATE_HOME/vpn"
    printf '%s\n' "$@" > "$XDG_STATE_HOME/vpn/quarantine"
    chmod 600 "$XDG_STATE_HOME/vpn/quarantine"
}

# `vpn secure`, the detailed list and the picker agree on what Secure Core is
# (#469): a state code (us-ca-11) or a Tor server is not
test_secure_core() {
    local got want name
    printf 'client\nremote 203.0.113.7 1194\n' > "$LOCATIONS_DIR/ch-tor-01.ovpn"
    printf 'client\nremote 203.0.113.7 1194\n# Secure Core\n' > "$LOCATIONS_DIR/nl-9.ovpn"
    want="ch-se-1.ovpn is-se-01.protonvpn.udp.ovpn nl-9.ovpn se-au-01.protonvpn.udp.ovpn secure-core-test.ovpn "
    got=$(bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; set +e
        detect_secure_core_profiles" 2> /dev/null | xargs -r -n1 basename | sort | tr '\n' ' ')
    [[ $got == "$want" ]]
    report $? "vpn secure: only Secure Core profiles, no US or Canadian state, no Tor" "got: $got"

    got=$(bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; set +e
        list_profiles '' detailed" 2> /dev/null)
    name=$(grep 'SECURE CORE' <<< "$got" | awk '{print $2 ".ovpn"}' | sort | tr '\n' ' ')
    [[ $name == "$want" ]]
    report $? "list detailed: the same ones have the Secure Core tag" "got: $name"
    grep -q 'us-ca-11.* (US)$' <<< "$got" && grep -q 'ca-qc-02.* (CA)$' <<< "$got"
    report $? "list detailed: a US or Canadian server shows its country" "$got"

    # The picker asks on a terminal
    got=$(script -qec "bash -c \"source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; set +e
        interactive_profile_selection ''\"" /dev/null <<< q | tr -d '\r')
    name=$(grep 'SECURE CORE' <<< "$got" | awk '{print $2 ".ovpn"}' | sort | tr '\n' ' ')
    [[ $name == "$want" ]]
    report $? "the picker: the same ones have the Secure Core tag" "got: $name"
    rm -f "$LOCATIONS_DIR/ch-tor-01.ovpn" "$LOCATIONS_DIR/nl-9.ovpn"
}

# File names and remote lines come from downloads: no escape codes (#471)
test_control_characters() {
    local esc=$'\033' got code
    local file="$LOCATIONS_DIR/fi-9${esc}[31m.ovpn"
    printf 'client\nremote 203.0.113.9%s[2J 1194\n' "$esc" > "$file"
    # The cache goes by whole seconds: this file can be as old as the cache
    find "$HOME" -name vpn_profiles.cache -delete
    for code in "list_profiles" "list_profiles '' detailed" "list_profiles fi" \
        "connect_to_profile() { :; }; connect_custom_profile '$file'" \
        "connect_to_profile() { :; }; connect_by_country fi" \
        "connect_custom_profile '$file.gone'"; do
        got=$(NO_COLOR=1 bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; set +e
            $code" 2>&1)
        [[ $got == *"fi-9?[31m"* && $got != *"$esc"* ]]
        report $? "no control characters from a file: ${code//"$file"/<profile>}" "$(cat -v <<< "$got")"
    done
    got=$(NO_COLOR=1 VPN_CONFIG_DIR="$HOME/.config/vpn" bash "$SRC_DIR/vpn" list 2>&1)
    [[ $got == *"fi-9?[31m"* && $got != *"$esc"* ]]
    report $? "no control characters from a file: vpn list" "$(cat -v <<< "$got")"
    rm -f "$file"
    find "$HOME" -name vpn_profiles.cache -delete
}

# The rest of the way of a name (#471): a written-out \x1b, which echo -e
# would make an escape code, the path check's message, and the log
test_control_characters_later() {
    local esc=$'\033' got dir="$WORK_DIR/downloads"
    mkdir -p "$dir"
    printf 'client\nremote 203.0.113.9 1194\n' | tee "$dir/fi-9\\x1b[31m.ovpn" > "$dir/fi-9${esc}[31m.ovpn"
    got=$(NO_COLOR=1 bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; set +e
        connect_to_profile() { :; }
        connect_custom_profile '$dir/fi-9\\x1b[31m.ovpn'; connect_custom_profile '$dir/no\\x1b[31m.ovpn'
        shown_name '$dir/fi-9\\x1b[31m.ovpn'" 2>&1)
    [[ $got == *"Connecting to custom profile: fi-9?x1b"* && $got == *"not found: "*"/no?x1b"* && $got == *$'\n'"fi-9?x1b[31m" && $got != *"$esc"* ]]
    report $? "a written-out escape code in a name stays text" "$(command cat -v <<< "$got")"

    got=$(bash -c "source '$SRC_DIR/vpn-validators'
        validate_profile_path '$dir/fi-9${esc}[31m.ovpn' '$LOCATIONS_DIR'
        validate_profile_path '$dir/no${esc}[31m.ovpn' '$LOCATIONS_DIR'
        validate_profile_content '$dir/no${esc}[31m.ovpn'" 2>&1)
    [[ $got == *"Profile: "*"fi-9?[31m"* && $got == *"does not exist: "*"no?[31m"* && $got == *"regular file: "*"no?[31m"* && $got != *"$esc"* ]]
    report $? "the path check shows no control characters" "$(command cat -v <<< "$got")"

    got=$(bash -c "source '$SRC_DIR/vpn-utils'
        log_message 'Saved: fi${esc}[31m' '$WORK_DIR/name.log'; log_message 'Saved: fi${esc}[31m'" 2>&1)
    got+=$(< "$WORK_DIR/name.log")
    [[ $(grep -o 'Saved: fi \[31m' <<< "$got" | wc -l) -eq 2 && $got != *"$esc"* ]]
    report $? "the log gets no control characters" "$(command cat -v <<< "$got")"
}

# The callers keep its output as the profile's name, for the log and the
# notifications (#471)
test_connection_attempt_name() {
    local got
    got=$(bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; set +e; VPN_DIR=/nonexistent
        name=\$(initialize_connection_attempt '$LOCATIONS_DIR/se-1.ovpn' 2> '$WORK_DIR/shown'); echo \"[\$name]\"" 2>&1)
    [[ $got == "[se-1]" ]] && grep -q "Connecting to OpenVPN profile: se-1" "$WORK_DIR/shown"
    report $? "a connection attempt: the name alone, and the Connecting line is shown" "got: $got"
}

test_quarantine_selection() {
    local got
    quarantine se-1 SE-66.protonvpn.udp
    expect_selection se "se-test.ovpn test-se-2.ovpn "
    got=$(select_for "")
    [[ $got != *" se-1.ovpn "* && $got != *"se-66.protonvpn.udp.ovpn"* && $got == *"dk-120.protonvpn.udp.ovpn"* ]]
    report $? "with no country, quarantined profiles are skipped too" "got: $got"

    quarantine se-au-01.protonvpn.udp
    got=$(bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; set +e
        detect_secure_core_profiles" 2> /dev/null | xargs -r -n1 basename | sort | tr '\n' ' ')
    [[ $got != *se-au-01* && $got == *is-se-01* ]]
    report $? "Secure Core selection skips quarantined profiles" "got: $got"

    quarantine se-1
    got=$(bash -c "source <(sed -n '/^[a-z_]*() {/,/^}/p' '$SRC_DIR/best-vpn-profile') 2> /dev/null
        LOCATIONS_DIR='$LOCATIONS_DIR' SELF='$SRC_DIR/best-vpn-profile'; list_profiles se" 2> /dev/null | xargs -r -n1 basename | sort | tr '\n' ' ')
    [[ $got != *" se-1.ovpn"* && $got != "se-1.ovpn "* && $got == *se-test.ovpn* ]]
    report $? "best-vpn-profile's own profile list skips quarantined profiles" "got: $got"

    quarantine dk-120.protonvpn.udp
    got=$(bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; set +e
        connect_by_country dk" 2>&1)
    [[ $got == *"All dk profiles are quarantined"* ]]
    report $? "every profile of a country quarantined: says so instead of 'no profiles'" "got: $(head -3 <<< "$got")"

    # Without the library (an older install), selection is unchanged
    quarantine se-1
    got=$(bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; unset -f quarantine_filter; set +e
        find_profiles_by_country se" 2> /dev/null | xargs -r -n1 basename | sort | tr '\n' ' ')
    [[ $got == "se-1.ovpn se-66.protonvpn.udp.ovpn se-test.ovpn test-se-2.ovpn " ]]
    report $? "without the quarantine library, selection is unchanged" "got: $got"

    quarantine
    expect_selection se "se-1.ovpn se-66.protonvpn.udp.ovpn se-test.ovpn test-se-2.ovpn "
    rm -f "$XDG_STATE_HOME/vpn/quarantine"
    expect_selection se "se-1.ovpn se-66.protonvpn.udp.ovpn se-test.ovpn test-se-2.ovpn "
}

# Run connector code with its messages. Args: $1 = code
connector() {
    bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1; set +e; $1" 2>&1
}
names() { xargs -r -n1 basename | sort | tr '\n' ' '; }

# What a command that chooses by itself can take: never Secure Core (#476)
test_choosable() {
    local got other="$WORK_DIR/choose" n
    got=$(connector "find_choosable_profiles ''" | names)
    [[ $got == "base-1.ovpn ca-qc-02.protonvpn.udp.ovpn chase-2.ovpn dk-120.protonvpn.udp.ovpn se-1.ovpn se-66.protonvpn.udp.ovpn se-test.ovpn test-se-2.ovpn us-ca-11.protonvpn.udp.ovpn " ]]
    report $? "with no country, no Secure Core profile can be chosen" "got: $got"

    # One regular profile, five Secure Core ones: by name, word and comment
    mkdir -p "$other"
    for n in se-1 se-au-01 is-br-02 ch-se-3 se-secure-1 se-9; do
        printf 'client\nremote 203.0.113.7 1194\n' > "$other/$n.ovpn"
    done
    echo '# Secure Core' >> "$other/se-9.ovpn"
    got=$(LOCATIONS_DIR="$other" connector "connect_to_profile() { shown_name \"\$1\"; }
        for i in {1..50}; do connect_random ''; done" | grep -v Selected | sort -u | tr '\n' ' ')
    [[ $got == "se-1 " ]]
    report $? "a random choice never takes Secure Core" "got: $got"
    got=$(LOCATIONS_DIR="$other" connector "find_choosable_profiles se" | names)
    [[ $got == "se-1.ovpn " ]]
    report $? "nor with a country: se-secure-1 and the one with the comment are left out" "got: $got"
    got=$(LOCATIONS_DIR="$other" connector "find_profiles_by_country se" | names)
    [[ $got == "se-1.ovpn se-9.ovpn se-secure-1.ovpn " ]]
    report $? "vpn list se still shows them" "got: $got"
    got=$(LOCATIONS_DIR="$other" VPN_ACCESSIBLE_MODE=1 bash "$SRC_DIR/vpn-connector" countries 2>&1)
    [[ $got == *"SE: 1 profile" ]]
    report $? "vpn-connector countries counts only what can be chosen" "got: $got"
}

test_secure_core_names() {
    local got f="$WORK_DIR/names"
    mkdir -p "$f"
    got=$(connector "for n in wg-ch-se-1.conf wg-SE-374.conf se-au-01.ovpn us-ca-11.ovpn; do secure_core_name /gone/\$n && echo \$n; done" | tr '\n' ' ')
    [[ $got == "wg-ch-se-1.conf se-au-01.ovpn " ]]
    report $? "a wg- prefix doesn't hide Secure Core; the file need not exist" "got: $got"

    printf 'client\n# Secure Core\n' > "$f/-l"
    printf 'client\n# Secure Core\n' > "$f/unreadable"
    printf 'client\n' > "$f/plain one"
    chmod 000 "$f/unreadable"
    got=$(connector "cd '$f'; printf '%s\n' -l unreadable 'plain one' - | split_secure_core secure; echo ==; printf '%s\n' -l unreadable 'plain one' - | split_secure_core regular" | tr '\n' '|')
    chmod 600 "$f/unreadable"
    [[ $got == "-l|==|unreadable|plain one|-|" ]]
    report $? "odd file names are searched, never options; unreadable is regular" "got: $got"
    got=$(connector "split_secure_core regular < /dev/null; echo end")
    [[ $got == end ]]
    report $? "an empty list gives nothing" "got: $got"
}

# Every row of PDR-SECURE-CORE-SELECTION D3
test_last_connection_kind() {
    local d="$XDG_STATE_HOME/vpn" p="$WORK_DIR/last" got
    mkdir -p "$d" "$p"
    kind() { connector last_connection_kind; }
    # save <file>: as after a connection to it
    save() { connector "save_reconnect_state '$1'" > /dev/null; }
    is() {
        got=$(timeout 10 bash -c "$(declare -f connector kind); SRC_DIR='$SRC_DIR' kind")
        [[ $got == "$1" ]]
        report $? "the last connection is '$1': $2" "got: $got"
    }
    rm -f "$d/last_profile" "$d/last_profile.sha256"
    is none "no record"
    printf 'client\n' > "$p/se-1.ovpn"
    printf 'client\n' > "$p/se-au-01.ovpn"
    printf 'client\n# Secure Core\n' > "$p/nl-9.ovpn"
    save "$p/se-1.ovpn"
    is regular "a regular profile"
    echo x >> "$p/se-1.ovpn"
    is unknown "the profile changed since"
    save "$p/nl-9.ovpn"
    is secure "the comment says so"
    mv "$p/nl-9.ovpn" "$p/moved"
    is unknown "the profile is gone and its name doesn't tell"
    save "$p/se-au-01.ovpn"
    mv "$p/se-au-01.ovpn" "$p/moved2"
    is secure "the name says so, the profile is gone"
    echo "/gone/wg-ch-se-1.conf" > "$d/last_profile"
    is secure "WireGuard, by its name, gone"
    save "$p/se-1.ovpn"
    rm -f "$d/last_profile.sha256"
    is unknown "no hash"
    : > "$d/last_profile"
    is unknown "an empty record"
    printf '/%05000d/se-au-01.ovpn\n' 0 > "$d/last_profile"
    is unknown "a record that is too long"
    rm -f "$d/last_profile"
    mkfifo "$d/last_profile"
    is unknown "a FIFO, without waiting"
    rm -f "$d/last_profile"
    echo "/gone/se-au-01.ovpn" > "$WORK_DIR/target"
    ln -s "$WORK_DIR/target" "$d/last_profile"
    is unknown "a symlink"
    rm -f "$d/last_profile"
}

test_save_last_connection() {
    local d="$XDG_STATE_HOME/vpn" p="$WORK_DIR/save" got
    mkdir -p "$d" "$p"
    printf 'client\n' > "$p/se-1.ovpn"
    printf 'client\n' > "$p/odd\\name.ovpn"
    connector "save_reconnect_state '$p/odd\\name.ovpn'" > /dev/null
    [[ $(cat "$d/last_profile" 2> /dev/null) == "$p/odd\\name.ovpn" && $(cat "$d/last_profile.sha256" 2> /dev/null) == "$(sha256sum < "$p/odd\\name.ovpn" | cut -d' ' -f1)" ]]
    report $? "a file name with a backslash is saved with its hash" "$(cat "$d"/last_profile* 2>&1)"

    connector "save_reconnect_state '$p/se-1.ovpn'" > /dev/null
    got=$(connector "sha256sum() { return 1; }; as_real_user() { [[ \$* != *sha256sum* ]] && \"\$@\"; }
        save_reconnect_state '$p/se-1.ovpn'; echo rc=\$?")
    [[ ! -e $d/last_profile && ! -e $d/last_profile.sha256 && $got == *"could not be saved"*rc=1* ]]
    report $? "a failed save leaves no older record and says so" "got: $got; $(ls "$d")"
    connector "save_reconnect_state '$p/se-1.ovpn'" > /dev/null
    got=$(connector "secure_user_dir() { return 1; }; save_reconnect_state '$p/se-1.ovpn'; echo rc=\$?")
    [[ ! -e $d/last_profile && $got == *"could not be saved"*rc=1* ]]
    report $? "nor when the state directory is refused" "got: $got; $(ls "$d")"
}

# As programs, with set -e: what the functions above can't show
test_reconnect_check_program() {
    local d="$WORK_DIR/prog" run="$WORK_DIR/run" state="$WORK_DIR/prog-state" got rc
    mkdir -p "$d" "$state/vpn"
    mkdir -m 700 "$run"
    program() {
        rc=0
        got=$(XDG_RUNTIME_DIR="$run" XDG_STATE_HOME="$state" LOCATIONS_DIR="$d" "$SRC_DIR/vpn-connector" reconnect-check 2>&1) || rc=$?
    }
    program
    [[ $rc -eq 1 && $got == *"No VPN profiles available"* ]]
    report $? "reconnect-check without profiles: says so, exit 1" "rc=$rc $got"
    printf 'client\nremote 203.0.113.7 1194\n' > "$d/se-au-01.ovpn"
    program
    [[ $rc -eq 1 && $got == *"Only Secure Core profiles are available"* ]]
    report $? "reconnect-check with only Secure Core: says so, exit 1" "rc=$rc $got"
    echo /gone/is-br-02.ovpn > "$state/vpn/last_profile"
    program
    [[ $rc -eq 0 && -z $got ]]
    report $? "reconnect-check after Secure Core: silent, exit 0" "rc=$rc $got"

    # Another connect holds the lock: its file must stay, or two connects
    # could run at once
    local lock
    lock=$(XDG_RUNTIME_DIR="$run" connector 'echo "$LOCK_FILE"' | tail -1)
    [[ $lock == "$run"/* ]] || {
        report 1 "the lock is in the test's own directory" "$lock"
        return
    }
    (
        exec 9> "$lock"
        flock -n 9
        echo 4242 >&9
        program
        [[ $rc -eq 0 && $(cat "$lock" 2> /dev/null) == 4242 ]]
    )
    report $? "reconnect-check leaves the lock of a running connect alone" "$(ls -l "$lock" 2>&1)"
    got=$(
        exec 9> "$lock"
        flock -n 9
        XDG_RUNTIME_DIR="$run" connector 'acquire_lock; echo "rc=$?"'
        [[ -e $lock ]] && echo kept
    )
    [[ $got == *"in progress"*rc=1*kept* ]]
    report $? "a refused connect leaves it too" "$got"
}

# The tunnel is up: a record that can't be saved must not stop the rest
test_failed_save_keeps_protection() {
    local p="$WORK_DIR/up.ovpn" got
    printf 'client\n' > "$p"
    got=$(env -u VPN_KILL_SWITCH bash -c "source '$SRC_DIR/vpn-connector' > /dev/null 2>&1
        save_reconnect_state() { return 1; }
        apply_leak_protection() { echo PROTECTED; }; start_tunnel_watch() { echo WATCHED; }
        notify_event() { :; }; pkill() { :; }; kill_switch_run() { :; }; ip() { :; }
        session_record_text() { :; }; write_session_file() { cat > /dev/null; }
        connector_config_value() { echo \"\$2\"; }
        handle_connection_success up 1 1 '$p'; echo rc=\$?" 2>&1)
    [[ $got == *PROTECTED*WATCHED*rc=0* ]]
    report $? "a failed save doesn't skip the leak protection and the watcher" "$got"
}

test_choosable
test_reconnect_check_program
test_failed_save_keeps_protection
test_secure_core_names
test_last_connection_kind
test_save_last_connection
test_country_selection
test_malicious_country_codes_rejected
test_secure_core
test_control_characters
test_control_characters_later
test_connection_attempt_name
test_quarantine_selection

echo ""
echo -e "${T_BLUE}Results: $TESTS_PASSED/$TESTS_RUN passed${T_NC}"
if [[ $TESTS_FAILED -gt 0 ]]; then
    for t in "${FAILED_TESTS[@]}"; do echo -e "  ${T_RED}✗${T_NC} $t"; done
    exit 1
fi
exit 0
