# PDR: Retry at once when the uplink returns during a recovery

**Document Version**: 0.2 (revised after the six-agent review; approved)
**Date**: 2026-12-23
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-23 by Doctor Hubert (v0.2), with deviations X1–X3
**PRD**: `docs/implementation/PRD-UPLINK-RETRY-2026-12-23.md` (approved 2026-12-23, v0.2)
**Issue**: #395
**Builds on**: PDR-WIREGUARD-RESUME-2026-12-22 (D1, D2, X1, X2), PDR-DEAD-PEER-RECOVERY-2026-12-20 (D4)

---

## 1. Summary

The watcher's uplink check gets three answers instead of two:

- **up:** proven to work;
- **down:** proven gone;
- **unknown:** neither can be proven.

Recovery uses them as follows:

- "down" seen while waiting, followed by "up", makes the next attempt due
  at once;
- an attempt is skipped while the network is proven down;
- a failure the network caused keeps the backoff where it was;
- only "up" counts for the fast rule (#392). That fixes it with the kill
  switch on.

| Part | File | What changes |
| --- | --- | --- |
| Uplink check | `src/vpn-tunnel-watch` `tw_uplink_state` (new), `tw_uplink_ok` | up / down / unknown: route, ping, then iputils `arping` |
| `arping` found | `src/vpn-tunnel-watch` `tw_find_arping` (new, run from `tw_setup`) | `TW_ARPING`: a trusted iputils `arping`, or empty |
| Recovery | `src/vpn-tunnel-watch` `recover_attempt` | Waiting check, skip while down, no-network failures, the floor |
| Memory | `src/vpn-tunnel-watch` | `W_UPLINK_DOWN`, `W_LAST_ATTEMPT_END`, `W_LAST_ATTEMPT_AT` |
| Live gate | `tests/live/dead-peer-gate.sh` | `uplink-off`, `uplink-on`: Wi-Fi off and on during a recovery |
| Docs | §7 | README, CHANGELOG (Added, Changed, Fixed), MACHINE-VALIDATION §14, the handoff |

## 2. Findings that shape the design (code, 2026-12-23)

- **`recover_attempt`** (called each pass while `W_ACTION=recover`):
  1. it returns while `W_NOW < W_NEXT_TRY`;
  2. then come the gates (the setting, a speedtest, the server route, the
     grace);
  3. then the kill switch step (`tw_kill_switch_enabled`, refreshed when
     on, `reconnecting` or `fallback`);
  4. then `W_ATTEMPT++` and the attempt;
  5. rc 0 clears the next try, and rc 75 takes the attempt off the count
     again;
  6. any other rc advances `W_BACKOFF_IDX` and sets the next try with
     `${BACKOFF[W_BACKOFF_IDX]:-${BACKOFF[-1]}}`.
- **The fallback** (tunnel routes down, kill switch off) is done by the
  attempt's `vpn-manager cleanup`, not before it.
- **Where a recovery ends or starts over:**
  - `tw_adopt` (`src/vpn-tunnel-watch:318`);
  - "passing traffic again" (`:421`);
  - the resume branch (`:344`), which clears `W_NEXT_TRY` and the backoff;
  - the take-over (`:377`, sets `W_RECOVERING=1` and keeps the backoff);
  - the watcher's exit.
- **The kill switch's OUTPUT chain** drops an ICMP echo to the gateway.
  ARP isn't filtered.
- **`vpn-kill-switch is-enabled`** is a bash script plus two `iptables`
  calls, and can wait on the xtables lock. Today it is read only when an
  attempt is due, and with no timeout.
- **iputils `arping`:** `-c1 -w1` exits 0 on a reply. `-V` prints
  "arping from iputils …". Another `arping` (Thomas Habets', busybox)
  prints something else, may exit non-zero on `-V`, and takes other
  options.
- **`set -e`:** `path=$(command -v arping)` exits the watcher when nothing
  is found, unless guarded.
- **Wi-Fi:** as root, `nmcli radio wifi off`/`on` needs no polkit. A
  soft-blocked radio also needs `rfkill unblock wifi`. After `on`,
  NetworkManager rejoins the known network by itself, and the gateway can
  change (re-read it, don't cache it).
- **Tests:**
  - `steps` stubs `tw_uplink_ok` from `$W/uplink_down`;
  - `recover` stubs the gates and `tw_reconnect`, and sets `KILL_SWITCH`;
  - `uplink_says` runs the real `tw_uplink_ok` with fake `ip` and `ping`,
    with `KILL_SWITCH` and `REAL_HOME` unset (so a real kill switch read
    there exits 127 and counts as "off").

## 3. Decisions

### D1 The uplink check: up, down, unknown (PRD R1; X1)

New `tw_uplink_state` prints `up`, `down` or `unknown` and always returns
0. It decides in this order:

1. **The route.** Take the first default route's `via` and `dev`.
   - No default route, or one without `via`: **down**. The connector
     refuses without a default route, and nothing can be sent.
   - `dev` equal to `W_IF`, or values that fail validation: **unknown**.
     This proves nothing about the uplink.
2. **The ping.** One ping through `dev`, as today. If it answers: **up**.
3. **ARP.** If `TW_ARPING` is empty: **unknown**. Otherwise one
   `timeout 2 "$TW_ARPING" -c1 -w1 -I "$dev" -- "$gw"`, with
   `9>&- 8>&- 200>&-`.
   - **No ARP reply: down.** The gateway isn't on the link, so nothing can
     be routed.
   - **An ARP reply:** the gateway is there but didn't answer the ping.
     The kill switch decides, read through `tw_ks_cached` (D6):
     - kill switch on: **up**, because the kill switch is what dropped the
       ping;
     - kill switch off: **unknown**. It could be a router that blocks ICMP,
       or §14's hotspot that forwards nothing.

`tw_uplink_ok` stays the fast rule's test: `[[ $(tw_uplink_state) == up ]]`.

So the fast rule is unchanged with the kill switch off (the ping decides),
and works with it on (ARP decides). Any doubt is "unknown", never "up".

### D2 `arping` found once, and trusted (PRD R1)

`tw_find_arping` runs from `tw_setup`:

```text
TW_ARPING=""
path=$(command -v arping 2> /dev/null) || return 0
path=$(readlink -f -- "$path" 2> /dev/null) || return 0
trusted_exec "$path" || return 0             # root-owned, not group/other-writable
out=$(timeout 3 "$path" -V 2>&1 9>&- 8>&- 200>&-) || true
[[ $out == *iputils* ]] && TW_ARPING=$path
return 0
```

- **The search path:** `command -v` runs under the watcher's fixed `PATH`
  (`TW_PATH`, system directories only).
- **Trust:** `trusted_exec` checks the resolved file. The "iputils" test
  only identifies the program; it proves no trust.
- **Declared state:** `TW_ARPING=""` is in the STATE block, so tests that
  don't run `tw_setup` see it empty.
- **Privileges:** `arping` runs with the watcher's full root privileges.
  iputils `arping` needs `CAP_NET_RAW`. It is not wrapped in a capability
  bound: that would add a dependency (`setpriv`) for a fixed-argument call
  to a root-owned system binary. Accepted.

### D3 The memory (PRD R3, R6)

New state, declared in the STATE block:

- `W_UPLINK_DOWN` (0/1): "down" seen since the last attempt started.
- `W_LAST_ATTEMPT_AT`: uptime when the last attempt started (0 = none).
- `W_LAST_ATTEMPT_END`: uptime when the last attempt ended (0 = none).

`tw_uplink_note` runs `tw_uplink_state`, sets `W_UPLINK_DOWN=1` on
"down", echoes the state and returns 0.

They are reset in these places:

- `W_UPLINK_DOWN=0` and `W_LAST_ATTEMPT_END=0`: in `tw_adopt`, in
  "passing traffic again", in the resume branch, and at the take-over.
- `W_LAST_ATTEMPT_AT=$W_NOW`: wherever a recovery begins (the fast rule,
  the 90 s rule, the take-over) and in the resume branch.

So X3's "at least one attempt every 300 s" counts from the start of the
recovery. A recovery that begins with no network, after a resume for
example, skips its attempts until the network works, or until 300 s have
passed.

### D4 Waiting, and the floor (PRD R3, R5; X2)

At the top of `recover_attempt`:

```text
if ((W_NOW < W_NEXT_TRY)); then
    st=$(tw_uplink_note)
    [[ $st == up && $W_UPLINK_DOWN -eq 1 ]] || return 0
    ((W_NOW - W_LAST_ATTEMPT_END >= TW_INTERVAL)) || return 0   # the floor
    tw_log INFO "the uplink works again: trying now"
    W_NEXT_TRY=$W_NOW
fi
```

The floor is the minimum gap since the last attempt ended. The gates follow
as today. If one holds the attempt back, the next try stays due, so the
waiting branch isn't entered again and the log line isn't repeated.

**The limit (PRD criterion 3, corrected; X2):**

- An early try needs a "down" seen since the last attempt started, then
  "up" while waiting, then at least one pass since the last attempt ended.
- So a flapping network gives at most one attempt per pass interval after
  each attempt, and each early attempt needs a fresh "down".
- The PRD's "one per two passes" didn't hold once the check before an
  attempt could see "down" itself (the architecture review).

### D5 Before and after an attempt (PRD R2, R4; X1, X3)

After the gates, **before** the kill switch step:

```text
local down_before=$W_UPLINK_DOWN pre post
pre=$(tw_uplink_note)
if [[ $pre == down ]] && ((W_NOW - W_LAST_ATTEMPT_AT < BACKOFF[-1])); then
    tw_log INFO "no network (no default route, or the gateway doesn't answer): not trying now"
    return 0                                  # skipped: not an attempt, next try stays due
fi
[[ $pre == down ]] || W_UPLINK_DOWN=0          # this attempt starts the memory over
```

- **The skip:** while the network is proven down, no attempt runs. The
  connect couldn't work, and skipping saves its cleanup and its minutes.
- **The safety (X3):** an attempt still runs at least every 300 s
  (`BACKOFF[-1]`), "down" or not. So a wrong "down" can never block
  recovery for good.
- **The kill switch step is untouched.** A skipped pass doesn't refresh the
  kill switch or set `reconnecting` or `fallback`.
- **With the kill switch off:** the dead tunnel's routes stay until the
  first real attempt. While the network is down, nothing could go through
  the uplink anyway.

Then the kill switch step, then:

```text
W_ATTEMPT=$((W_ATTEMPT + 1)); W_LAST_ATTEMPT_AT=$W_NOW
tw_reconnect || rc=$?
[[ $rc == 0 || $rc == 75 ]] || post=$(tw_uplink_note)   # before tw_now
tw_now; W_LAST_PASS=$W_NOW; W_LAST_ATTEMPT_END=$W_NOW
```

The outcome:

- **rc 0:** as today, and `W_UPLINK_DOWN=0`.
- **rc 75:** as today (`W_ATTEMPT--`). `W_UPLINK_DOWN=$down_before`, and
  `W_LAST_ATTEMPT_AT` and `W_LAST_ATTEMPT_END` go back to their earlier
  values: nothing is spent.
- **Any other rc:**
  - the delay is computed once: `delay=${BACKOFF[W_BACKOFF_IDX]:-${BACKOFF[-1]}}`;
  - **`post == down`, a no-network failure:** the index is kept. Log
    "attempt N failed with no network; next try in D s (the backoff is
    kept)". `W_UPLINK_DOWN` is already 1 from `tw_uplink_note`, so the
    waiting branch can try again as soon as the network is up.
  - **Otherwise (up or unknown), an ordinary failure:** the index advances,
    as today.
  - `W_NEXT_TRY=$((W_NOW + delay))`.
- **The attempt count** advances for every real attempt, as today, and
  `vpn status` shows it.
- **The first-attempt DNS check** (kill switch off) is unchanged.

**Why "unknown" counts as ordinary:** without proof that the network is
gone, a failure may be the server's, so the backoff advances. A router that
blocks ICMP therefore keeps today's backoff (60, 120, then 300 s) and never
loops every 60 s.

### D6 The kill switch read: once per pass, with a timeout

`tw_ks_cached` returns the kill switch state for this pass (`W_PASS`). It
runs `tw_kill_switch_enabled` at most once per pass, under
`timeout 5` (added in `tw_kill_switch_enabled` itself; a timeout counts as
"off"). D1 reads it only after a failed ping and an ARP reply.

The kill switch step in `recover_attempt` keeps its own read, as today,
once per attempt.

### D7 Log

New lines, all INFO:

- "the uplink works again: trying now";
- "no network (no default route, or the gateway doesn't answer): not
  trying now";
- "attempt N failed with no network; next try in D s (the backoff is
  kept)".

The state file and `vpn status` are unchanged.

### D8 Live gate (PRD tests)

Two new modes in `tests/live/dead-peer-gate.sh`, for WireGuard and
OpenVPN: `uplink-off` (the kill switch off) and `uplink-on` (turned on for
the run, as `on`).

**Refusals.** The gate refuses to start when any of these holds:

- `nmcli` is missing, or NetworkManager doesn't answer;
- the default route's device isn't Wi-Fi (`nmcli -t -f DEVICE,TYPE
  device`); no answer counts as "not Wi-Fi";
- the network isn't usable now: the gateway answers a ping and HTTPS works,
  the same check as the resume modes;
- `SSH_CONNECTION` or `SSH_TTY` is set, since the run would cut the session;
- another gate's watchdog, or a reconnect, is running.

**Warning.** It prints first: "Wi-Fi goes off for up to 200 s: this
machine loses the network (SSH, Tailscale, this session) until it is back.
If it doesn't come back: sudo rfkill unblock wifi; sudo nmcli radio wifi
on".

**The root runner.** One process, started with `sudo` before any change:

1. Drop the server's replies (tagged INPUT rules). Wait up to 240 s for
   `fallback` (off) or `reconnecting` (on).
2. Note the reconnect log's size, then `nmcli radio wifi off`. Wait up to
   180 s for a "no network" line (a skip or a no-network failure) after
   that point.
3. 20 s later: `rfkill unblock wifi`, then `nmcli radio wifi on`, then
   remove the drop. Wi-Fi is off at most 200 s.
4. Poll every 0.5 s, re-reading the default route each time:
   - `T0`: the gateway answers (ping, or ARP when the ping is dropped with
     the kill switch on). Limit 120 s, after which the run is invalid: the
     network, not the watcher.
   - Whether an attempt was running at `T0` (an "Attempting reconnect" line
     with no result yet). If so, the run is invalid ("an attempt was
     running; run again").
   - `T1`: the first "Attempting reconnect" after `T0`. Limit 60 s.
   - `T2`: `connected` with a new session. Limit 120 s.
5. Print everything on stdout.

The runner's EXIT trap runs, in this order:

1. `rfkill unblock wifi`, then `nmcli radio wifi on`, each under
   `timeout 10`;
2. remove the drop;
3. put the kill switch back;
4. mark the run done.

**The gate's main shell** (`run_uplink`, as `run_resume`) judges the
measurements. The run passes when all of these hold:

- the log has "the uplink works again" after `T0`. Without the feature
  there is no such line, so a natural timer can't pass for it;
- `T1 - T0 <= 30 s`: up to 15 s to the next pass, the checks (up to about
  5 s), and the gate's 0.5 s polling and the log write;
- the no-network failures, if any, said "the backoff is kept";
- the tunnel is back, with traffic through it and DNS resolving;
- with the kill switch on, no IPv4, IPv6 or DNS left outside the tunnel
  while reconnecting (the `on` mode's checks, reused, not copied).

**Time budget:** 240 + 180 + 20 + 120 + 60 + 120 = 740 s.

### D9 Watchdog

The existing uptime watchdog gets a 20-minute limit in the uplink modes.
After the limit it runs `rfkill unblock wifi; nmcli radio wifi on` up to
six times, 10 s apart, each under `timeout 10`, until Wi-Fi is on.

The run's done flag disarms it, as today: a finished run's watchdog never
touches Wi-Fi.

The radio must be on before a run (the network has to work), so "on" is
the earlier state, and the gate restores that.

## 4. Security

- **`arping`** runs as root and must pass three checks:
  - found under the fixed system `PATH`, symlinks resolved;
  - root-owned and not writable by group or others (`trusted_exec`);
  - identified as iputils.

  It gets fixed options, a validated device and gateway, `--` before the
  gateway, a timeout, and the descriptors closed. It sends one ARP request
  on the local link, with no capability bound (accepted, D2).
- **The kill switch is unchanged.** With it on, no IP packet leaves outside
  the tunnel, and ARP carries nothing of the user's.
- **Someone on the local link answering or not answering ARP:**
  - answering for a dead gateway, with the kill switch on, gives "up". At
    most one early attempt per "down" seen, then ordinary failures and the
    backoff advances. It can't cause a fallback with the kill switch on.
  - not answering gives "down", so attempts are skipped. That is limited
    by the 300 s safety (X3), and someone who can do this can already
    jam the link.
- **The fallback** happens only in a real attempt (kill switch off), as
  today. A skipped pass never brings it forward, and a no-network failure
  doesn't change its timing.
- **The gate:**
  - one `sudo` before any change, and refusing to run over SSH;
  - an EXIT trap with Wi-Fi first;
  - an uptime watchdog that retries Wi-Fi and is disarmed by a finished
    run;
  - Wi-Fi off for at most 200 s by design.

## 5. Performance

- **A healthy pass** starts no process.
- **A waiting pass**, once per pass:
  - one `ip`;
  - one `ping` under `timeout 2`, which with the kill switch on is always
    dropped and burns its wait;
  - if the ping fails and `arping` is trusted, one `arping` under
    `timeout 2`;
  - if ARP answers, one kill switch read (a bash script plus two
    `iptables`) under `timeout 5`.

  That is about 1 to 3 s, so the 15 s cadence holds (`tw_loop` sleeps the
  rest).
- **The fast rule** after a failed probe: the same check. The kill switch
  read is cached per pass, so it runs at most once per pass.
- **Around an attempt:** two checks, next to a connect of seconds to
  minutes.
- **While the network is proven down:** no attempts at all (skipped), only
  the checks. Before, there was a futile connect every 60–300 s.
- **After the network returns:** the next attempt comes within one pass
  plus the checks. A drop shorter than a pass that falls between two checks
  isn't seen, and the backoff applies as today.

## 6. Testing

TDD, in `tests/unit/test_tunnel_watch.sh`. D1 and D2 are independent of
D3–D5 and go first.

**1. The real `tw_uplink_state`**, extending `uplink_says` with fake `ip`,
`ping` and `arping`, `TW_ARPING` set, and a `tw_ks_cached` stub. This
makes the ARP path really run.

| Case | State | Also asserted |
| --- | --- | --- |
| No default route | down | — |
| A route with no `via` | down | — |
| Route through `W_IF` | unknown | — |
| Invalid route values | unknown | — |
| The ping answers | up | no `arping`, no kill switch read |
| The ping fails, `TW_ARPING` empty | unknown | — |
| The ping fails, ARP silent | down | — |
| The ping fails, ARP answers, kill switch on | up | exactly `-c1 -w1 -I <dev> -- <gw>` |
| The ping fails, ARP answers, kill switch off | unknown | — |

- `timeout` and the closed descriptors on the ARP line;
- the kill switch read at most once per pass.

**2. `tw_find_arping`**, with fake binaries on `PATH`:

| Fake `arping` | `TW_ARPING` |
| --- | --- |
| iputils `-V` | its path |
| Another `-V`, exiting 1 | empty (and the watcher doesn't exit) |
| None | empty |
| Not root-owned | empty |
| A symlink to a trusted iputils | the resolved path |

**3. The fast rule:**

- with the kill switch on: the ping fails, ARP answers → eligible, dead
  after two failures (the #392 fix);
- with the kill switch off and only ARP answering → not eligible;
- the existing fast-rule tests stay green.

**4. Recovery**, with `$W/uplink` holding `up`, `down` or `unknown` (the
stub's answer), changed between passes and inside the `tw_reconnect` stub,
and each call traced. Failing tests first:

- **Skip:**
  - due, the uplink down → skipped: no attempt, no kill switch step, next
    try still due, the memory set;
  - down for 300 s → an attempt runs anyway (X3).
- **Return:**
  - waiting, the memory set, then up → "the uplink works again" and an
    attempt in that pass;
  - "unknown" never triggers one.
- **The floor:** an early try less than one pass after the last attempt
  ended → waits for the next pass.
- **No-network failure:** down after a failed attempt → the index is kept,
  next +60 s, the log says so, and the attempt is counted (`att=`).
- **Ordinary failures:**
  - up or unknown after a failed attempt → the index advances (60, 120,
    300 s);
  - unknown throughout → today's backoff exactly.
- **Flapping** (the uplink keyed on the time: down in some windows, up in
  others) → at most one attempt per pass after each attempt ended. Each
  early attempt needs a fresh "down".
- **A gate holding the early try** (a speedtest) → still due at the next
  pass, the log line once.
- **rc 75** → no attempt counted; the memory and both times back as
  before.
- **rc 0** with the check before the attempt down → recovered, the memory
  cleared.
- **Check counts:** one per waiting pass, one before an attempt, and one
  after a failed one.
- **The kill switch on** → `reconnecting` on a real attempt, never
  `fallback`; a skipped pass sets neither.
- **The first-attempt DNS check** (kill switch off) still runs after a
  no-network failure.

**5. Resets**, through `steps`/`pass`: the memory set, then each event,
then a waiting pass with the uplink up → no early try. The events are
adoption, "passing traffic again", a resume, and the take-over.

**6. Gate static tests:**

- the modes and every refusal (including SSH);
- the warning before `nmcli radio wifi off`;
- the EXIT trap's order (Wi-Fi first) and `rfkill unblock`;
- the watchdog's Wi-Fi retries and its 20-minute limit;
- the runner holds no `sudo`;
- "the uplink works again" is required.

**7. Then the gate code,** and a sandbox dry run with fake `nmcli`,
`rfkill`, `iptables`, `ping` and `arping`. It checks that Wi-Fi is turned
back on when the runner gets TERM.

Before each push: ShellCheck 0.12 with `-S warning`, and
`shfmt -i 4 -ci -sr`.

**Live** (Doctor Hubert, §14): after `./install.sh`, `idle` first, then
`uplink-off` and `uplink-on` on WireGuard, then `off` and `on` for
regression.

## 7. Delivery and docs

One issue (#395) and one PR. The PR stays draft until the live runs pass.

- **README:** the dead-peer section:
  - "with no network, the watcher waits instead of failing attempts, and
    tries again as soon as the network works";
  - the fast rule works with the kill switch on.
- **CHANGELOG:**
  - Added: the retry when the network returns.
  - Changed: no attempts while the network is proven gone (at least one
    every 5 minutes), and failures it caused don't grow the backoff.
  - Fixed: the fast rule never fired with the kill switch on (#392).
- **Code comments** at `BACKOFF` and the new state.
- **MACHINE-VALIDATION §14:**
  - the two modes, their warning and refusals;
  - "If something fails": `sudo rfkill unblock wifi; sudo nmcli radio wifi
    on`;
  - a row per run.
- **No new dependency:** `arping` is part of `iputils`, which already
  provides `ping`. Only the gate needs `nmcli` and `rfkill`.
- **Handoff:** `docs/implementation/SESSION-HANDOFF-395-uplink-retry-<date>.md`,
  which CI requires per PR (`git add -f`).

## 8. Deviations from the PRD

- **X1, three answers instead of two (R1, R2).**
  - **The PRD says:** use `arping` only when the ping fails with the kill
    switch on; a failure with the uplink down before or after the attempt
    keeps the backoff; the attempt runs anyway.
  - **The PDR does instead:**
    - `arping` runs whenever the ping fails, to tell "down" from
      "unknown";
    - the kill switch is read only when ARP answers;
    - only a proven "down" keeps the backoff, and "unknown" counts as
      ordinary;
    - while the network is proven down, attempts are skipped.
  - **Why:**
    - with the kill switch on and no usable `arping`, every ping fails.
      The PRD's rule would then never grow the backoff, and a dead server
      would be retried every 60 s forever (the performance review);
    - a router that blocks ICMP would do the same with the kill switch
      off;
    - and an attempt that can't work costs its cleanup and its minutes.
- **X2, the limit (criterion 3).**
  - **The PRD says:** at most one attempt per two passes.
  - **The PDR does instead:** an early attempt needs a fresh "down", then
    "up", and at least one pass since the last attempt ended.
  - **Why:** the PRD's bound didn't hold once the check before an attempt
    could see "down" itself. The PRD's R4 "next pass" path could also chain
    attempts. It is replaced by the waiting branch and the floor.
- **X3, a safety attempt every 300 s while "down".** This is new. A wrong
  "down" can never block recovery for good.
- **Implementation notes (2026-12-23, after the implementation reviews).**
  These are narrower than D1 and D8, and need no new approval:
  - **Fewer cases count as "down".** A default route without a gateway
    (`via`) counts as **unknown**, not down: a point-to-point uplink (ppp,
    wwan) has none and works. So do an `arping` error (2) or timeout (124),
    and no ARP reply on a link that doesn't use ARP (`IFF_NOARP`). Only no
    default route at all, or exit 1 ("no reply") on an ARP link, proves the
    network gone.
  - **The uplink gate modes run in the user's shell**, not a root runner.
    There is no suspend, so the sudo keepalive stays valid.
  - **The restore** turns Wi-Fi on first, retrying until NetworkManager
    says it is enabled. While it isn't, the run isn't marked done, so the
    watchdog stays armed and retries it.

## 9. Requirement trace

| PRD | PDR |
| --- | --- |
| R1 the uplink check | D1, D2, D6, X1 |
| R2 no-network failures | D5, X1 |
| R3 waiting | D3, D4 |
| R4 a return during an attempt | D5 (`post`), D4 |
| R5 the limit | D4, X2 |
| R6 reset | D3 |
| R7 both protocols, both kill switch states | D1, D8 |
| R8 status, setting | D7 |
| Criterion 1 | D4, D8 |
| Criterion 2 | D1, §6 step 3 |
| Criterion 3 | D4, D5, X2 |
| Criteria 4, 5 | §5, §6 live |

## 10. Agent Review (2026-12-23, v0.1)

| Agent | Score | Main findings, applied in v0.2 |
| --- | --- | --- |
| architecture-designer | 4.0 | The limit didn't hold: the pre-check's "down" arms an early try, and R4 chains (the floor, X2); `is-enabled` without a timeout on every failed ping (D6); don't skip attempts on a possibly wrong "down" (X3's safety) |
| security-validator | 4.2 | `arping` trust (`trusted_exec`, symlinks resolved, `-V` under a timeout); the gate's Wi-Fi: retries, `rfkill`, the done flag, the trap's order; ARP abuse both ways |
| performance-optimizer | 4.0 | No `arping` with the kill switch on froze the backoff (X1); a futile attempt while down (the skip); the kill switch read cached and timed out |
| test-automation-qa | 3.5 | The gate's false green by the natural timer ("the uplink works again" required); the budget; T1 and a running attempt; time-keyed uplink answers; more cases |
| code-quality-analyzer | 3.5 | Keep the `BACKOFF[-1]` fallback; `local`s; `set -e` in `arping` discovery; the stub that left the ARP path untested; the post-check before `tw_now` |
| documentation-knowledge-manager | 4.2 | The R4 limit gap and `-q` against the PRD; the gate's limits and invalid runs; "Changed" in the CHANGELOG |

## 11. Approval

Approved 2026-12-23 by Doctor Hubert (v0.2), including X1–X3.
