# Session Handoff: `vpn secure` takes only Secure Core profiles (#469)

**Date**: 2026-12-31
**Issue**: #469
**Branch**: fix/secure-core-detection

## Completed Work

- `is_secure_core` in `src/vpn-connector` is the one check for `vpn secure`,
  `list detailed` and the picker: entry country ch, is or se plus an exit
  country, or a name or comment that says so. Before, `vpn secure` also took
  `us-ca-11` (`ca` is the state) and names with `tor` in them.
- The detailed list shows `us-ca-11` as a US server; the picker marks
  `ch-se-01`. Both picker fixtures changed on purpose.

## Current Project State

**Tests**: four new checks in `test_country_selection.sh` failed before the
change (17/21, now 21/21). Not tried with a real connection.

## Next Session Priorities

1. The other small items in SESSION_HANDOVER.md.
2. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: the small items that are left
**Context**: #469 is in `master` after v1.1.1, not in a release
**Reference docs**: SESSION_HANDOVER.md
**Ready state**: no live connects without asking

**Expected scope**: the queue, with a handoff after each item
