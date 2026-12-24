# Session Handoff: #191, error messages that say what to do next (PRD and PDR)

**Date**: 2026-12-24 (previous: SESSION-HANDOFF-174-accessible-2026-12-23.md)
**Issue**: #191 Improve error message actionability
**Branch**: `docs/issue-191-prd`

## ✅ Completed Work

- PRD-ACTIONABLE-ERRORS-2026-12-24 v0.2: approved, with the recommended answers to Q1–Q5:
  - no error codes and no `vpn help error`;
  - `COMPONENT:` off the screen;
  - no "did you mean";
  - two PRs;
  - an indented `Fix:` line in libraries.
- PDR-ACTIONABLE-ERRORS-2026-12-24 v0.2: approved.

## 🎯 Current Project State

**Tests**: no code yet.
**Plan**: two PRs under #191.

- PR 1: `vpn_error` (D1), `component_missing` (D2), `package_for_program` (D3), wrong commands (D4), session files (D5), the D11 checks.
- PR 2: connect, authentication, WireGuard, credentials, profiles, countries, kill switch, cleanup, OpenVPN start (D6–D10).

### Agent Validation Status

- [x] general-purpose-agent (PRD v0.1). Applied in v0.2:
  - the kill switch's real partial state;
  - the OpenVPN reason limits;
  - the broken tests listed;
  - "did you mean" cut.
- [x] PDR v0.1, six agents:

  | Agent | Score |
  | --- | --- |
  | architecture | 4.0 |
  | security | 3.5 |
  | performance | 4.0 |
  | testing | 3.5 |
  | code quality | 3.5 |
  | documentation | 4.0 |

  All must-fixes applied in v0.2:
  - safe credentials commands;
  - no raw OpenVPN lines in the error log;
  - a step-less call still shows the error;
  - no-fork country parser;
  - WireGuard kept out of the country list (FR8);
  - runtime next-step check;
  - the `vpn help` sections parsed;
  - registration in `focused_suites`.

## 🚀 Next Session Priorities

1. PR 1 on `feat/issue-191-error-handler`: red tests first (D11 and items 4, 10, 11, 12), with the exit-status baseline.
2. PR 2 on `feat/issue-191-messages`.
3. Still open: #403, #392's resume gate pass, #385's OpenVPN off run, #167.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then implement #191 PR 1 per PDR-ACTIONABLE-ERRORS-2026-12-24 v0.2 (D1–D5, D11).

**Immediate priority**: `tests/unit/test_error_messages.sh` red first, registered in `focused_suites`; then `vpn_error` and every helper caller (2–4 hours)
**Context**: PRD and PDR approved 2026-12-24 and merged; `vpn_error` loses `COMPONENT:` and the error ID, the next step becomes required, 18 component checks in `vpn` become `component_missing`
**Reference docs**: docs/implementation/PRD-ACTIONABLE-ERRORS-2026-12-24.md, docs/implementation/PDR-ACTIONABLE-ERRORS-2026-12-24.md
**Ready state**: master with the PRD and PDR

**Expected scope**: PR 1 merged

## 📚 Key Reference Documents

- docs/implementation/PRD-ACTIONABLE-ERRORS-2026-12-24.md
- docs/implementation/PDR-ACTIONABLE-ERRORS-2026-12-24.md
- docs/DEVELOPER_GUIDE.md (Error Handler)
