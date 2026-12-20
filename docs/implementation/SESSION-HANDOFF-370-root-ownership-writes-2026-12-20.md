# Session Handoff: #370, root profile ownership and root writes in the user's state directory

**Date**: 2026-12-20 (previous: SESSION-HANDOFF-223-wireguard-validated-2026-12-19.md)
**Issue**: #370 (the low security items from the WireGuard PR 7 review)
**PR**: #371 fix(security): root profile ownership and root writes in the user's state directory
**Branch**: `fix/issue-370-root-ownership-writes`
**Installed**: this branch, by Doctor Hubert at 09:06 on 2026-12-20.

## ✅ Completed Work

- Doctor Hubert chose the security follow-ups over a PRD for #174, #186, #191 or #167.
- **Profile ownership** (`src/vpn-validators`):
  - `validate_profile_path` and `filter_valid_profile_paths` accepted any owner as root.
  - Root for a user (sudo, the hooks) now accepts only that user's or root's profiles.
  - Root with no known user accepts only root's own, as WireGuard already did.
  - Helpers: `profile_owner_expected`, `profile_owner_allowed`.
- **Root writes** (`src/vpn-utils`, `src/vpn-connector`, `src/vpn-kill-switch`):
  - Root wrote `last_profile`, `last_profile.sha256`, the kill switch state and the Tailscale record by name in the user-owned `~/.local/state/vpn`.
  - The user could swap the temp file for a symlink after `mktemp`, and root would truncate and write the target.
  - These writes now go through `write_user_file`: a 600 temp file renamed over the target, run as the user via `as_real_user` / `run_as_user` (runuser, or setpriv).
  - The profile is hashed as the user. The Tailscale record is removed as the user.
  - The Tailscale record was 644; it is now 600. If the record cannot be written, Tailscale DNS stays on.
  - The kill switch now warns when its state cannot be saved.
  - `_wg_as_user` in `src/vpn-wireguard` was replaced by the shared `run_as_user`.
- **Tests**:
  - `test_hardening.sh` `test_root_profile_ownership`: an 8-case matrix through both validators.
  - `test_leak_protection.sh`: root writers via `unshare -r`, `test_write_user_file`, `test_as_real_user_cases`.
- **Follow-up filed**: #372, root appends to the user's log files by name. The security review also flagged a `chmod` on the log files that follows a swapped symlink.

## 🎯 Current Project State

**Tests**: ✅ full suite 165/165. Unit files: test_hardening 99/99, test_leak_protection 55/55, test_kill_switch_cleanup 30/30, test_wireguard 58/58, test_wireguard_setup 29/29, test_wireguard_connect 39/39, test_hook_helpers 97/97; test_auto_reconnect and test_profile_cache pass.
**Branch**: ✅ clean and pushed. The unrelated `locations/README.md` deletion in the working tree is not committed and waits for Doctor Hubert's decision.
**CI/CD**: ✅ green on the first push; re-check after the last push.

### Agent Validation Status

- security-validator: 4.0. Both goals are closed.
  - Fixed: the record removal now runs as the user; the kill switch warns when its state write fails.
  - Moved to #372: the log files.
  - Accepted: a root-owned profile the user cannot read gets no reconnect state. Both callers ignore the return value, so the connection still works.
  - Not done: `restore_tailscale_dns` reads the record as root (low impact).
- code-quality-analyzer: 4.3.
  - Fixed: the duplicated run-as-user helper, the record comment, and a test for root without a known user.
  - Not done: absolute paths inside `write_user_file`. sudo's secure_path and the hooks' PATH already cover this.

## 🔬 Live check (2026-12-20)

- **Connect** (sudo path): `last_profile`, `last_profile.sha256` and `tailscale-dns-paused` were rewritten through the new code. Owner `m`, mode 600, hash matches, no temp files left.
- **Suspend/resume**:
  - The 41 hook restored the server route at 10:47:21.
  - The VPN survived the resume, so nothing was rewritten.
  - The hooks' root path, which doesn't go through sudo, has not run live yet.
- **Kill switch**: off since 2026-12-19 17:31 UTC, before this branch was installed. The stale `kill_switch.state` said enabled; a cleanup later removed it. Its write path through `write_user_file` has not run live.
- **Outage from 11:00 to 12:17**: caused by the network, not by this change.
  - The kernel log shows `tun0` PKT ID RX errors from 10:52 and the peer deleted at 11:00:35 (keepalive).
  - The phone hotspot then deauthenticated the laptop at 11:05, missed about 100 beacons at 11:07, and dropped out at 11:48.
  - The first connect after the hotspot came back at 12:17 succeeded in 6 s.
  - Neither the profile check nor the DNS guard could have blocked a connect (the profiles connect by IP; the kill switch was off).
- Doctor Hubert decided to merge on this evidence.
- Follow-ups filed:
  - #373: a dead peer leaves the tunnel routes and blackholes traffic.
  - #374: record OpenVPN's error when a connect attempt fails.

## 🚀 Next Session Priorities

1. When the kill switch is next turned on (`vpn kill-switch on`), check that `~/.local/state/vpn/kill_switch.state` is owned by `m`, mode 600, interface `tun0`.
2. #373 (needs a design decision from Doctor Hubert), #374, #372.
3. A PRD for one of #174, #186, #191, #167.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then pick the next item with Doctor Hubert (#370 is merged via PR #371).
**Immediate priority**: #374 (OpenVPN's error kept on a failed connect, small), or #373 (a dead peer blackholes traffic; ask Doctor Hubert how to recover first).
**Context**: on 2026-12-20 a weak phone hotspot killed the tunnel and nothing recovered, because the kill switch, and with it auto-reconnect, has been off since 2026-12-19.
**Reference docs**: docs/implementation/SESSION-HANDOFF-370-root-ownership-writes-2026-12-20.md
**Ready state**: master with #371 merged; installed copy is the #371 branch (same code).
**Expected scope**: one issue, through PR and merge.

## 📚 Key Reference Documents

- Issue #370, PR #371, follow-ups #372, #373, #374
- docs/MACHINE-VALIDATION.md (suspend/resume section)
