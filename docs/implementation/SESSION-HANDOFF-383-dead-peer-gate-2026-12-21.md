# Session Handoff: #383, the live gate for dead-peer recovery

**Date**: 2026-12-21 (previous: SESSION-HANDOFF-381-watch-status-2026-12-21.md)
**Issue**: #383 test(live): a supervised gate for dead-peer recovery, with automatic teardown
**PR**: the PR from `test/issue-383-dead-peer-gate` (PR 4 of 4 for #373)
**Branch**: `test/issue-383-dead-peer-gate`

## ✅ Completed Work

- **`tests/live/dead-peer-gate.sh off|on`**, run by hand only and registered in `by_hand`.
  - It drops the replies from every server address of the connected profile: one tagged iptables INPUT rule per address. It reads only the profile's `remote` lines and prints only the addresses.
  - It logs each watcher state with its time since the drop.
  - For `off` it checks the fallback: the tunnel routes and the VPN's DNS are gone, the uplink works (retried for up to 30 s, with the drop kept), and `vpn status` says NOT protected.
  - For `on` it checks the block: no IPv4, IPv6 or DNS traffic leaves while reconnecting, and `vpn status` says RECONNECTING.
  - Then it removes the drop and waits for the VPN to come back by itself.
- **Safety.**
  - A detached root watchdog is armed before the first rule. Whatever happens to the script, it removes this run's rules and restores the kill switch after 15 minutes, and it leaves as soon as the run is done.
  - The restore runs from a trap on EXIT, and a keep-alive holds sudo for the run.
  - Static tests (9) check this order, the rule shape, the per-run tag, the watchdog's cleanup, that the profile is never printed, and the registration.
- **Three live runs with Doctor Hubert**, recorded in `docs/MACHINE-VALIDATION.md` §14 and linked from the README:
  - `off`, run 1: the fallback at 115 s. The uplink check failed because the gate checked too early and removed the drop at once. Gate fixed.
  - `off`, run 2: all checks passed. The fallback came at 198 s, because NetworkManager's failed connectivity check made `41-vpn-server-route` restore the routes, and the watcher honoured 41's 90 s grace.
  - `on`: everything blocked, back 12 s after the drop was removed. The status check failed, which found the bug below.
- **Fix found by the `on` run:** during the watcher's reconnect, the connector's new OpenVPN session hid the watcher's state, so `vpn status` and `vpn doctor` said "not running" instead of RECONNECTING. `watch_state_current` no longer compares the session while the state is reconnecting or fallback. Tests were written first.
- **Gate fixes from the runs:** the watchdog leaves once the run is done, the drop is kept through the fallback, and the uplink gets 30 s.

## 🎯 Current Project State

**Tests**: `test_tunnel_watch` 189/189 and the doctor, utils and hook suites pass. ShellCheck 0.12 and shfmt are clean. Full suite: see the PR.
**Branch**: ✅ pushed.
**CI/CD**: 🔄 see the PR.
**Installed**: master (#382). The status fix in this branch is not installed, so the `on` status check is still to be confirmed live after merging and installing.

### Agent Validation Status

- No new agent review for this PR. It is a test script plus a three-line reader fix that tests cover, both following the reviewed PDR §6.
- The live runs serve as the end-to-end validation. Optionally, run test-automation-qa or security-validator on the gate before merging.

## 🚀 Next Session Priorities

1. Merge this PR when CI is green (Doctor Hubert). Then `./install.sh`, `vpn reconnect`, and `tests/live/dead-peer-gate.sh on` once more to confirm that `vpn status` says RECONNECTING. Record it in §14.
2. Decide the watcher's grace after a 41 route restore: keep 90 s, or shorten it to about 30 s (recommended). After a resume the watcher's own 90 s detection already covers most of the grace. It is a PDR value, so Doctor Hubert decides; then an issue and a small PR.
3. Close #373 once both are done; dead-peer recovery is then complete.
4. Optional: make `test_process_detection` independent of a live VPN; it reads the real `/var/run/openvpn.pid`.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue from #383 (live gate for dead-peer recovery; both cases run, one status bug found and fixed).
**Immediate priority**: confirm the `on` case live after installing the merged fix (vpn status must say RECONNECTING), record it, then settle the watcher's grace after a 41 route restore (Doctor Hubert's decision; about 30 s recommended) and close #373. About half a day.
**Context**: dead-peer recovery works live. Fallback with the kill switch off at 115–198 s, a full block with it on, and self-recovery 12–15 s after the server answers again.
**Reference docs**: docs/MACHINE-VALIDATION.md §14, docs/implementation/SESSION-HANDOFF-383-dead-peer-gate-2026-12-21.md, docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md (D4).
**Ready state**: master with this PR merged, if Doctor Hubert merged it. Check that the installed copy matches master.
**Expected scope**: one live `on` run and its record, the grace decision and its issue and PR if wanted, and closing #373.

## 📚 Key Reference Documents

- docs/MACHINE-VALIDATION.md §14
- docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md
- Issues #373, #383
