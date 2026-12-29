# Session Handoff: #167 - v1.1.0 is released, the AUR upload is next

**Date**: 2026-12-29
**Issue**: #167 (stays open until the AUR upload)
**Branch**: chore/aur-1.1.0
**PR**: draft, from this branch

## Completed Work

- `v1.1.0` is tagged on `659c493` and released on GitHub. Every job of the
  release workflow passed. The published archive has the right checksum, and
  the same bytes as one built from the tag on Doctor Hubert's machine.
- The 1.1.0 package, built from the published archive, is installed on that
  machine. The VPN and the kill switch stayed on, and `vpn doctor` is healthy.
- `packaging/aur` is set to 1.1.0 by `scripts/update-pkgbuild.sh`: the version
  and the archive's checksum, nothing else.

## Current Project State

**Tests**: ✅ the packaging tests and `scripts/test-package.sh` pass. `namcap`
reports no errors on the real package. CI runs the whole suite.

**AUR**: the name `protonvpn-manager` was free on 2026-12-29. Nothing is
uploaded.

### Agent Validation Status

- Not run: the script writes the version and the checksum, no code changed.

## Next Session Priorities

1. This PR: every check green, then merge with Doctor Hubert's word.
2. The AUR upload, only when Doctor Hubert says so: `docs/RELEASE_PROCESS.md`,
   "The AUR Package". It needs an AUR account with an SSH key.
3. After the upload: README ("From the AUR") and `docs/RELEASE_PROCESS.md`
   still say that nothing is on the AUR. Then close #167.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: merge this PR if it is still open, then the AUR upload
when Doctor Hubert says so
**Context**: v1.1.0 is released and installed on their machine
**Reference docs**: SESSION_HANDOVER.md, docs/RELEASE_PROCESS.md
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the queue, with a handoff after each item
