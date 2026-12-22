# Session Handoff: #392 PRD, faster WireGuard recovery after a suspend

**Date**: 2026-12-22 (previous: SESSION-HANDOFF-390-watch-wireguard-start-2026-12-22.md)
**Issue**: #392 feat(reconnect): faster WireGuard recovery after a suspend
**Branch**: `docs/issue-392-wireguard-resume-prd`
**Installed**: master after PR #391 (Doctor Hubert reinstalls with `./install.sh`)

## ✅ Completed Work

- PR #391 merged (squash, all checks green); #390 closed. The WireGuard dead-peer work is complete.
- Issue #392 opened (`enhancement`, `needs-prd`, `priority:medium`).
- PRD v0.2: `docs/implementation/PRD-WIREGUARD-RESUME-2026-12-22.md`, built around option A (Doctor Hubert's choice):
  - a fast rule: two failed probes one pass apart, each with a handshake older than 180 s and a default route in place, nothing received → dead;
  - the resume pass probes an idle WireGuard tunnel at once (today it waits up to 60 s, since the frozen counters look idle);
  - the current 90 s / 150 s rule stays; whichever fires first wins.
- Root cause found while writing it: after a suspend the first probe can wait up to 60 s (idle gate), then 90 s of failures: about 100–165 s from wake-up.

## 🎯 Current Project State

**Tests**: no code changed.
**Branch**: PRD and this handoff only.

### Agent Validation Status

- [x] general-purpose-agent (PRD review): 3.5/5 on v0.1. All must-fix items applied in v0.2:
  - the uplink check applied to only the second failure (false positive while the uplink returns): now required at both;
  - the resume description: a busy tunnel is probed in the resume pass, an idle one waits 60 s, so F4 sets the last probe back explicitly;
  - timing: target now 60 s from the default route's return (best ~20 s, worst ~55 s); criterion 4 is "whichever rule fires first";
  - criterion 2 excludes a lost endpoint route (X3);
  - "default route not through the tunnel" is just "a default route exists" (the connector uses 0/1 and 128/1);
  - the backoff cost of a false alarm added to the risks;
  - nice-to-haves applied: implausible ages (before boot, future) are unknown; retry wording (5 s for 90 s); A2 and operstate as open questions.

## 🚀 Next Session Priorities

1. Doctor Hubert: review and approve the PRD (6 open questions, all with recommendations).
2. Then the PDR with the 6 core agents, including how the live gate times the default route's return across a suspend.
3. Deferred: the OpenVPN `off` gate run for #385.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #392 (faster WireGuard recovery after a suspend; PRD v0.2 written, awaiting approval).

**Immediate priority**: get Doctor Hubert's answers to the PRD's 6 open questions, then write the PDR (1–2 hours)
**Context**: the fast rule (two stale-handshake failures with a default route) plus probing at once on resume; the current rule stays
**Reference docs**: docs/implementation/PRD-WIREGUARD-RESUME-2026-12-22.md, docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md (X3), src/vpn-tunnel-watch
**Ready state**: branch `docs/issue-392-wireguard-resume-prd` pushed; master installed after #391

**Expected scope**: PRD approved, PDR drafted and reviewed

## 📚 Key Reference Documents

- docs/implementation/PRD-WIREGUARD-RESUME-2026-12-22.md
- docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md
- docs/MACHINE-VALIDATION.md §14
