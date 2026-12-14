# Session Handoff: #308 auto-reconnect tells a wedged tunnel from a recovering one

**Date**: 2026-12-14 (previous: SESSION-HANDOFF-203-accessibility-wording-2026-12-14.md)
**Issue**: #308
**PR**: #320
**Branch**: `feat/issue-308-reconnect-health`

## ✅ Completed Work

- **PRD approved** by Doctor Hubert. The **PDR** passed the core review (architecture, security, tests: 3.5 each, every blocker fixed), with the decisions delegated to Claude.
- **`src/vpn-utils`**:
  - `tunnel_gateway_probe` sends two pings to the VPN gateway, taken from the tunnel's `0.0.0.0/1` route (D1: Proton's `topology subnet` has no peer address; the gateway answered live). It returns 0, 1 or 2 (inconclusive).
  - `restore_record_read` and `restore_record_update` keep a root-owned `"<epoch> <OpenVPN PID>"` record, with one grace per incident and no re-arm within 600 s for the same process (D2).
  - `restore_grace_active` reads it.
- **`41-vpn-server-route`**: on a successful restore (rc 10 only) it writes `/run/protonvpn-manager/server-route.restored`.
- **`50-vpn-reconnect`**:
  - `reconnect_decision` (`healthy`, `wedged` or `down`) runs before the lock (D4).
  - `reconnect_after_check` then takes the lock and waits at most 1 s for `41`'s lock; if `41` is still restoring it does not reconnect (D5).
  - Next comes the grace, `AUTO_RECONNECT_GRACE` (default 90, written plainly, 0-600), then the existing cooldown, profile validation and reconnect.
  - It now acts on `connectivity-change` with an empty interface (D7).
  - Older `vpn-utils` falls back to today's rule.
- **Tests**:
  - `test_server_route_restore` 81: the probe, the grace boundaries through an explicit `now`, the record rules.
  - `test_server_route_hook` 105: the record is written on rc 10 only and not re-armed.
  - `test_auto_reconnect` 102: the decision, the flow order through a trace, a real held lock bounding the wait, a FIFO lock, the config values, `connectivity-change`.
  - The chain test 18: `41`'s restore, then `50`'s grace.
  - The lab 8/8.
- **Docs**: README, MACHINE-VALIDATION §9 (a live check with auto-reconnect on), CHANGELOG, the PRD note, the PDR §6 deviations.

## 🎯 Current Project State

**Tests**: ✅

- `run_tests.sh` 136/136 before the rebase; the key suites pass again after it. `test_suite_safety` 97/97.

**ShellCheck**: ✅ 0.12 and pre-commit.
**Branch**: ✅ clean, rebased on master (#318 and #319 are in).

### Agent Validation Status

- PDR: architecture-designer 3.5, security-validator 3.5, test-automation-qa 3.5. All blockers fixed (PDR §8).
- code-quality-analyzer (PR): 3.5/5.
  - The BLOCKER is fixed: a failed restore logged a false error through a `;;&` fallthrough in `41`, and a test now covers it.
  - Applied: a shared `openvpn_pid_read` (with the skew fallback tested), comments on the timeout budget and on the wait's return, and consistent arithmetic.

## 🚀 Next Session Priorities

1. Merge this PR once CI is green.
2. #297: the PDR (its PRD is approved, on branch `docs/prd-308-297`), then the implementation in phases.
3. With Doctor Hubert: install master; the live checks MACHINE-VALIDATION §11 (#294) and §9 (#308, with auto-reconnect on).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then write the PDR for #297 (`vpn speedtest` and the quarantine list; the PRD is approved, on branch `docs/prd-308-297`).
**Immediate priority**: the #297 PDR with the core review, then phase 1 with TDD (1-2 days).
**Context**: #308 is done; the backlog is triaged. All earlier PRs are merged.
**Reference docs**: docs/implementation/PRD-PROFILE-THROUGHPUT-2026-12-14.md
**Ready state**: master is clean. The VPN is connected (master not yet installed).
**Expected scope**: the #297 PDR approved and phase 1 merged.

## 📚 Key Reference Documents

- docs/implementation/PDR-RECONNECT-HEALTH-2026-12-14.md; issue #308
