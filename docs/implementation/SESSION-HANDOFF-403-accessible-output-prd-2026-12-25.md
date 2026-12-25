# Session Handoff: #403, accessible output (PRD and PDR)

**Date**: 2026-12-25 (previous: SESSION-HANDOFF-191-errors-pr2-2026-12-24.md)
**Issue**: #403 Accessible output: tables as labelled lines, units, prompts, progress during long waits
**Branch**: `docs/issue-403-accessible-output-prd`

## ✅ Completed Work

- PRD-ACCESSIBLE-OUTPUT-2026-12-25 v0.2: approved, with the recommended
  answers to Q1–Q7:
  - `--no-accessible` beats the variables and detection; the last flag
    wins;
  - new prompt wording in accessible mode only;
  - a progress line every 10 seconds, not a user setting;
  - `kilobytes` (1024-based);
  - three PRs;
  - the connector-only commands and `best-vpn-profile test` included;
  - the bracketed tags (`[PROGRESS]`, `[INFO]`) kept.
- PDR-ACCESSIBLE-OUTPUT-2026-12-25 v0.3: approved, with deviations
  X1–X5 (X1 `Testing <name>`, X2 comma clauses in `vpn state`).
- Findings from the code:
  - `vpn list` already prints one name per line;
  - no prompt hangs today without a terminal;
  - the speedtest's own connect and its reconnect are silent for up to
    35 and 60 seconds.

## 🎯 Current Project State

**Tests**: no code yet.
**Plan**: three PRs under #403, each from master after the one before
merges.

- PR 1 `feat/issue-403-no-accessible-prompts`:
  - the `normal/` characterisation fixtures as the first commit;
  - D1 (`--no-accessible`);
  - D2 (`vpn_ask_yes_no`, the picker's terminal check).
- PR 2 `feat/issue-403-labelled-lines`: D3 and D4 (one record printer per
  table, units in words).
- PR 3 `feat/issue-403-progress`:
  - D5 (the connect loop's clock check, the childless ticker stopped with
    KILL);
  - MACHINE-VALIDATION §17.

### Agent Validation Status

- [x] general-purpose-agent and ux-accessibility-i18n-agent (PRD v0.1):
  4/5 and 3.5/5, applied in v0.2. The accessibility agent's "drop the
  bracketed tags" became Q7 (kept).
- [x] PDR v0.1, six agents, then the three under CLAUDE.md's thresholds
  again on v0.2:

  | Agent | v0.1 | v0.2 |
  | --- | --- | --- |
  | architecture | 3.5 | |
  | security | 3.5 | 4.3 |
  | performance | 3.5 | |
  | testing | 3.5 | |
  | code quality | 3.5 | 4.2 |
  | documentation | 4.2 | 4.6 |

  Key changes:
  - the ticker waits with `read -t` on its own pipe, not `sleep`, and is
    stopped with KILL. The speedtest's restore ignores TERM, so a TERM
    stop would hang; prototyped, stop took 3 ms;
  - fds 7, 200 and 201 closed in the ticker;
  - `set +e` inside it;
  - one status-capture idiom for `vpn_ask_yes_no`.

## 🚀 Next Session Priorities

1. #403 PR 1: characterisation fixtures first, then red tests for the flag
   matrix and the prompts.
2. #403 PR 2, then PR 3.
3. Still open: #392's resume gate pass on another network, #385's OpenVPN
   off run, #167.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then implement #403 PR 1 per
PDR-ACCESSIBLE-OUTPUT-2026-12-25 v0.3 (D1, D2, §6 step 1).

**Immediate priority**: `tests/unit/test_accessible_output.sh` registered
in `tests/unit_tests.sh`; first commit the `normal/` characterisation
fixtures (green on today's code), then red tests for `--no-accessible`
and the three prompts (3–5 hours)
**Context**: PRD and PDR approved 2026-12-25 and merged; `--no-accessible`
reuses `_VPN_ACCESSIBLE_FLAG_HERE` with `0`; `vpn_ask_yes_no` returns
0/1/2 and callers capture the status
**Reference docs**: docs/implementation/PRD-ACCESSIBLE-OUTPUT-2026-12-25.md,
docs/implementation/PDR-ACCESSIBLE-OUTPUT-2026-12-25.md,
tests/unit/test_accessible_mode.sh
**Ready state**: master with the PRD and PDR

**Expected scope**: PR 1 merged

## 📚 Key Reference Documents

- docs/implementation/PRD-ACCESSIBLE-OUTPUT-2026-12-25.md
- docs/implementation/PDR-ACCESSIBLE-OUTPUT-2026-12-25.md
- docs/implementation/PDR-ACCESSIBLE-FLAG-2026-12-23.md (#174's decision
  code)
