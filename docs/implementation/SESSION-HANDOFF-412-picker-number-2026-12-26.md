# Session Handoff: #412, the profile picker reads its number as decimal

**Date**: 2026-12-26 (previous: SESSION-HANDOFF-403-accessible-output-pr2-2026-12-26.md)
**Issue**: #412
**Branch**: `fix/issue-412-picker-octal`

## ✅ Completed Work

- `interactive_profile_selection` matches `^[123456789][0123456789]{0,4}$`
  instead of `^[0-9]+$` (listed, because `[0-9]` matches `²` under
  en_US.UTF-8). Before, with 12 profiles: `010` connected to profile 8, `08`
  gave bash errors, and 18446744073709551617 connected to profile 1. All
  are `Invalid selection` now.
- CHANGELOG, under Fixed.

## 🎯 Current Project State

**Tests**: 11 new checks in `tests/unit/test_accessible_output.sh`, on a
terminal: `10` connects to the tenth profile; `010`, `01`, `08`,
`09`, `0`, `13`, `100000`, 2^64 + 1, `²` and `1²` connect to nothing. The
file passes 148/148, and all 64 scripts of the suite pass.

**Lint**: pre-commit is clean on every commit.

### Agent Validation Status

- [x] **code-quality-analyzer: 4/5**. Applied: the `²` case and the missing
  inputs as tests.

**Older, the same flaw in hand-typed settings** (from the review, by
reading; not changed): a leading zero in `FAILOVER_SERVERS`,
`LATENCY_CACHE_MAX_AGE`, `VPN_LATENCY_*` or `SPEEDTEST_SECONDS` is read as
octal, or gives a bash error and the default.

**How to run the suite in parallel** (learned today): each script needs the
suite's private home (`setup_test_env`), and its own PID namespace
(`unshare -cp --fork --mount-proc`), because some look for openvpn
processes. The hook tests check root-owned folders and must run outside a
user namespace.

## 🚀 Next Session Priorities

1. PR 3 of #403 (D5): progress lines during long waits, MACHINE-VALIDATION
   §17, and three wordings Doctor Hubert approved 2026-12-26 (the PR 2
   handoff lists them).
2. Still open: PR #401 (release workflow), #392's resume gate pass, #385's
   OpenVPN off run, #167.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #403 with PR 3
(progress lines, PDR D5).

**Immediate priority**: the red tests for the connect loop and the ticker
(2-4 hours)
**Context**: PRs 1 and 2 of #403 and #412 are done
**Reference docs**: SESSION-HANDOFF-403-accessible-output-pr2-2026-12-26.md,
PDR-ACCESSIBLE-OUTPUT-2026-12-25.md D5, §5 and §6
**Ready state**: master up to date

**Expected scope**: PR 3 drafted with its tests green

## 📚 Key Reference Documents

- docs/implementation/PDR-ACCESSIBLE-OUTPUT-2026-12-25.md
