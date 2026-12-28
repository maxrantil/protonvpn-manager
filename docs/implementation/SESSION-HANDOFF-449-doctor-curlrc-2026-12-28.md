# Session Handoff: Issue #449 - vpn doctor and ~/.curlrc

**Date**: 2026-12-28
**Issue**: #449
**Branch**: fix/issue-449-doctor-curlrc
**PR**: draft, from this branch

## Completed Work

- `vpn doctor` calls curl with `-q` in both places. Without it, curl run by
  root follows the user's `~/.curlrc`, which can name files to write. Even
  `curl --version` empties a file named there.
- `test_root_user_files.sh` fails when a curl call without `-q` is added to
  the sources, the hooks or the package's steps.
- `vpn speedtest` already used `-q`. The handoff for #446 and #447 says it
  doesn't; that is wrong.

## Current Project State

**Tests**: ✅ `test_vpn_doctor.sh` and `test_root_user_files.sh` pass; both
failed before the fix

### Agent Validation Status

- [x] security-validator: 4, from before its finding was fixed (the test missed
  some ways to write a curl call); not scored again

## Next Session Priorities

1. The PR: every check green, then merge with Doctor Hubert's word.
2. The move, MACHINE-VALIDATION §18, steps 6 and 7, with Doctor Hubert at the
   machine. Build the package again first, so that it has this fix.
3. `v1.1.0` and the AUR, only when Doctor Hubert says so.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: merge the PR for #449 if it is still open, then
steps 6 and 7 of the move (#167) with Doctor Hubert at the machine
**Context**: the package is installed on Doctor Hubert's machine, without
the fixes for #444, #446, #447 and #449
**Reference docs**: SESSION_HANDOVER.md, MACHINE-VALIDATION §18
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the queue, with a handoff after each item
