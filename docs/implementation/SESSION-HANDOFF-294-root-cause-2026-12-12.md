# Session Handoff: #294 root cause, PRD and PDR approved

**Date**: 2026-12-12 to 2026-12-14 (previous: SESSION-HANDOFF-295-live-validation-2026-12-12.md)
**Issue**: #294 (after resume the VPN never recovers and plain internet does not return)
**PR**: none yet (branch is local and not pushed)
**Branch**: `feat/issue-294-resume-recovery`

## ✅ Completed Work

- **#296 / #295 checked**: PR #296 merged on 2026-12-12 at 11:41 UTC, and #295 closed at the same time.
- **Root cause confirmed** (`docs/implementation/ISSUE-294-RESUME-ROOT-CAUSE-2026-12-12.md`):
  - **Lab** (`unshare -rn`, real OpenVPN with `persist-tun`):
    - a wifi bounce drops the server's `/32`;
    - after its restart OpenVPN logs `Preserving previous TUN/TAP instance` and adds no routes;
    - re-adding the route recovers the tunnel, also after the restart.
  - **Live** (2026-12-12): the route is lost when the machine **goes to sleep**, because NetworkManager takes the wifi down at "will suspend now". After resume OpenVPN is alive, tun0 is DOWN, the `/1` routes stay, and the server routes into tun0.
  - **Not yet live**: the fix itself. The probe timed out, because its wall-clock deadline ran on during a 44 h sleep.
- **PRD approved** (2026-12-14, v0.2): `docs/implementation/PRD-RESUME-SERVER-ROUTE-2026-12-14.md`. The general-purpose-agent gave v0.1 3.5/5; all 12 findings applied.
- **PDR approved** (2026-12-14, v0.3): `docs/implementation/PDR-RESUME-SERVER-ROUTE-2026-12-14.md`.
  - Six core agents reviewed v0.1. All 5 blockers were fixed in v0.2.
  - Doctor Hubert delegated Q1-Q3 to Claude, asking for long-term thinking: "slow is fast". The decisions (§9):
    - **Q1**: install `41` independently of `--no-nm-dns`.
    - **Q2**: no `SIGUSR1` to OpenVPN; measure live first.
    - **Q3**: the shared helpers go in a **separate refactor PR first** (#307).
- **Issues filed**:
  - **#307**: the shared-helper refactor (PR A), with no behaviour change.
  - **#308**: `vpn_is_healthy` counts a wedged tunnel as healthy (D3, needs a PRD).
  - #294 got a status comment.
- **TDD RED**: `tests/unit/test_server_route_restore.sh` fails 7/7 by design, and is registered.

## 🎯 Current Project State

**Tests**: ⚠️ `test_server_route_restore.sh` is RED (7/7) by design. Nothing else has changed.
**Branch**: ✅ `feat/issue-294-resume-recovery` is clean and local only. It holds the docs, the RED test and the lab write-up. Rebase it on master after #307 is merged.
**CI/CD**: n/a (not pushed)
**Machine**: connected with `vpn connect se`, reconnected by hand after the resume on 2026-12-14. The kill switch is off.

### Agent Validation Status

- general-purpose-agent (PRD): 3.5 → all findings applied
- architecture-designer 4.0, documentation-knowledge-manager 4.0, code-quality-analyzer 3.8, test-automation-qa 3.5, security-validator 3.5, performance-optimizer 3.5 (PDR v0.1) → all blockers fixed in v0.2
- Checked against the code and the evidence: security's claim that "the `/1` routes are gone" is wrong (they stay); the kill switch allows the server by destination only

## 🚀 Next Session Priorities

1. **#307 (PR A)**: from a fresh master, branch `refactor/issue-307-shared-hook-helpers`.
   - Work through PDR §2.1 with TDD.
   - The existing suites for `40` and the kill switch must pass unchanged.
   - Draft PR, agent review, merge.
2. **#294 (PR B)**: rebase `feat/issue-294-resume-recovery` on master, then work through PDR §1 steps 2-8.
3. Then the live check (PDR §5.7), with Doctor Hubert's go-ahead.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then start #307 (share root-hook helpers through vpn-utils: a refactor with no behaviour change, the first step of the #294 fix).
**Immediate priority**: #307, PR A (½ day). Move `is_ipv4` and `is_root_private` to `vpn-utils`, add `path_private`, `run_dir_private` and `rate_exceeded`/`rate_record`, and move `40-vpn-dns-repair` and the kill switch onto them.
**Context**: the #294 PRD and PDR are approved. PR B (the `41-vpn-server-route` hook) builds on these helpers. Merges are squashed, so the refactor goes in its own PR.
**Reference docs**: docs/implementation/PDR-RESUME-SERVER-ROUTE-2026-12-14.md (§2.1, §5.2, §9), issue #307
**Ready state**: master is clean. `feat/issue-294-resume-recovery` is local and unpushed (docs plus the RED test); leave it for PR B. The VPN is connected.
**Expected scope**: TDD for the helpers. The existing suites for `40` and the kill switch must pass unchanged. Draft PR, agent review, ready for merge.

## 📚 Key Reference Documents

- `docs/implementation/PDR-RESUME-SERVER-ROUTE-2026-12-14.md`
- `docs/implementation/PRD-RESUME-SERVER-ROUTE-2026-12-14.md`
- `docs/implementation/ISSUE-294-RESUME-ROOT-CAUSE-2026-12-12.md`
- Issues #294, #307, #308, #306
