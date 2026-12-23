# PRD: Retry at once when the uplink returns during a recovery

**Document Version**: 0.2 (revised after agent review; approved)
**Date**: 2026-12-23
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-23 by Doctor Hubert (v0.2), with the recommended answers to all six open questions
**Issue**: #395
**Related**: #392 (PR #394, PRD/PDR-WIREGUARD-RESUME-2026-12-22), PRD/PDR-DEAD-PEER-RECOVERY-2026-12-20

---

## 1. Executive Summary

### Problem Statement

When the network itself is gone, every reconnect attempt fails. The watcher
then backs off: it waits 60 s, then 120 s, then 300 s between attempts
(`BACKOFF` in `src/vpn-tunnel-watch`). It doesn't notice when the network
comes back, so the VPN can stay down for **up to 5 more minutes** after the
network works again:

- **Kill switch off:** traffic goes over the uplink, **not protected**, the
  whole time.
- **Kill switch on:** traffic stays blocked the whole time.

This happened in every suspend run on 2026-12-22 and 23 (MACHINE-VALIDATION
§14). The phone hotspot passed nothing for minutes after the wake. The
attempts failed after 60, 120 and 300 s, and the backoff reached 300 s even
though no server had been tried on a working network. Each time Doctor
Hubert reconnected by hand once the network was back.

### A gap found while writing this: the uplink check and the kill switch

