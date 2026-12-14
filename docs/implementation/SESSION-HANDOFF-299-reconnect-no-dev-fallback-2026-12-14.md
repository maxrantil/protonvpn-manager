# Session Handoff: #299 no development-mode fallback in 50-vpn-reconnect

**Date**: 2026-12-14 (previous: SESSION-HANDOFF-294-implementation-2026-12-14.md)
**Issue**: #299
**PR**: #311
**Branch**: `fix/issue-299-reconnect-no-dev-fallback`

## ✅ Completed Work

- `etc/NetworkManager/dispatcher.d/50-vpn-reconnect`:
  - The fallback is gone. Before, the hook sourced `vpn-utils` from a `src/` directory next to itself (`realpath "$0"`) whenever `/usr/local/bin/vpn-manager` was missing.
  - It now sets `VPN_DIR=/usr/local/bin`, exits 0 when `vpn-utils` is missing, and sources it only after an inline `root_owned_safe` check of the directory and the file, the same as `40-vpn-dns-repair` and `41-vpn-server-route`.
- `tests/unit/test_auto_reconnect.sh`:
  - static checks: no fallback, the fixed `VPN_DIR`, one `source` after the ownership check, a quiet exit when files are missing;
  - a behavioural test of `root_owned_safe`: it trusts only a root-owned path that group and others can't write and that isn't a symlink.
- **Review follow-up**: security-validator 3.5/5, with one BLOCKER. The hook ran `vpn-kill-switch`, `vpn-manager` and `vpn-connector` as root after only a `-x` check.
  - Fixed: a new `trusted_exec` requires a regular, executable, root-owned file that group and others can't write and that isn't a symlink.
  - Tests check each case by name, and a static test checks that no bare `-x` check remains.
- `CHANGELOG.md`: a Security entry.

## 🎯 Current Project State

**Tests**: ✅ `test_auto_reconnect` 68/68, `test_hardening` 77/77, `test_dns_repair_hook` 69/69, `test_suite_safety` 97/97.
**ShellCheck**: ✅ 0.11 at `-S warning`, and pre-commit.
**Branch**: ✅ clean.

### Agent Validation Status

- security-validator: 3.5. The BLOCKER (unchecked programs run as root) is fixed with `trusted_exec`. Applied: per-case test labels, a comment to keep the `root_owned_safe` copies in sync. Not done: checks on parent directories (`/usr`, `/usr/local`), the same as in 40 and 41.

## 🚀 Next Session Priorities

1. Merge this PR and #310 once CI is green.
2. Next issues: #306 (crashed tunnel in `vpn status`, leftover server route on cleanup), #300 (a hook log fallback without syslog), #302, #304.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue with #306 (name a crashed tunnel in `vpn status`, remove its server route on cleanup).
**Immediate priority**: #306 (½ day), TDD with the fakes in `tests/fakes/`.
**Context**: #299 removed the root hook's development-mode fallback; #294's hook (#310) restores the server route after a resume.
**Reference docs**: issue #306, docs/MACHINE-VALIDATION.md §10 step 6
**Ready state**: master has #309, #310 and #299 once merged. The VPN is connected.
**Expected scope**: #306 PR merged after green CI.

## 📚 Key Reference Documents

- Issue #299; `etc/NetworkManager/dispatcher.d/40-vpn-dns-repair` (the pattern it follows)
