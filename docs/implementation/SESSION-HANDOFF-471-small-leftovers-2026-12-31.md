# Session Handoff: small leftovers (#471)

**Date**: 2026-12-31
**Issue**: #471
**Branch**: fix/small-leftovers

## Completed Work

- Control characters in a profile's file name or `remote` line are shown as
  `?`: `vpn list`, the connector's lists, the picker, connect messages and
  `vpn speedtest` (`shown_name` in `src/vpn-connector`).
  Backslashes too where `echo -e` prints the name. `log_message` and the path
  check's messages drop them as well.
- The picker cancels on `Q` too.
- `vpn doctor`: "1 .ovpn profile", "2 OpenVPN processes", no "(s)".
- `VPN_TAILSCALE_TAKEOVER_WAIT`: `08` is 8, anything but a number is 5.
- Found on the way: "Connecting to OpenVPN profile" went into the profile's
  name, so into the log and the notifications, and not on the screen.

## Current Project State

**Tests**: new checks for all of it but the speedtest's names and the doctor's
"processes"; every new check failed without its change. No live connect was
made.

### Agent Validation Status

- [x] code-quality-analyzer: code quality 4, security 3 for the first version.
  Its three findings (a written-out `\x1b`, the path check, the log) are fixed,
  each with a test; not scored again.

### Left as they are

- `resolvconf: signature mismatch` when the package is removed: openresolv's
  own message, harmless.
- #191 D7, Proton's label wording: needs a look at the Proton account page.

## Next Session Priorities

1. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: the AUR upload (#167), only if the AUR takes new
accounts again; otherwise ask Doctor Hubert what comes next
**Context**: #469 and #471 are in `master` after v1.1.1, not in a release
**Reference docs**: SESSION_HANDOVER.md
**Ready state**: clean master; no live connects without asking

**Expected scope**: the queue, with a handoff after each item
