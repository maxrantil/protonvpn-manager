# PRD: Let auto-reconnect tell a wedged tunnel from a recovering one

**Document Version**: 0.2 (draft, revised after review)
**Date**: 2026-12-14
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-14 by Doctor Hubert (v0.2)
**Related Issue**: #308 (follows #294, PDR-RESUME-SERVER-ROUTE D3)

---

## 1. Executive Summary

### Problem Statement

`50-vpn-reconnect` is opt-in (`AUTO_RECONNECT=true` with the kill switch on). It
decides whether to reconnect with `vpn_is_healthy`, which asks two things: does
this tool's OpenVPN run, and is `tun0` administratively up? Neither says whether
traffic passes. That goes wrong in both directions:

1. **Wedged but "healthy"**: after a resume, `tun0` stays UP for about a minute
   while nothing passes (#294 probe). `50` sees "healthy" and does nothing. The
   restart then falls to OpenVPN and to `41-vpn-server-route`.
2. **Recovering but "unhealthy"**: once `41` has restored the server route,
   OpenVPN recovers by itself within seconds, but `tun0` is DOWN meanwhile.
   On the `up` or `connectivity-change` event after (or with) `41`'s restore,
   `50` sees "not healthy" and tears the session down to reconnect (PDR-RESUME-SERVER-ROUTE, D3). Both paths end
   connected, but the user gets an extra full reconnect and its pause.

### Proposed Solution

`50` reconnects only when recovery won't happen by itself:

- **Recovering**: if `41` *successfully* restored the server route within the
  last `AUTO_RECONNECT_GRACE` seconds (default 90) and this tool's OpenVPN
  still runs, `50` skips the reconnect and logs it.
- **Wedged**: when `vpn_is_healthy` says healthy, `50` also probes the tunnel's
  peer through the tunnel (one ping, 2 s at most). If that fails and no grace
  applies, the tunnel counts as unhealthy. An inconclusive probe (no usable
  peer) never causes a reconnect.

`50` acts only on events (as it does today). A wedge that outlasts the grace
period is caught on the next `up` or `connectivity-change` event, not by a
timer.

### Success Criteria

1. After a resume with auto-reconnect on, a tunnel that `41` is recovering is
   not torn down: no extra reconnect within the grace period. That's checked by
   test and by the live check.
2. A tunnel that is UP but passes nothing for longer than the grace period is
   reconnected by `50`.
3. Users without auto-reconnect see no change. This is the default; `41`
   alone handles a resume.
4. The probe adds at most its `timeout` (3 s) to an event in `50`.

## 2. Background

- `vpn_is_healthy` has been `openvpn_is_ours` plus "tunnel up" since #294. It is
  shared with `40-vpn-dns-repair`, which needs only "is ours, is up". This PRD
  does **not** change `vpn_is_healthy`; the data-path check is `50`'s own.
- `41`'s `server-route.times` is a rate-limit record: it also holds failed
  restores (rc 2) and keeps only the last 3 entries. So it can't tell `50` when
  the last *successful* restore was. This PRD adds a dedicated record.
- `50` runs in name order after `40` and `41`, but only on `up` and
  `connectivity-change` for `wl*`, `eth*` and `enp*`. `41` also acts on
  `dhcp4-change`, so a restore and `50`'s next run may come from different
  events.
- `50` refreshes the kill switch (its step 4.5) before the health check; that
  already takes time on each event.

## 3. Requirements

### Functional

- **FR1, the restore record (in `41`)**: after a successful restore (rc 10
  only), `41` writes `/run/protonvpn-manager/server-route.restored` holding the
  epoch seconds, through `rate_write` (mode 600, atomic, in the private run
  dir).
- **FR2, grace (in `50`)**: after `acquire_lock`, `50` reads that record. The
  value is validated like `rate_times` (a plain number, not in the future). If
  it is less than `AUTO_RECONNECT_GRACE` seconds old and `openvpn_is_ours`
  holds, `50` skips the reconnect and logs `Recovering after a server route
  restore; not reconnecting (grace Ns)`. The grace is absolute from the newest
  restore, whether `tun0` is up or down.
- **FR3, ordering with `41`**: the grace check and the probe run after `50`'s
  `acquire_lock`. If `41` holds `server-route.lock` (it is mid-restore), `50`
  waits at most 1 s for it, then goes on.
- **FR4, the data-path probe (in `50`)**: when `vpn_is_healthy` holds, `50` reads
  the tunnel's peer from `ip -4 -o addr show dev tun0` (the `peer` field) and
  checks it with `is_unicast_ipv4`. It then runs
  `timeout 3 ping -n -c1 -W2 -I tun0 <peer> 9>&-` (a fixed PATH).
  - A missing or invalid peer skips the probe, and the tunnel counts as
    healthy (fail open).
  - A failed ping, with no grace, makes the tunnel unhealthy, and the existing
    rules decide (cooldown, max attempts, profile validation).
  - The probe's output is never logged.
- **FR5, configuration**: `AUTO_RECONNECT_GRACE` in the user's config. It is
  whitelisted in the config parser's `grep -E` and `case` like the other keys,
  must match `^[0-9]{1,3}$` and be ≤ 600, and falls back to 90 otherwise. 0
  turns the grace off.
- **FR6, logging**: each decision is logged in `50`'s log (skipped for grace,
  wedged then reconnecting, probe skipped with no peer).

