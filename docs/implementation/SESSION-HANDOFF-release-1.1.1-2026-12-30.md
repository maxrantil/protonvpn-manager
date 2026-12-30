# Session Handoff: v1.1.1, notes and changelog

**Date**: 2026-12-30
**Issues in it**: #455, #457, #459, #460
**Branch**: chore/release-1.1.1
**PR**: from this branch; merge it after the live checks only

## Completed Work

- `docs/releases/v1.1.1.md` and the `1.1.1` heading in `CHANGELOG.md`. Its date
  has to be the day of the tag: change it if that is not 2026-12-30.

## Current Project State

**Tests**: no code changes here; `scripts/release-notes.sh 1.1.1` accepts the
notes. The live check of #455 and #457 with OpenVPN is still to do.

## Next Session Priorities

1. The live check with Doctor Hubert (`tests/live/dead-peer-gate.sh on`, OpenVPN).
2. Merge this PR, tag `v1.1.1`, check the release, then a PR with
   `packaging/aur` set to 1.1.1.
3. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: the live check, then v1.1.1
**Context**: a test build of master, 1.1.0-1.3, is in
`~/.cache/protonvpn-manager-build`
**Reference docs**: SESSION_HANDOVER.md, docs/MACHINE-VALIDATION.md (§14),
docs/RELEASE_PROCESS.md
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the live check and the release
