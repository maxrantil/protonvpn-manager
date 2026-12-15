# Session Handoff: live validation of §9, §11 and §12

**Date**: 2026-12-15 (previous: SESSION-HANDOFF-332-kill-switch-all-remotes-2026-12-15.md, PR #333 merged)
**Issues**: #294, #297, #308 (validated live); #325, #328, #330, #332 (found and fixed); #327, #334 (open)
**PR**: opened this session (docs only)
**Branch**: `docs/live-validation-2026-12-15`

## ✅ Completed Work

- **Live with Doctor Hubert**, recorded in `docs/MACHINE-VALIDATION.md`:
  - **§11 (#294)**: the resume recovered in 16 s with no command typed.
  - **§12 (#297)**: the run, the restore, the history and Ctrl-C (after #325).
  - **§9 (#308)**: the resume with the grace, and two dropped tunnels reconnected in 5-6 s with no leak (after #328, #330, #332).
- **Found and fixed live**:
  - #325: Ctrl-C was silent;
  - #328: auto-reconnect turned the kill switch off, a leak;
  - #330: session files became `root:root`;
  - #332: the kill switch allowed only one of the profile's servers.
- **Filed**: #334, the kill switch enables with no server allowed when it cannot read the session.

## 🎯 Current Project State

**Tests**: ✅ full suite 140/140, safety contract 97/97 (on #332).
**Branch**: docs only; merge after green CI.
**Machine**: master installed; the kill switch and auto-reconnect are on; `50-vpn-reconnect` reinstalled by hand.

### Agent Validation Status

- security-validator reviewed #332 (4/5, no critical or high findings).

## 🚀 Next Session Priorities

1. #334: refuse to enable the kill switch with no server allowed (small).
2. #327: make a failing focused suite's output visible in CI, then fix the flaky latency check.
3. Large items: #223 (WireGuard), then #301.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then fix #334 (the kill switch must not enable with no VPN server allowed).
**Immediate priority**: #334 (1-2 h), then #327 (1 h).
**Context**: the live checks §9, §11 and §12 passed on 2026-12-15 after the #325, #328, #330 and #332 fixes.
**Reference docs**: docs/MACHINE-VALIDATION.md §9; src/vpn-kill-switch (get_vpn_server_allow)
**Ready state**: master is clean and installed; the VPN is connected with the kill switch on.
**Expected scope**: #334 and #327 merged.

## 📚 Key Reference Documents

- docs/MACHINE-VALIDATION.md (§9, §11, §12 results)
