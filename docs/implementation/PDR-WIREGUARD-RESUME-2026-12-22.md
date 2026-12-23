# PDR: Faster WireGuard recovery after a suspend (stale handshake)

**Document Version**: 0.2 (revised after the six-agent review; approved)
**Date**: 2026-12-22
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-22 by Doctor Hubert (v0.2), with deviation X1
**PRD**: `docs/implementation/PRD-WIREGUARD-RESUME-2026-12-22.md` (approved 2026-12-22, v0.2)
**Issue**: #392
**Builds on**: PDR-WIREGUARD-DEAD-PEER-2026-12-21 (D2, D3, D7, X3), PDR-DEAD-PEER-RECOVERY-2026-12-20

---

## 1. Summary

The watcher gets a second way to call a WireGuard peer dead (the fast rule),
and probes a WireGuard tunnel at once after a resume. Everything after
"dead" is unchanged.

| Part | File | What changes |
| --- | --- | --- |
| Fast rule | `src/vpn-tunnel-watch` `watch_step`, new `tw_fast_check` | Two fast-eligible failures on consecutive probes → dead |
| Uplink check | `src/vpn-tunnel-watch` new `tw_uplink_ok` | The default route's gateway answers one ping through the uplink (X1) |
| Handshake age | `src/vpn-tunnel-watch` new `tw_age_cached`, `tw_handshake_stale` | At most one `wg show` per pass, shared by both rules |
| Resume | `src/vpn-tunnel-watch` `watch_step` | WireGuard: the last probe set a full `IDLE_PROBE_EVERY` back |
| Log | `tw_check_dead`, `tw_fast_check` | Which rule fired, with the handshake age |
| Live gate | `tests/live/dead-peer-gate.sh` | `resume` and `resume-healthy`: a real suspend with `rtcwake`, run by one root process |
| Docs | §7 | README, CHANGELOG, MACHINE-VALIDATION §14, the handoff |

## 2. Findings that shape the design (code, 2026-12-22)

- **Passes:** `tw_loop` starts passes exactly 15 s apart in whole seconds of
  `/proc/uptime` (`delay = t0 + 15 - now`). The probe's time is absorbed
  into the interval, so consecutive `W_NOW` values differ by exactly 15.
- **The wait between passes** is `read -t` on the watcher's FIFO. That timer
  doesn't run during a suspend, so the resume pass comes 0–15 s after the
  wake-up.
- **Resume:** the resume branch clears the failures and sets
  `W_LAST_PROBE=$W_NOW`, then goes on in the same pass.
  - A tunnel that received packets takes the `TW_RX > W_RX` path, as
    healthy.
  - A busy tunnel is probed.
  - After a long suspend the counters are frozen (`sent` is 0), so the
    tunnel counts as idle and waits up to 60 s for its probe.
  - A gap under 45 s (`SUSPEND_GAP`) doesn't count as a resume at all.
- **Today's time from wake-up to recovery:**
  - up to 15 s to the resume pass;
  - up to 60 s of idle wait;
  - 90 s of failures, at least 3 of them.

  That is about 100–165 s.
- **The probe** (`tunnel_gateway_probe`) is `ip | head`, then
  `timeout 4 ping -c2 -i0.5 -W2`. A failed probe takes about 2.5 s, 4 s at
  most.
  - `rc=2` (no gateway route) with `W_GW` set becomes `rc=1`, a failure.
  - `rc=2` with `W_GW` empty matches no branch of `case $rc` and changes
    nothing.
- **Routes:** `wg_setup` (`src/vpn-wireguard`) routes `0.0.0.0/1` and
  `128.0.0.0/1` into `wgproton0`, and refuses `Table` and `FwMark`. The
  `default` route stays on the uplink.
- **The default route can lie.** After a resume, NetworkManager may keep the
  old default route while Wi-Fi re-associates or waits for DHCP. A route
  existing doesn't prove the uplink passes traffic (this is what X1
  addresses).
