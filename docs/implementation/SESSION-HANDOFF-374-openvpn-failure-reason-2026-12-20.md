# Session Handoff: #374, record OpenVPN's error when a connect attempt fails

**Date**: 2026-12-20 (previous: SESSION-HANDOFF-370-root-ownership-writes-2026-12-20.md)
**Issue**: #374 fix(connector): record OpenVPN's error when a connect attempt fails
**PR**: #375 fix(connector): record OpenVPN's error when a connect attempt fails
**Branch**: `fix/issue-374-openvpn-error-log`
**Installed**: not yet (the installed copy is still the #371 code).

## ✅ Completed Work

- Doctor Hubert chose #374 before #373.
- **#373 decision** (recorded on the issue): on a detected dead peer, always auto-reconnect, whether or not the kill switch is on. While retries fail and the kill switch is off, take the tunnel routes down so traffic falls back to the uplink. Detection and the `vpn status` display are still open.
- **`openvpn_failure_reason`** (`src/vpn-connector`):
  - Reads the last 200 lines of this attempt's `openvpn.log`, never through a symlink.
  - Keeps error lines (error, unreachable, refused, timeout, fail, cannot, fatal, exiting, restarting, resolve).
  - Drops lines that mention username, password, auth-token, credential or secret.
  - Strips timestamps and non-printable bytes (`LC_ALL=C`), cuts lines at 200 characters, and keeps the last 3 distinct lines, newest last.
- **`openvpn_reason_headline`**: the newest line that is not a restart or exit notice (otherwise the newest line).
- **`connect_openvpn_profile`**: on a timed-out attempt, `vpn_connect.log` gets `Connection attempt N failed for OpenVPN <profile>: <headline>` and one `OpenVPN: <line>` per reason line. The screen shows `Reason: <headline>`.
- **Tests**: `test_hardening.sh` `test_failed_attempt_keeps_openvpn_reason`, with 7 checks:
  - extraction and deduplication;
  - no credentials;
  - the headline, and a host name containing "user" is kept;
  - no reason and no abort under `set -euo pipefail`;
  - a symlinked or missing log;
  - the lines in `vpn_connect.log`;
  - the on-screen reason.

## 🎯 Current Project State

**Tests**: ✅ test_hardening 106/106; full suite 145/145. The exit-code tests that make real connections were skipped.
**Branch**: ✅ clean and pushed. ShellCheck 0.12 (`-S warning`) and shfmt are clean.
**CI/CD**: 🔄 re-check after the last push.

### Agent Validation Status

- security-validator: 4.5, no blocking findings.
  - Applied: the locale-independent `tr`.
  - Accepted: server IPs and host names in the user's own log. A server-pushed `AUTH_FAILED,<text>` without the filtered words could still be logged; the user can already read the 640 `openvpn.log`.
- code-quality-analyzer: 4.0.
  - Fixed: the bare `user` and `pass` filter dropped useful lines (a RESOLVE error for a host name containing "user"), and the screen showed the generic "process restarting" line.
  - Added: tests for a log with no error line under errexit, and for RESOLVE and restart lines. The symlink test no longer points at the credentials file.

## 🚀 Next Session Priorities

1. After install: on the next failed connect, check that `vpn_connect.log` shows OpenVPN's reason.
2. When the kill switch is next turned on, check that `~/.local/state/vpn/kill_switch.state` is owned by `m`, mode 600, interface `tun0` (carried over from #370).
3. #373: dead-peer detection and recovery under the decision above. A PRD first, since it changes reconnect behaviour.
4. #372, then a PRD for one of #174, #186, #191, #167.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue from #374 (OpenVPN's failure reason is now kept in vpn_connect.log; PR #375).
**Immediate priority**: #373, the dead OpenVPN peer that blackholes traffic. Write the PRD first. Doctor Hubert decided: always reconnect, even with the kill switch off, and while retries fail with the kill switch off, take the routes down.
**Context**: on 2026-12-20 a weak hotspot killed the peer, and nothing recovered because auto-reconnect only runs with the kill switch on.
**Reference docs**: docs/implementation/SESSION-HANDOFF-374-openvpn-failure-reason-2026-12-20.md, issue #373 and its decision comment.
**Ready state**: master with #375 merged, if Doctor Hubert merged it; check that the installed copy matches master.
**Expected scope**: a PRD for #373 for approval, then a PDR.

## 📚 Key Reference Documents

- Issues #373, #374, PR #375
- docs/implementation/SESSION-HANDOFF-370-root-ownership-writes-2026-12-20.md
