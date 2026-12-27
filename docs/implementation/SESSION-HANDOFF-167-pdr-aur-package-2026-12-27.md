# Session Handoff: #167 - PDR for the AUR package

**Date**: 2026-12-27
**Issue**: #167 - Create PKGBUILD for AUR distribution
**Branch**: `docs/issue-167-pdr-aur-package`

## ✅ Completed Work

- `PDR-AUR-PACKAGE-2026-12-27.md` v0.3: five PRs, two layouts from one file
  list, `vpn setup`, a removal that pacman refuses while the VPN or the kill
  switch is on, and a clean way over from `install.sh`.
- **Waits for Doctor Hubert**: X1 and X2 (deviations from the PRD) and D-a to
  D-e in section 11.

## 🎯 Current Project State

**Tests**: docs only, no code changed
**Branch**: ✅ clean

### Agent Validation Status

- [x] architecture-designer: 3, then 4
- [x] security-validator: 2.5, then 4
- [x] performance-optimizer: 3.5, then 4
- [x] test-automation-qa: 2.5, then 4
- [x] code-quality-analyzer: 3, then 4
- [x] documentation-knowledge-manager: 3.8, then 4.4; its last findings are
  in v0.3 (not scored again)

## 🚀 Next Session Priorities

1. #422, then #420 (merges authorised once all checks pass).
2. After Doctor Hubert's answers on section 11: amend the PRD for X1 and X2,
   then PR 1 of #167 (the release archive misses `etc/` today).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then fix #422 (`vpn disconnect`
with a `wgproton0` that has no session record).

**Immediate priority**: #422, failing tests first
**Context**: #167's PRD is approved; its PDR waits for Doctor Hubert
**Reference docs**: #422, `src/vpn-manager`, `src/vpn-wireguard`
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects or
disconnects without asking

**Expected scope**: #422 merged, then #420

## 📚 Key Reference Documents

- docs/implementation/PDR-AUR-PACKAGE-2026-12-27.md
- docs/implementation/PRD-AUR-PACKAGE-2026-12-27.md
