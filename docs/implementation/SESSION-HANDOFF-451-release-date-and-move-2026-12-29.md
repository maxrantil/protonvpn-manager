# Session Handoff: #451 and #167 - the move is done, v1.1.0 is next

**Date**: 2026-12-29
**Issues**: #451, #167 (stays open)
**Branch**: docs/issue-167-release-date-and-move
**PR**: draft, from this branch

## Completed Work

- `docs/MACHINE-VALIDATION.md` §18: steps 1 to 7 are ticked, with the results
  of 2026-12-28 and 2026-12-29. Step 8, going back to `install.sh`, was not run.
- `CHANGELOG.md`: the `1.1.0` heading has the date 2026-12-29. Change it again
  if the tag is made on another day.
- #451: after an attempt that failed with no network, the watcher's log
  promised a try in 60 s. It now says that the next try comes when the network
  is back, and at the latest after about how many seconds. `vpn status`, which
  showed the same 60 s with the kill switch off, now shows that latest time.
  The timing of the tries is unchanged. PDR-UPLINK-RETRY keeps the old words.
  No changelog entry: the message is not in a full release yet.

## Current Project State

**Tests**: `test_tunnel_watch.sh` passes; its four checks of the message and of
the time in `vpn status` failed before the fix. CI runs the whole suite.

### Agent Validation Status

- [x] code-quality-analyzer: 4, from before its findings were fixed (`vpn
  status`, "about", a missing test); not scored again

**Installed on Doctor Hubert's machine**: package `0.0.0-3` (`fb7e9c0`),
without #451. The VPN (WireGuard SE-174) and the kill switch are on.

## Next Session Priorities

1. This PR: every check green, then merge with Doctor Hubert's word.
2. The `v1.1.0` tag, only when Doctor Hubert says so.
3. The AUR upload, only when Doctor Hubert says so.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: merge the PR for #451 if it is still open, then
`v1.1.0` when Doctor Hubert says so
**Context**: the move to the package is done and passed on their machine
**Reference docs**: SESSION_HANDOVER.md, docs/releases/v1.1.0.md
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the queue, with a handoff after each item
