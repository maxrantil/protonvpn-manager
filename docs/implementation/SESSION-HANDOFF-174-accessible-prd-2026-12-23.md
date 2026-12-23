# Session Handoff: #174, `--accessible` on every command (PRD and PDR)

**Date**: 2026-12-23 (previous: SESSION-HANDOFF-186-vpn-state-2026-12-23.md)
**Issue**: #174 Standardize --accessible flag across all commands
**Branch**: `docs/issue-174-accessible-prd`

## ✅ Completed Work

- PRD-ACCESSIBLE-FLAG-2026-12-23 v0.2: approved, with the recommended answers to Q1–Q5.
- PDR-ACCESSIBLE-FLAG-2026-12-23 v0.3: approved, with deviations X1–X3.
- Follow-up #403: tables as labelled lines, units, prompts, progress during long waits, `--no-accessible` (needs its own PRD).

## 🎯 Current Project State

**Tests**: no code yet.
**Plan**: two PRs under #174.

- Stage 1: colour through `vpn-colors`; fixtures first.
- Stage 2: the flag and the decision in `vpn-colors`.

### Agent Validation Status

- [x] general-purpose-agent (PRD): 3/5. Applied: exact counts, the two stages, one vocabulary, stripping rules, sudo and hooks, bold colours.
- [x] PDR v0.1, seven agents:

  | Agent | Score |
  | --- | --- |
  | architecture | 3.5 |
  | security | 3.5 |
  | performance | 3.5 |
  | testing | 3.5 |
  | code quality | 3.8 |
  | documentation | 4.2 |
  | accessibility | 3.5 |

  All must-fixes applied in v0.2.
- [x] Re-review: security 4.3, code quality 4.5. The root rule was applied in v0.3.

## 🚀 Next Session Priorities

1. Stage 1 on `feat/issue-174-color`: fixtures, the grep test (red), the conversion.
2. Stage 2 on `feat/issue-174-accessible`.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then implement #174 Stage 1 per PDR-ACCESSIBLE-FLAG-2026-12-23 v0.3 (D1, D2).

**Immediate priority**: the characterisation fixtures and the escape-code grep test, then the conversion (2–3 hours)
**Context**: 130 bold codes plus resets in vpn-connector, vpn-manager, vpn and vpn-utils go through new BOLD_* variables in vpn-colors; normal output byte for byte the same
**Reference docs**: docs/implementation/PRD-ACCESSIBLE-FLAG-2026-12-23.md, docs/implementation/PDR-ACCESSIBLE-FLAG-2026-12-23.md
**Ready state**: master with the PRD and PDR

**Expected scope**: Stage 1 merged

## 📚 Key Reference Documents

- docs/implementation/PRD-ACCESSIBLE-FLAG-2026-12-23.md
- docs/implementation/PDR-ACCESSIBLE-FLAG-2026-12-23.md
