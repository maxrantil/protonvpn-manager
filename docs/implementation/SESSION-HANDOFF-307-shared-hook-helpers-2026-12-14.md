# Session Handoff: #307 shared root-hook helpers

**Date**: 2026-12-14 (previous: SESSION-HANDOFF-294-root-cause-2026-12-12.md)
**Issue**: #307 (share root-hook helpers through vpn-utils)
**PR**: #309 (draft)
**Branch**: `refactor/issue-307-shared-hook-helpers`

## ✅ Completed Work

- **Shared helpers in `src/vpn-utils`** (PDR-RESUME-SERVER-ROUTE §2.1, PR A):
  - `is_ipv4` moved from `vpn-kill-switch`;
  - `path_private <path> <mask>` added;
  - `is_root_private` (moved) is now `path_private "$1" 022`;
  - `run_dir_private`, and `rate_exceeded` (read-only) with `rate_record`, plus the internal `rate_times`.
  - All of them are exported.
- **`vpn-kill-switch`**: its copies of `is_ipv4` and `is_root_private` are removed. It already sources `vpn-utils`.
- **`40-vpn-dns-repair`**:
  - The private run-dir check and the rate limiter are now the shared ones. `rate_limited` stays, as a 3-line wrapper that keeps the hook's policy.
  - `root_owned_safe` stays inline, because it runs before sourcing.
  - A version-skew guard was added: with an older `vpn-utils`, it exits 0.
- **Tests**:
  - New `tests/unit/test_hook_helpers.sh` (60 cases), registered in `unit_tests.sh`.
  - `test_dns_repair_hook.sh` now sources `src/vpn-utils` the way the hook does. It has no new assertions and still passes 68/68.

## 🎯 Current Project State

**Tests**: ✅

- `run_tests.sh`: 13/13 suites, 132/132 tests, run while the VPN was connected.
- Run directly: `test_hook_helpers` 60/60, `test_dns_repair_hook` 68/68, `test_kill_switch` all passed, `test_kill_switch_cleanup` 28/28, `test_dns_guard` 68/68, `test_leak_protection` 50/50, `test_dns_mismatch` 40/40, `test_hardening` 77/77, `test_install_nm_dns` 124/124, `test_auto_reconnect` all passed, `test_process_detection` all passed, `test_suite_safety` 97/97.
- The baseline before the change had the same counts.

**ShellCheck**: `-S warning` clean with 0.10.0 (pre-commit's copy). CI pins 0.11.0.
**Branch**: ✅ clean.
**CI/CD**: 🔄 on the draft PR.

### Agent Validation Status

- Pending, before the PR is marked ready: code-quality-analyzer, security-validator, test-automation-qa.

## 🚀 Next Session Priorities

1. Run the agent reviews on PR A and apply their findings. Then mark it ready, and Doctor Hubert merges it (squash).
2. #294 (PR B): rebase `feat/issue-294-resume-recovery` on master, then work through PDR §1 steps 2-8.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #294 PR B (the `41-vpn-server-route` hook), now that #307's shared helpers are merged.
**Immediate priority**: rebase `feat/issue-294-resume-recovery` on master, then do PDR §1 steps 2-8 with TDD (1 day).
**Context**: `vpn-utils` now has `path_private`, `run_dir_private`, `rate_exceeded`/`rate_record` and `is_ipv4`. `tests/unit/test_server_route_restore.sh` is RED (7/7).
**Reference docs**: docs/implementation/PDR-RESUME-SERVER-ROUTE-2026-12-14.md, issue #294
**Ready state**: master contains #307. The VPN is connected.
**Expected scope**: `openvpn_is_ours`, `vpn_restore_server_route`, the hook, installer and tests (unit, integration, namespace end-to-end), docs, then a draft PR.

## 📚 Key Reference Documents

- `docs/implementation/PDR-RESUME-SERVER-ROUTE-2026-12-14.md` (§2.1, §9 Q3)
- Issue #307
