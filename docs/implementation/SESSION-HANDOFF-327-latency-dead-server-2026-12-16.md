# Session Handoff: #327 follow-up, the real cause of the latency flake

**Date**: 2026-12-16 (previous: SESSION-HANDOFF-170-error-log-2026-12-16.md)
**Issue**: #327 (follow-up; the first fix, PR #337, made the failure visible)
**PR**: opened this session
**Branch**: `test/latency-dead-server-address`

## ✅ Completed Work

- **The failing check, now visible in CI** (thanks to #337): "rank fails while the server does not answer" (PR #346's run).
- **Cause**: the test's "dead" server was `127.0.0.2`. When ping fails, the evaluator falls back to a TCP connect on port 443, and on loopback any local service on 443 answered it. #337 had guessed the TCP listener, which was a different race.
- **Proof**: in a user network namespace with a listener on `127.0.0.2:443` only, the old test fails exactly this check and the new one passes it. The other failures in that namespace appear in both versions; they come from the namespace itself.
- **Fix**: the server is `203.0.113.2` (a documentation range, never routed), so its TCP fallback always times out (1 s, `VPN_LATENCY_TCP_TIMEOUT=1`).

## 🎯 Current Project State

**Tests**: ✅ `test_latency_selection.sh` 39/39.
**Branch**: the PR is open. Merge it after every check is green, then re-run PR #346's CI.

### Agent Validation Status

- Test-only; reviewed inline, with a reproduction.

## 🚀 Next Session Priorities

1. Merge #346 (the error log) once its re-run is green.
2. The WireGuard PRD awaits approval.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then act on Doctor Hubert's decisions (the WireGuard PRD, the backlog scope).
**Immediate priority**: the PDR if the PRD is approved.
**Context**: the latency flake's real cause is fixed.
**Reference docs**: tests/unit/test_latency_selection.sh
**Ready state**: master is clean.
**Expected scope**: per the decisions.

## 📚 Key Reference Documents

- PR #337, #346
