# PRD: Faster WireGuard recovery after a suspend (stale handshake)

**Document Version**: 0.2 (revised after agent review; approved)
**Date**: 2026-12-22
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-22 by Doctor Hubert (v0.2), with the recommended answers to all six open questions
**Issue**: #392
**Related**: PRD/PDR-WIREGUARD-DEAD-PEER-2026-12-21 (X3), #390 (PR #391), PRD/PDR-DEAD-PEER-RECOVERY-2026-12-20

---

## 1. Executive Summary

### Problem Statement

On 2026-12-22, after a 21-hour suspend, the WireGuard tunnel was dead on
resume. The internet stayed down, and the watcher still hadn't reconnected
after about 70 s. At that point Doctor Hubert reconnected by hand.

The watcher had done what it was designed to do. Three things make it slow
after a resume:

- **The first pass comes late.** The watcher sleeps 15 s (`TW_INTERVAL`)
  between passes, so its first pass can come up to 15 s after the wake-up.
- **The tunnel looks idle.** That pass sees the time gap, clears the
  failures and sets the last probe to now. The packet counters froze during
  the suspend, so the tunnel counts as idle (nothing sent since the last
  pass). An idle tunnel is probed at most once a minute
  (`IDLE_PROBE_EVERY`), so the first probe can wait up to **60 s**.
- **Then it waits the full dead-peer rule.** A WireGuard peer counts as dead
  only after 90 s of failed probes (at least 3) with nothing received, and a
  handshake older than 150 s. After a suspend of over 150 s the handshake is
  already too old, so the handshake check adds nothing. The 90 s wait is
  all that's left.

From wake-up to reconnect, that comes to **about 100 to 165 s**. But the
signal that settles it is there at the first failed probe: a handshake hours
old while probes fail and the uplink is up.

Nothing else helps on resume: `41-vpn-server-route` exits at its OpenVPN PID
gate and never runs for WireGuard (PDR-WIREGUARD-DEAD-PEER X3).

### Proposed Solution

Two changes in the watcher, both for WireGuard only:

1. **A fast rule.** The peer is dead as soon as two failed probes, at least
   one pass apart with nothing received in between, each found:
   - a handshake **older than 180 s**;
   - a **default route** in place, so the uplink was up at both ends of the
     gap.
2. **Probe at once after a resume.** The resume pass probes a WireGuard
   tunnel even when it looks idle.

The current rule (90 s and 150 s) stays, and whichever rule fires first
starts the recovery. Recovery itself is unchanged: the same reconnect, kill
switch behaviour, backoff, state file and status lines.

### Why 180 s, two failures and the default route

- **180 s.** With `PersistentKeepalive = 25`, a live tunnel renews its
  handshake within about 145 s: REKEY_AFTER_TIME (120 s), plus the next
  keepalive. That is what the current 150 s threshold rests on, and the
  `idle` gate measured 120 s at most. At 180 s (REJECT_AFTER_TIME)
  WireGuard refuses the old keys itself, so nothing passes until a new
  handshake completes.
- **Two failures.** After a resume, every handshake is older than 180 s,
  live peer or dead, so the age alone can't tell them apart. What tells
  them apart is time with a working uplink:
  - The probe's packet makes WireGuard start a handshake.
  - It retries every 5 s (REKEY_TIMEOUT), for up to 90 s
    (REKEY_ATTEMPT_TIME).
  - A live peer completes the handshake within a round trip, so a second
    probe 15–19 s later succeeds, or at least finds a fresh handshake.
  - A dead peer leaves about 3 handshake attempts unanswered in that time.
- **The default route at both failures.** The connector routes
  `0.0.0.0/1` and `128.0.0.0/1` into the tunnel and never touches the
  `default` route. So "a default route exists" means NetworkManager has the
  uplink up. A failure seen while the uplink was still coming back
  (reassociating, DHCP) doesn't count toward the fast rule.

### Success Criteria

Times are measured from the moment the uplink's default route comes back
after a resume.

1. **Fast recovery after a resume.** The WireGuard server stopped
   answering during a suspend of over 3 minutes. Within **60 s** of the
   default route coming back, the tunnel is back. With the kill switch
   off, traffic has fallen back to the uplink instead.
   - Best case about 20 s, worst case about 55 s: two probe passes of up
     to 19 s each, after up to 15 s to the first pass, plus a WireGuard
     connect of up to about 15 s.
   - Today it takes about 100 s or more.
