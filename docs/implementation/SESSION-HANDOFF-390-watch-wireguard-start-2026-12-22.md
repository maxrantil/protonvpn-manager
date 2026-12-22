# Session Handoff: #390, the dead-peer watcher starts for WireGuard

**Date**: 2026-12-22 (previous: SESSION-HANDOFF-387-watch-wireguard-2026-12-21.md)
**Issue**: #390 feat(reconnect): start the dead-peer watcher for WireGuard, with a live gate
**PR**: #391 (PR 2 of 2, PDR-WIREGUARD-DEAD-PEER D4, D7)
**Branch**: `feat/issue-390-wireguard-watch-start`

## ✅ Completed Work

- **D4, start.** `connect_wireguard_profile` calls `start_tunnel_watch` after the kill switch step. It is never called after a failed connect.
- **D7, live gate.** `tests/live/dead-peer-gate.sh` covers WireGuard:
  - the endpoint comes from the session record and is checked with `ipv4_public`;
  - the route check uses the session's interface;
  - an `idle` mode runs for 10 minutes and reports the largest handshake age; it fails if it can't read the handshake.
- **Status.**
  - "Dead-peer recovery: starting" covers the first seconds after a connect, before the watcher's first state (`watch_running`).
  - The hints say "connect again". `vpn reconnect` always connects OpenVPN, so the accessible mode names the right command for each protocol.
- **Take-over, found live (kill switch on).**
  - The bug: `50-vpn-reconnect` tore the session down, failed and gave up. The watcher, not yet recovering, took the missing session for a stop and exited.
  - The fix: the watcher takes over when the last line of `reconnect.attempts` is a failure. That attempt must have started at or after the watcher last saw its session (wall clock, `W_SEEN_WALL`), within 10 minutes (`TAKEOVER_WINDOW`).
- **Gate robustness.** The gate waits up to 20 s for a fresh watcher's first state, up to 10 s for a finished run's watchdog to leave, and up to 20 s for the tunnel routes in the fallback.
- **Docs:** README, CHANGELOG, `docs/MACHINE-VALIDATION.md` §14 (every run, including the failed ones).

## 🎯 Current Project State

**Tests**: ✅ `test_tunnel_watch` 265/265, `test_wireguard_connect` 43/43, `test_vpn_doctor` 39/39. `test_process_detection` still fails on a machine with a live VPN, as on master (known, not from this PR).
**Live (WireGuard, 2026-12-22)**:

- `idle`: pass, largest handshake age 120 s (limit 150 s).
- `on`: pass after the take-over fix. 50 failed, the watcher took over 3 s later, and the VPN was back 75 s after the drop was removed, with nothing leaking.
- `off`: pass. Fallback at 151 s, the uplink working at once, back 9 s after the drop was removed.

The take-over was tightened after these runs (review). The rule now needs the session seen before the failure, which holds in the live case: the unit tests cover that path.
**Branch**: clean, pushed. **CI**: see PR #391.

### Agent Validation Status

- [x] code-quality-analyzer: 3.5/5.
  - HIGH: the take-over could revive a VPN stopped with `vpn-manager` directly. Fixed with the "started since last seen" rule.
  - MEDIUM: the failed line carries the attempt's start time, so 2 minutes was too short for OpenVPN. Window now 10 minutes.
  - LOW: `wgproton0` hard-coded in `idle`, and no "could not read" failure. Fixed.
- [x] security-validator: 4/5, nothing critical.
  - Medium: a refused watcher stop plus a recent failure. Narrowed by the new rule; `vpn` warns when its stop is refused. Accepted.
  - Low: `watch_running` trusted any user process. It now needs a root process whose second argument is the watcher.
  - Low: the gate sources the installed `vpn-utils`. Accepted, since it is root-installed and the gate is a manual tool.
- [x] test-automation-qa: 3.5/5. Added:
  - a stop after an older failure gives no take-over;
  - the 600/601 s edge;
  - malformed, future-dated and symlinked attempts files;
  - which line comes last decides;
  - `watch_running` negatives (reused PID, junk, symlink, not root);
  - gate checks anchored on `run_idle`, and a check that the session directory is never printed.
  - Not done: a trap for the fake watcher (it dies in 30 s anyway).

## 🚀 Next Session Priorities

1. Doctor Hubert: reinstall, then merge #391 when CI is green. That completes the WireGuard dead-peer work.
2. Follow-up worth an issue: faster recovery after a suspend on WireGuard. After a 21 h suspend (2026-12-22) the tunnel was dead and the watcher needed about 90 s or more; `41-vpn-server-route` doesn't run for WireGuard (PDR X3). Either a stale handshake (well over 180 s) at the first failed probe means dead at once, or 41 learns WireGuard.
3. Deferred: the OpenVPN `off` gate run for #385 (the 30 s grace).
4. Optional: make `test_process_detection` independent of a live VPN.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue from #390 (PR #391: the dead-peer watcher starts for WireGuard; all three WireGuard live gates passed 2026-12-22).

**Immediate priority**: once #391 is merged, open an issue for faster WireGuard recovery after a suspend (the handshake age at the first failed probe, or 41 for WireGuard) and write its PRD if Doctor Hubert agrees (1–2 hours)
**Context**: dead-peer recovery now covers OpenVPN and WireGuard. After a suspend, a dead WireGuard tunnel takes about 90 s or more to recover, because 41 skips WireGuard
**Reference docs**: docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md (X3), docs/MACHINE-VALIDATION.md §14
**Ready state**: master after #391; reinstall with ./install.sh

**Expected scope**: the follow-up issue and PRD; the deferred OpenVPN `off` run if Doctor Hubert has time

## 📚 Key Reference Documents

- docs/implementation/PRD-WIREGUARD-DEAD-PEER-2026-12-21.md
- docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md
- docs/MACHINE-VALIDATION.md §14
