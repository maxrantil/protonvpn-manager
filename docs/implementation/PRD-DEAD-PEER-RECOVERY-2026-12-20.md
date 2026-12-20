# PRD: Recover from a dead OpenVPN peer instead of blackholing traffic

**Document Version**: 0.2 (revised after agent review)
**Date**: 2026-12-20
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-20 by Doctor Hubert (v0.2), with the recommended answers to all four open questions
**Related Issue**: #373 (related: #294, #308, #227, #374)

---

## 1. Executive Summary

### Problem Statement

When the OpenVPN server stops answering and the uplink still looks fine to
NetworkManager, **all traffic goes into a dead tunnel and nothing recovers it**.
The internet looks dead until the user disconnects by hand, and `vpn status`
still says the VPN is connected.

Seen live on 2026-12-20 on a weak phone hotspot (OpenVPN 2.7 with DCO, kill
switch off, auto-reconnect off):

1. At 10:52 the kernel logged `tun0: PKT ID RX error`. At 11:00:35 it logged
   `tun0: deleting peer ... reason 2`, which means the DCO keepalive expired.
2. OpenVPN kept `tun0` and its `0.0.0.0/1` and `128.0.0.0/1` routes
   (`persist-tun`), so every packet went into the tunnel and was lost.
3. `50-vpn-reconnect` ran on NetworkManager events but did nothing. With the
   kill switch off it only logs `Kill switch not enabled; VPN up, no reconnect
   needed`. It never probes the tunnel in that case.
4. The user's own `vpn connect` attempts from 11:03 to 11:27 failed on the weak
   uplink. A connect at 12:17 succeeded.

### Proposed Solution

A dead peer is **detected** while the VPN is up, whatever the kill switch and
auto-reconnect are set to. Then, as Doctor Hubert decided on 2026-12-20:

1. **Always reconnect**, with or without the kill switch.
2. **Kill switch off and the reconnects keep failing**: take the tunnel's routes
   down, so traffic falls back to the uplink, unprotected. Keep trying to
   reconnect in the background. When a reconnect succeeds, traffic goes back
   into the tunnel.
3. **Kill switch on**: traffic stays blocked, as today, and only the reconnects
   run.
4. `vpn status` shows each of these states plainly.

### Success Criteria

1. After the peer dies with the kill switch off, the user has working internet
   again within **4 minutes**, with no action needed: through a new tunnel if
   one can be built, otherwise through the uplink. The budget is about 90 s to
   detect, at most 120 s of reconnects before the fallback, and about 30 s of
   margin.
2. A short outage that OpenVPN's own `ping-restart` recovers from causes no
   reconnect and no route change. One happened at 19:32 on 2026-12-20, and the
   tunnel was back within 10 s.
3. With the kill switch on, nothing ever leaves outside the tunnel, as today.
4. `vpn status` distinguishes four states: connected; connected but not passing
   traffic; reconnecting; and fallen back to the uplink with traffic **not**
   protected.
5. Nothing happens after the user's own `vpn disconnect`, for a tunnel that is
   not this tool's, or while a `vpn speedtest` runs.

## 2. Background & Context

### Current State

- **OpenVPN 2.7 with DCO.** Proton pushes `ping 10, ping-restart 60`. On a
  ping-restart, OpenVPN restarts in-process. With `persist-tun` it keeps tun0
  and its routes. If the server never answers again, it retries forever with
  the routes still in place.
- **`vpn-connector`** starts OpenVPN through `sudo` with `--daemon`, then exits.
  The only code of this tool that runs while the VPN is up is the OpenVPN
  `--up`/`--down` DNS helper (`vpn-dns-update`, with `--up-restart`) and the
  NetworkManager dispatcher hooks.
