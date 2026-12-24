# Session Handoff: #191 PR 1, error messages that say what to do next

**Date**: 2026-12-24 (previous: SESSION-HANDOFF-191-errors-prd-2026-12-24.md)
**Issue**: #191 Improve error message actionability
**Branch**: `feat/issue-191-error-handler`

## ✅ Completed Work

PR 1 of PDR-ACTIONABLE-ERRORS-2026-12-24 v0.2: D1–D5 and the D11 checks.

- **D1 `vpn_error`**:
  - no `COMPONENT:` line on screen (the log keeps it), no error ID;
  - the next step is required: without one, `NEXT STEPS: none given (a bug:
    please report it)`;
  - helpers take the caller's message, every argument read with `${n:-}`;
  - `permission_error` and `config_error` removed;
  - unread template and action keys removed.
- **D2**: `component_missing` in `src/vpn` replaces the 18 component calls.
  `vpn-doctor`'s component lines add `Fix: reinstall (./install.sh from
  the source directory)`.
- **D3**: `package_for_program` in `vpn-utils`. `dependency_error component
  program...` uses it when it is loaded. The connector's check, its
  OpenVPN-path step and `vpn-doctor`'s `Install with:` use it.
- **D4**: unknown command → `Run 'vpn help' for the list of commands`.
  `vpn-manager`'s stop errors → `ps -p <pid>; then: vpn kill`, and
  `vpn kill`, not `vpn kill-all`.
- **D5**: the four session-file failures (three OpenVPN, one WireGuard)
  share `session_files_step`: `sudo -v`, then `vpn doctor`.

**Small additions beyond the PDR, to satisfy D11 in PR 1:**

- **Three connector calls had no step**, so they got a short one now. PR 2
  (D9) rewrites them:
  - invalid country code: a two-letter code; `vpn list`;
  - `Cannot read profile`: `ls -l`;
  - `Cannot read credentials`: `ls -l`, `chmod 600`.
- **`vpn-connector:1652`** (the `vpn-wireguard` library missing) passed a
  sentence to `dependency_error`. It is now a missing component, with the
  reinstall step.
- **`dependency_error` with no programs** prints the "none given" step,
  never an empty `sudo pacman -S`.

**Left for PR 2 as planned:**

- the text of `vpn:266` and `vpn-connector:567`, `:921` and `:988` (D9).
  They have the new signatures, but keep their old steps;
- `:1122` (D10).

## 🎯 Current Project State

**Tests:**

- **New:** `tests/unit/test_error_messages.sh` passes 120/120. It is
  registered in `focused_suites` after `unit/test_error_handler.sh`.
- **Red run before any code:** 50/113 passed.
- **Exit-status baseline:** all 1, both in the red run and now:
  - `vpn frobnicate`;
  - install incomplete;
  - missing `ip`;
  - session files;
  - both `vpn-manager` stop paths.
- **Updated tests:**
  - `test_error_handler.sh` (48/48): the component in the log, D1's
    signatures, `ERR-001` removed, the "none given" line;
  - `integration_tests.sh`: the dependency check expects
    `Required programs missing` and `sudo pacman -S openvpn iproute2`.
- **Lint:** ShellCheck 0.12.0 `-S warning`, shfmt and pre-commit are clean.
  `ERR_PERMISSION` and `ERR_CONFIG` carry an SC2034 directive (they are read
  by the scripts that source the handler).

**Docs**: CHANGELOG (Changed), DEVELOPER_GUIDE (Error Handler: the rule, the
label rule, the signatures, the checks), README (a Troubleshooting note
linking the PRD and PDR).

### Agent Validation Status

- [x] **code-quality-analyzer: 4.2/5**, no blocking bug. Applied:
  - the call parser also finds calls after `(`, `)` and `elif`;
  - a cross-check that the parser finds every line naming each helper;
  - no helper gets an empty literal step;
  - steps built by `*_step` functions are scanned for `vpn` commands;
  - `vpn help` is read in a clean environment;
  - `dependency_error` with no programs.
- **Not applied:**
  - `echo -e` on steps: already there before this change, left as it is;
  - the connector's own copy of the reinstall text: D2 counts only `vpn`'s
    18 calls.

## 🚀 Next Session Priorities

1. PR 2 on `feat/issue-191-messages`: D6–D10, items 1–3, 5–9 and 13,
   README "When something fails", MACHINE-VALIDATION §16.
2. Still open: #403, #392's resume gate pass, #385's OpenVPN off run, #167.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then implement #191 PR 2 per
PDR-ACTIONABLE-ERRORS-2026-12-24 v0.2 (D6–D10).

**Immediate priority**: red tests for items 1–3, 5–9 and 13 in
`tests/unit/test_error_messages.sh` (item 8 in `test_kill_switch.sh`), then
the OpenVPN reason kinds (D6) and the country parser (D9) (3–5 hours)
**Context**: PR 1 merged: `vpn_error` requires a next step, and
`test_error_messages.sh` lints every call. The connector's country,
profile-read and credentials-read steps are interim texts that D9 replaces.
**Reference docs**: docs/implementation/PDR-ACTIONABLE-ERRORS-2026-12-24.md
§4, this handoff
**Ready state**: master with PR 1 merged

**Expected scope**: PR 2 merged, #191 closed

## 📚 Key Reference Documents

- docs/implementation/PRD-ACTIONABLE-ERRORS-2026-12-24.md
- docs/implementation/PDR-ACTIONABLE-ERRORS-2026-12-24.md
- docs/DEVELOPER_GUIDE.md (Error Handler)
