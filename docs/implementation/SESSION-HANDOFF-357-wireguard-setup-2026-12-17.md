# Session Handoff: #357, WireGuard PR 3 (setup, teardown, rollback, lab)

**Date**: 2026-12-17 (previous: SESSION-HANDOFF-356-session-record-readers-2026-12-17.md)
**Issue**: #357 (PR 3 of #223)
**PR**: opened this session
**Branch**: `feat/issue-357-wireguard-setup`

## ✅ Completed Work

- **`wg_setup`** (`src/vpn-wireguard`, PDR D3), with rollback on any failure or on INT/TERM/HUP:
  1. the link;
  2. `wg setconf` from a root-only key file, deleted at once (a failed delete rolls back);
  3. the address, the MTU, up;
  4. the `WG_BEFORE_ROUTES` callback (the kill switch, PR 5);
  5. the endpoint /32 via the uplink (a previous plain route is saved; any other route there is refused);
  6. 0/1 and 128/1 into the tunnel;
  7. the `WG_AFTER_ROUTES` callback (DNS, PR 4/5);
  8. DNS must route through the tunnel;
  9. the handshake within `WG_HANDSHAKE_TIMEOUT`, with the pings reaped.
- **Refusals**:
  - before anything changes: invalid values, an existing `wgproton0`, no default route, a callback that isn't a function, a key file that isn't root's alone (left untouched);
  - every later refusal deletes the key.
- **`wg_teardown`** (D4): the tunnel routes, the link, then the endpoint route, restored or removed. It is idempotent and returns 1 if the link survives.
- **`wg_handshake_age`**.
- **Tests**:
  - `test_wireguard_setup.sh` 29 (new): the order, rollback from every step, the key never on a command line, TERM mid-setup, the refusals, teardown;
  - **`test_wireguard_lab.sh` 14 (new)**: a real WireGuard server in nested namespaces (`unshare -rmn`), proving:
    - traffic through the tunnel;
    - **Tailscale's rule 5270 still first, and no policy rules added** (the fix for #265's root cause);
    - a 1400-byte packet passes;
    - a wrong key rolls back;
    - teardown leaves nothing.
  - In CI, a missing kernel module fails the lab instead of skipping it.

## 🎯 Current Project State

**Tests**: ✅ full suite 144/144; safety contract 98/98; unit 29/29 and lab 14/14 after the last fixes.
**Branch**: the PR is open; merge after every check is green.

### Agent Validation Status

- security-validator: 3/5 first, then **4/5**.
  - Fixed with tests: callbacks taken from the environment, signals, the key file lifetime and trust, unrestorable endpoint routes, the teardown status, and the gateway validation.
  - Also fixed from the re-review: steps marked before their commands (no signal gap), pings killed on an interrupt, no second signal during rollback, the refusal helper at top level with a warning.
  - A stale endpoint route from a crashed session is passed to PR 4's cleanup (comment on #358).
- Not changed, with reasons: per-command sudo (the tool ships no sudoers, as on the OpenVPN path), and IPv6 on `wgproton0` (no automatic address; the IPv6 guard comes in PR 5).

## 🚀 Next Session Priorities

1. **Gate for PR 3 (PDR §7):** Doctor Hubert sees the lab run once: `bash tests/integration/test_wireguard_lab.sh` (safe: its own namespaces, nothing on the host).
2. PR 4 (#358): the connector, disconnect and cleanup (WireGuard still refused for users).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then start WireGuard PR 4 (#358): the connector, disconnect and cleanup on wg_setup/wg_teardown (PDR D4, D9).
**Immediate priority**: #358 (1 day).
**Context**: PRs 1-3 merged: parser, record, readers, setup, teardown, and the lab (14/14).
**Reference docs**: docs/implementation/PDR-WIREGUARD-2026-12-16.md
**Ready state**: master is clean.
**Expected scope**: PR 4 merged.

## 📚 Key Reference Documents

- tests/integration/test_wireguard_lab.sh
