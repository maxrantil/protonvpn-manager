# Session Handoff: PRD and PDR for dead-peer recovery on WireGuard

**Date**: 2026-12-21 (previous: SESSION-HANDOFF-385-watch-grace-2026-12-21.md)
**Issue**: #387 (PR 1 of 2), opened from the approved PDR
**PR**: the docs PR from `docs/wireguard-dead-peer-prd`
**Branch**: `docs/wireguard-dead-peer-prd`

## ✅ Completed Work

- **#385 / PR #386 merged** on its unit tests, as Doctor Hubert decided. Its live `off` run is deferred to the next OpenVPN session. **#373 closed** with a summary.
- Doctor Hubert now mostly uses WireGuard (faster) and asked for dead-peer recovery on it.
- **PRD** `docs/implementation/PRD-WIREGUARD-DEAD-PEER-2026-12-21.md`, v0.2, approved 2026-12-21 with the recommended answers:
  - dead = the OpenVPN rule plus a handshake older than 150 s;
  - the 150 s threshold fixed;
  - one `DEAD_PEER_RECOVERY` setting for both protocols;
  - a server that stays dead is retried with the backoff, with no server switch.
  - The general-purpose agent scored v0.1 3.5. Its main correction: the server doesn't answer keepalives, so received packets are no idle health signal on WireGuard.
- **PDR** `docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md`, v0.2, approved 2026-12-21. Core review of v0.1: architecture 3, security 4, tests 3.5, code quality 3.5, docs 3.5; all folded in.
  - **X3 corrects the PRD:** `41-vpn-server-route` exits at `pre_gate /var/run/openvpn.pid` (line 73), so it never runs for WireGuard. There is no endpoint route restore and no grace; a WireGuard reconnect starts at once. A 41 fix for WireGuard is a possible follow-up.
  - **D1–D3:** `W_PROTO`, the id `<started>:wg`, a builtins-only fast path, the per-pass idle delta (`TW_WG_IDLE_TX=2`), and an inline `tw_handshake_age` (no `vpn-wireguard` in the watcher).
  - **D4:** the start for WireGuard only in PR 2, with the live gate.
  - **D7:** the gate's WireGuard and `idle` modes, reading the endpoint from the record, never from the profile.
- **Issue #387** is open for PR 1: the watcher follows WireGuard sessions, dormant until PR 2.

## 🎯 Current Project State

**Tests**: no code changed (docs only).
**Branch**: ✅ pushed.
**CI/CD**: 🔄 see the docs PR.
**Installed**: master before #386 (the branch from #384). Doctor Hubert is on WireGuard; the watcher doesn't run for it yet.

### Agent Validation Status

See PDR §10 for each agent's score and what was folded in.

## 🚀 Next Session Priorities

1. #387, PR 1, test-first. **Isolation first:** the machine runs WireGuard, so no test may touch the real `wgproton0`, the session record or `wg`.
2. PR 2: the WireGuard start, the gate's WireGuard and `idle` modes, and the live runs with Doctor Hubert (`off`, `on`, `idle`), then the docs.
3. On the next OpenVPN session: the deferred `off` gate run for #385.
4. Optional follow-ups: 41 for WireGuard; `test_process_detection` independent of a live VPN.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue from the WireGuard dead-peer PRD and PDR (both approved 2026-12-21; docs PR merged if Doctor Hubert merged it).
**Immediate priority**: #387, PR 1 of 2: the dead-peer watcher follows WireGuard sessions (PDR D1-D3, D5, D6), dormant until PR 2, test-first. About 1 day.
**Context**: OpenVPN dead-peer recovery is done (#373). WireGuard detection is the OpenVPN rule plus a handshake older than 150 s, with no 41 grace (X3).
**Reference docs**: docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md, docs/implementation/SESSION-HANDOFF-wireguard-dead-peer-prd-pdr-2026-12-21.md.
**Ready state**: master with the docs PR merged. Doctor Hubert is on WireGuard: keep every test away from the real wgproton0, session record and wg.
**Expected scope**: #387 implemented test-first, with agent validation and a draft PR, CI green.

## 📚 Key Reference Documents

- docs/implementation/PRD-WIREGUARD-DEAD-PEER-2026-12-21.md
- docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md
- docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md
- Issues #373, #385, #387
