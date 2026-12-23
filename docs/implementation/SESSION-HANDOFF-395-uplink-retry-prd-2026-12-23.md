# Session Handoff: #395 PRD, retry at once when the uplink returns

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
**Branch**: the PRD and this handoff.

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

## 🚀 Next Session Priorities

1. Doctor Hubert: approve the PRD (6 open questions, all with recommendations).
2. The PDR with the 6 core agents, including the Wi-Fi off/on live gate mode and its local watchdog.
3. Still to do from #392: a resume gate pass on a network that survives a sleep.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #395 (retry at once when the uplink returns; PRD v0.2 awaiting approval).

**Immediate priority**: Doctor Hubert's answers to the PRD's 6 open questions, then the PDR (1–2 hours)
**Context**: the uplink check pings first and uses arping when the kill switch is on, which also fixes #392's fast rule under the kill switch; no-network failures don't advance the backoff
**Reference docs**: docs/implementation/PRD-UPLINK-RETRY-2026-12-23.md, src/vpn-tunnel-watch (recover_attempt, tw_uplink_ok), src/vpn-kill-switch (the OUTPUT chain)
**Ready state**: branch `docs/issue-395-uplink-retry-prd` pushed, draft PR open

**Expected scope**: PRD approved, PDR drafted and reviewed

## 📚 Key Reference Documents

- docs/implementation/PRD-UPLINK-RETRY-2026-12-23.md
- docs/implementation/PDR-WIREGUARD-RESUME-2026-12-22.md (X1, X2)
- docs/MACHINE-VALIDATION.md §14
