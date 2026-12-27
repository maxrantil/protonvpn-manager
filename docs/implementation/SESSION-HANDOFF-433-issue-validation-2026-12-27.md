# Session Handoff: Issue #433 - Remove the issue validation workflow that never starts

**Date**: 2026-12-27
**Issue**: #433
**PR**: #434
**Branch**: ci/issue-433-remove-issue-validation

## ✅ Completed Work

- Deleted `.github/workflows/issue-validation.yml`. All of its runs ended in `startup_failure`: the shared workflows it calls ask for `issues: write`, the repository default is read, and the file did not grant more
- The standalone workflows `issue-ai-attribution-check.yml`, `issue-format-check.yml`, `issue-prd-reminder.yml` and `issue-auto-label.yml` keep doing the same jobs

## 🎯 Current Project State

**Tests**: No code or tests changed; the suite runs on the PR
**CI/CD**: `master` is protected with nine required checks, and a PR must be up to date with it to merge

- No workflow, script or README referred to the file. The older handoff `SESSION-HANDOFF-trim-tests-ci-2026-11-07.md` mentions it and is left as history
- The shared attribution check also catches disguised spellings, which the standalone one does not. The deleted workflow never started, so no working check is lost

### Agent Validation Status

- [x] code-quality-analyzer: 4.8/5 for the deletion; its corrections to this handoff are applied
- Other agents were not run: the change deletes one workflow that never started

## 🚀 Next Session Priorities

1. PR 3 of #167: `vpn setup`, and a `vpn` form for every documented command
2. Confirm that the next issue opened produces no `Issue Validation` run

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue with PR 3 of #167
(`vpn setup`).

**Immediate priority**: the failing tests for `src/vpn-setup`
**Context**: #433 removed a workflow that never started; no code changed
**Reference docs**: PDR-AUR-PACKAGE-2026-12-27.md (sections 3 and 8)
**Ready state**: VPN up (WireGuard) and kill switch on when last recorded
(#431): no live connects, disconnects, installs or `vpn setup` without asking

**Expected scope**: PR 3 as a draft, reviewed

## 📚 Key Reference Documents

- PDR-AUR-PACKAGE-2026-12-27.md
- SESSION-HANDOFF-431-uninstall-stops-2026-12-27.md
