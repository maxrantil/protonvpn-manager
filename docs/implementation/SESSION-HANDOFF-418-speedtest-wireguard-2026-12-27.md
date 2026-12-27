# Session Handoff: #418 - The speedtest notices WireGuard

**Date**: 2026-12-27
**Issue**: #418 - A running WireGuard connection is not noticed, so every
profile is skipped
**Branch**: `fix/issue-418-speedtest-wireguard`

## ✅ Completed Work

- `vpn_running` in `src/vpn-speedtest` also sees `wgproton0`, as the
  connector does. A WireGuard connection is remembered, stopped before the
  first profile, and restored at the end and on a signal.
- WireGuard is not taken down when its profile is unknown, a symlink
  or outside the locations directory: the run is refused first.
- A connection (either kind) that stays up after the stop ends the run.
- When the kill switch was on and the run turned it off, it says so at the
  end, with the command to turn it on.
- The restore's children no longer inherit the speedtest's lock.
- Tests: `test_speedtest.sh` has 17 more checks. `test_accessible_output.sh`
  and `test_number_settings.sh` no longer see this machine's own WireGuard.

## 🎯 Current Project State

**Tests**: ✅ all 65 scripts pass here
**Live**: not run from a real WireGuard connection yet
(`docs/MACHINE-VALIDATION.md` §12)

### Agent Validation Status

- [x] code-quality-analyzer: 4; its test and wording findings are in
- [x] security-validator: 3.5, then 4 after the fixes in this PR

### Decisions

- The kill switch stays off after a run, as after `vpn disconnect`; turning
  it on again by itself would be a new feature.
- Left out: `vpn disconnect` with a `wgproton0` that has no session record
  says "not running", returns 0 and releases the kill switch, while the
  interface stays (the DNS guard goes too). Older: #422.

## 🚀 Next Session Priorities

1. #167: PKGBUILD for the AUR (PRD first if needed).
2. The live check of #418 (§12).
3. #422: disconnect without a session record; #420: two messages with
   brackets.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then start on #167 (PKGBUILD for
the AUR).

**Immediate priority**: #167, a PRD if the workflow asks for one
**Context**: #403 and #418 are done; the check by ear passed
**Reference docs**: #167, `install.sh`, `.github/workflows/`
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the PRD for Doctor Hubert to approve

## 📚 Key Reference Documents

- docs/MACHINE-VALIDATION.md §12
- docs/implementation/SESSION-HANDOFF-403-check-by-ear-2026-12-27.md