- **`uplink_device`** (vpn-utils) runs `ip` without closing the watcher's
  lock descriptors (`9>&- 200>&-`), so the watcher reads routes inline, as
  `tw_gateway` does.
- **The age:**
  - `tw_handshake_age` returns nothing both when there's no handshake and
    when `wg` fails, and clamps a future epoch to 0. Its epoch check is
    `^[1-9][0-9]{0,11}$`.
  - `tw_handshake_stale` reads the age only once the 90 s rule holds. It
    throttles the read only while the age is unknown (`W_AGE_READ`,
    `W_AGE_UNKNOWN`), and warns once per incident.
- **The no-link path** (the interface gone) does `tw_count_failure`, then
  `tw_check_dead no-link`, and clears nothing.
- **Grace:** `recover_attempt` checks `in_restore_grace` and
  `wait_for_server_route`. Both stay inert for WireGuard, because 41 never
  runs for it (X3).
- **Log:** `log_event` writes to syslog (lost on this machine) and to the
  user's reconnect log (`LOG_FILE`). The gate reads the latter.
- **Reconnect cost:**
  - the WireGuard cleanup (a few `ip` calls, plus up to 5 s if
    `restore_tailscale_dns` waits for Tailscale);
  - a connect that returns as soon as the first handshake lands: typically
    1–3 s, at most `WG_HANDSHAKE_TIMEOUT`, 10 s.

  About 2–15 s in all. A failed attempt sets the 60 s backoff.
- **Tests:** `tests/unit/test_tunnel_watch.sh` fakes `tw_handshake_age`
  (counting calls in `$W/hs_calls`), the uptime file and the probe. Its
  WireGuard scenarios start at uptime 0. It puts a guard `wg` in `$W/bin`;
  there is no guard `ip` yet.
- **Live:** `rtcwake` is installed, `/sys/class/rtc/rtc0` exists and
  `/sys/power/state` offers `mem`.
  - The gate's watchdog counts `sleep 5` loops, which stop during a
    suspend.
  - The user's `sudo -n -v` keepalive stops too, so sudo may ask for a
    password after the wake.

## 3. Decisions

### D1 Fast rule (PRD F1, F2)

New constant `TW_WG_FAST_AGE=180`, next to `TW_WG_DEAD_HANDSHAKE`. Its
comment: WireGuard refuses keys older than this (REJECT_AFTER_TIME), and a
live tunnel renews at 120 s plus the next keepalive.

New state, declared in the STATE block and cleared in `tw_clear_failures`:
`W_FAST_AT`, the `W_NOW` of the last fast-eligible failure in a row, or
empty.

In `watch_step`, the probe's `case $rc`:

- `0)`: as today (`tw_clear_failures` also clears `W_FAST_AT`).
- `1)`:
  1. `tw_count_failure`.
  2. For WireGuard only, `tw_fast_check`, which always returns 0.
  3. If `W_ACTION` is now `recover`, return 0.
  4. Otherwise `tw_check_dead`, as today.
- `2)` (no gateway recorded): **new** branch, `W_FAST_AT=""`.

The no-link path also sets `W_FAST_AT=""` before `tw_count_failure`.

`tw_fast_check`:

```text
if tw_fast_eligible; then
    if [[ -n $W_FAST_AT ]] && ((W_NOW - W_FAST_AT >= TW_INTERVAL)); then
        log (D5); W_RECOVERING=1; W_ACTION=recover
    elif [[ -z $W_FAST_AT ]]; then
        W_FAST_AT=$W_NOW
    fi
else
    W_FAST_AT=""
fi
return 0
```

- **A second failure less than one pass after the first** keeps the first
  failure's time. That can't happen in the loop, since passes are exactly
  15 s apart, but unit tests pin it.
- **Already-recovering passes** never get here: `W_RECOVERING` returns
  earlier in `watch_step`.
- **Nothing received** needs no new check: a received packet takes the
  `TW_RX > W_RX` path, then `tw_baseline`, then `tw_clear_failures`.
