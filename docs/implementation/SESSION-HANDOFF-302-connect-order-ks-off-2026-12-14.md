# Session Handoff: #302 connect order with the kill switch off

**Date**: 2026-12-14 (previous: SESSION-HANDOFF-306-crashed-tunnel-2026-12-14.md)
**Issue**: #302
**PR**: opened this session
**Branch**: `test/issue-302-connect-order-ks-off`

## ✅ Completed Work

- `tests/integration/test_dns_persistence.sh`:
  - **A fake `tailscale`**. tailscaled runs only while `$WORK_DIR/ts_corpdns` exists, so the existing cases are unchanged. Its `set` calls go to the fake firewall's call log, so their order against the firewall changes can be checked. The fake `sudo` may run it.
  - **`connect` takes the kill switch setting and an optional `tailscale`**. `first_call` finds a call's position in the log.
  - **New `test_connect_sequence_kill_switch_off`** checks, with `VPN_KILL_SWITCH=0`:
    - the IPv6 guard, the Tailscale pause and the DNS guard are applied in that order;
    - there is no kill switch jump;
    - the DNS guard is first in both families and the IPv6 guard is on;
    - disconnect removes every chain and jump, gives Tailscale its DNS back (`--accept-dns=true`), and removes the VPN's DNS entry.
  - The sandbox self-test now expects `tailscale` to be the fake.
- **Mutation check**: moving the Tailscale pause after the DNS guard in `apply_leak_protection` fails the order test.

## 🎯 Current Project State

**Tests**: ✅ `test_dns_persistence` 40/40. ShellCheck 0.11 and pre-commit are clean.
**Branch**: ✅ clean.

### Agent Validation Status

- Test-only change. The mutation check stands in for a test review: the new case fails when the order it guards is broken.

## 🚀 Next Session Priorities

1. Merge #312 (#306) and this PR once CI is green.
2. Next: #300 (a hook log fallback without syslog; also `sudo` in the server-route.log docs), then #304 (ShellCheck 0.12).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue with #300 (a log fallback for the dispatcher hooks when syslog is missing).
**Immediate priority**: #300 (½ day): a shared root-private log helper in `vpn-utils` (from `41`'s `hook_log` and `trim_log`), used by `40` and `41`; `vpn-dns-update` also writes to stderr (it lands in openvpn.log); the leftover-guard race re-check.
**Context**: #294, #299, #306 and #302 are done. This machine has no syslog.
**Reference docs**: issue #300
**Ready state**: master is clean. The VPN is connected.
**Expected scope**: #300 merged after green CI, then #304.

## 📚 Key Reference Documents

- Issue #302; `tests/integration/test_dns_persistence.sh`
