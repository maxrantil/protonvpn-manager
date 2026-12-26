# Session Handoff: #403 PR 1, --no-accessible and questions in words

**Date**: 2026-12-26 (previous: SESSION-HANDOFF-403-accessible-output-prd-2026-12-25.md)
**Issue**: #403 Accessible output (open: PRs 2 and 3 follow)
**PR**: #411 (draft)
**Branch**: `feat/issue-403-no-accessible-prompts`

## ✅ Completed Work

PR 1 of PDR-ACCESSIBLE-OUTPUT-2026-12-25: D1 and D2.

- **Characterisation first**: 12 `normal/` fixtures of today's output,
  captured before any production change. They guard D6 for all three PRs.
- **D1**: `--no-accessible` is stripped like `--accessible`; the last one
  wins. It decides before detection, also as root, and
  `VPN_ACCESSIBLE_MODE`, `SCREEN_READER` and `SCREEN_READER_MODE` are not
  handed to children. The detection notice names it.
- **D2**: `vpn_ask_yes_no` in `vpn-colors`, used by `state_clean` and
  `vpn-speedtest`. The profile picker checks for a terminal before it
  lists anything.
- **Docs**: `vpn help`, README "Screen reader use", CHANGELOG.

**Decisions and deviations:**

- **`vpn` hands the decision over before it execs the speedtest.** `exec`
  keeps the PID, so as root `VPN_ACCESSIBLE_PARENT` named the wrong
  process and `sudo vpn --accessible speedtest` fell back to normal
  output. Not in the PDR; found in review, and tested.
- **Help order:** `--no-accessible` comes after the "Also
  VPN_ACCESSIBLE_MODE=1" lines, so "Also" still refers to `--accessible`.
- **Existing tests changed** (the PDR expected none but the speedtest's):
  - `test_speedtest.sh` and `test_vpn_state.sh` load `vpn-colors`, where
    the question now lives;
  - `test_error_messages.sh` runs the picker on a terminal;
  - `tests/fixtures/color/help.out` has the new line.
- **`vpn state` sizes are pinned by a `stat` stub** in the new test: a
  directory's size depends on the filesystem, and two files hold the temp
  path.

## 🎯 Current Project State

**Tests:**

- `tests/unit/test_accessible_output.sh`: 70/70.
- **Red run** before any code: 39/67.
- Full suite: unit 97/0, integration 21/0, end-to-end 17/0.
- **The two Ctrl+C failures are explained.** `test_kill_switch_cleanup.sh`
  and `test_wireguard_connect.sh` fail when the suite is started as a
  shell background job (`&`), because SIGINT is then ignored. Run side by
  side, both pass with normal SIGINT and fail with it ignored. The #191
  PR 2 handoff called this timing under load.

**Lint**: pre-commit is clean on every commit.

### Agent Validation Status

- [x] **code-quality-analyzer: 4.3/5**, no open production bug above low.
  Applied: a `set +e` test that can fail, and a test for the CR trim (each
  checked by breaking the code). Not applied: the picker's terminal check
  runs after `begin_connect` (D2 only asks for it before the list).
- [x] **security-validator: 4.5/5**, low risk. Applied: the root speedtest
  handover.
- [x] **ux-accessibility-i18n-agent: 4.5/5**. Applied: the help order, the
  README and CHANGELOG wording. Not applied: see below.

**Known, not changed** (the PDR keeps the picker's answer check as it is):

- The picker reads `010` as octal, so it selects profile 8; `08` and `09`
  give a bash error, and a huge number wraps around. A fix is one regex:
  `^[1-9][0-9]{0,4}$`.
- `vpn-connector interactive` run directly doesn't take the flags; they
  are `vpn`'s. The picker rejects `Q`, and an invalid answer names no next
  step.

## 🚀 Next Session Priorities

1. PR #411: Doctor Hubert's review, then ready and merge on all green.
2. PR 2 of #403 (D3, D4): `vpn_plural`, labelled lines, units. Add two
   lines D4's table lacks: "Remove these 1 items" (`vpn-state`) and "This
   tests 1 profiles" (`vpn-speedtest`).
3. PR 3 (D5): progress lines, MACHINE-VALIDATION §17.
4. Still open: PR #401 (release workflow), #392's resume gate pass, #385's
   OpenVPN off run, #167.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #403 with PR 2
(labelled lines and units, PDR D3 and D4).

**Immediate priority**: check that PR #411 is merged, branch from master,
and write the red `accessible/` fixtures (2-4 hours)
**Context**: PR 1 added `--no-accessible`, `vpn_ask_yes_no` and the
`normal/` fixtures that must not change
**Reference docs**: this handoff, PDR-ACCESSIBLE-OUTPUT-2026-12-25.md §3
and §6, tests/unit/test_accessible_output.sh
**Ready state**: feature branch pushed, PR #411 in draft

**Expected scope**: PR 2 drafted with its tests green

## 📚 Key Reference Documents

- docs/implementation/PRD-ACCESSIBLE-OUTPUT-2026-12-25.md
- docs/implementation/PDR-ACCESSIBLE-OUTPUT-2026-12-25.md
