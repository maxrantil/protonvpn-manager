# Session Handoff: #328, auto-reconnect turned the kill switch off

**Date**: 2026-12-15 (previous: SESSION-HANDOFF-325-speedtest-output-2026-12-15.md)
**Issue**: #328
**PR**: opened this session
**Branch**: `fix/issue-328-reconnect-kill-switch`

## ✅ Completed Work

- **Live §9 with Doctor Hubert** (the kill switch and auto-reconnect on; the reconnect hook reinstalled from master):
  - **Part 1, resume, passes.** The route came back on `eth1` (the phone over USB) instead of `wlan0`, 2 s after the resume. The hook logged `Recovering after a server route restore; not reconnecting (grace 90s)`. Same OpenVPN process; pages loaded 10 s after the resume.
  - **Part 2, dropped tunnel, failed on security.** The hook reconnected within 7 s, but its `vpn-manager cleanup` disabled the kill switch: the state file's timestamp is 17:40:07, the moment of the cleanup. The probe loaded a page at 17:40:09 and 17:40:12 with `tun0` not up, and the kill switch stayed off afterwards.
- **Fix**: `50-vpn-reconnect` passes `VPN_KEEP_KILL_SWITCH=1` to the cleanup, as it already did to the connect.
- **Tests**: `test_kill_switch_cleanup.sh` 30/30. The hook check now covers the cleanup line, and a behaviour test checks that `vpn-manager cleanup` keeps the kill switch with the variable and removes it without. `test_auto_reconnect.sh` 108/108.

## 🎯 Current Project State

**Tests**: ✅ focused suites; full suite and safety contract run before the push.
**Branch**: the PR is open; merge after green CI.

### Agent Validation Status

- A security fix, reviewed inline: the variable is the existing contract (`release_vpn_network_state`, `clear_stale_vpn_state`); no new privilege or path.

## 🚀 Next Session Priorities

1. Doctor Hubert: install the fixed hook (`sudo install ... 50-vpn-reconnect`), run `vpn kill-switch on`, then repeat §9 part 2. Expect the kill switch still enabled afterwards and `http=000` until `tun0` is up.
2. §9 part 3: after the 30 s cooldown, a second drop reconnects too.
3. #327 (a flaky latency test in CI).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then finish §9 with Doctor Hubert after the #328 fix (a reconnect turned the kill switch off).
**Immediate priority**: reinstall `50-vpn-reconnect`, re-enable the kill switch, repeat §9 parts 2 and 3 (30 min).
**Context**: §11 and §12 passed live on 2026-12-15; §9 part 1 passed; part 2 found #328.
**Reference docs**: docs/MACHINE-VALIDATION.md §9; issue #328
**Ready state**: master contains the fix once #328's PR is merged.
**Expected scope**: §9 recorded as passing; then #327.

## 📚 Key Reference Documents

- docs/MACHINE-VALIDATION.md §9; issues #328, #327
