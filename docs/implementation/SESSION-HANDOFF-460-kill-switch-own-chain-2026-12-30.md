# Session Handoff: #460 - rules in the kill switch's own chain

**Date**: 2026-12-30
**Issue**: #460
**Branch**: fix/kill-switch-own-chain
**PR**: from this branch

## Completed Work

- `vpn-kill-switch is-blocking` (for `vpn status` during a reconnect) knows the
  rules `enable` writes. Any other rule in the kill switch's chain that may let
  traffic out gives "can't tell" (2). One that only blocks, or comes after the
  final DROP, changes nothing.
- The VPN server and the tunnel are recognised by root's record
  (`kill_switch.server`), so a server on port 53 is not "DNS to your router".
  That answer (3) needs the current default gateway's address.
- `vpn kill-switch emergency` removes every jump, as `off` does.

## Decisions

- Without the record (enabled with `--force` and no session, or the record could
  not be written) the answer is "can't tell": nothing says whose the address is.
- The same after a move to another network with LAN DNS allowed, until the rules
  are refreshed.

## Current Project State

**Tests**: the new tests failed before the fix and pass with it, on the fake
firewall. Read-only on the live firewall (WireGuard, Tailscale, kill switch on):
"blocks", as before. `emergency` was not run live. CI runs the whole suite.

### Agent Validation Status

- [x] security-validator: security 4, code quality 4. Fixed since: "DNS to your
  router" took any address, and any tunnel device counted as the VPN's. Not
  scored again

## Next Session Priorities

1. The live checks with Doctor Hubert, then v1.1.1.
2. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: the live checks, then v1.1.1
**Context**: installed is 1.1.0-1.2, without #459 and #460
**Reference docs**: SESSION_HANDOVER.md, docs/RELEASE_PROCESS.md
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the queue, with a handoff after each item
