# Session Handoff: #223, WireGuard PDR (draft v0.3); PRD approved

**Date**: 2026-12-16 (previous: SESSION-HANDOFF-327-latency-dead-server-2026-12-16.md)
**Issue**: #223 (and #301)
**PR**: opened this session (docs only)
**Branch**: `docs/pdr-wireguard`

## ✅ Completed Work

- PRD-WIREGUARD-2026-12-16 v0.2 is marked approved (Doctor Hubert, 2026-12-16).
- **PDR-WIREGUARD-2026-12-16 v0.3**, awaiting approval. The core design:
  - a root-owned session record `vpn.state` for both protocols;
  - `src/vpn-wireguard` (an allowlist parser, then setup, rollback and teardown);
  - the setup order keeps the kill switch on throughout;
  - the key lives on disk only for one `wg setconf`;
  - seven PRs, with the live gate before release.
- **Core review**:
  - architecture: approve with changes, all folded in;
  - security: 3/5 on v0.1, 4/5 on v0.2, and its four new items are folded into v0.3;
  - tests: the lab was checked as feasible in `unshare -rmn`, and the recipe, skip policy and negative tests are folded in.

  Performance, code quality and documentation review each PR at implementation.
- **Backlog decisions applied**:
  - closed: #176, #177, #185, #190;
  - #174, #186, #191, #167 marked as needing a PRD;
  - #172 closed after measuring (`vpn status` 0.5 s; one `pgrep` of 71 processes).

## 🎯 Current Project State

**Tests**: no code changed.
**Branch**: docs only; merge after every check is green.

### Agent Validation Status

- See PDR §9.

## 🚀 Next Session Priorities

1. Doctor Hubert: approve PDR v0.3. Then create the 7 issues (PDR §7) and start PR 1 (the library, parser and record).
2. Backlog: #169 (coverage), #179 (one error style), #183 and #189 (test structure), #187 (function headers).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then start WireGuard PR 1 (PDR-WIREGUARD-2026-12-16 §7) once the PDR is approved.
**Immediate priority**: the issues for PDR §7, then PR 1: `src/vpn-wireguard` (`wg_profile_parse`), `vpn.state` for OpenVPN connects, install and trusted paths (1 day).
**Context**: the PRD is approved; PDR v0.3 passed the core review (security 4/5).
**Reference docs**: docs/implementation/PDR-WIREGUARD-2026-12-16.md
**Ready state**: master is clean.
**Expected scope**: PR 1 merged.

## 📚 Key Reference Documents

- PRD/PDR-WIREGUARD-2026-12-16.md