- **Consecutive probes:** every outcome other than an eligible failure
  clears `W_FAST_AT`. That covers success, `rc=2`, no-link, an ineligible
  failure, a new session and a resume. So the two failures always come
  from consecutive probes.
- **Backoff:** the fast rule only sets `W_RECOVERING`. The recovery path,
  its gates, `W_NEXT_TRY` and the backoff are untouched. The kill switch on
  still gives `reconnecting` (traffic blocked), never `fallback`.
- **Whichever rule fires first:** a pass that isn't dead by the fast rule
  still runs `tw_check_dead`.

OpenVPN sessions never call `tw_fast_check`.

### D2 Fast-eligible (PRD F1, F3; X1)

`tw_fast_eligible` is used only as an `if` condition. It holds when all of
these hold, checked in this order so the cheap checks go first:

1. **The uplink works** (`tw_uplink_ok`, X1):
   - Read the first default route inline:
     `read -ra tok < <(ip -4 -o route show default 2> /dev/null 9>&- 200>&-)`.
   - Take its `via` and `dev`. No `via`, or `dev` equal to `W_IF`, fails
     the check.
   - The gateway must answer one ping through that device:
     `timeout 2 ping -n -c1 -W1 -I "$dev" -- "$gw"`, with `9>&- 8>&- 200>&-`,
     after `is_unicast_ipv4` and the interface-name check.
   - A route left over from before the suspend, Wi-Fi still associating, or
     a gateway that doesn't answer pings: not eligible. The 90 s rule still
     applies.
2. **The handshake age is known** (`tw_age_cached`, D3), non-empty and
   numeric.
3. **The age is over 180 s:** `((10#$W_AGE > TW_WG_FAST_AGE))`.
4. **The age is plausible:** `((10#$W_AGE <= W_NOW))`.
   - `W_NOW` is `/proc/uptime`, which counts suspended time, so it is the
     real time since boot.
   - An age above it puts the handshake before the boot, which can't be:
     the wall clock moved. That counts as unknown.
   - A future epoch is already clamped to 0 (fresh).
   - A smaller clock step can still make an age look stale. The real
     protection is that both failures need it, and a working uplink, and
     nothing received.

### D3 One age read per pass (PRD non-functional: cost)

New state: `W_PASS`, a pass counter incremented at the top of `watch_step`.
Also `W_AGE` (the last age read, or empty) and `W_AGE_PASS` (the pass it
was read in). Both are declared, and cleared in `tw_clear_failures`.

- **`tw_age_cached`:**
  - If `W_AGE_PASS == W_PASS`, keep `W_AGE`.
  - Else, if the age is unknown and was read under `IDLE_PROBE_EVERY`
    seconds ago (`W_AGE_UNKNOWN`, `W_AGE_READ`), keep it unknown without
    reading.
  - Else read `tw_handshake_age` and validate it with `^[0-9]{1,12}$`
    (anything else is empty). Set `W_AGE`, `W_AGE_PASS`, `W_AGE_READ` and
    `W_AGE_UNKNOWN`.
  - It logs nothing.
- **`tw_handshake_stale`** calls `tw_age_cached`, then keeps its own
  behaviour: the single "unknown" warning (only it warns), and the 150 s
  comparison.
  - The warning still comes at the 90 s point, as before, even when the
    fast check found the age unknown earlier. A flag `W_AGE_WARNED`,
    cleared in `tw_clear_failures`, replaces the use of `W_AGE_UNKNOWN` as
    the "already warned" test.
- **Cost:** at most one `wg show` per pass, and only on a failed WireGuard
  probe with a working uplink. An unknown age is re-read at most once a
  minute, so the fast rule can be blocked up to 60 s after `wg` fails.

### D4 Probe at once after a resume (PRD F4)

