# Session Handoff: #376, move 50-vpn-reconnect's recovery code into vpn-recovery

**Date**: 2026-12-20 (previous: SESSION-HANDOFF-373-dead-peer-prd-pdr-2026-12-20.md)
**Issue**: #376 refactor(reconnect): move 50-vpn-reconnect's recovery code into a vpn-recovery library
**PR**: #378, PR 1 of 4 for the dead-peer recovery (#373, PDR D8)
**Branch**: `refactor/issue-376-vpn-recovery-library`

## ✅ Completed Work

- **New `src/vpn-recovery`** (root-only, sourced, 755 like the other libraries). It holds `as_user`, `user_cat`, `log_event`, `validate_profile`, `speedtest_running`, `wait_for_server_route`, `in_restore_grace` and `attempt_reconnect`, moved unchanged. A diff against master's hook shows them identical apart from shfmt's spacing around redirections. Sourcing it only defines functions.
- **`50-vpn-reconnect`**:
  - `main` calls `load_recovery` right after `validate_inputs`, so ignored events never touch the library.
  - It sources the library only when it is a regular, `root_owned_safe` file.
  - If the library is missing, untrusted or fails to load, `recovery_missing` writes an ERROR line to the user's `reconnect.log` as the user (runuser, or setpriv if runuser is absent) and exits 0.
  - `load_config` and `check_cooldown` stay in 50, since they are 50's own keys and its wall-clock cooldown. This deviates from the issue's task list: the watcher's own exact-match setting reader comes in PR 2.
- **`install.sh` / `uninstall.sh`** handle `vpn-recovery`.
- **shfmt** (CI `shell-quality.yml` and `config/.pre-commit-config.yaml`) now covers `src/vpn-recovery`.
- **`docs/ARCHITECTURE_OVERVIEW.md`** lists the library.
- **Tests**:
  - New in `test_auto_reconnect` (test-first; 15, then 4, failing before the code):
    - the library defines exactly the shared functions and runs nothing;
    - each function is defined once;
    - `main`'s order;
    - one source line;
    - `load_recovery` run in a sandbox for trusted, missing, directory, not-root, fails-to-source, no-runuser (setpriv) and runuser-fails.
  - Repointed to the library, with assertions unchanged or narrowed to the file that holds the code:
    - `test_auto_reconnect` (symlink, path, hash, trusted_exec, flows, speedtest);
    - `test_kill_switch_cleanup`;
    - `test_wireguard_connect`;
    - `test_hardening`;
    - `test_server_route_hook_chain`.

## 🎯 Current Project State

**Tests**: ✅

- test_auto_reconnect 132/132
- test_hardening 106/106
- test_kill_switch_cleanup 30/30
- test_wireguard_connect 39/39
- test_server_route_hook 109/109
- test_server_route_hook_chain 18/18
- test_install_nm_dns 140/140

ShellCheck 0.12 (`-S warning`) and shfmt are clean.
**Branch**: ✅ clean, pushed.
**CI/CD**: 🔄 check PR #378.
**Installed**: ⚠️ behind master. The installed copy lacks #374's `vpn-connector`; this PR also needs `./install.sh` and a hand reinstall of 50. An older installed 50 keeps working on its own, because it does not source the library.

### Agent Validation Status

- code-quality-analyzer: 4.0, the move correct, nothing blocking. Applied:
  - only a regular file is sourced, and a failed `source` is logged;
  - the setpriv fallback;
  - behavioural `load_recovery` tests in place of line greps.
- security-validator: 4.0, no critical or high findings. The trust chain matches vpn-utils's (fixed root-owned `VPN_DIR`, checked before any source). Applied: the setpriv fallback. Accepted:
  - a broken install logs one line per acted-on event, with no rate limit;
  - the check-then-source gap is the same as vpn-utils's, and only someone who can write the root-owned dir can use it.
- test-automation-qa: 3.5. Applied:
  - the integrity-hash, symlink and path greps narrowed to the library;
  - `trusted_exec` checked per file, with the bare `-x` check scanning both;
  - `load_recovery` run for every case, including runuser failing.
  - Not added as a permanent test: a diff against master's function bodies, because CI's checkout may lack master. It was checked by hand (identical apart from shfmt spacing).

## 🚀 Next Session Priorities

1. Merge #378 once CI is green (Doctor Hubert), then run `./install.sh` and reinstall 50 by hand: `sudo install -o root -g root -m 755 etc/NetworkManager/dispatcher.d/50-vpn-reconnect /etc/NetworkManager/dispatcher.d/`.
2. PR 2 (PDR D1 to D5): the `vpn-tunnel-watch` watcher, the connector start and the `src/vpn` stops. Open its issue first.
   - Measure whether keepalives raise `rx_packets` on an idle tunnel.
3. PR 3 (status, setting, `doctor`, README), then PR 4 (the live gate).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue from #376 (vpn-recovery library; PR #378).
**Immediate priority**: PR 2 of 4 for #373: open its issue, then build the root dead-peer watcher test-first (PDR D1 to D5: start from the connector, detection, recovery, the stops in src/vpn). About 1 to 2 days.
**Context**: 50's recovery code now lives in src/vpn-recovery, so the watcher can share it.
**Reference docs**: docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md (D1 to D5, §6), docs/implementation/SESSION-HANDOFF-376-vpn-recovery-library-2026-12-20.md.
**Ready state**: master with #378 merged, if Doctor Hubert merged it. Check that the installed copy (install.sh plus the hand-installed 50) matches master.
**Expected scope**: the watcher's issue, the step function and loop with unit tests, the start and stop integration, and a draft PR.

## 📚 Key Reference Documents

- docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md
- docs/implementation/SESSION-HANDOFF-373-dead-peer-prd-pdr-2026-12-20.md
- Issues #373, #376; PR #378
