#!/bin/bash
# ABOUTME: Commands that look for profiles work from a folder the user can't read (#438)
# ABOUTME: find lists everything there, then fails because it can't return to that folder

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC_DIR="$PROJECT_ROOT/src"
TESTS_RUN=0
TESTS_FAILED=0

WORK=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/home/.config/vpn/locations" "$WORK/bin" "$WORK/shut"
chmod 700 "$WORK/home/.config/vpn" "$WORK/home/.config/vpn/locations"
printf 'client\nremote 192.0.2.1 1194\n' > "$WORK/home/.config/vpn/locations/se-01.ovpn"
chmod 600 "$WORK/home/.config/vpn/locations/se-01.ovpn"
# Every server answers, without a network
cat > "$WORK/bin/ping" << 'EOF'
#!/bin/bash
echo "rtt min/avg/max/mdev = 10.0/10.0/10.0/0.0 ms"
EOF
printf '#!/bin/bash\nexit 1\n' > "$WORK/bin/sudo"
chmod 755 "$WORK/bin/ping" "$WORK/bin/sudo"

# from_shut <command...>: run it from the unreadable folder; sets OUT and RC
from_shut() {
    OUT=$(
        cd "$WORK/shut" && chmod 000 "$WORK/shut" || exit 99
        env -u VPN_CONFIG_DIR -u LOCATIONS_DIR -u XDG_CONFIG_HOME HOME="$WORK/home" \
            XDG_STATE_HOME="$WORK/home/.local/state" XDG_CACHE_HOME="$WORK/home/.cache" \
            XDG_RUNTIME_DIR="$WORK/run" PATH="$WORK/bin:$PATH" NO_COLOR=1 "$@" 2>&1 < /dev/null
    )
    RC=$?
    chmod 700 "$WORK/shut"
}

# expect <name> <text the output has>: and exit code 0
expect() {
    TESTS_RUN=$((TESTS_RUN + 1))
    if [[ $RC -eq 0 && $OUT == *"$2"* ]]; then
        echo "  ✓ $1"
    else
        echo "  ✗ $1 (rc=$RC, output: $OUT)"
        TESTS_FAILED=$((TESTS_FAILED + 1))
    fi
}

echo "Commands from a folder the user can't read"
from_shut bash "$SRC_DIR/vpn" list
expect "vpn list" "se-01"
from_shut bash "$SRC_DIR/vpn" profiles quarantined
expect "vpn profiles quarantined" "No profiles are quarantined"
from_shut bash "$SRC_DIR/best-vpn-profile" test
expect "best-vpn-profile test" "se-01"
# The profile list when the cache can't be built, or can't be trusted
# shellcheck disable=SC2016  # expanded by the inner shell
from_shut bash -c 'source "$1/vpn-connector"; set -euo pipefail
    rebuild_cache() { return 1; }; is_cache_valid() { return 1; }
    get_cached_profiles; echo done' _ "$SRC_DIR"
expect "the direct scan without a cache" "done"
# shellcheck disable=SC2016  # expanded by the inner shell
from_shut bash -c 'source "$1/vpn-connector"; set -euo pipefail
    rebuild_cache() { return 1; }; is_cache_valid() { return 0; }; validate_cache_metadata() { return 1; }
    get_cached_profiles; echo done' _ "$SRC_DIR"
expect "the direct scan with a damaged cache" "done"

echo "Tests run: $TESTS_RUN, failed: $TESTS_FAILED"
((TESTS_FAILED == 0))
