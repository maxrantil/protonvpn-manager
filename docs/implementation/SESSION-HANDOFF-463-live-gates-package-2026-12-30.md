# Session Handoff: #463 - the live scripts run with the package

**Date**: 2026-12-30
**Issue**: #463
**Branch**: test/live-gates-package
**PR**: from this branch

## Completed Work

- `tests/live/dead-peer-gate.sh` and `wireguard-gate.sh` use the package's
  programs (`/usr/lib/protonvpn-manager`), or those of `install.sh` when there
  is no package.
- `dead-peer-gate.sh on` reads `vpn status` while the tunnel is dead and for 150 s
  of reconnecting. It fails when a report says CONNECTED, "attempt 0" or nothing
  about the fault. With OpenVPN one attempt has to be shown for 60 s.

## Current Project State

**Tests**: the judging of a report has unit tests; the scripts themselves run by
hand only, and were not run yet with this change.

### Agent Validation Status

- [ ] None: only test scripts and their documentation changed

## Next Session Priorities

1. The live checks with Doctor Hubert, then v1.1.1.
2. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: the live checks, then v1.1.1
**Context**: installed is 1.1.0-1.2, without #459 and #460
**Reference docs**: SESSION_HANDOVER.md, docs/MACHINE-VALIDATION.md (§14),
docs/RELEASE_PROCESS.md
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the queue, with a handoff after each item
