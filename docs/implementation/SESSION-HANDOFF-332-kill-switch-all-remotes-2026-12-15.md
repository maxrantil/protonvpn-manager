# Session Handoff: #332, the kill switch allows every profile remote

**Date**: 2026-12-15 (previous: SESSION-HANDOFF-330-session-dir-group-2026-12-15.md, PR #331 merged)
**Issue**: #332
**PR**: opened this session
**Branch**: `fix/issue-332-kill-switch-all-remotes`

## ✅ Completed Work

- **Root cause of the 3-minute auto-reconnect in live §9** (from the kept `openvpn.log.1`):
  - `write UDPv4: Operation not permitted` to .184, then .182, each followed by a 20 s server-poll timeout;
  - the kill switch allowed only .180, but the profile lists 5 IPs with `remote-random`.
- **Fix** (`src/vpn-kill-switch`):
  - `profile_allow_all` allows the session's server first, then every other IPv4 remote of the trusted session profile;
  - each address is limited to its protocol and ports, with at most 16 addresses (`MAX_REMOTE_IPS`);
  - the profile is read once (`session_profile_text`);
  - hostname, IPv6 and commented-out remotes are skipped;
  - unchanged: `enable <ip>`, and the refusal of a log IP the profile does not list.
- **Tests**: `test_hardening.sh` 85/85, 3 new: all remotes in order, the 16 cap, and hostname/IPv6/comment skipping.

## 🎯 Current Project State

**Tests**: ✅ focused suites (`test_kill_switch` 12, `test_leak_protection` 50); full suite and safety contract run before the push.
**Branch**: the PR is open; merge after green CI.

### Agent Validation Status

- security-validator: 4/5, no critical or high findings. Allowing the profile's own remotes on their ports is an acceptable surface; the user could already allow any IP with `enable <ip>`.
- Its main finding was the per-IP re-read of the profile (a disconnect meanwhile could drop part of the list). Fixed by reading the profile once.
- Its edge-case tests were added. The rest are info items: `<connection>` blocks are not parsed, which fails closed, and `is_ipv4` could reject leading zeros as hardening.

## 🚀 Next Session Priorities

1. Doctor Hubert: `./install.sh`, then `vpn kill-switch on`. It should print one "Allowing VPN server" line per address.
2. Repeat §9 part 2. Expect a reconnect within seconds, no leak, and the kill switch still enabled. Then part 3 after the 30 s cooldown.
3. #327 (a flaky latency test).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then finish §9 with Doctor Hubert after #328, #330 and #332.
**Immediate priority**: reinstall, re-enable the kill switch, repeat §9 parts 2 and 3 (30 min).
**Context**: §11 and §12 passed live on 2026-12-15. §9 part 2 found #328 (the kill switch turned off), #330 (session files owned by root) and #332 (only one server allowed).
**Reference docs**: docs/MACHINE-VALIDATION.md §9
**Ready state**: master contains all three fixes once #332's PR is merged.
**Expected scope**: §9 recorded; then #327.

## 📚 Key Reference Documents

- docs/MACHINE-VALIDATION.md §9; issues #328, #330, #332
