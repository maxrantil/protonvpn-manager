# Session Handoff: Issue #167 - Artix is the supported system

**Date**: 2026-12-28
**Issue**: #167 (stays open)
**Branch**: docs/issue-167-artix-first
**PR**: draft, from this branch

## Completed Work

- Decided by Doctor Hubert: systemd isn't pushed, because Proton has an official
  app for Arch and none for Artix. Artix is the supported system. Arch with
  systemd may work and isn't tested.
- The README, the user guide and the `v1.1.0` release notes say so. No code is
  changed; the few checks for systemd in it stay.

## Current Project State

**Tests**: no code changed; CI runs them all

### Agent Validation Status

- [ ] documentation-knowledge-manager: not run, a few sentences of wording

## Next Session Priorities

1. The PR: every check green, then merge with Doctor Hubert's word.
2. The move (#167), MACHINE-VALIDATION §18, steps 5 to 8, with Doctor Hubert at
   the machine.
3. `v1.1.0` and the AUR, only when Doctor Hubert says so.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: merge the open PRs with Doctor Hubert's word, then steps
5 to 8 of the move (#167) with Doctor Hubert at the machine
**Context**: the package with #441's fix is installed on Doctor Hubert's machine
**Reference docs**: SESSION_HANDOVER.md, MACHINE-VALIDATION §18
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the queue, with a handoff after each item

## Key Reference Documents

- README, the first lines and "Prerequisites"