- **`50-vpn-reconnect`** (NetworkManager dispatcher, on `up` and
  `connectivity-change`; #227 and #308):
  - It is opt-in, installed by hand and never by `install.sh`.
  - It acts only when `AUTO_RECONNECT=true` **and** the kill switch is on. Only
    then does it probe the tunnel with `tunnel_gateway_probe` (two pings to the
    VPN gateway through tun0) and reconnect a wedged tunnel.
  - It has been off on this machine since 2026-12-19. The installed copy is
    older than master.
- **`41-vpn-server-route`** (#294) re-adds the server's host route when the
  link comes back, but only while the tunnel's routes are present
  (`tunnel_routes_present`). After it acts, `50` gives OpenVPN a grace period
  (default 90 s).
- **`vpn_is_healthy`** counts a tunnel that is up but passing nothing as
  healthy (#308). That is why `vpn status` cannot see this failure.

### Restart behaviour (checked in today's log)

- At the 19:32 ping-restart, the `--down` helper ran with `restart` and
  **removed the VPN DNS**. The `--up` helper re-applied it once the tunnel was
  back.
- So during a restart cycle that never succeeds, `resolv.conf` already holds the
  uplink's DNS, while the `/1` routes still send everything, the DNS queries
  included, into the dead tunnel.
- The fallback needs to remove only the routes. OpenVPN's own helper puts the
  VPN DNS back whenever its in-process restart succeeds.

### Why nothing fires

- A dead peer on a link that stays associated produces no NetworkManager `up`
  event.
- `connectivity-change` is not reliable, because NetworkManager's own check
  runs through the dead tunnel.
- The hook did run at 10:02 UTC, for an event type it does not log, and did
  nothing because the kill switch was off.
- No OpenVPN script runs while the restart cycle keeps failing.

Detection needs a source of its own.

### Evidence that may matter

- The kernel log has `Dead loop on virtual device tun0` near the
  `deleting peer` line, so the server's host route may also have gone, as in
  #294, with no NetworkManager event to restore it.
- The `dmesg -T` times are skewed by suspend, so this is not confirmed.
- Detection must work whatever the cause: a dead server, a lost route or a weak
  uplink.

## 3. Requirements

### Functional

- **F1 Detection.** While this tool's OpenVPN session is up, its health is
  checked at a fixed interval. The session is **dead** when both hold:
  - the probes have failed for at least 90 s in a row, longer than one
    `ping-restart` cycle, so that OpenVPN's own recovery comes first;
  - a second signal agrees: the tunnel's receive counter has not grown, or
    OpenVPN has not completed a restart in that time.

  An inconclusive probe, for example with no gateway route, never counts as
  dead. Detection does not depend on NetworkManager events, `AUTO_RECONNECT` or
  the kill switch.
- **F2 Reconnect.** A dead session is reconnected with the last profile, under
  the existing safeguards:
  - the validated profile and its hash;
  - one lock shared with `50-vpn-reconnect`, so that only one of them
    reconnects at a time;
  - the cooldown;
  - the 41 grace period;
  - the speedtest pause.
- **F3 Fallback (kill switch off only).**
  - **When:** the reconnects have not produced a working tunnel within 120 s of
    detection.
  - **What is removed:** only this tool's tunnel routes: `0.0.0.0/1`,
    `128.0.0.0/1` and the IPv6 equivalents pushed by `redirect-gateway ipv6`,
    on the session's tunnel interface.
  - **What is left alone:** the server host route, Tailscale and any other
    routes, and the kill switch rules.
  - **DNS:** already the uplink's while OpenVPN restarts (see §2). It is checked,
    not assumed.
  - **No default route on the uplink:** nothing is removed, and the state is
    logged.
  - **Afterwards:** reconnects go on in the background with a backoff, until one
    succeeds or the user disconnects.
- **F4 Fallback state is never assumed.** After a fallback, the state is
  re-evaluated at every check. If OpenVPN's own restart, or a reconnect, has
  put working routes back, the fallback ends and the status says so. The PDR
  decides whether the fallback restarts OpenVPN rather than only removing
  routes, so that OpenVPN's state and the routes cannot diverge.
- **F5 Kill switch on.** No fallback. The kill switch keeps blocking, refreshed
  for the current uplink as today, so that the reconnects can reach the server.
  If the kill switch is turned on during a fallback, the fallback ends and the
  kill switch takes over.
- **F6 Return.** When a reconnect succeeds, traffic goes back into the tunnel
  with no user action. The normal connect restores the routes and DNS.
- **F7 Stop.** `vpn disconnect`, `vpn cleanup` and a new `vpn connect` end any
  recovery in progress. Recovery never restarts a VPN the user turned off.
- **F8 Status.** `vpn status` shows one of:
  - *connected*;
  - *not passing traffic (since HH:MM)*;
  - *reconnecting (attempt N)*;
  - *fallen back to the uplink, traffic NOT protected, reconnecting*.

  The status comes from a root-written state file, validated like the session
  record and ignored when stale, that is, when its session is gone. The fallback
  state is also announced once by desktop notification (`notify_event`). Every
  change is logged to `reconnect.log`.
- **F9 Scope of control.** Recovery acts only on this tool's OpenVPN session,
  checked with `openvpn_is_ours` and the session record. A WireGuard session,
  another program's VPN, or no session at all: nothing happens.

### Non-functional

- **Security.** Anything that runs as root keeps the rules of the existing root
  hooks:
  - no trust in user-writable paths or the environment;
  - every file access in the user's home happens as the user;
  - input is validated.

  Falling back to the uplink is allowed **only** with the kill switch off.
  That setting is the user's own choice of availability over leak protection;
  the fallback must never happen with the kill switch on.
- **Lifecycle.** Whatever runs the checks:
  - exits by itself when the session is no longer this tool's, or when the
    session's start time changes;
  - runs as a single instance, under a lock and a PID file in the root-owned
    `/run/protonvpn-manager`;
  - is stopped by `vpn disconnect` and `vpn cleanup`.

  It must never outlive its session, also across a crash, a suspend or a
  resume. `vpn status` reports a session whose checker is missing.
- **Cost.** One probe at a time and no measurable battery cost. Where cheap, no
  probe while the tunnel is visibly receiving traffic.
- **No systemd.** The machine runs Artix with elogind and NetworkManager.
  Anything long-running is started and stopped by this tool itself.
- **Installed by default** through `install.sh`, with no separate opt-in.
- **Tests.** Unit and integration tests use faked `/proc`, `ip` and probe
  results. An end-to-end test runs live:
  - it drops the traffic to the server with a firewall rule and removes the rule
    automatically;
  - it asserts the routes, `resolv.conf` and the status line at each stage.

### Out of Scope

- WireGuard dead-peer detection (`latest-handshakes`). It can be a follow-up
  issue.
- Choosing a different server on reconnect (`best-vpn-profile`). The last
  profile is used, as in `50-vpn-reconnect`.
- Changing what `50-vpn-reconnect` does on NetworkManager events, apart from
  sharing its lock.
- A fallback with the kill switch on.

## 4. Options Considered (for the PDR to decide)

| Option | Detects without NM events | Notes |
| --- | --- | --- |
| A. A watcher started by `vpn-connector` with the session, stopped with it | Yes | Recommended. It lives exactly as long as the session; it is a root process to secure. |
| B. Make `50-vpn-reconnect` probe with the kill switch off | No | It needs NM events, which do not come (§2). |
| C. A cron job every minute | Yes | It needs cron installed and set up, and must check state so that it never acts after `vpn disconnect`. |
| D. OpenVPN's `--up`/`--down` scripts or management interface | Partly | The scripts run at each restart attempt, not while a restart keeps failing. The management interface could show this, at the cost of a socket to secure. |

## 5. Risks & Open Questions

### Risks

- **Unprotected traffic after a fallback.** The decision accepts this, but the
  user must see it, through F8's status line and notification.
- **Flapping on a weak uplink:** the tunnel comes up, dies, falls back and comes
  up again. The backoff and the 90 s detection margin must keep this calm.
- **Races.** OpenVPN's in-process restart, 41, 50 and the checker all change
  routes or reconnect. The shared lock and the 41 grace period are reused
  rather than reinvented. F4 covers OpenVPN restoring routes by itself.
- **A false "dead":** a Proton gateway that stops answering ping while it still
  forwards traffic. F1's second signal guards against this.
- **After a fallback, 41 no longer restores the server route,** because the
  tunnel routes are gone. Reconnects then use the uplink's default route,
  which is correct.

### Open Questions for Doctor Hubert (answered 2026-12-20: all as recommended)

1. **Default on?** Should recovery run without `AUTO_RECONNECT=true`? Without
   that, it would not have helped on 2026-12-20. Recommended: on by default,
   with one setting to turn it off.
2. **Fallback deadline:** how long should reconnects try before the routes come
   down? Recommended: 120 s after detection, which keeps criterion 1 at
   4 minutes.
3. **Retry backoff after a fallback:** recommended after 1, 2 and 5 minutes,
   then every 5 minutes, until a connect succeeds or the user disconnects.
4. **Suspend:** should a fallback survive a suspend? Recommended: no. On resume
   the normal path, 41 and then the checker, starts over.
