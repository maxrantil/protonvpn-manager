# Session Handoff: #392, faster WireGuard recovery after a suspend (implementation)

**Date**: 2026-12-22 (previous: SESSION-HANDOFF-392-wireguard-resume-prd-2026-12-22.md)
**Issue**: #392 feat(reconnect): faster WireGuard recovery after a suspend
**Branch**: `feat/issue-392-wireguard-resume`
**Design**: PRD and PDR-WIREGUARD-RESUME-2026-12-22 (both approved; PDR with deviation X1), merged in PR #393

## ✅ Completed Work

- **Watcher (D1–D5):**
  - the fast rule `tw_fast_check`: two fast-eligible failures one pass apart → dead;
  - `tw_fast_eligible`: the uplink works (`tw_uplink_ok`, X1: the default gateway answers one ping through its device), the handshake is known, over 180 s and no older than the uptime;
  - `tw_age_cached`: at most one `wg show` per pass, shared with `tw_handshake_stale`, whose "unknown" warning still comes only at the 90 s point;
  - the resume pass probes an idle WireGuard tunnel at once;
  - the current rule's log names the handshake age for WireGuard.
- **Live gate (D6, D7):** `resume` and `resume-healthy`.
  - A root runner, started with one `sudo` before the suspend, does the drop, `rtcwake`, the measurements and the clean-up. Its EXIT trap removes the drop, clears the RTC alarm and marks the run done.
  - The watchdog counts `/proc/uptime`.
  - A sandbox dry run (fake iptables, rtcwake, ip, ping and curl) found and fixed one bug: the EXIT trap ran after the runner's locals were gone, so the tag and the done flag are globals now.
- **Docs:** README, CHANGELOG, MACHINE-VALIDATION §14 (the modes, the checklist, the "doesn't wake" recovery).

## 🎯 Current Project State

**Tests**: ✅ `test_tunnel_watch` 327/327 (62 new or changed). ShellCheck 0.12 `-S warning` and shfmt clean.
**Live (2026-12-22/23, WireGuard, iPhone hotspot)**:

- `idle`: pass (largest handshake age 116 s).
- `off`: pass (fallback at 135 s by the 90 s rule; back 6 s after the drop was removed).
- `resume` / `resume-healthy`: no verdict.
  - s2idle woke early (17 s, 359 s), so the gate now sleeps deep (PDR X2).
  - After each wake the hotspot passed nothing for minutes. A control run with no VPN confirmed it: the gateway was silent 600 s after the wake.
  - The watcher behaved as designed with no uplink: the fast rule stayed off, the 90 s rule fell back and retried.
  - A resume pass on another network is still to do (MACHINE-VALIDATION §14).
- Gate fixes from the runs:
  - an early wake is an invalid run;
  - deep sleep for the run, put back on every exit;
  - 240 s for both modes;
  - an unusable network refused before any change.
**Branch**: pushed and rebased on master (PRD/PDR included).

### Agent Validation Status

- [x] code-quality-analyzer: 4.5/5, no must-fix. Applied: the eligibility comment (the uplink is checked first on purpose); the runner's uplink check excludes the tunnel; the endpoint route read before and after the suspend; the watchdog clears the RTC alarm only for the resume modes. Not applied: "one new attempt line" as a pass condition (the first attempt may still be running at T2; the count is printed).
- [x] security-validator: 4.3/5, no must-fix. Applied: the done flag also marked if sudo never starts the runner; the runner validates the gateway and device; HTTPS as the user (`runuser`). Accepted: `rtcwake -m disable` clears any alarm (resume modes only); a hostile Wi-Fi gateway answering pings can only cause what the 90 s rule already allows.
- [x] test-automation-qa: 4/5. Applied: the "age equal to the uptime" false green; an idle pass between the failures; already recovering; the unknown-age test asserts every pass. Static gate checks stay string checks (a live gate can't run in the suite).

## 🚀 Next Session Priorities

1. Merge #394 once CI is green (Doctor Hubert agreed to merge on the unit tests, `idle`, `off` and the logs).
2. When on a network that comes back after a sleep: run `resume` and `resume-healthy` (§14 "Still to do").
3. Possible follow-up: retry at once when the uplink returns after a fallback (today the backoff can wait up to 5 minutes).
4. Deferred: the OpenVPN `off` gate run for #385.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue after #392 (faster WireGuard recovery after a suspend; PR #394 merged, idle and off passed live, resume gates still to pass on a network that survives a sleep).

**Immediate priority**: decide with Doctor Hubert the next issue: retry at once when the uplink returns after a fallback (follow-up), or the deferred OpenVPN `off` run for #385 (1 hour)
**Context**: this laptop's iPhone hotspot passes nothing for 10+ minutes after a suspend (control run, no VPN), and s2idle wakes early; the resume gate sleeps deep and refuses an unusable network
**Reference docs**: docs/MACHINE-VALIDATION.md §14, docs/implementation/PDR-WIREGUARD-RESUME-2026-12-22.md (X1, X2)
**Ready state**: master after #394; reinstall with ./install.sh

**Expected scope**: one follow-up issue opened (with a PRD if it changes behaviour), or the #385 run recorded

## 📚 Key Reference Documents

- docs/implementation/PRD-WIREGUARD-RESUME-2026-12-22.md
- docs/implementation/PDR-WIREGUARD-RESUME-2026-12-22.md
- docs/MACHINE-VALIDATION.md §14
