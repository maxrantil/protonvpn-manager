# Session Handoff: v1.1.1, notes and changelog

**Date**: 2026-12-30
**Issues in it**: #455, #457, #459, #460
**Branch**: chore/release-1.1.1
**PR**: #465, merged after the live check passed

## Completed Work

- `docs/releases/v1.1.1.md` and the `1.1.1` heading in `CHANGELOG.md`. Its date,
  2026-12-31, is the day of the tag.
- The live check with OpenVPN on a dead server, run by Doctor Hubert with the
  test build 1.1.0-1.3 (`tests/live/dead-peer-gate.sh on`): all checks passed.
  `vpn status` was right in all 36 reports; the VPN reconnected by itself 36 s
  after the server answered again.

## Current Project State

**Tests**: no code changes here; `scripts/release-notes.sh 1.1.1` accepts the
notes. Not run live: `wireguard-gate.sh` since #464, and `vpn kill-switch
emergency` since #462.

## Next Session Priorities

1. Tag `v1.1.1`, check the release, then a PR with `packaging/aur` set to 1.1.1.
2. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: tag v1.1.1 if that is not done, then `packaging/aur`
**Context**: the test build 1.1.0-1.3 is installed on Doctor Hubert's machine
**Reference docs**: SESSION_HANDOVER.md, docs/MACHINE-VALIDATION.md (§14),
docs/RELEASE_PROCESS.md
**Ready state**: no live connects without asking

**Expected scope**: the release and the package files