`tw_uplink_ok` (#392) tests the uplink with one ping to the default
gateway. The kill switch's OUTPUT chain drops that ping (`src/vpn-kill-switch`).
The chain accepts, in order:

1. loopback;
2. ESTABLISHED and RELATED traffic;
3. the VPN server's ports;
4. the tunnel;
5. `tailscale0`;
6. libvirt's network;
7. DHCP.

Everything else is dropped, and an echo request to the gateway is new
traffic. So:

- **The fast rule (#392) never fires with the kill switch on.** Detection
  falls back to the 90 s rule. That is never slower than before #392, but
  the gain is lost. The unit tests stub `tw_uplink_ok`, so they couldn't
  see this.
- **The retry this PRD asks for** needs an uplink check that works with the
  kill switch on.

ARP isn't IP traffic: iptables doesn't see it, and the project uses no
arptables or nftables ARP rules. `arping`, from the same `iputils` package
as `ping`, asks the gateway for its hardware address through the uplink's
device. That works whatever the kill switch does.

An ARP reply proves less than a ping, though: it shows only that the
gateway is on the link. After a suspend the hotspot answered ARP while it
forwarded nothing (§14). The ping is what kept the fast rule from firing
then. So the ping stays first, and ARP is used only where the ping can't
pass.

### Proposed Solution

1. **The uplink check works with the kill switch on.** It pings the gateway
   as today. If the ping fails and the kill switch is on, one `arping`
   decides instead. This fixes the fast rule with the kill switch on.
2. **Failures with no network don't count against the server.** An attempt
   made while the uplink wasn't working (before or after it) doesn't
   advance the backoff.
3. **Retry when the uplink returns.** While waiting for the next try, each
   pass checks the uplink. When it has been down and works again, the next
   attempt is due at once.

### Success Criteria

1. **Quick return.** The network comes back while the watcher is waiting to
   retry. The next attempt starts within **one pass (15 s) plus the check**
   of the uplink working, instead of up to 300 s later. It holds with the
   kill switch on and off, for WireGuard and OpenVPN.
2. **The fast rule with the kill switch on.** A WireGuard peer that died
   during a suspend is found by the fast rule with the kill switch on, as
   it is with the kill switch off.
3. **No storm.** A network that keeps dropping out causes at most one
   attempt per two passes (30 s). The backoff never grows from failures
   with no network. A dead server on a working network keeps today's
   backoff: 60, 120, then 300 s.
4. **No cost when healthy.** A healthy pass still starts no process.
5. The §14 runs (`off`, `on`, `idle`) still pass.

## 2. Background & Context

- **Recovery today:** `watch_step` returns `recover` while recovering.
  `recover_attempt` returns at once until `W_NEXT_TRY` is due. Then it runs
  the gates: the setting, a speedtest, the server route, the grace, the
  kill switch. Then the attempt (`attempt_reconnect`: `vpn-manager cleanup`,
  then `vpn-connector custom`), which can take minutes.
  - A failure advances `W_BACKOFF_IDX` and sets the next try 60, 120 or
    300 s later.
  - A success clears the next try.
  - Ten minutes connected resets the backoff.
  - A resume (`SUSPEND_GAP`) clears the next try and the backoff.
  - Another reconnect running (rc 75) costs no attempt.
- **Why an attempt fails with no network:** the connector refuses to set up
  WireGuard without a default route, and OpenVPN can't reach any server
  ("Network is unreachable"). Neither tells the watcher why.
- **50-vpn-reconnect** (a root NetworkManager dispatcher hook) already runs
  on `up` and `connectivity-change`. It reconnects only with the kill
  switch on and `AUTO_RECONNECT` on, and it shares `reconnect.lock` with
  the watcher, which gets rc 75 when 50 holds the lock.
- **The uplink check (#392, X1):**
  - takes the default route's `via` and `dev`, both validated;
  - pings once through `dev`, with the lock descriptors closed;
  - is used only by the fast rule, after a failed probe.
- **`arping` here:** iputils 20250605, root-owned, no file capabilities.
  The watcher runs as root, so it has `CAP_NET_RAW`. Thomas Habets'
  `arping` is a different program with different options (`-w` is in
  microseconds). On Arch it conflicts with iputils, but another machine
  could have it.
- **DHCP under the kill switch:** UDP 68 to 67 is allowed out, and replies
  come in on INPUT, so the kill switch needs no change for the uplink to
  come back.

## 3. Requirements

### Functional

- **R1 The uplink check.** `tw_uplink_ok` keeps its route parsing and
  validation, and its ping.
  - **When the ping fails and the kill switch is on**, it asks the gateway
    once with `arping -c1 -w1 -I <dev> -- <gateway>`, with the same
    validation and closed descriptors. A reply means the uplink works.
  - **Only the iputils `arping`** is used. The watcher checks once, at
    start, that `arping -V` names iputils. Any other `arping`, or none,
    means no ARP check: the uplink then counts as down when the ping fails,
    which is today's behaviour.
  - The kill switch state is read only when the ping has failed.
- **R2 What a failure says about the uplink.** Around each attempt the
  watcher runs the uplink check twice:
  - **just before** it (after the gates);
  - **just after** a failure.

  rc 75 ("another reconnect is running") is not a failure here. If either
  check finds the uplink down, the failure is a **no-network failure**:
  - it counts as an attempt (shown in `vpn status`);
  - it does **not** advance the backoff index;
  - the next try is the current step (60 s at first).

  If both checks find the uplink working, the failure is an ordinary one
  and the backoff advances as today.
- **R3 Waiting.** While recovering and waiting for the next try, each pass
  runs the uplink check.
  - It remembers whether the uplink was seen **down** since the last
    attempt started: before or after it, or while waiting.
  - When the check then finds it **working**, the next try is due now, and
    the watcher logs "the uplink works again: trying now".
  - The attempt goes through every gate as usual. The "seen down" memory is
    cleared only when an attempt actually starts, so a gate that holds the
    attempt back (a speedtest, for example) loses nothing.
- **R4 A return during an attempt.** The uplink can be down just before an
  attempt and working just after it fails. That failure is a no-network
  failure, and since the uplink now works, the next try is due at the next
  pass. A drop and return wholly inside one attempt can't be seen, and the
  attempt's own result stands.
- **R5 The limit.** An early try needs the uplink to have been seen down
  and then working. Checks happen at most once per pass, so a flapping
  uplink causes at most one attempt per two passes (30 s). An early attempt
  that fails while the uplink works is an ordinary failure, so the backoff
  advances: a gateway that answers but forwards nothing (§14's hotspot)
  wastes one attempt per return.
- **R6 Reset.** The "seen down" memory is cleared wherever a recovery ends
  or starts over:
  - adopting a session (`tw_adopt`);
  - the tunnel passing traffic again;
  - a resume (`SUSPEND_GAP`);
  - the watcher stopping.

  A take-over (`tw_failed_reconnect_recent`) starts with it cleared.
- **R7 Both protocols and both kill switch states.**
- **R8 Status and setting unchanged.** `vpn status` already shows the
  attempt and "next try at …", rewritten after each attempt. No new
  setting: it is part of `DEAD_PEER_RECOVERY`.

### Non-functional

- **Cost:**
  - A healthy pass starts no process.
  - While waiting to retry: each pass runs one `ip`, one `ping` of up to
    1 s, and, with the kill switch on and the ping failing, one
    `kill-switch is-enabled` and one `arping` of up to 1 s.
  - Around each attempt: two such checks.
  - The fast rule with the kill switch on now also reaches the ARP check
    after each failed probe.
- **Security:**
  - `arping` runs as root with fixed arguments and validated values, and
    the descriptors closed, as the ping.
  - It sends only an ARP request on the local link.
  - With the kill switch on, no IP packet leaves outside the tunnel, and
    the kill switch is unchanged.
- **Tests (TDD):**
  - **Unit, with the uplink check, the reconnect and the clock faked:**
    - a failure with the uplink down (before, or after, the attempt) →
      a no-network failure, the backoff index unchanged;
    - the uplink then back while waiting → the attempt in that pass;
    - the uplink down before the attempt and back after it → the next try
      at the next pass;
    - the uplink still down → no early try; each no-network failure 60 s
      apart;
    - both checks up → the backoff advances (a dead server, as today);
    - flapping → at most one attempt per two passes;
    - a gate holding the early attempt back → still due at the next pass;
    - rc 75 → no attempt counted, no marking;
    - the memory cleared on adoption, on traffic, on a resume, and at a
      take-over.
  - **Unit, the real `tw_uplink_ok`, with fake `ip`, `ping`, `arping` and
    kill switch:**
    - the ping answers → no `arping`, no kill switch read;
    - the ping fails, the kill switch off → down, no `arping`;
    - the ping fails, the kill switch on, `arping` answers → up, with
      exactly `-c1 -w1 -I <dev> -- <gw>`;
    - no `arping`, or a non-iputils one (`-V` without "iputils") → down;
    - the descriptors closed.
  - **Unit:** the fast rule fires with the kill switch on when ARP answers
    and the ping doesn't.
  - **Live:** a gate mode that takes the uplink away without a suspend. The
    PDR designs it. For example:
    1. drop the server's replies until the fallback (or reconnecting);
    2. turn Wi-Fi off until an attempt fails;
    3. turn Wi-Fi back on and remove the drop;
    4. measure from the uplink's return to the next attempt and to the
       tunnel back.

    It runs in both kill switch states. A local root watchdog turns Wi-Fi
    back on whatever happens. This session loses its network during the
    run too.

### Out of Scope

- Switching to another server when the same one stays dead.
- Waking the watcher from NetworkManager events (option C below).
- The phone hotspot's own behaviour after a suspend.
- A `vpn doctor` check for `arping`.

## 4. Options Considered

| Option | Notes |
| --- | --- |
| A. The uplink check before, after and between attempts; no-network failures don't advance the backoff (this PRD) | **Recommended.** Inside the watcher, uses the check it already has; at most one pass late. |
| B. Shorter backoff (for example 30 s steady) | Simple, but more failed attempts against a dead server, and still up to 30 s late. |
| C. Let 50-vpn-reconnect's `up` / `connectivity-change` events wake the watcher | Immediate, but NetworkManager says "connected" while the hotspot forwards nothing (§14), so the check is needed anyway. Possible later. |
| ARP only (no ping) | Works under the kill switch, but weaker: it would let the fast rule fire while the hotspot forwards nothing. |
| Allow ICMP to the gateway in the kill switch | A hole in the kill switch for the check's sake; ARP needs none. |

## 5. Risks & Open Questions

### Risks

- **A gateway that answers but forwards nothing** (a captive portal, a
  phone with no data): with the kill switch off the ping can still answer.
  The early attempt fails as an ordinary failure, and the backoff advances.
  That is one wasted attempt per return.
- **With the kill switch on, ARP is the only signal.** The fast rule can
  then fire while the hotspot forwards nothing: the reconnect fails, and
  traffic stays blocked, as it would anyway with the kill switch on.
- **A wrong or missing `arping`:** the ARP check is skipped. The fast rule
  then keeps the kill switch gap on that machine, which is today's
  behaviour.
- **50-vpn-reconnect and the watcher at the same return:** one gets the
  lock, the other rc 75, which is counted as nothing. The test covers that
  rc 75 neither marks nor spends the return.
- **The live test turns Wi-Fi off,** which cuts this session too. The
  watchdog must be a local root process that turns Wi-Fi on again.

### Open Questions for Doctor Hubert (answered 2026-12-23: all as recommended)

1. **The uplink check: the ping first, ARP only when the ping fails and the
   kill switch is on (R1)?** Recommended: yes.
2. **Fix the fast rule's kill switch gap here, or as a separate bug issue
   first?** It's the same one-function change. Recommended: here, with its
   own test and a CHANGELOG "Fixed" entry.
3. **Failures with no network don't advance the backoff (R2)?**
   Recommended: yes.
4. **Retry at the first pass that finds the uplink working, without
   waiting for a second one?** Recommended: one pass. A bounce costs one
   attempt, and R5 limits it.
5. **Both protocols and both kill switch states (R7)?** Recommended: yes.
6. **A live gate mode that turns Wi-Fi off and on, with a local
   watchdog?** Recommended: yes, with the warning shown first, as the
   resume modes do.
