# Session Handoff: #297 phase 1A, the profile quarantine

**Date**: 2026-12-14 (previous: SESSION-HANDOFF-308-reconnect-health-2026-12-14.md)
**Issue**: #297 (phase 1A of 2; `vpn speedtest` is phase 1B)
**PR**: opened this session
**Branch**: `feat/issue-297-quarantine`

## ✅ Completed Work

- **The PRD** was approved by Doctor Hubert. **The PDR** passed the core review (architecture with security 3.5, tests 3), and every blocker was fixed in v0.2 (D1-D11). Doctor Hubert delegated the decisions.
- **`src/vpn-quarantine`** (new library):
  - `quarantine_name`, `quarantine_list`, `quarantine_filter` and `quarantine_is_listed`;
  - `quarantine_add` and `quarantine_remove`: locked, atomic, mode 600, never through a symlink, with the state dir checked;
  - names are validated and lowercased;
  - a missing or untrusted list means nothing is filtered, and the filter always exits 0.
- **Selection**:
  - `find_profiles_by_country` is now `find_profiles_raw` plus a filtering wrapper. It covers connect, country, best, fast, random, failover and `vpn reconnect`.
  - `detect_secure_core_profiles` filters too.
  - `best-vpn-profile`'s own `list_profiles` filters when the library sits next to it.
  - `vpn list` and the interactive pick mark `[quarantined]`.
  - An explicit `custom` connect gets a note.
  - A country whose profiles are all quarantined says so.
- **Commands**: `vpn profiles quarantined|quarantine <name>...|restore <name>...|--all`. A name must match a profile to be added.
- **Install**: `install.sh` and `uninstall.sh` carry `vpn-quarantine`.
- **Tests**:
  - `test_quarantine.sh`, 30 cases (new, registered): the library, the commands, the profile tree checksummed before and after, and an allowlist of every `get_cached_profiles` consumer.
  - `test_country_selection.sh`: 5 new selection cases.

## 🎯 Current Project State

**Tests**: ✅

- `run_tests.sh` 138/138, `test_suite_safety` 97/97. After the rebase: `test_quarantine` 30, `test_country_selection` 16, `test_auto_reconnect` passes.

**ShellCheck**: ✅ 0.12 and pre-commit.
**Branch**: ✅ clean, rebased on master (#308 is in).

### Agent Validation Status

- PDR: architecture-designer (with security) 3.5, test-automation-qa 3. All blockers fixed (PDR §6-7). Code-quality review at the PR.

## 🚀 Next Session Priorities

1. Merge this PR once CI is green.
2. #297 phase 1B, `vpn speedtest` (PDR §3 and D2-D5, D7, D10, D11):
   - new `src/vpn-speedtest` and `src/vpn-throughput`;
   - the speedtest lock, which `50-vpn-reconnect` reads to pause;
   - `last_profile` saved and restored;
   - the curl hardening.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then build #297 phase 1B, `vpn speedtest`, per docs/implementation/PDR-PROFILE-THROUGHPUT-2026-12-14.md §3 and D2-D11.
**Immediate priority**: `src/vpn-throughput` (the history and the proposal rule, with the `SPEEDTEST_NOW`/`TZ` clock), then `src/vpn-speedtest` (the run, the lock, the trap, the pause for `50`), TDD (1-2 days).
**Context**: phase 1A (the quarantine list and filter) is merged; #308 is merged.
**Reference docs**: the PDR above; issue #297
**Ready state**: master is clean. The VPN is connected.
**Expected scope**: phase 1B merged after green CI; then the live checks with Doctor Hubert (§9, §11, and a speedtest of 2-3 profiles).

## 📚 Key Reference Documents

- docs/implementation/PRD-PROFILE-THROUGHPUT-2026-12-14.md, PDR-PROFILE-THROUGHPUT-2026-12-14.md
