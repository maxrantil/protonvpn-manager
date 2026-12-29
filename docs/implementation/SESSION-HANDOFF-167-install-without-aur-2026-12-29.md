# Session Handoff: #167 - installing the package without the AUR

**Date**: 2026-12-29
**Issue**: #167 (stays open until the AUR upload)
**Branch**: docs/issue-167-install-without-aur
**PR**: draft, from this branch

## Completed Work

- The README says how to build and install the package from the published
  release, with `makepkg` in `packaging/aur`, and how to update it.
- The part about moving from `install.sh` no longer says that there is no
  package.

## Current Project State

**Tests**: the README's clone and build steps were run from a fresh clone:
`makepkg` built 1.1.0-1 from the published archive. The install step was not
run again: that version is already installed on Doctor Hubert's machine.

**AUR**: blocked. New accounts are paused since at least 2026-12-29, with no
date given. An SSH key for the AUR is ready on that machine.

### Agent Validation Status

- Not run: a README change only.

## Next Session Priorities

1. This PR: every check green, then merge with Doctor Hubert's word.
2. When the AUR takes new accounts again: the account, a login test, then the
   upload, only when Doctor Hubert says so (`docs/RELEASE_PROCESS.md`, "The AUR
   Package").
3. After the upload: the README ("As a Package") and
   `docs/RELEASE_PROCESS.md` still say that nothing is on the AUR. Then close
   #167.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.

**Immediate priority**: merge this PR if it is still open, then the AUR upload
when accounts are open again and Doctor Hubert says so
**Context**: v1.1.0 is released and installed on their machine
**Reference docs**: SESSION_HANDOVER.md, docs/RELEASE_PROCESS.md
**Ready state**: VPN up (WireGuard) and kill switch on: no live connects
without asking

**Expected scope**: the queue, with a handoff after each item
