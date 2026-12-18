# Session Handoff: #361, WireGuard PR 7 (release)

**Date**: 2026-12-18 (previous: SESSION-HANDOFF-360-wireguard-health-2026-12-18.md)
**Issue**: #361 (PR 7 of #223)
**Branch**: `feat/issue-361-wireguard-release`

## ✅ Completed Work

- **Released to users**: `refuse_wireguard` is gone. `vpn custom <path>.conf` connects WireGuard. Listing, country selection and ranking stay OpenVPN only (PRD FR8).
- **Hook 50** reconnects a WireGuard session (the stand-aside from #360 is removed).
- **Root reads profiles as the user**: as root (sudo, the hooks), the parser reads the profile through runuser/setpriv as the real user. With no user known, root accepts only root-owned profiles.
- **The parse comes before the one-VPN check**: a bad profile is explained even while a VPN runs. Control characters are stripped from the logged path.
- **`tests/live/wireguard-gate.sh`** (run by hand, listed as by_hand in the safety contract):
  - a root watchdog is armed before connecting, with a per-run flag and only the root-owned `/usr/local/bin/vpn-manager`;
  - DNS is checked first, with teardown at once on failure;
  - it checks status, traffic through wgproton0, the handshake, no added policy rules, IPv6 blocked and doctor;
  - after teardown it checks the link, record and routes are gone and DNS (Tailscale's too) is back;
  - `~/vpn-wg-keep` is read once and deleted.
- **Docs**: README (WireGuard section, commands, troubleshooting), CHANGELOG, MACHINE-VALIDATION §13.

## 🎯 Current Project State

**Tests**: ✅ full suite 145/145; safety contract 98/98; test_wireguard 58, test_wireguard_connect 39, fence 21.

### Agent Validation Status

- security-validator: 3.5 at first. Fixed: root reads as the user (findings 1 and 2), the hash comment, the gate's root binary check, the per-run flag, and the kill switch note. Re-score in the PR comments.

## Live gate (2026-12-18)

Passed with Doctor Hubert (wg-SE-174), after two fixes to the gate script: a DISCONNECTED status read as connected, and an IPv6 route check that should test the IPv6 guard and a real ping. Status and the kill switch with a kept session worked. Not yet run: suspend/resume (§11 for WireGuard) and an expired key.

Outside the repo: Doctor Hubert's statusbar script (~/.local/bin/statusbar/sb-internet2) now shows WireGuard and takes the country from last_profile.

## 🚀 Next Session Priorities

1. **Live gate with Doctor Hubert** (PDR §6), before the PR is marked ready:
   - `./install.sh` on this branch;
   - `tests/live/wireguard-gate.sh ~/.config/vpn/locations/<fresh>.conf`;
   - then §13 by hand.
2. If the gate fails: fix on this branch and run it again.
3. Later, a PRD each: WireGuard country selection and ranking, transfer counters in status (FR5 "counters" not shown yet).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then run the WireGuard live gate with Doctor Hubert on feat/issue-361-wireguard-release (PR 7, #361).
**Immediate priority**: ./install.sh, then tests/live/wireguard-gate.sh with a fresh Proton WireGuard config, then MACHINE-VALIDATION §13.
**Context**: WireGuard PRs 1-6 are merged; PR 7 releases it and is open, waiting on the live gate.
**Reference docs**: docs/implementation/PDR-WIREGUARD-2026-12-16.md §6; docs/MACHINE-VALIDATION.md §13
**Ready state**: branch pushed, CI green, PR open.
**Expected scope**: the gate passes, then the PR is merged; or a fix and a rerun.

## 📚 Key Reference Documents

- PDR-WIREGUARD-2026-12-16.md, PRD-WIREGUARD-2026-12-16.md, tests/live/wireguard-gate.sh