### Non-functional

- **NF1**: no change to `vpn_is_healthy` or `40`. `41` changes only by
  writing the restore record (FR1).
- **NF2**: the probe goes only through `tun0`, to the tunnel's own peer. It
  can't leave outside the tunnel, and with the kill switch on it is subject to
  it like any tunnel traffic. Nothing reaches a third party.
- **NF3**: the root-hook rules apply: fixed paths, inputs validated, reads of
  root-private files only.

### Out of Scope

- Changing what `vpn status` reports.
- Health-checking without auto-reconnect (the default setup).
- A management-interface connection to OpenVPN (`--management`).

## 4. Options Considered

| Option | Wedged detected | Recovering spared | Cost |
| --- | --- | --- | --- |
| **A. Grace after a 41 restore, plus a gateway probe (chosen)** | Yes | Yes | Small; reuses 41's state |
| B. Probe only | Yes | No: a recovering tunnel fails the probe too | Small |
| C. Grace only | No | Yes | Smallest |
| D. The OpenVPN management interface (state query) | Yes | Yes | Large: a new socket, auth, and a change to every connect |

## 5. Risks & Open Questions

- **R1**: Proton's peer may not answer ICMP. The PDR checks this live. If it
  doesn't, the probe falls back to a TCP connect to the pushed DNS server
  (port 53) through `tun0`, or is left out and only the grace remains.
- **R2**: detection is event-driven. With no further event a wedged tunnel
  waits; `41` usually fixes the resume case anyway.
- **Q1**: a default grace of 90 s (one ping-restart, 60 s, plus reconnect
  time). The live check measures it.

## 6. Testing

- **Unit**:
  - grace inside and outside the window (an injectable clock or a record
    path, as in `41`'s tests);
  - a missing, corrupt or future record;
  - a failed restore (rc 2) writes no record;
  - probe success and failure (a fake `ping`), and no usable peer (fail open);
  - config validation.
- **Registration**: the new test scripts go in `unit_tests.sh`
  `focused_suites`.
- **Integration**: the 41-then-50 sequence on one event, with a recovering
  tunnel. No reconnect within the grace period; a reconnect after it while
  still wedged.
- **Live** (MACHINE-VALIDATION): a resume with auto-reconnect on, where the log
  shows the grace skip and no second connect.

## Note after the PDR

The PDR changes FR4's probe target to the VPN gateway from the tunnel's `0.0.0.0/1` route (D1): Proton's `topology subnet` gives `tun0` no peer address. It also adds one grace per incident, tied to the OpenVPN PID (D2). See `PDR-RECONNECT-HEALTH-2026-12-14.md` §6.

## 7. Agent Review (2026-12-14)

general-purpose-agent: 3.5/5 on v0.1. All findings applied in v0.2:

- **Blockers fixed**:
  - a dedicated restore record (`server-route.restored`, rc 10 only) instead
    of the rate-limit file;
  - the probe target is the tunnel peer, and an inconclusive probe never
    reconnects;
  - the grace check and the probe run after `acquire_lock`, with a short wait
    on `41`'s lock.
- **Should-fix applied**: absolute grace, event-driven detection stated,
  config whitelisting, the probe command and its security, the event scope,
  testability.

At the PDR: security-validator, test-automation-qa, architecture-designer.

## 8. Approval

- [x] Doctor Hubert approves the PRD (2026-12-14)
