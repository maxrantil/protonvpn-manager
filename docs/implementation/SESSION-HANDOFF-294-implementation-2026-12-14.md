# Session Handoff: #294 implemented (PR #310), review applied

**Date**: 2026-12-14 (previous: SESSION-HANDOFF-307-shared-hook-helpers-2026-12-14.md)
**Issue**: #294 (after resume the VPN never recovers and plain internet does not return)
**PR**: #310 (draft), stacked on #309 (#307 shared helpers)
**Branch**: `feat/issue-294-resume-recovery`

## ✅ Completed Work

PDR §1 steps 2-7, test-first. Each step's failing test is committed before its code.

- **`src/vpn-utils`**:
  - `openvpn_is_ours`, split from `vpn_is_healthy`, whose results don't change;
  - `is_unicast_ipv4`, `ipv4_canonical`;
  - `default_routes [iface]`, the one default-route parser;
  - `vpn_restore_server_route <iface>`, which reports tab-separated lines and returns 0, 10, 2 or 1.
- **`etc/NetworkManager/dispatcher.d/41-vpn-server-route`**:
  - **Events**: `up`, `dhcp4-change`, `connectivity-change`.
  - **Before sourcing anything**: a fork-free pre-gate needs a running PID.
  - **Trust**: it sources only the root-owned `vpn-utils`, behind a logged version-skew guard. The session must be root's alone (dir 022, profile 077).
  - **Gating**: `openvpn_is_ours`, then a private run dir. It skips while `50`'s lock is held (regular file only, read-only, so a FIFO can't hang it), and takes its own flock.
  - **Restore**: only while the tunnel's `/1` routes remain, through the lowest-metric real uplink, at most 3 restores in 30 s.
  - **Logging**: syslog (2 s timeout) and `/run/protonvpn-manager/server-route.log`, trimmed to 200 lines.
- **`install.sh`**: `install_server_route_hook`, whenever NetworkManager runs, also with `--no-nm-dns`. It uses `nm_running`, and `--uninstall-nm-dns` keeps the hook and says so.
- **`uninstall.sh`**: `remove_server_route_hook`.
- **Tests** (all registered in `unit_tests.sh`):
  - `test_server_route_restore` 38;
  - `test_server_route_hook` 99;
  - `test_server_route_hook_chain` 15 (integration);
  - `test_server_route_lab` 8 (end to end: a real OpenVPN in `unshare -rmn` running the real hook, with a negative control; 3 runs stable);
  - `test_auto_reconnect`, with `openvpn_is_ours` added;
  - `test_install_nm_dns` 139;
  - shared fakes `tests/fakes/fake-ip-routes` and `fake-stat-root`.
- **Mutation checks**:
  - The hook tests fail without the trust, `50`-lock or OpenVPN check.
  - The lab fails (4/7) without the restore, and shows OpenVPN stuck restarting.
- **Docs**: README (the hook, removal, a pointer from Connection Issues), TROUBLESHOOTING Scenario 6, MACHINE-VALIDATION §1/§9/§10/§11, CHANGELOG. The PDR records D4-D10.

## 🎯 Current Project State

**Tests**: ✅ `run_tests.sh` 13/13 suites, 136/136. `test_suite_safety` 97/97. All run while the VPN was connected; the live VPN was never touched.
**ShellCheck**: ✅ `-S warning` and pre-commit, clean.
**Branch**: ✅ clean and pushed.
**CI/CD**: ⚠️ #310 targets the #307 branch, and the workflows run only for PRs against master. CI runs once #309 is merged and #310 is retargeted.

### Agent Validation Status (PR #310)

| Agent | Score | Notes |
| --- | --- | --- |
| documentation-knowledge-manager | 4.3 | All applied (Scenario 6 opens with `vpn reconnect`, a check that needs no server IP, §10/§11 updates) |
| architecture-designer | 4.2 | Applied: D4 and D5 recorded, the shared `default_routes` parser, a comment on the caller's contract |
| security-validator | 4.0 | Applied: the `/1`-routes precondition (D6). Documented, not changed: every `remote` address that needs it and private ranges (D7, as FR4 was approved) |
| test-automation-qa | 4.0 | Applied: the faithful fake `ip` (it had sorted on the wrong field), the lab negative control and polling, R5 cited (test_hardening 13b/13c) plus a template guard |
| devops-deployment-agent | 4.0 | Applied: a removal line, a §11 `vpn-utils` pre-check, a logged skew guard |
| performance-optimizer | 4.0 | Applied: a stale-PID pre-gate, trimming on every write, a `logger` timeout |
| code-quality-analyzer | 3.8 | Applied: the metric overflow fix, unexpected return codes logged, the full skew list, `reconnect_busy` readability, a dedicated uninstall step |

**Not done, with reasons**:

- The end-to-end test isn't forced to run in CI (a `REQUIRE_LAB` variable or a runner sysctl). It warns loudly when it skips, and runs locally (8/8). A follow-up if CI coverage matters.
- A "no IPv4 server address" warning is logged on each event for hostname-only profiles. The 200-line log bounds it.

## 🚀 Next Session Priorities

1. **Doctor Hubert merges #309** (squash). It still showed **open** on GitHub at the end of this session.
2. Then rebase #310 onto master:
   - `git fetch && git rebase --onto origin/master origin/refactor/issue-307-shared-hook-helpers feat/issue-294-resume-recovery`
   - `git push --force-with-lease`
   - `gh pr edit 310 --base master`
   - Wait for CI (check whether the lab test ran or skipped), mark #310 ready, and Doctor Hubert merges.
3. **Live check (MACHINE-VALIDATION §11)**: install, `vpn connect se`, suspend for at least 1 minute, resume, then wait 90 s without typing. Expect `ip route get <server>` via the wifi and a `Restored` line in `/run/protonvpn-manager/server-route.log`.
4. Close #294 after the live check. Then: #308 (needs a PRD), #306, #297, #298-#302, #304.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then finish #294 (PR #310 implemented and reviewed, stacked on #309).
**Immediate priority**: once #309 is merged, rebase #310 onto master (`git rebase --onto origin/master origin/refactor/issue-307-shared-hook-helpers`), retarget it to master, get CI green and mark it ready (1 h). After the merge, the live suspend check, MACHINE-VALIDATION §11 (with Doctor Hubert).
**Context**: the `41-vpn-server-route` hook restores the VPN server's route after a resume. Unit, integration and end-to-end tests pass (136/136, lab 8/8), and all 7 agent reviews were applied.
**Reference docs**: docs/implementation/SESSION-HANDOFF-294-implementation-2026-12-14.md, docs/implementation/PDR-RESUME-SERVER-ROUTE-2026-12-14.md, docs/MACHINE-VALIDATION.md §11
**Ready state**: `feat/issue-294-resume-recovery` is pushed and clean. The live VPN is connected (no install of this branch yet).
**Expected scope**: #310 merged, installed, the live check passed, #294 closed. Then pick the next issue (#308 PRD or #306).

## 📚 Key Reference Documents

- `docs/implementation/PDR-RESUME-SERVER-ROUTE-2026-12-14.md` (§7: D1-D10)
- `docs/implementation/ISSUE-294-RESUME-ROOT-CAUSE-2026-12-12.md`
- `docs/MACHINE-VALIDATION.md` §11
- PRs #309, #310; issues #294, #307, #308
