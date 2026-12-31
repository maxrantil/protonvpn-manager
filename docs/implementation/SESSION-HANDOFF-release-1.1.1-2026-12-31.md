# Session Handoff: v1.1.1 is published, `packaging/aur` set to 1.1.1

**Date**: 2026-12-31
**Issues**: #455, #457, #459, #460 are in the release; #167 stays open
**Branch**: chore/aur-1.1.1

## Completed Work

- The live check with OpenVPN on a dead server, run by Doctor Hubert: all
  checks passed (`tests/live/dead-peer-gate.sh on`).
- `v1.1.1` (`cbcb4b4`) tagged and published by the release workflow. The
  archive's checksum is right, and its content is the same as a local build
  from the tag.
- `packaging/aur` set to 1.1.1 with `scripts/update-pkgbuild.sh`. `makepkg`
  builds the package from the published archive.

## Current Project State

**Tests**: the whole suite passed in the release workflow. Here, with OpenVPN
up, `test_accessible_output.sh` fails one check because it sees the real
`tun0` (#466); with the network hidden it passes 204/204.
**Not run live**: `wireguard-gate.sh` since #464, and `vpn kill-switch
emergency` since #462.

## Next Session Priorities

1. #167: the AUR upload, when the AUR takes new accounts again.
2. #466: the test that sees a live OpenVPN tunnel.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: the AUR upload (#167), only if the AUR takes new
accounts again; otherwise #466
**Context**: v1.1.1 is published; nothing is on the AUR
**Reference docs**: SESSION_HANDOVER.md, docs/RELEASE_PROCESS.md
**Ready state**: clean master; no live connects without asking

**Expected scope**: the queue, with a handoff after each item
