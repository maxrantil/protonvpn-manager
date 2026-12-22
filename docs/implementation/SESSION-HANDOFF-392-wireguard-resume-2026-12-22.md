# Session Handoff: #392, faster WireGuard recovery after a suspend (implementation)

**Date**: 2026-12-22 (previous: SESSION-HANDOFF-392-wireguard-resume-prd-2026-12-22.md)
**Issue**: #392 feat(reconnect): faster WireGuard recovery after a suspend
**Branch**: `feat/issue-392-wireguard-resume`
**Design**: PRD and PDR-WIREGUARD-RESUME-2026-12-22 (both approved; PDR with deviation X1), merged in PR #393

## ✅ Completed Work

- **Watcher (D1–D5):**
  - the fast rule `tw_fast_check`: two fast-eligible failures one pass apart → dead;
  - `tw_fast_eligible`: the uplink works (`tw_uplink_ok`, X1: the default gateway answers one ping through its device), the handshake is known, over 180 s and no older than the uptime;
  - `tw_age_cached`: at most one `wg show` per pass, shared with `tw_handshake_stale`, whose "unknown" warning still comes only at the 90 s point;
  - the resume pass probes an idle WireGuard tunnel at once;
  - the current rule's log names the handshake age for WireGuard.
- **Live gate (D6, D7):** `resume` and `resume-healthy`.
  - A root runner, started with one `sudo` before the suspend, does the drop, `rtcwake`, the measurements and the clean-up. Its EXIT trap removes the drop, clears the RTC alarm and marks the run done.
  - The watchdog counts `/proc/uptime`.
  - A sandbox dry run (fake iptables, rtcwake, ip, ping and curl) found and fixed one bug: the EXIT trap ran after the runner's locals were gone, so the tag and the done flag are globals now.
- **Docs:** README, CHANGELOG, MACHINE-VALIDATION §14 (the modes, the checklist, the "doesn't wake" recovery).

## 🎯 Current Project State

**Tests**: ✅ `test_tunnel_watch` 322/322 (57 new or changed). ShellCheck 0.12 `-S warning` and shfmt clean.
**Live**: not run yet. Needs `./install.sh` from this branch first.
**Branch**: pushed and rebased on master (PRD/PDR included).

### Agent Validation Status

- [ ] code-quality-analyzer, security-validator, test-automation-qa: running

## 🚀 Next Session Priorities

1. Apply the agent findings.
2. Doctor Hubert: `./install.sh`, then `vpn custom <profile>.conf`, then the §14 runs: `resume`, `resume-healthy`, `idle`, `off`. The resume modes suspend the machine.
3. Record the runs in §14, then mark the PR ready.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #392 (faster WireGuard recovery after a suspend; code and unit tests done on feat/issue-392-wireguard-resume, live runs pending).

**Immediate priority**: Doctor Hubert installs the branch and runs the §14 `resume` and `resume-healthy` gates; fix what they find with TDD (1–2 hours)
**Context**: the fast rule (two stale-handshake failures with the uplink's gateway answering) and a probe at once on resume; the gate suspends with rtcwake from one root runner
**Reference docs**: docs/implementation/PDR-WIREGUARD-RESUME-2026-12-22.md, docs/MACHINE-VALIDATION.md §14
**Ready state**: branch pushed, draft PR open, nothing installed from it yet

**Expected scope**: the four live runs recorded in §14, PR ready

## 📚 Key Reference Documents

- docs/implementation/PRD-WIREGUARD-RESUME-2026-12-22.md
- docs/implementation/PDR-WIREGUARD-RESUME-2026-12-22.md
- docs/MACHINE-VALIDATION.md §14
