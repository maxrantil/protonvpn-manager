# Session Handoff: #223, WireGuard PRD (draft v0.2)

**Date**: 2026-12-16 (previous: SESSION-HANDOFF-298-config-reader-2026-12-16.md)
**Issue**: #223 (and #301)
**PR**: opened this session (docs only)
**Branch**: `docs/prd-wireguard`

## ✅ Completed Work

- **`docs/implementation/PRD-WIREGUARD-2026-12-16.md`** v0.2, awaiting Doctor Hubert's approval.
  - Core decision: no `wg-quick`. The tool sets up `wgproton0` itself, with OpenVPN's routing model (main-table `0/1` and `128/1` routes and an endpoint `/32` via the gateway), so Tailscale's rule 5270 stays first. That was the root cause of #265.
  - A root-owned session record (`wg.state`) is the single source for the hooks, the kill switch, cleanup and status.
  - MVP: FR1-FR7 and FR9, a namespace lab (WireGuard works in `unshare -rn` here) and a live gate with a timed teardown. FR8 (country, latency, quarantine, speedtest, preference) waits for a later PRD.
- **Found**: `~/.config/vpn/locations/wg-SE-374.conf` has an invalid endpoint port (`518200`) and a commented-out `DNS` line. Doctor Hubert will need fresh configs for the live gate (Q1).

## 🎯 Current Project State

**Tests**: no code changed.
**Branch**: docs only; merge after green CI (the PRD stays a draft until approved).

### Agent Validation Status

- general-purpose-agent reviewed v0.1: the design is sound; approve with changes. All 10 findings were folded into v0.2 (see PRD §8 and Appendix A).

## 🚀 Next Session Priorities

1. Doctor Hubert: approve the PRD or request changes. Then write the PDR with the 6 core agents.
2. Meanwhile: the older backlog (#175-#192), picked by value.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue with the WireGuard work (#223): if PRD-WIREGUARD-2026-12-16 v0.2 is approved, write the PDR.
**Immediate priority**: the PDR (half a day), after approval.
**Context**: the design avoids wg-quick to keep Tailscale's DNS working (#265's root cause).
**Reference docs**: docs/implementation/PRD-WIREGUARD-2026-12-16.md (Appendix A is the change list)
**Ready state**: master is clean; no WireGuard code yet.
**Expected scope**: an approved PDR and the first GitHub issues.

## 📚 Key Reference Documents

- PRD-WIREGUARD-2026-12-16.md; issues #223, #301, #265
