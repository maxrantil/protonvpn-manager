# Session Handoff: tests no longer see a live OpenVPN tunnel (#466)

**Date**: 2026-12-31
**Issue**: #466
**Branch**: fix/issue-466-tests-see-live-tun

## Completed Work

- `setup_test_env`'s `ip` hides `tun0`, `tun1`... as it hid `wgproton0` (#422).
  The `ip` stub of `test_accessible_output.sh` does the same.
- Three tests make their own `tun0` in a network namespace and use the real
  `ip` there: `test_server_route_lab.sh`, `test_kill_switch_cleanup.sh` and
  `test_hardening.sh`.

## Current Project State

**Tests**: with OpenVPN up, `test_accessible_output.sh` went from 203/204 to
204/204; the new check in `test_suite_safety.sh` failed before the change
(now 100/100). Every other script passes. No change in `src/`.
**Not run**: the namespace check of `test_hardening.sh` needs real root and is
skipped without it. As a pretend root (`unshare -rn`) it fails the same way on
`master`.
**While a VPN is up**, five suites that run the real `vpn cleanup` skip
themselves; `unshare -cpn --fork --mount-proc` hides the VPN from them.

## Next Session Priorities

1. #167: the AUR upload, when the AUR takes new accounts again.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: the AUR upload (#167), only if the AUR takes new
accounts again; otherwise ask Doctor Hubert what comes next
**Context**: v1.1.1 is published; #466 changed tests only
**Reference docs**: SESSION_HANDOVER.md, docs/RELEASE_PROCESS.md
**Ready state**: clean master; no live connects without asking

**Expected scope**: the queue, with a handoff after each item
