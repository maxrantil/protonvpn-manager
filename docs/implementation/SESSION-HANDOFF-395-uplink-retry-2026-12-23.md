# Session Handoff: #395, retry at once when the uplink returns (implementation)

**Date**: 2026-12-23 (previous: SESSION-HANDOFF-395-uplink-retry-prd-2026-12-23.md)
**Issue**: #395 feat(reconnect): retry at once when the uplink returns during a recovery
**Branch**: `feat/issue-395-uplink-retry`
**Design**: PRD and PDR-UPLINK-RETRY-2026-12-23 (both approved; the PDR with X1–X3), merged in PR #396

## ✅ Completed Work

- **The uplink check (D1, D2, D6).** `tw_uplink_state` answers up, down or unknown: the route, then a ping, then an iputils `arping`.
  - `arping` is found once (`tw_find_arping`: resolved, `trusted_exec`, `-V` must say iputils).
  - The kill switch read is cached per pass and has a 5 s timeout.
  - This fixes #392's fast rule with the kill switch on: the kill switch dropped the check's ping.
- **Recovery (D3–D5).**
  - **While waiting:** each pass checks the uplink. A "down" seen since the last attempt started, then "up", make the next try due at once, at least one pass after the last attempt ended.
  - **While the network is proven down:** no attempt, except one at least every 300 s.
  - **A failure the network caused** keeps the backoff.
  - **Resets:** `tw_recovery_begins` covers the fast rule, the 90 s rule and the take-over; `tw_uplink_memory_clear` covers adoption and traffic again; the resume branch resets too.
- **Live gate (D8, D9).** `uplink-off` and `uplink-on`.
  - Refusals: over SSH, an uplink that isn't Wi-Fi, no NetworkManager, an unusable network.
  - The run: Wi-Fi off until "no network", at most 200 s, then on with the drop removed. The next attempt must start within 30 s of the uplink working, with "the uplink works again" logged.
  - Safety: `restore` turns Wi-Fi on first, and the watchdog (20 min) retries it. The `on` leak checks are shared.
  - Deviation from the PDR's D8: no separate root runner. There's no suspend, so the sudo keepalive stays valid. The EXIT trap and the watchdog give the same guarantees.
- **Sandbox dry runs** with a fake `nmcli`, writing the watcher's log lines: a pass; without "the uplink works again" it fails, as it must.
- **Docs:** README, CHANGELOG (Added, Changed, Fixed), MACHINE-VALIDATION §14.

## 🎯 Current Project State

**Tests**: ✅ `test_tunnel_watch` 401/401 (65 new or changed), `test_wireguard_connect` 43/43, `test_install_nm_dns` 140/140. ShellCheck 0.12 `-S warning` and shfmt clean.
**Live** (2026-12-23, hotspot, WireGuard wg-SE-174): ✅ `idle`, `uplink-off`, `uplink-on` and `off` all passed (§14). The next attempt started 5 s and 8 s after the uplink worked (target 30 s); reconnected 20 s and 21 s after. `on` not run separately: `uplink-on` covers its leak checks.

### Agent Validation Status

- [x] security-validator: 4.3/5. Must-fix applied: the Wi-Fi restore could fail once and still disarm the watchdog. It now retries until NetworkManager says it's enabled; while Wi-Fi is off the run isn't marked done; `run_uplink` checks it. Also applied:
  - a gateway-less default route is unknown;
  - NOARP links are unknown;
  - fd 8 closed on `ip` and the kill switch read;
  - the gate validates the device.

  Accepted: LAN ARP spoofing causes at most one early attempt per pass; the SSH check is only a guard.
- [x] code-quality-analyzer: 4.0/5. Applied:
  - the Wi-Fi restore (as above);
  - `arping` errors and timeouts are unknown, only exit 1 is down;
  - an attempt still running from before Wi-Fi came back makes the run invalid;
  - the final "Wi-Fi on" pass is conditional.

  Not applied: reusing the waiting check's result before the attempt in the same pass. That is a PDR check count; it costs 2–3 s only with the kill switch on.
- [x] test-automation-qa: 4.0/5. Applied:
  - the flapping test is exact: 10 attempts in 20 passes, none closer than two passes;
  - the rc 75 test also checks the attempt start time;
  - "no network" is said again for the next outage.

  Not applied: a full `fast_run` through the real `tw_uplink_state`. The real chain is tested up to `tw_fast_eligible`, and the fast-rule tests cover eligible → dead.

## 🚀 Next Session Priorities

1. #395 is done once PR #397 is merged.
2. Still to do from #392: a `resume` and `resume-healthy` pass on a network that comes back after a sleep (not the hotspot).
3. Deferred: the OpenVPN `off` run for #385.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then pick the next item: #392's resume gate pass on another network, or the deferred OpenVPN `off` run (#385).

**Immediate priority**: ask Doctor Hubert which network is available for the resume gate (1 hour)
**Context**: #395 merged (PR #397): no attempts while the network is proven down, an early try when it returns, the fast rule works with the kill switch on; all uplink gate modes passed live
**Reference docs**: docs/MACHINE-VALIDATION.md §14
**Ready state**: master clean, nothing open for #395

**Expected scope**: one live gate run recorded in §14

## 📚 Key Reference Documents

- docs/implementation/PRD-UPLINK-RETRY-2026-12-23.md
- docs/implementation/PDR-UPLINK-RETRY-2026-12-23.md
- docs/MACHINE-VALIDATION.md §14
