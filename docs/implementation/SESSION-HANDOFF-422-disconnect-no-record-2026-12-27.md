# Session Handoff: #422 - disconnect without a session record

**Date**: 2026-12-27
**Issue**: #422 - `wgproton0` without a session record stays up, but the kill
switch is released
**Branch**: `fix/issue-422-disconnect-no-record`

## ✅ Completed Work

- `vpn disconnect` takes a WireGuard `wgproton0` down without a session record
  too (`wg_stop_unrecorded`). The kill switch, guards and DNS are released only
  once the link is gone.
- An OpenVPN running beside the WireGuard is stopped before the release.
- When the link can't be removed, `vpn disconnect` and `vpn cleanup` return 1
  and name the next step. `vpn cleanup` used to stop without a word, or say
  "completed".
- A `wgproton0` that is not WireGuard is left alone, with the command to
  remove it, also when a stale WireGuard record is there.
- Not done, on purpose: keeping the record after a failed teardown. `vpn
  status` would then say "connected"; a second disconnect finishes without it.
- Tests: the shared framework hides this machine's own `wgproton0`, so the
  results don't depend on a running VPN. Progress-line checks accept a first
  tick that reads as 2 seconds (failed once in CI, on #424).

## 🎯 Current Project State

**Tests**: ✅ 65 scripts, 0 failed, with the VPN up
**Not run live**: tested with fakes only; the live VPN was not touched

### Agent Validation Status

- [x] code-quality-analyzer: 4, then 4.5
- [x] security-validator: 4, then 4.5
- [x] ux-accessibility-i18n-agent: 3.5, then 4.5

Left as is, low: after a failed teardown, the second disconnect can remove a
route to the server that existed before the VPN. After a crash that took the
link, a disconnect leaves the route to the server (an existing test requires
that it touches no route).

## 🚀 Next Session Priorities

1. #420: five messages with "(s)" or "(run again)" for screen readers.
2. #167: Doctor Hubert's answers on the PDR (#424), section 11.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then fix #420 (accessible wording
leftovers, all five messages).

**Immediate priority**: #420, failing tests first
**Context**: #422 is done; #167's PDR waits for Doctor Hubert
**Reference docs**: #420, `src/vpn-state`, `src/vpn-connector`
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects or
disconnects without asking

**Expected scope**: #420 merged, then a full handoff

## 📚 Key Reference Documents

- docs/implementation/PDR-AUR-PACKAGE-2026-12-27.md (#424)
