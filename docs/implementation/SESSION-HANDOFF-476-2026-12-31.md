# Session Handoff: Issue #476 - Secure Core is never chosen unasked

**Date**: 2026-12-31
**Issue**: #476
**PR**: not opened yet (ask Doctor Hubert before pushing)
**Branch**: `feat/issue-476-secure-core-selection`
**Design**: `PRD-SECURE-CORE-SELECTION-2026-12-31.md`, `PDR-SECURE-CORE-SELECTION-2026-12-31.md`, both approved

## Completed work

- `connect`, `best`, `fast` and the servers they try after a failure leave
  Secure Core out; with only Secure Core left they stop and say so.
- `vpn reconnect` stays on Secure Core after a Secure Core connection, checks
  that there is a server before it stops the VPN, and after a failure or Ctrl+C
  says whether traffic is protected.
- `vpn secure` tries the next Secure Core server when one doesn't answer.
- A connection that can't be saved leaves no older record, and says so.

## Found by the reviews and fixed

- Every `vpn-connector` command removed the connect lock file at exit, also one
  it didn't hold; `reconnect-check` made that reachable from `vpn reconnect`.
- A failed save ended the script (`set -e`) before the leak protection started.
  Older than this issue.
- `vpn-speedtest` left the profile it measured last as the last connection.
- A fake address in `test_latency_selection.sh` had disabled the hanging ping
  test.

## Current state

- **Tests**: all 76 scripts pass, and the five that need no VPN running pass in a
  namespace (`cda78b2`, the last code commit).
- **Speed**: `vpn best` 1950 ms, 2009 ms before (lab, 7 runs each, interleaved).
- **Live check**: passed. `best` took a regular server (80.6 ms) although a
  Secure Core entry measured faster (62.2 ms); `secure` took that one, and
  `reconnect` stayed on Secure Core.

### Agent validation

- security-validator: 3/5, two important findings, fixed
- code-quality-analyzer: 3/5, one important finding (the lock), fixed
- test-automation-qa: 3/5, two important findings, fixed
- ux-accessibility-i18n-agent: 4/5, one important finding, fixed
- documentation-knowledge-manager: 3.5/5, one important finding, fixed
- The scores are from before the fixes; the agents did not run again.

### Left as it is

- `vpn connect --kill-switch` (OpenVPN): if the kill switch can't be enabled, the
  script ends before the dead-peer watcher starts. Older than this issue.
- Some Tailscale checks in `test_leak_protection.sh` fail now and then on a
  loaded machine, also on `master`.
- `best-vpn-profile best` (for scripts) still ranks Secure Core profiles.

## Next steps

1. Push and open the PR, after asking.
2. Merge after approval, with CI all green; close #476.

## Startup prompt

Read CLAUDE.md to understand our workflow, then finish Issue #476 (code and tests done).

**Immediate priority**: the PR
**Context**: Secure Core is no longer chosen by connect, best or fast
**Reference docs**: this file and the PDR
**Ready state**: `feat/issue-476-secure-core-selection`, committed locally
**Expected scope**: PR, merge after approval, close #476
