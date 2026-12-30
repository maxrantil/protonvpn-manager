# Session Handoff: #457 - no green CONNECTED on a dead tunnel

**Date**: 2026-12-30
**Issue**: #457
**Branch**: fix/issue-457-status-headline
**PR**: draft, from this branch

## Completed Work

- When the dead-peer watcher says that the tunnel passes no traffic
  (not passing, reconnecting, fallback), its line is the status line in `vpn
  status`, in place of "✓ CONNECTED". The details stay below it. Accessible mode
  does the same. Without such a state the output is as before.
- The report's last line is then `status_check`, not `connection_established`.

## Decisions

- "DISCONNECTED" stays above "RECONNECTING" when no VPN runs, and "NO TUNNEL"
  above it while OpenVPN is still connecting: both are true.
- After a successful reconnect the status can say "RECONNECTING" for up to 15 s
  more, until the watcher's next pass.

## Current Project State

**Tests**: the new tests failed before the fix and pass with it. The fault was
seen live (WireGuard, #455's check on 2026-12-30); the fix was not tried on a
dead tunnel. CI runs the whole suite.

### Agent Validation Status

- [x] code-quality-analyzer: 4.5, low findings only; fixed: the line no longer
  starts with "connected", accessible mode always has a "Status:" line, the
  README, and tests for "NO TUNNEL" and `set -e`

## Next Session Priorities

1. This PR: every check green, then merge with Doctor Hubert's word.
2. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: merge the PR for #457 if it is still open
**Context**: installed is 1.1.0-1.1, with #455 but without this fix
**Reference docs**: SESSION_HANDOVER.md
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the queue, with a handoff after each item
