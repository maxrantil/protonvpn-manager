# Session Handoff: v1.1.2 is published, `packaging/aur` set to 1.1.2

**Date**: 2026-12-31
**Issues**: #469 and #471 are in the release; #167 stays open
**Branch**: chore/aur-1.1.2

## Completed Work

- The live check with the test build, run by Doctor Hubert: an OpenVPN connect
  to se-45 with the kill switch on. The screen, the log and the status were
  right.
- `v1.1.2` (`798fc31`) tagged and published by the release workflow. The
  archive's checksum is right, and it is identical to a local build.
- `packaging/aur` set to 1.1.2 with `scripts/update-pkgbuild.sh`. `makepkg`
  builds the package from the published archive.

## Current Project State

**Tests**: the whole suite passed in the release workflow.
**Not run live**: `vpn secure` since #469, `wireguard-gate.sh` since #464, and
`vpn kill-switch emergency` since #462.

## Next Session Priorities

1. #167: the AUR upload, when the AUR takes new accounts again.
2. With Doctor Hubert: the live checks left in SESSION_HANDOVER.md (#418, #392,
   #385).

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: the AUR upload (#167), only if the AUR takes new
accounts again; otherwise ask Doctor Hubert what comes next
**Context**: v1.1.2 is published; nothing is on the AUR
**Reference docs**: SESSION_HANDOVER.md, docs/RELEASE_PROCESS.md
**Ready state**: clean master; no live connects without asking

**Expected scope**: the queue, with a handoff after each item
