# Session Handoff: v1.1.2, notes and changelog

**Date**: 2026-12-31
**Issues in it**: #469, #471
**Branch**: chore/release-1.1.2
**PR**: from this branch; merge it after the live check only

## Completed Work

- `docs/releases/v1.1.2.md` and the `1.1.2` heading in `CHANGELOG.md`. Its date
  has to be the day of the tag: change it if that is not 2026-12-31.
- A test build of `master` (`8da387f`), 1.1.1-1.1, in
  `~/.cache/protonvpn-manager-build` on Doctor Hubert's machine. pacman takes
  1.1.2 as newer.

## Current Project State

**Tests**: no code changes here; `scripts/release-notes.sh 1.1.2` accepts the
notes. #469 and #471 are not tried with a real connection yet.

## Next Session Priorities

1. Doctor Hubert installs the test build and connects once with OpenVPN.
2. With their word: merge this PR, tag `v1.1.2`, check the release, then a PR
   with `packaging/aur` set to 1.1.2.
3. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: the live check, then v1.1.2 with Doctor Hubert's word
**Context**: the release PR is open; the test build is 1.1.1-1.1
**Reference docs**: SESSION_HANDOVER.md, docs/RELEASE_PROCESS.md
**Ready state**: no live connects and no tag without asking

**Expected scope**: the live check and the release
