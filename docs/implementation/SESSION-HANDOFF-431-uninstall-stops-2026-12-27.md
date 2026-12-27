# Session Handoff: #431 - uninstall.sh stops before removing anything

**Date**: 2026-12-27
**Issue**: #431 - uninstall.sh stops before removing anything when temporary
files or profiles are there
**Branch**: `fix/issue-431-uninstall-stops`

## ✅ Completed Work

- The `((count++))` lines that ended the script under `set -e` are plain
  assignments now.
- When `vpn disconnect` fails, nothing is removed and the reason is shown: the
  kill switch is still on then, and only the programs can turn it off.
- It asks for the `sudo` password first, says beforehand that the kill switch
  goes off, and shows what disconnecting did.
- The final check looks for installed files that are left (programs, settings
  file, 41 hook), not for the source directory, which stays on purpose. When
  one is left, it is named and the exit code is 1.
- The backup is private (700/600), holds profiles in subdirectories too, and
  nothing from `/tmp`. Only this run's backup is named.
- The closing message was never reached before. It now says what is true:
  `~/.config/vpn` stays, and so does the NetworkManager DNS setup, with the
  command that undoes it.
- `test_install_record.sh` checks every uninstall case for this, and has nine
  new cases.

## 🎯 Current Project State

**Tests**: ✅ 69 scripts, 0 failed. The `install.sh` cases of the record are
unchanged.

### Agent Validation Status

- [x] code-quality-analyzer: 3, then 4 after the rework; its last two points are in
- [x] security-validator: 3.5, then 4.5; its last two points are in

## 🚀 Next Session Priorities

1. PR 3 of #167: `vpn setup`, and a `vpn` form for every documented command.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue with PR 3 of #167
(`vpn setup`).

**Immediate priority**: the failing tests for `src/vpn-setup`
**Context**: #431 is fixed; the record guards both installers
**Reference docs**: PDR-AUR-PACKAGE-2026-12-27.md (sections 3 and 8)
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects,
disconnects, installs or `vpn setup` without asking

**Expected scope**: PR 3 as a draft, reviewed

## 📚 Key Reference Documents

- tests/fixtures/install-record.txt
