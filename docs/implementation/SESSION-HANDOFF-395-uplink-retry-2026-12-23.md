# Session Handoff: #395, retry at once when the uplink returns (implementation)

**Date**: 2026-12-23 (previous: SESSION-HANDOFF-395-uplink-retry-prd-2026-12-23.md)
**Issue**: #395 feat(reconnect): retry at once when the uplink returns during a recovery
**Branch**: `feat/issue-395-uplink-retry`
**Design**: PRD and PDR-UPLINK-RETRY-2026-12-23 (both approved; the PDR with X1–X3), merged in PR #396

## ✅ Completed Work

- **The uplink check (D1, D2, D6).** `tw_uplink_state` answers up, down or unknown: the route, then a ping, then an iputils `arping`.
  - `arping` is found once (`tw_find_arping`: resolved, `trusted_exec`, `-V` must say iputils).
  - The kill switch read is cached per pass and has a 5 s timeout.
  - This fixes #392's fast rule with the kill switch on: the kill switch dropped the check's ping.
- **Recovery (D3–D5).**
  - **While waiting:** each pass checks the uplink. A "down" seen since the last attempt started, then "up", make the next try due at once, at least one pass after the last attempt ended.
  - **While the network is proven down:** no attempt, except one at least every 300 s.
  - **A failure the network caused** keeps the backoff.
  - **Resets:** `tw_recovery_begins` covers the fast rule, the 90 s rule and the take-over; `tw_uplink_memory_clear` covers adoption and traffic again; the resume branch resets too.
- **Live gate (D8, D9).** `uplink-off` and `uplink-on`.
  - Refusals: over SSH, an uplink that isn't Wi-Fi, no NetworkManager, an unusable network.
  - The run: Wi-Fi off until "no network", at most 200 s, then on with the drop removed. The next attempt must start within 30 s of the uplink working, with "the uplink works again" logged.
  - Safety: `restore` turns Wi-Fi on first, and the watchdog (20 min) retries it. The `on` leak checks are shared.
  - Deviation from the PDR's D8: no separate root runner. There's no suspend, so the sudo keepalive stays valid. The EXIT trap and the watchdog give the same guarantees.
- **Sandbox dry runs** with a fake `nmcli`, writing the watcher's log lines: a pass; without "the uplink works again" it fails, as it must.
- **Docs:** README, CHANGELOG (Added, Changed, Fixed), MACHINE-VALIDATION §14.

## 🎯 Current Project State

**Tests**: ✅ `test_tunnel_watch` 394/394 (58 new or changed), `test_wireguard_connect` 43/43, `test_install_nm_dns` 140/140. ShellCheck 0.12 `-S warning` and shfmt clean.
**Live**: not run yet. Needs `./install.sh` from this branch first.

### Agent Validation Status

- [ ] code-quality-analyzer, security-validator, test-automation-qa: running

## 🚀 Next Session Priorities

1. Apply the agent findings.
2. Doctor Hubert: `./install.sh`, connect WireGuard, then the §14 runs.
   - Order: `idle`, `uplink-off`, `uplink-on`, `off`, `on`.
   - The uplink modes turn Wi-Fi off: not over SSH.
3. Record the runs in §14, then mark the PR ready and merge when green.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #395 (retry when the uplink returns; code, unit tests and gate modes done on feat/issue-395-uplink-retry, live runs pending).

**Immediate priority**: Doctor Hubert installs the branch and runs §14 `uplink-off` and `uplink-on`; fix what they find with TDD (1–2 hours)
**Context**: the uplink check answers up, down or unknown; no attempts while the network is proven down; an early try when it returns; the fast rule now works with the kill switch on
**Reference docs**: docs/implementation/PDR-UPLINK-RETRY-2026-12-23.md, docs/MACHINE-VALIDATION.md §14
**Ready state**: branch pushed, draft PR open, nothing installed from it yet

**Expected scope**: the live runs recorded in §14, the PR merged

## 📚 Key Reference Documents

- docs/implementation/PRD-UPLINK-RETRY-2026-12-23.md
- docs/implementation/PDR-UPLINK-RETRY-2026-12-23.md
- docs/MACHINE-VALIDATION.md §14