In the resume branch of `watch_step`, for `W_PROTO == wireguard`:
`W_LAST_PROBE=$((W_NOW - IDLE_PROBE_EVERY))` instead of `W_NOW`. The idle
gate's test (`W_NOW - W_LAST_PROBE < IDLE_PROBE_EVERY`) is then false, so
the resume pass probes. OpenVPN keeps `W_LAST_PROBE=$W_NOW`.

- A tunnel that received packets still takes the healthy path and isn't
  probed.
- A resume followed by a new session goes through `tw_adopt`, then
  `tw_baseline`, which sets `W_LAST_PROBE=$W_NOW`. That's fine: a new
  session isn't stale.
- The comment at the `TW_GRACE` constant ("detection starts over") is
  updated: the 90 s rule now counts from the resume pass for WireGuard.
  - After a resume, it can fire about 90 s after the wake-up, against about
    150 s today.

**Timing**, measured from `T0`, when the uplink first works (its gateway
answers). `p1` is the resume pass, 0–15 s after the wake-up.

- **Uplink working before `p1`:** `p1` gives the first eligible failure, and
  the next pass the second. Detection comes `(p1 - T0) + 15 s` plus a probe
  (about 2.5 s) after `T0`, so about 17–34 s.
- **Uplink working after `p1`:** `p1` isn't eligible. The next pass `p2`,
  within 15 s of `T0`, gives the first eligible failure, and `p2 + 15 s` the
  second. Again about 17–34 s.
- **After detection:**
  - **The fallback**, with the kill switch off: the cleanup takes the
    tunnel routes down, about 1–6 s later.
  - **The tunnel back**, with a server that answers: the connect adds
    about 2–15 s.

  So about 18–50 s from `T0` to the fallback or the tunnel back, within the
  60 s target.
- **A failed reconnect** (the server still dead, or the uplink failing
  again) sets the usual 60 s backoff. With the kill switch off, the
  fallback holds meanwhile.

**Criterion 4, mid-session.** The handshake is at most about 145 s old when
the peer dies, so it passes 180 s within about 35–180 s. Probes fail every
pass from then on, so the fast rule fires at the next eligible pair. The
current rule fires at 90–150 s. Whichever comes first wins, so detection
is never slower.

### D5 Log (PRD F5, F7)

- **Fast rule:** WARN, for example "wgproton0 passes nothing and its
  handshake is 75600 s old (2 failed checks, the uplink answering): the
  peer is dead (fast rule)".
  - Logged once: the next pass is already recovering.
- **Current rule:** `tw_check_dead` keeps its message. For WireGuard it adds
  "handshake N s old", only when `W_AGE_PASS == W_PASS`. The no-link path
  never adds it.

The state file, the status lines and the notifications are unchanged.

### D6 Live gate (PRD tests, criteria 1-3, 5)

Two new modes in `tests/live/dead-peer-gate.sh`, for WireGuard only. The
gate refuses them:

- for an OpenVPN session;
- when `/sys/power/state` lacks `mem`;
- for `resume`, unless the kill switch is off.

**A root runner.** After the usual checks, the gate starts one root process
with `sudo` before anything changes. That process:

- does the whole sequence: drop, suspend, measure, remove the drop, restore;
- runs it under an EXIT trap that removes the drop and the RTC alarm
  (`rtcwake -m disable`);
- writes its measurements to a file the user's shell prints.

So nothing after the wake needs sudo, and the expired timestamp can't strand
the drop.

**Before the suspend**, the gate prints, in this order:

1. "the machine suspends for N s and wakes by itself";
2. "the server's replies stay dropped across the suspend, the kill switch
   is off";
3. the watchdog's limit;
4. the recovery command (MACHINE-VALIDATION "If something fails").

**`resume`** (criterion 1, kill switch off):

1. Arm the watchdog (D7), then drop the endpoint's replies as the `off`
   mode does (one tagged INPUT rule). Record the attempts file's last line
   and the size of the reconnect log.
2. Suspend at once: `rtcwake -m mem -s 240`.
   - Waiting awake for the handshake to age would let the watcher recover
     before the suspend.
   - 240 s asleep ages it past 180 s by itself.
