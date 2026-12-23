# Session Handoff: #395 PRD approved, PDR v0.2 written

**Date**: 2026-12-23 (previous: SESSION-HANDOFF-392-wireguard-resume-2026-12-22.md)
**Issue**: #395 feat(reconnect): retry at once when the uplink returns during a recovery
**Branch**: `docs/issue-395-uplink-retry-prd`
**Installed**: master after PR #394 (#392)

## ✅ Completed Work

- PR #394 merged; #392 closed.
- Issue #395 opened (`enhancement`, `needs-prd`, `priority:medium`).
- PRD v0.2: `docs/implementation/PRD-UPLINK-RETRY-2026-12-23.md`.
  - **The uplink check:** ping first; when the ping fails and the kill switch is on, one iputils `arping`.
  - **No-network failures** (uplink down before or after the attempt) don't advance the backoff.
  - **Waiting:** each pass checks the uplink and retries as soon as it works again after being down.
  - **Reset:** the memory is cleared on adoption, on traffic, on a resume and at a take-over.
- **Gap found in #392:** the kill switch's OUTPUT chain drops the uplink check's ping, so the fast rule never fires with the kill switch on. It falls back to the 90 s rule, never slower than before. The PRD fixes it (open question 2: here, or a separate bug issue).

## 🎯 Current Project State

**Tests**: no code changed.
**Branch**: the PRD (approved), PDR v0.2 and this handoff; draft PR #396.

### Agent Validation Status

- [x] general-purpose-agent (PRD review): 3.5/5 on v0.1. Applied in v0.2:
  - the uplink checked before and after each attempt (a return during an attempt was missed);
  - the backoff not advanced by no-network failures (a flapping hotspot reached 300 s);
  - the memory's placement and every reset;
  - cleared only when an attempt starts (gates);
  - the iputils `arping` checked;
  - the ping kept first (ARP said "up" while the hotspot forwarded nothing);
  - the 50-vpn-reconnect rc 75 race;
  - no kill switch change needed for DHCP;
  - the `vpn doctor` check dropped.
- [x] PRD approved 2026-12-23, all six answers as recommended.
- [x] PDR v0.1 reviewed by the 6 core agents: architecture 4.0, security 4.2, performance 4.0, test-automation-qa 3.5, code-quality 3.5, documentation 4.2. Applied in v0.2 (PDR §10).
  - The uplink check has three answers: up, down, unknown.
  - Attempts are skipped while the network is proven down, with a safety attempt every 300 s.
  - There is a floor of one pass after an attempt.
  - The kill switch read is cached and timed out.
  - `arping` is trusted via `trusted_exec`.
  - The gate's false green, budget, Wi-Fi retries and refusals are fixed.
  - Deviations X1–X3 need approval.

## 🚀 Next Session Priorities

1. Doctor Hubert: approve the PDR v0.2, including X1–X3.
2. Merge docs PR #396, then implement #395 with TDD per PDR §6.
3. Still to do from #392: a resume gate pass on a network that survives a sleep.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #395 (retry at once when the uplink returns; PRD approved, PDR v0.2 awaiting approval incl. X1–X3).

**Immediate priority**: once the PDR is approved, merge #396 and implement #395 with TDD per PDR §6 (half a day)
**Context**: the uplink check pings first and uses arping when the kill switch is on, which also fixes #392's fast rule under the kill switch; no-network failures don't advance the backoff
**Reference docs**: docs/implementation/PRD-UPLINK-RETRY-2026-12-23.md, src/vpn-tunnel-watch (recover_attempt, tw_uplink_ok), src/vpn-kill-switch (the OUTPUT chain)
**Ready state**: branch `docs/issue-395-uplink-retry-prd` pushed, draft PR open

**Expected scope**: the uplink check, the retry and the gate modes with unit tests, draft PR; live runs by Doctor Hubert

## 📚 Key Reference Documents

- docs/implementation/PRD-UPLINK-RETRY-2026-12-23.md
- docs/implementation/PDR-UPLINK-RETRY-2026-12-23.md
- docs/implementation/PDR-WIREGUARD-RESUME-2026-12-22.md (X1, X2)
- docs/MACHINE-VALIDATION.md §14
