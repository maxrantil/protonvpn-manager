# Session Handoff: #392 PRD approved, PDR v0.2 written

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
**Branch**: PRD (approved), PDR v0.2 and this handoff; draft PR #393.

### Agent Validation Status

- [x] general-purpose-agent (PRD review): 3.5/5 on v0.1. All must-fix items applied in v0.2:
  - the uplink check applied to only the second failure (false positive while the uplink returns): now required at both;
  - the resume description: a busy tunnel is probed in the resume pass, an idle one waits 60 s, so F4 sets the last probe back explicitly;
  - timing: target now 60 s from the default route's return (best ~20 s, worst ~55 s); criterion 4 is "whichever rule fires first";
  - criterion 2 excludes a lost endpoint route (X3);
  - "default route not through the tunnel" is just "a default route exists" (the connector uses 0/1 and 128/1);
  - the backoff cost of a false alarm added to the risks;
  - nice-to-haves applied: implausible ages (before boot, future) are unknown; retry wording (5 s for 90 s); A2 and operstate as open questions.
- [x] PRD approved by Doctor Hubert 2026-12-22, all six answers as recommended.
- [x] PDR v0.1 reviewed by the 6 core agents: architecture 4.0, security 3.8, performance 3.5, test-automation-qa 3.5, code-quality 3.5, documentation 4.2. Every must-fix applied in v0.2 (PDR §10). Key changes:
  - X1 (deviation, needs approval): the uplink check is "the default route's gateway answers one ping", not "a default route exists" (NetworkManager keeps the old route while Wi-Fi re-associates);
  - the live gate's suspend runs in one root process (no sudo after the wake), the watchdog counts /proc/uptime, the RTC alarm is cleared on exit;
  - a pass counter for the age cache; explicit W_FAST_AT clears on the no-link and rc=2 paths; timings re-derived (17–34 s detection from the uplink working).

## 🚀 Next Session Priorities

1. Doctor Hubert: approve the PDR v0.2, including X1.
2. Then mark PR #393 ready and merge it when green (docs only), and implement #392 on a new branch with TDD in the order of PDR §6.
3. Deferred: the OpenVPN `off` gate run for #385.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #392 (faster WireGuard recovery after a suspend; PRD approved, PDR v0.2 awaiting approval incl. deviation X1).

**Immediate priority**: once the PDR is approved, merge docs PR #393, then implement #392 with TDD per PDR §6 (half a day)
**Context**: the fast rule (two stale-handshake failures with a default route) plus probing at once on resume; the current rule stays
**Reference docs**: docs/implementation/PDR-WIREGUARD-RESUME-2026-12-22.md, docs/implementation/PRD-WIREGUARD-RESUME-2026-12-22.md, docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md (X3), src/vpn-tunnel-watch
**Ready state**: branch `docs/issue-392-wireguard-resume-prd` pushed; master installed after #391

**Expected scope**: watcher fast rule and resume probe with unit tests, the gate's resume modes, draft PR; live runs by Doctor Hubert

## 📚 Key Reference Documents

- docs/implementation/PRD-WIREGUARD-RESUME-2026-12-22.md
- docs/implementation/PDR-WIREGUARD-RESUME-2026-12-22.md
- docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md
- docs/MACHINE-VALIDATION.md §14
