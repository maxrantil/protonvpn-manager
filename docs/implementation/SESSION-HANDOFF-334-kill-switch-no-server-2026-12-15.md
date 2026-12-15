# Session Handoff: #334, the kill switch refuses without a server

**Date**: 2026-12-15 (previous: SESSION-HANDOFF-live-validation-2026-12-15.md, PR #335 merged)
**Issue**: #334
**PR**: opened this session
**Branch**: `fix/issue-334-kill-switch-no-server`

## ✅ Completed Work

- **`src/vpn-kill-switch`**:
  - a user's `enable` (`REQUIRE_SERVER=1`, set when `--force` is absent) refuses with an error that says why and how to fix it, when no trusted source gives a VPN server;
  - it returns 1 before any rule changes;
  - `refresh` (already on, must keep blocking) and `--force` keep the warning and go on.
- **Tests**:
  - `test_hardening.sh` 87/87, with 2 new cases (the refusal changes nothing; `--force` still enables). The invalid-IP case now expects a refusal.
  - `test_kill_switch_cleanup.sh`: the netns enable names its server (its session files are not root-owned).
  - `test_dns_persistence.sh` 40/40: the simulated connect gets a root-owned session (a `stat` fake reports uid 0 for the session directory), and the fake sudo allows `cat`, `mktemp`, `tee` and `mv` inside the test directory only.
- **Docs**: TROUBLESHOOTING-KILL-SWITCH scenario 1b; CHANGELOG.

## 🎯 Current Project State

**Tests**: ✅ focused suites; full suite and safety contract run before the push.
**Branch**: the PR is open; merge after green CI.

### Agent Validation Status

- Reviewed inline: it fails closed. Nothing changes on refusal, and the paths that must keep blocking (refresh, the sleep hook's `--force`) are unchanged.

## 🚀 Next Session Priorities

1. #327: make a failing focused suite's output visible in CI, then fix the flaky latency check.
2. #223 (WireGuard): needs a PRD.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then fix #327 (show a failing focused suite's output in CI; fix the flaky latency check).
**Immediate priority**: #327 (1-2 h).
**Context**: #334 merged; the live checks §9, §11 and §12 passed on 2026-12-15.
**Reference docs**: tests/run_tests.sh, tests/unit_tests.sh, tests/unit/test_latency_selection.sh
**Ready state**: master is clean and installed; the VPN is connected with the kill switch on.
**Expected scope**: #327 merged; then a PRD for #223.

## 📚 Key Reference Documents

- docs/TROUBLESHOOTING-KILL-SWITCH.md (scenario 1b)
