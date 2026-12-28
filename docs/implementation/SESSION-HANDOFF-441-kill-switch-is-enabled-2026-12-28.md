# Session Handoff: Issue #441 - scripts that check the kill switch

**Date**: 2026-12-28
**Issue**: #441
**Branch**: fix/issue-441-kill-switch-is-enabled
**PR**: draft, from this branch

## Completed Work

- `vpn kill-switch is-enabled`: exit code 0 is on, 1 is off, 2 is "can't tell",
  and nothing on stdout. An unknown `vpn kill-switch` command, a missing kill
  switch program and an invalid `VPN_INTERFACE` give 2 as well, not 1.
- `is_enabled` in `src/vpn-kill-switch` decides from one read of `OUTPUT` for
  IPv4 and one for IPv6. Before, any failed command counted as "off". Its other
  callers only ask "on or not", so nothing changes for them.
- `vpn setup --remove-old` says that your own scripts may still call the
  removed programs, and what to use instead. So do the README and
  MACHINE-VALIDATION §18.
- `test_process_detection.sh` no longer reads this machine's live WireGuard
  session. It failed on master too while WireGuard was connected.

Found during the move on Doctor Hubert's machine (#167): two personal scripts
called `/usr/local/bin/vpn-kill-switch`. They use the package's internal path
now, and can change to `vpn kill-switch is-enabled` once a package with this fix
is installed.

## Current Project State

**Tests**: ✅ every script passes. Some only one at a time: those that look for
OpenVPN processes find the fake ones of tests that run beside them

### Agent Validation Status

- [x] code-quality-analyzer: 4
- [x] security-validator: 4. Both scores are from before their findings were
  fixed; not scored again

Left as it was: from a terminal, sudo may ask for a password before
`is-enabled` answers.

## Next Session Priorities

1. The PR: every check green, then merge with Doctor Hubert's word.
2. The move, MACHINE-VALIDATION §18, steps 5 to 8, with Doctor Hubert at the
   machine. Build the package again first, so that it has this fix.
3. `v1.1.0` and the AUR, only when Doctor Hubert says so.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: merge the PR for #441 if it is still open, then steps 5
to 8 of the move (#167) with Doctor Hubert at the machine
**Context**: the package is installed on Doctor Hubert's machine, without #441
**Reference docs**: SESSION_HANDOVER.md, MACHINE-VALIDATION §18
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the queue, with a handoff after each item

## Key Reference Documents

- `tests/unit/test_vpn_setup.sh`, "The vpn forms"
- README, "Moving from install.sh to the package"
