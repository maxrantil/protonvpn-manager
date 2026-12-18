# Session Handoff: #360, WireGuard PR 6 (health, hooks, status, doctor)

**Date**: 2026-12-18 (previous: SESSION-HANDOFF-359-wireguard-kill-switch-2026-12-18.md)
**Issue**: #360 (PR 6 of #223)
**PR**: opened this session
**Branch**: `feat/issue-360-wireguard-health`

## ✅ Completed Work

- **`vpn-utils`**:
  - `wg_is_ours` and `wg_link_is_wireguard` moved here, so the root hooks (which load only `vpn-utils`) can recognise WireGuard; the link type comes from `ip -o link show dev wgproton0 type wireguard`;
  - `vpn_is_healthy` uses `vpn_is_ours`;
  - `tunnel_gateway_probe` pings the record's DNS when the tunnel route has no gateway;
  - `session_server_addresses`: the WireGuard endpoint, or the OpenVPN remotes, now also used by `vpn_restore_server_route`;
  - `session_setup_in_progress`: WireGuard pending and under 15 s; a start in the future is stale;
  - a lenient `session_record_load <dir> any` for cleanup only;
  - `vpn_dns_mismatch` reads `<interface>.protonvpn`.
- **Hook 41**: trusts a WireGuard session through its record, restores the endpoint after a resume, and leaves a setup in progress alone.
- **Hook 50**: stops on a setup in progress, and **stands aside for WireGuard until #361** (its cleanup would take the tunnel down).
- **`vpn status`** (both forms) and **`vpn doctor`**: the WireGuard session, its server and the last handshake. No handshake is reported with the likely causes, and WireGuard plus OpenVPN at once fails.
- **`vpn cleanup`**: after a crash that took the link, it removes the endpoint /32 only when the route has this tool's shape (through a current default gateway), and clears the leniently read record afterwards.
- **Found and fixed**: `vpn doctor --check=<one>` crashed at the summary (unbound array keys).
- **Tests**:
  - `test_session_record` 39: health, probe, addresses, the setup-in-progress rule with a future start, lenient load;
  - `test_wireguard_connect` 35: status, doctor, the stale route (ours versus another gateway);
  - 41: WireGuard restore and pending; 50: structural checks.

## 🎯 Current Project State

**Tests**: ✅ full suite 145/145; safety contract 98/98; WireGuard lab 17/17; OpenVPN lab 8/8.
**Branch**: the PR is open; merge after every check is green.

### Agent Validation Status

- security-validator: 4/5, no way for a non-root user to steer root.
- Fixed from its findings: the future pending start, the lenient record cleared after cleanup, a stale route removed only when it has this tool's shape, 50 standing aside for WireGuard, the link type filter, a trust comment on `session_server_addresses`.

## 🚀 Next Session Priorities

1. PR 7 (#361), the release:
   - lift `refuse_wireguard` for explicit profiles, and let hook 50 reconnect WireGuard;
   - README, CHANGELOG, MACHINE-VALIDATION §13, and `tests/live/wireguard-gate.sh` (the watchdog started first);
   - **then the live gate with Doctor Hubert** on that branch, with a fresh Proton config, before the PR is ready.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then build WireGuard PR 7 (#361): lift refuse_wireguard for explicit profiles, WireGuard auto-reconnect in hook 50, docs, MACHINE-VALIDATION §13 and the live gate script.
**Immediate priority**: #361, then the live gate with Doctor Hubert (the configs are in the repo's ignored locations/, mode 600).
**Context**: PRs 1-6 merged; everything works in the labs, nothing is reachable by users yet.
**Reference docs**: docs/implementation/PDR-WIREGUARD-2026-12-16.md §6 (live gate), §7
**Ready state**: master is clean.
**Expected scope**: PR 7 ready after the live gate passes.

## 📚 Key Reference Documents

- PDR-WIREGUARD-2026-12-16.md; tests/integration/test_wireguard_lab.sh
