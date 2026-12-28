# Session Handoff: Issue #438 - vpn doctor from a folder the user can't read

**Date**: 2026-12-27
**Issue**: #438
**Branch**: fix/issue-438-doctor-unreadable-folder

## Completed Work

- `vpn doctor` runs all ten checks from any folder. `find` lists the profiles
  but fails when it can't return to the folder it started in, and that ended
  the doctor without a word.
- `tests/unit/test_vpn_doctor.sh` runs it from a folder with mode 000.
- The same fault, found in the review and fixed here too: `vpn list` exited
  with 1 after printing everything, `vpn profiles` did nothing without a word,
  `best-vpn-profile test` said no server was reachable, and the connector's
  direct scan (used when the profile cache can't be built) exited with 1.
  `tests/unit/test_unreadable_folder.sh` covers these.

Found during #167's virtual machine checks
(`SESSION-HANDOFF-167-vm-checks-2026-12-27.md`).

## Current Project State

**Tests**: ✅ all 73 scripts pass

### Agent Validation Status

- [x] code-quality-analyzer: 4, for the doctor's fix alone; the other commands it named
  are fixed since, not scored again

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.