2. **No false alarm after a resume.** After a real suspend of 10 minutes or
   more (the live gate uses 240 s: PDR X2, Doctor Hubert 2026-12-23), with a healthy server and an intact endpoint route, the watcher
   doesn't reconnect. A lost endpoint route makes the tunnel dead even
   though the server is up (X3). Recovering it then is correct.
3. **No false alarm while idle.** The gate's `idle` run (10 minutes) still
   passes, with no reconnect.
4. **Never slower mid-session.** Whichever rule fires first wins, so
   detection is never slower than today. For a peer that dies mid-session,
   the fast rule fires once the handshake is over 180 s old. That is about
   35–180 s after the death, against 90–150 s for the current rule.
5. The `off`, `on` and `idle` gate runs from §14 still pass.

## 2. Background & Context

### The watcher today (WireGuard)

- **Passes:** one every 15 s (`TW_INTERVAL`), timed with `/proc/uptime`,
  which counts suspended time. Packets received mean healthy.
- **Probes:** nothing received and more than 2 packets sent (more than
  keepalives) means a probe. `tunnel_gateway_probe` pings the session's DNS
  server, Proton's in-tunnel address, twice within 4 s. An idle tunnel is
  probed at most once a minute.
- **Dead** (`tw_check_dead`) when all of these hold:
  - 90 s since the first failure (`DEAD_AFTER`);
  - at least 3 failures (`MIN_FAILS`);
  - nothing received since;
  - for WireGuard, a handshake older than 150 s (`TW_WG_DEAD_HANDSHAKE`),
    read with `wg show <if> latest-handshakes` (`tw_handshake_stale`).

  An age that can't be read counts as unknown, never as dead, and is read
  again at most once a minute.
- **Resume:** a gap over 45 s (`SUSPEND_GAP`) clears the failures and the
  backoff, and sets `W_LAST_PROBE` to now. A busy tunnel is still probed in
  that pass; an idle one waits up to 60 s.
- **The handshake age** is the wall clock minus the handshake's epoch,
  clamped at 0. Nothing caps it from above.
- **The default route:** `uplink_device` (vpn-utils) gives the device of the
  first `default` route.
- **Backoff after a failed reconnect:** 60, 120, then 300 s.

### Measured (2026-12-22)

- The `idle` gate: largest handshake age 120 s over 10 minutes (limit 150 s).
- After the 21 h suspend: dead tunnel, and no reconnect by about 70 s.

## 3. Requirements

### Functional

- **F1 Fast rule (WireGuard only).** A failed probe is **fast-eligible**
  when, read right after it:
  - a default route exists (any device);
  - the handshake age is readable and over **180 s**.

  The session is dead when a fast-eligible failure follows an earlier
  fast-eligible failure of the same incident by at least one pass
  (`TW_INTERVAL`), with nothing received since the first failure. Recovery
  then starts exactly as from the current rule.
  - A pass between them with no default route, an unreadable or fresh
    handshake, or packets received clears the fast-eligible count. The
    current rule's failures still count.
  - Not from the `no-link` path (the interface is gone), and not while
    already recovering.
- **F2 Current rule unchanged.** The 90 s / 3 failures / 150 s rule still
  applies whenever the fast rule doesn't. OpenVPN is untouched.
- **F3 Unknown stays unknown.** None of these is ever fast-eligible:
  - no handshake yet;
  - an age that can't be read (`wg show` fails);
  - an implausible age: a handshake epoch before the machine booted, or in
    the future.
- **F4 Probe at once after a resume (WireGuard).** On resume, a WireGuard
  session is probed in the resume pass even when it looks idle: the resume
  sets the last probe a full `IDLE_PROBE_EVERY` back. OpenVPN keeps today's
  behaviour, since 41 handles its resume.
- **F5 Log.** The log line says which rule fired, with the handshake age:
  for example "wgproton0 passes nothing and its handshake is 75600 s old:
  the peer is dead".
- **F6 No new setting.** Covered by `DEAD_PEER_RECOVERY`. The 180 s
  threshold and the one-pass gap are fixed constants, as the 150 s one is.
- **F7 Status unchanged.** The same states: not passing traffic,
  reconnecting, fallback. They just come sooner.

### Non-functional

- **Cost:**
  - A healthy pass still starts no process.
  - A failed WireGuard probe now reads the handshake age (one `wg show`)
    and the default route (one `ip route`) each time, not only at the dead
    check.
  - Failures are rare, and the probe already costs a `ping`.
- **Security:** no new privileges and no new input from the user's side.
  The watcher already reads the routes and the handshake.