3. When `rtcwake` returns, record `Tw` (the uptime). Then, every 0.5 s,
   check whether the default route's gateway answers a ping, the same
   check as D2. `T0` is the first time it does.
   - The gate records whether it failed at first.
   - A route that never went away still gives a real `T0`: the first
     moment the uplink worked.
4. Every 0.5 s, read the watcher's state and try an HTTPS request with the
   uplink as the route (the `off` mode's check):
   - `T1`: the state becomes `fallback`;
   - `T2`: the request succeeds.
5. **Pass** when all of these hold:
   - `T2 - T0 <= 60 s`;
   - the reconnect log's new part has the fast rule's line;
   - one new attempt line.

   The gate prints `Tw`, `T0`, `T1` and `T2`.
6. Remove the drop, wait for the tunnel to come back, and check the DNS, as
   `off` does. Print the time to the tunnel back (information only).

**`resume-healthy`** (criterion 2):

1. Nothing is dropped. Record:
   - the attempts file's last line;
   - the size of the reconnect log;
   - the endpoint route (`ip route get <endpoint>`).
2. `rtcwake -m mem -s 600`.
3. After the wake, watch for 3 minutes.
4. **Pass** when all of these hold:
   - the last attempt line is unchanged;
   - no "peer is dead" line in the log's new part;
   - the state is `connected`;
   - the endpoint route still goes through the uplink.
5. If the endpoint route is gone (X3), the gate reports it. It passes only
   if the recovery came from the 90 s rule or the tunnel never broke. A fast
   rule firing with the endpoint route intact is a fail.

### D7 Watchdog across a suspend

- **Counting:** the watchdog counts `/proc/uptime` (`read -r up _`), which
  includes suspended time: `until ((now - start >= limit))`, checked every
  2 s. The `waited += 5` counting goes.
- **Limits:** 15 minutes for `resume` (240 s asleep plus at most about
  5 minutes awake). 20 minutes for `resume-healthy` (600 s asleep plus
  3 minutes).
- **The machine doesn't wake** (a missed RTC alarm): nothing can run while
  it sleeps.
  - The user wakes it with the power button.
  - The root runner then goes on and restores.
  - If it was killed, the watchdog's first check after the wake is past
    the limit and removes the drop.
  - MACHINE-VALIDATION "If something fails" gets the manual commands:
    - `sudo iptables -S INPUT | grep dead-peer-gate` to see leftover
      rules;
    - the delete loop;
    - `sudo rtcwake -m disable`.

## 4. Security

- **No new privileges in the watcher.** It already runs `ip`, `ping` and
  `wg` as root with a clean environment. The new calls close the lock
  descriptors and use only fixed arguments, plus values that are validated
  first:
  - the gateway, with `is_unicast_ipv4`;
  - the device, with the interface-name regex;
  - the age, digits only.
- **Forcing the fallback:** the fast rule needs a probe failing through the
  tunnel, nothing received, a working uplink and a handshake over 180 s. A
  local user or network attacker who can cause that can already cause it
  for the 90 s rule. The fast rule only shortens detection; it adds no
  power. With the kill switch off, the fallback's unprotected traffic is
  the approved behaviour (PDR-DEAD-PEER-RECOVERY X1).
- **The gate:**
  - one `sudo` at the start, then a root runner with an EXIT trap and an
    uptime-based watchdog;
  - fixed suspend times (240 or 600 s), no user input;
  - a warning on screen before every suspend;
  - the RTC alarm cleared on exit.
- **Log content:** the handshake age and counts only. No keys, no endpoint.

## 5. Performance

- **A healthy pass** starts no process, as today.
- **The resume pass** of an idle WireGuard tunnel now probes once: `ip`,
  `head`, `timeout`, `ping`.
- **A failed WireGuard probe** adds:
  - `ip`;
  - with a gateway, one `ping` of up to 1 s;
  - with the uplink working, at most one `wg show`.

  That sits next to a probe of 2.5–4 s. A failing incident has at most
  about 7 such passes before a rule fires.
- **Detection after a resume:** about 17–34 s from the uplink working,
  against about 100–165 s from the wake-up today. Mid-session it is never
  slower (D4).

## 6. Testing

TDD in `tests/unit/test_tunnel_watch.sh`, in this order:

1. **Harness first:**
   - a guard `ip` in `$W/bin` that records `unplanned`;
   - a `tw_uplink_ok` stub, overridden after sourcing, reading a toggle
     file `$W/uplink` (default: working);
   - fast-rule scenarios starting at uptime 1000, so an age of 181 s is
     plausible.
2. **Existing tests updated** (they change with D3), with their new counts
   named in the PR:
   - "age read only once the OpenVPN rule holds" now expects a read per
     failed pass while the uplink works, and none while it doesn't;
   - the unknown-age tests keep exactly one warning, at the 90 s point;
   - "wgproton0 gone, no handshake read" stays as it is (the no-link path).
3. **A failing fast-rule test:** age 181 s. An age of 150 s or less would
   pass by accident.
4. **The other cases:**
   - **Fires:** two eligible failures 15 s apart → dead, with the fast
     rule's line, logged once.
   - **Thresholds:** age exactly 180 s; age equal to `W_NOW` (eligible)
     and `W_NOW + 1` (not); a future epoch.
   - **Timing:** one failure only; a second failure under 15 s later keeps
     the first time; exactly +15 s fires; a gap of +40 s after a resume
     starts over.
   - **The uplink:** not working at the first failure and working at the
     second → not dead, dead one pass later; not working at the second;
     a default route through `W_IF`; no `via`.
   - **Starts over:**
     - something received between the failures;
     - a probe success between them;
     - an idle `rc=0` pass between them;
     - `rc=2` between them;
     - an eligible, an ineligible, then an eligible failure.
   - **The age:**
     - unknown at either failure;
     - unknown, then `wg` recovers within 60 s (still blocked) and after
       (eligible);
     - a clock step between the failures.
   - **Not for:** the no-link path, an already-recovering session, an
     OpenVPN session.
   - **Against the 150 s rule:** ages of 160 and 170 s throughout give dead
     at 90 s by the current rule.
   - **Mid-session:** a fresh handshake ageing past 180 s fires the fast
     rule before 90 s.
   - **Resume:**
     - an idle WireGuard tunnel is probed in the resume pass, and an idle
       OpenVPN one isn't (one pair, two protocols);
     - a WireGuard tunnel that received packets isn't probed;
     - a resume while the uplink isn't working takes three passes.
   - **Age reads:** at most one `wg show` per pass (counted in
     `$W/hs_calls`); a cached age isn't reused in the next pass.
   - **Recovery:**
     - with the kill switch on, the fast rule gives `reconnecting`, never
       `fallback`;
     - a failed reconnect after it follows the 60 s backoff.
   - **Log:** the current rule's message gains the age for WireGuard only.
5. **The resume probe** (D4).
6. **Gate static tests:**
   - the refusals (OpenVPN, no `mem`, `resume` with the kill switch on);
   - the warning lines come before `rtcwake`;
   - the watchdog reads `/proc/uptime` and no `waited +=` remains;
   - the EXIT trap has `rtcwake -m disable`.
7. **Then the gate code.**

Before each push: `shellcheck -S warning` (0.12, as CI) and
`shfmt -i 4 -ci -sr`.

**Live:** after `./install.sh`, Doctor Hubert runs `resume`,
`resume-healthy`, `idle` and `off`. They are recorded in §14 with their
numbers.

## 7. Delivery and docs

One issue (#392) and one PR: the watcher change, the unit tests, the gate
modes and the docs. The PR stays draft until the live runs pass.

- **README:** the dead-peer recovery section gets "after a suspend,
  WireGuard recovers within about a minute".
- **CHANGELOG** (Unreleased): "WireGuard: a dead tunnel after a suspend is
  detected in about 20–35 s (handshake older than 180 s on two failed
  checks with the uplink working)".
- **MACHINE-VALIDATION §14:**
  - the two modes, their warnings and the suspend times;
  - a row per run (date, mode, `Tw`/`T0`/`T1`/`T2`, result);
  - the "doesn't wake" recovery.
- **Handoff:** `docs/implementation/SESSION-HANDOFF-392-wireguard-resume-<date>.md`
  (CI requires one per PR).

## 8. Deviations from the PRD

- **X1, stricter uplink check.** The PRD's F1 asks for "a default route
  exists" at both failures. The PDR asks for more: the default route's
  gateway must answer one ping through the uplink.
  - **Why:** after a resume, NetworkManager may keep the old route while
    Wi-Fi re-associates. A fast "dead" then would reconnect against a dead
    link, fail, and wait out the 60 s backoff. That is slower than today,
    and unprotected with the kill switch off.
  - **Cost:** a gateway that never answers pings disables the fast rule.
    The 90 s rule still applies.
  - **Measuring:** criterion 1 is then measured from the uplink working,
    not from the route's return. That is the same moment or later.

- **X2, live gate after the first runs (Doctor Hubert, 2026-12-23).** This
  laptop suspends with s2idle, which woke after 17 s and 359 s instead of
  240 and 600 s, and its phone hotspot stopped passing traffic after the
  10-minute sleep.
  - The resume modes sleep deep for the run (the root runner switches
    `/sys/power/mem_sleep` and puts it back on every exit; the watchdog
    does too) and refuse a machine without deep sleep.
  - `resume-healthy` sleeps 240 s, not 600 s, and both modes keep the
    15-minute watchdog. 240 s still ages the handshake past 180 s.
  - Both refuse to start when the network doesn't carry traffic, and an
    uplink that never returns after the wake is reported as the network's
    fault.
  - The runner measures how long the machine really slept and calls an
    early wake an invalid run.

## 9. Requirement trace

| PRD | PDR |
| --- | --- |
| F1 fast rule | D1, D2, X1 |
| F2 current rule unchanged | D1 (step 4), D3 |
| F3 unknown stays unknown | D2, D3 |
| F4 probe at once after a resume | D4 |
| F5 log | D5 |
| F6 no new setting | D1 (constant) |
| F7 status unchanged | D1 (backoff, kill switch), D5 |
| Criterion 1 | D4, D6 `resume` |
| Criterion 2 | D6 `resume-healthy` |
| Criteria 3, 5 | §6 live (`idle`, `off`) |
| Criterion 4 | D1, D4 |

## 10. Agent Review (2026-12-22, v0.1)

| Agent | Score | Main findings, all applied in v0.2 |
| --- | --- | --- |
| architecture-designer | 4.0 | The no-link and `rc=2` paths didn't clear `W_FAST_AT`; a stale default route makes "route exists" a weak uplink signal (X1) |
| security-validator | 3.8 | Watchdog stops during a suspend; sudo may prompt after the wake (root runner, uptime watchdog); clear the RTC alarm; refuse a tunnel default route |
| performance-optimizer | 3.5 | D4's ranges mis-derived (now 17–34 s); reconnect is 2–15 s; say which moment the 60 s covers |
| test-automation-qa | 3.5 | Fake uptime from 0 makes ages implausible (start at 1000); a guard `ip`; name the changed tests; more edge cases; TDD order; T0 definition |
| code-quality-analyzer | 3.5 | `tw_fast_check` returns 0; a pass counter instead of a timestamp cache; `10#` and empty guards; the unknown warning stays at the 90 s point |
| documentation-knowledge-manager | 4.2 | State what a <15 s second failure does; reconcile the numbers; justify the plausibility test; a docs plan; the clock-step test |

Not applied: the security review's 30 s grace case for D4. 41 never runs
for WireGuard, so `in_restore_grace` never holds (X3).

## 11. Approval

Approved 2026-12-22 by Doctor Hubert (v0.2), including X1.
