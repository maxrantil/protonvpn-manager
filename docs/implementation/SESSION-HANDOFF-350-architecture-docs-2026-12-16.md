# Session Handoff: #350, architecture docs match the code

**Date**: 2026-12-16 (previous: SESSION-HANDOFF-179-error-style-2026-12-16.md)
**Issue**: #350
**PR**: opened this session (docs only)
**Branch**: `docs/issue-350-architecture-components`

## ✅ Completed Work

- ARCHITECTURE_OVERVIEW:
  - the diagram replaces the removed `fix-ovpn-configs` and the "(unused)" box with `vpn-kill-switch` and the NetworkManager hooks;
  - the component headings lose their year-old line counts (331, 875, 968; today 373, 1,186, 1,989), which go stale;
  - component 6 is now a table of the supporting components and the root hooks;
  - the source tree lists every file in `src/` and the hooks.
- DEPLOYMENT_GUIDE: the repository tree drops `fix-ovpn-configs`, and the settings now live in `~/.config/vpn` (not a `locations/` and `credentials.txt` in the repository).

## 🎯 Current Project State

**Tests**: docs only (markdown lint passes).
**Branch**: the PR is open; merge after every check is green.

### Agent Validation Status

- Documentation; reviewed inline against `src/` and the ABOUTME headers.

## 🚀 Next Session Priorities

1. PDR-WIREGUARD v0.3 awaits approval; then WireGuard PR 1.
2. #183 and #189 (test structure), #187 (function headers).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then start WireGuard PR 1 if the PDR is approved.
**Immediate priority**: per the approval.
**Context**: #350 done.
**Reference docs**: docs/ARCHITECTURE_OVERVIEW.md
**Ready state**: master is clean.
**Expected scope**: per the decisions.

## 📚 Key Reference Documents

- docs/ARCHITECTURE_OVERVIEW.md