- **Tests (TDD), unit:** with a faked age, counters, probe, default route
  and boot time:
  - **Thresholds:** age 180 vs 181 s; one failure only; two failures less
    than one pass apart.
  - **Between the failures:** something received; a fresh handshake at the
    second failure.
  - **The default route:** missing at the first failure and present at
    the second (the key false-positive case); missing at the second; a
    pass without it between the failures.
  - **Ages:** unknown at either failure; implausible (before boot, future);
    a clock step between the failures.
  - **The resume pass:** probes an idle WireGuard tunnel at once; an idle
    OpenVPN one waits as today.
  - **Mid-session:** a death with a fresh handshake still takes whichever
    rule fires first.
  - **Recovery:** after the fast rule fires, a failed reconnect keeps the
    backoff, as from the current rule.
- **Tests, live:** done by Doctor Hubert, in §14.
  - **Dead server:** drop the endpoint's replies with the gate's iptables
    rule and its watchdog (automatic teardown). Suspend for more than
    3 minutes, then resume. Measure from the default route's return to
    the tunnel back.
  - **Healthy server:** suspend for 10+ minutes with nothing dropped. Check
    the endpoint route after the resume, and expect no reconnect.

  The PDR designs how the gate times the default route's return across a
  suspend.

### Out of Scope

- **Teaching `41-vpn-server-route` about WireGuard** (issue #392, option B):
  restoring the endpoint route after a network change. That could be a later
  phase with its own PRD. The reconnect already rebuilds the route.
- **OpenVPN resume timing.**
- `vpn reconnect` always connecting OpenVPN.

## 4. Options Considered

| Option | Notes |
| --- | --- |
| A. Fast rule: two stale-handshake failures with the uplink up (this PRD) | **Recommended.** Small and contained in the watcher, testable with the existing fakes; uses signals already read. |
| A1. Dead at the first failed probe with a stale handshake | Fastest, but right after a resume every handshake is stale and the uplink may still be settling: one failure can't tell a live peer from a dead one. |
| A2. As A, plus "the endpoint resolves through the tunnel" (`ip route get`) as a sure death signal | A lost endpoint route can't heal by itself. Possible later addition, with option B. |
| B. 41 learns WireGuard | Fixes the stale-route case too, but touches a root dispatcher hook, and doesn't help when the server itself is gone. Later phase. |
| C. Shorter `DEAD_AFTER` for WireGuard | Faster everywhere, but raises the false-alarm risk mid-session without using the handshake signal. |

## 5. Risks & Open Questions

### Risks

- **A false alarm costs more than a reconnect.** Suppose the fast rule fires
  while the uplink is not really working yet: a route but no carrier, a
  stale DHCP lease or a captive portal. The reconnect fails, and the backoff
  waits 60 s before the next try.
  - That can make recovery slower than today.
  - With the kill switch off, there is a short unprotected moment during
    the cleanup.

  The default route at both failures, and the one-pass gap, are there to
  make this rare. The live healthy-suspend run checks it.
- **"A default route exists" is a route-table fact.** It doesn't prove the
  uplink passes traffic. With several default routes, `uplink_device`
  takes the first; the rule only needs one to exist.
- **Clock jumps.** The handshake age uses the wall clock (`wg` epochs); the
  passes use `/proc/uptime`.
  - After a resume, NTP may step the clock and inflate the age. That doesn't
    matter after a suspend of over 3 minutes, since the age is truly over
    180 s then.
  - Mid-session, a step forward of over 35 s could make a fresh handshake
    look stale. The rule still needs two failed probes with nothing
    received, so the tunnel really is failing at the time.
  - F3 rejects ages that can't be right (before boot, or in the future).
- **Endpoint route lost (X3).** The server is up, but the tunnel can't
  handshake, so the fast rule fires. That is the right outcome: the
  reconnect rebuilds the route.

### Open Questions for Doctor Hubert (answered 2026-12-22: all as recommended)

1. **Threshold 180 s** (WireGuard's own REJECT_AFTER_TIME), fixed?
   Recommended: yes.
2. **Two fast-eligible failures one pass apart**, rather than one (A1)?
   Recommended: two.
3. **The default route required at both failures** (F1)? This guards
   against the uplink still coming back. Recommended: yes. Also
   requiring the uplink's carrier (operstate up) is possible, but it adds a
   device lookup for little gain. Recommended: not now.
4. **Probe at once after a resume for WireGuard only** (F4), not OpenVPN?
   Recommended: WireGuard only.
5. **Target 60 s from the default route's return** (criterion 1; best about
   20 s, worst about 55 s)? Recommended: yes.
6. **The endpoint-through-the-tunnel signal (A2)** later, with option B,
   not now? Recommended: later.
