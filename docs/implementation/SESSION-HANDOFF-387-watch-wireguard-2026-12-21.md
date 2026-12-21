# Session Handoff: #387, the dead-peer watcher follows WireGuard sessions

**Date**: 2026-12-21 (previous: SESSION-HANDOFF-wireguard-dead-peer-prd-pdr-2026-12-21.md)
**Issue**: #387 feat(reconnect): the dead-peer watcher follows WireGuard sessions (dormant until PR 2)
**PR**: #389 (PR 1 of 2, PDR-WIREGUARD-DEAD-PEER D1–D3, D5, D6)
**Branch**: `feat/issue-387-watch-wireguard`

## ✅ Completed Work

- **D1, session identity.** A WireGuard session is `<started>:wg` on `wgproton0` (`W_PROTO`).
  - **Fast path, builtins only:** the link exists, its ifindex is unchanged, and the record's start is unchanged and still `up`.
  - **Full path:** `wg_is_ours`. A pending setup gives `other`; a foreign record or a missing link gives `none`.
  - **Adoption** points the DNS check at the session's DNS.
- **D2, detection.**
  - Idle: nothing received and at most 2 packets sent (keepalives), probed at most once a minute.
  - Dead: the OpenVPN rule plus a handshake older than 150 s. The age is read only once that rule holds; the handshake check is skipped when the link is gone.
  - An unknown age is never dead: logged once, read again at most once a minute.
  - While recovering, a pending record (from a killed reconnect) keeps the recovery going.
- **D3, the handshake read.** Inline `timeout 5 wg show wgproton0 latest-handshakes`, which prints public keys only. No `vpn-wireguard` in the watcher.
- **D6, status and doctor.** `vpn_session_started` covers both protocols, with `openvpn_session_started` kept as an alias. `vpn status` (both modes) and `vpn doctor` handle WireGuard.
- **D5, recovery.** The code is unchanged; tests show that:
  - cleanup removes `wgproton0.protonvpn` (the test fails if DNS removal is disabled);
  - the next connect replaces a stale endpoint route.
- **Docs:** `docs/ARCHITECTURE_OVERVIEW.md`.
- **Nothing starts the watcher for WireGuard yet.** That is PR 2.

## 🎯 Current Project State

**Tests**: ✅

- `test_tunnel_watch` 240/240. A fake `wg` guards every block that loads the watcher, and a final check fails if any test reached the real one.
- `test_wireguard_connect` 41/41.
- The full suite 166/166, run with Doctor Hubert's WireGuard session up: `wgproton0` untouched, no real `wg` reached.
- ShellCheck 0.12 and shfmt are clean.

**Branch**: ✅ pushed.
**CI/CD**: 🔄 see PR #389.
**Installed**: master from before #386. Doctor Hubert is on WireGuard; the watcher doesn't run for it.

### Agent Validation Status

- **security-validator: 4.0.** Applied: the ifindex check on the fast path. Confirmed: the record pins the interface to `wgproton0`, the DNS value is IPv4 only, and nothing prints keys.
- **code-quality-analyzer: 4.0.** Applied: the 5 s timeout on `wg`, the state check on the fast path, the log wording.
  - **Accepted, recorded here:** a session that never completed a handshake reads as an unknown age, which is never dead. A WireGuard connect only succeeds after a handshake within 10 s, so an adopted session always had one, and `vpn doctor` warns about a missing handshake.
- **test-automation-qa: 3.0.** Applied:
  - the real handshake reader tested against a fake `wg`;
  - OpenVPN ↔ WireGuard switching;
  - idle keepalives probed at most once a minute;
  - the OpenVPN regression;
  - positive no-spawn and doctor checks;
  - the `wg` guard in every block that loads the watcher.
- **architecture-designer: 4.0.** Applied: recovering past a pending record. Confirmed:
  - the session record on the fast path;
  - the cleanup and reconnect chain;
  - 50's shared lock;
  - the state file's session field;
  - no 41 grace for WireGuard (X3).
  - **For PR 2:** test that a reconnect's `start_tunnel_watch` is a no-op while the watcher runs.

## 🚀 Next Session Priorities

1. Merge #389 when CI is green (Doctor Hubert).
2. PR 2 (PDR D4, D7). Open its issue first.
   - `start_tunnel_watch` in `connect_wireguard_profile`, tested as a no-op while a watcher runs.
   - The gate's WireGuard mode: the endpoint from the record, validated with `ipv4_public`.
   - The gate's `idle` mode: 10 minutes, and the largest handshake age seen.
   - With Doctor Hubert on WireGuard: the `off`, `on` and `idle` runs, then the README, CHANGELOG and MACHINE-VALIDATION.
3. On the next OpenVPN session: the deferred `off` run for #385.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue from #387 (the dead-peer watcher follows WireGuard sessions, dormant; PR #389).
**Immediate priority**: PR 2 of 2 for WireGuard dead-peer recovery: open its issue. Then start the watcher after a WireGuard connect (D4) and add the gate's WireGuard and idle modes (D7). Run them live with Doctor Hubert on WireGuard, and record them. About a day.
**Context**: the watcher detects a dead WireGuard tunnel (the OpenVPN rule plus a handshake older than 150 s) and recovers it as for OpenVPN; nothing starts it for WireGuard until PR 2.
**Reference docs**: docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md (D4, D7, §6, §7), docs/implementation/SESSION-HANDOFF-387-watch-wireguard-2026-12-21.md.
**Ready state**: master with #389 merged, if Doctor Hubert merged it. Doctor Hubert is on WireGuard: tests must never touch the real wgproton0, the record or wg.
**Expected scope**: the PR 2 issue, D4 and D7 test-first, three supervised live runs and their record, and the docs.

## 📚 Key Reference Documents

- docs/implementation/PDR-WIREGUARD-DEAD-PEER-2026-12-21.md
- docs/implementation/SESSION-HANDOFF-wireguard-dead-peer-prd-pdr-2026-12-21.md
- Issue #387; PR #389
