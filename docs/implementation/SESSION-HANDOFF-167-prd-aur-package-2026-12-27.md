# Session Handoff: #167 - PRD for the AUR package

**Date**: 2026-12-27
**Issue**: #167 - Create PKGBUILD for AUR distribution
**Branch**: `docs/issue-167-prd-aur-package`

## ✅ Completed Work

- `PRD-AUR-PACKAGE-2026-12-27.md` v0.2: a pacman package, a `vpn setup`
  command for the steps that need the user or the machine, a clean way over
  from `install.sh`, and safe removal and updates.
- Approved in advance by Doctor Hubert (2026-12-27); Q1 to Q9 take the
  recommended answers and stay open to change.

## 🎯 Current Project State

**Tests**: docs only, no code changed
**Branch**: ✅ clean

### Agent Validation Status

- [x] general-purpose-agent: 3 for v0.1, 4.5 for v0.2. The findings of both
  rounds are in, or left to the PDR (one shared implementation).

### Found on the way

- The release workflow's archive leaves out `etc/`: `./install.sh` from a
  release would install no hooks (R7).

## 🚀 Next Session Priorities

1. The PDR for #167, for Doctor Hubert to approve.
2. #422, then #420.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then write the PDR for #167 (the
AUR package).

**Immediate priority**: the PDR, reviewed by the six core agents
**Context**: the PRD is approved, with the recommended answers to Q1-Q9
**Reference docs**: PRD-AUR-PACKAGE-2026-12-27.md, `install.sh`,
`uninstall.sh`, `.github/workflows/release.yml`
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects, no
installs without asking

**Expected scope**: a PDR ready for approval; nothing implemented

## 📚 Key Reference Documents

- docs/implementation/PRD-AUR-PACKAGE-2026-12-27.md
