# Session Handoff: #167 - PDR for the AUR package

**Date**: 2026-12-27
**Issue**: #167 - Create PKGBUILD for AUR distribution
**Branch**: `docs/issue-167-pdr-aur-package`

## ✅ Completed Work

- `PDR-AUR-PACKAGE-2026-12-27.md` v0.3: five PRs, two layouts from one file
  list, `vpn setup`, a removal that pacman refuses while the VPN or the kill
  switch is on, and a clean way over from `install.sh`.
- **Approved by Doctor Hubert** on 2026-12-27, with X1 and X2 (deviations from
  the PRD); D-a to D-e take the recommended answer. The PRD is amended (v0.3).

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

1. #420 (PR #428), then PR 1 of #167: one script builds the release archive,
   which misses `etc/` today.
2. PRs 2 to 5 of #167. No tag and no AUR upload without asking.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then start on
PR 1 of #167 (the release archive).

**Immediate priority**: PR 1 of #167, failing tests first
**Context**: #167's PRD and PDR are approved
**Reference docs**: the PDR, `.github/workflows/release.yml`, `install.sh`
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects or
disconnects without asking

**Expected scope**: PR 1 merged, then PR 2

## 📚 Key Reference Documents

- docs/implementation/PDR-AUR-PACKAGE-2026-12-27.md
- docs/implementation/PRD-AUR-PACKAGE-2026-12-27.md
