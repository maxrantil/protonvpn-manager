# Session Handoff: v1.1.2, notes and changelog

**Date**: 2026-12-31
**Issues in it**: #469, #471
**Branch**: chore/release-1.1.2
**PR**: #473, from this branch; the live check passed

## Completed Work

- `docs/releases/v1.1.2.md` and the `1.1.2` heading in `CHANGELOG.md`. Its date
  has to be the day of the tag: change it if that is not 2026-12-31.
- A test build of `master` (`8da387f`), 1.1.1-1.1, in
  `~/.cache/protonvpn-manager-build` on Doctor Hubert's machine. pacman takes
  1.1.2 as newer.

## Current Project State

**Tests**: no code changes here; `scripts/release-notes.sh 1.1.2` accepts the
notes.

**Live check**: passed on 2026-12-31 with the test build. Doctor Hubert
connected to se-45 with OpenVPN and turned the kill switch on. "Connecting to
OpenVPN profile" was on the screen, `connection_established` had only the
profile's name, and the status was CONNECTED.

**Not run live**: `vpn secure` (#469), and names with control characters
(#471). The tests cover both.

## Next Session Priorities

1. Merge this PR, tag `v1.1.2` (Doctor Hubert approved it), check the release,
   then a PR with `packaging/aur` set to 1.1.2.
2. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: tag v1.1.2 if it isn't yet, then `packaging/aur`
**Context**: the live check passed; publishing v1.1.2 is approved
**Reference docs**: SESSION_HANDOVER.md, docs/RELEASE_PROCESS.md
**Ready state**: no live connects and no other tag without asking

**Expected scope**: the release and the package files
