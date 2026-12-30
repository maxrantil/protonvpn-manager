# Session Handoff: #455 - vpn status during a reconnect

**Date**: 2026-12-30
**Issue**: #455
**Branch**: fix/issue-455-status-during-reconnect
**PR**: draft, from this branch

## Completed Work

- **The attempt's number**: the watcher counts the attempt and writes its state
  before the attempt starts, so `vpn status` shows the one that is running.
  Before the watcher's first own attempt (another reconnect holds the lock) no
  number is shown.
- **The state stays**: an attempt takes up to minutes and the watcher writes
  nothing meanwhile. While it is recovering and its process runs, the state now
  counts for up to 600 s (`WATCH_ATTEMPT_MAX`), otherwise 45 s as before. The
  45 s had also hidden "traffic NOT protected" with the kill switch off.
- **The kill switch** is read each time (`vpn-kill-switch is-blocking`: both
  halves by their rules, never a password prompt). Turned off during an attempt, status says
  that traffic is NOT protected; unreadable, it says that it can't tell.
- **DNS advice**: none while the watcher reconnects and the kill switch blocks
  traffic. With `KILL_SWITCH_ALLOW_LAN_DNS=true`, or when it can't be read, only
  the `vpn cleanup` advice is left out; status names the DNS exception. The guard's state is still shown. `vpn doctor` uses the same code.

## Decisions

- With the kill switch off, or when it can't be read, the DNS advice stays.
- This departs from the dead-peer PDR's D6 ("stale after 45 s") only while an
  attempt runs.

## Current Project State

**Tests**: the new tests failed before the fix and pass with it. Nothing was
tried on a live connection. CI runs the whole suite.

### Agent Validation Status

- [x] security-validator: 3 (the kill switch turned off meanwhile, LAN DNS, one
  half on, a password prompt); all fixed.
  Second review 3.5 (the DNS exception not named, only the jump checked); fixed
  Third review 4, low findings only, left as they are: a rule someone adds by
  hand inside the kill switch's own chain isn't noticed; a VPN server on port 53
  is described as "DNS to your router"
- [x] code-quality-analyzer: 3.5 (the password prompt, a next try shown during
  an attempt); fixed, not scored again

## Next Session Priorities

1. This PR: every check green, then merge with Doctor Hubert's word.
2. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: merge the PR for #455 if it is still open
**Context**: v1.1.0 is released and installed; this fix is not in it
**Reference docs**: SESSION_HANDOVER.md
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the queue, with a handoff after each item
