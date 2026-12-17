# Session Handoff: #359, WireGuard PR 5 (kill switch, DNS guard, IPv6)

**Date**: 2026-12-18 (previous: SESSION-HANDOFF-358-wireguard-connector-2026-12-17.md)
**Issues**: #359 (PR 5 of #223), #301 (closed by this PR)
**PR**: opened this session
**Branch**: `feat/issue-359-wireguard-kill-switch`

## ✅ Completed Work

- **Kill switch** (`get_vpn_server_allow`): a trusted WireGuard record gives exactly `<endpoint> udp <port>`, and the interface comes from the record (PR 2): `wgproton0`.
- **DNS guard**: `-o wgproton0 -j RETURN` next to `tun+` (#301). Only this name is exempt, never another WireGuard link or a wildcard.
- **IPv6 guard**: unchanged and pinned first. IPv6 is REJECTed outside lo, the link-local and multicast ranges, `tun+`, tailscale0 and virbr+, so for WireGuard it is blocked everywhere (PRD FR4).
- **Connector** (the PR 4 refusal is lifted):
  - `WG_BEFORE_ROUTES` refreshes the kill switch when it is on, and requires its output to allow exactly this session's endpoint, or it rolls back;
  - `--kill-switch` enables it after success, and a failed enable warns in red and in the log.
- **Lab** (`test_wireguard_lab.sh` 17):
  - the real kill switch runs in the namespace, with the server moved to 185.159.156.200 (the record refuses documentation addresses);
  - with a leak route, traffic outside the tunnel goes through without the kill switch and is blocked with it, while tunnel traffic passes.
- **Tests**: `test_hardening` 98, `test_dns_guard` 68, `test_wireguard_connect` 28.

## 🎯 Current Project State

**Tests**: ✅ full suite 145/145; safety contract 98/98; lab 17/17.
**Branch**: the PR is open; merge after every check is green.

### Agent Validation Status

- security-validator: 4/5, no leak and nothing that fails open.
  - Fixed with tests: a silent `--kill-switch` failure, and a refresh that doesn't allow the endpoint; the stale DNS guard comment was corrected.
  - Documented, not changed:
    - after a rollback or disconnect with the kill switch on, the last endpoint stays allowed (UDP to a Proton server only; nothing routes into `wgproton0`), until the next connect re-enables with its own server;
    - DNS during the handshake wait is as for OpenVPN; `wg_setup` refuses DNS that doesn't route through `wgproton0`.

## 🚀 Next Session Priorities

1. PR 6 (#360): health, hooks, status, doctor (PDR D7, D8), including the stale endpoint route from #360's comments.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then start WireGuard PR 6 (#360): vpn_is_healthy for WireGuard (the handshake or a probe), 41/50 on the record (endpoint, the pending-setup rule, the grace on started), and status/doctor (PDR D7, D8).
**Immediate priority**: #360 (1 day).
**Context**: PRs 1-5 merged; WireGuard works with the kill switch but is still refused for users.
**Reference docs**: docs/implementation/PDR-WIREGUARD-2026-12-16.md; the comments on #360
**Ready state**: master is clean.
**Expected scope**: PR 6 merged.

## 📚 Key Reference Documents

- tests/integration/test_wireguard_lab.sh
