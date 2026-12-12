# Session Handoff: #294 root cause confirmed, failing test written

**Date**: 2026-12-12 (previous: SESSION-HANDOFF-295-live-validation-2026-12-12.md)
**Issue**: #294 (after resume the VPN never recovers and plain internet does not return)
**PR**: none yet (branch is local, not pushed)
**Branch**: `feat/issue-294-resume-recovery`

## ✅ Completed Work

- **#296 / #295 checked**: PR #296 merged on 2026-12-12 at 11:41 UTC, and #295 closed at the same time. The branch starts from that master (`fdec169`).
- **Root cause confirmed in a lab** with no live network touched (`unshare -rn`, real OpenVPN 2.7.10 server and client, `persist-tun`):
  - A wifi bounce drops the server's `/32` host route. `ip route get <server>` then resolves to `dev tun0`.
  - After its ping-restart OpenVPN logs `Preserving previous TUN/TAP instance: tun0` and adds no routes. It never recovers.
  - Re-adding `<server>/32 via <gw>` recovers the tunnel at once, and also 15 s later, after the restart.
  - Write-up, with the lab script: `docs/implementation/ISSUE-294-RESUME-ROOT-CAUSE-2026-12-12.md`.
- **Machine facts found**:
  - OpenVPN runs with **DCO** (`ovpn-dco tun0`). The "Dead loop on virtual device tun0" message is the kernel's form of the same route loop.
  - `vpn_is_healthy` counts the wedged-but-UP tun0 as healthy for about 1 min after resume.
  - The leftover `149.50.216.193 via 172.20.10.1` route from the earlier session is still on the machine (#306).
- **TDD RED**: `tests/unit/test_server_route_restore.sh` has 7 cases for the new `vpn-utils` function `vpn_restore_server_route <iface>`, and all 7 fail because the function doesn't exist yet. The script is registered in `tests/unit_tests.sh`.
- **Commits**: `c0083b9` (test), `7b935f5` (RCA doc).

## 🎯 Current Project State

**Tests**: ⚠️ `test_server_route_restore.sh` fails 7/7 by design (RED). Nothing else changed.
**Branch**: ✅ Clean after this handoff commit. Not pushed: CI would go red on the RED test, so push together with the implementation or as a draft PR.
**CI/CD**: n/a (not pushed)
**Machine**: VPN disconnected, kill switch off. The installed code is #295's, which master now contains. No live suspend test was done.

### Agent Validation Status

- No agents were consulted this session. The scope was RCA plus RED tests, and no production code changed.
- Before the PDR: architecture-designer (hook placement, gating), security-validator (root `ip route` from profile content), test-automation-qa (test contract).

## 🚀 Next Session Priorities

1. **Doctor Hubert**: approve a live suspend check (optional). After resume, before reconnecting, run `ip route get <server>` and expect `dev tun0`. Then `sudo ip route replace <server>/32 via <gw> dev wlan0` should recover the tunnel within 60 s.
2. **PRD for #294** (fix option 1, decided 2026-11-17). Then the PDR, which needs these decisions:
   - which hook calls `vpn_restore_server_route`;
   - the gating: only when this tool's OpenVPN runs, regardless of AUTO_RECONNECT or the kill switch;
   - IPv6 remotes;
   - `vpn_is_healthy` and a wedged tun0;
   - how this overlaps with #306.
3. GREEN: implement the function and the hook wiring, add hook and integration tests, then open a draft PR.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #294 (root cause confirmed in a lab, failing tests on `feat/issue-294-resume-recovery`).
**Immediate priority**: the PRD for #294, which is fix option 1: re-add the VPN server's host route after the wifi reconnect. Then the PDR (½ day).
**Context**: the resume drops the server's `/32` route, and with `persist-tun` OpenVPN never re-adds it. Re-adding it recovers the tunnel even after the restart.
**Reference docs**: docs/implementation/ISSUE-294-RESUME-ROOT-CAUSE-2026-12-12.md, issue #294, docs/implementation/PRD-AUTO-RECONNECT-SECURITY-2025-11-23.md
**Ready state**: branch local and unpushed. `tests/unit/test_server_route_restore.sh` is RED (7/7) by design. VPN disconnected.
**Expected scope**: a PRD approved by Doctor Hubert, a PDR draft, and an optional live suspend check, only with Doctor Hubert's go-ahead.

## 📚 Key Reference Documents

- `docs/implementation/ISSUE-294-RESUME-ROOT-CAUSE-2026-12-12.md`
- `etc/NetworkManager/dispatcher.d/50-vpn-reconnect`, `etc/NetworkManager/dispatcher.d/40-vpn-dns-repair`
- Issues #294 and #306
