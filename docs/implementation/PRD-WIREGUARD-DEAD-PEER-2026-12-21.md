# PRD: Recover from a dead WireGuard peer, as for OpenVPN

**Document Version**: 0.2 (revised after agent review; approved)
**Date**: 2026-12-21
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-21 by Doctor Hubert (v0.2), with the recommended answers to all four open questions
**Related**: #373 (OpenVPN dead-peer recovery, done), PRD/PDR-DEAD-PEER-RECOVERY-2026-12-20, PRD/PDR-WIREGUARD-2026-12-16

---

## 1. Executive Summary

### Problem Statement

Doctor Hubert now mostly uses WireGuard, because it's faster. A dead WireGuard
server hurts him the same way a dead OpenVPN server did on 2026-12-20 (#373).

- When the server stops answering, through a weak hotspot, a server crash or a
  path that drops packets, `wgproton0` and its routes stay in place.
- Every packet goes into the tunnel and is lost: the internet just stops, and
  `vpn status` still says `CONNECTED (WireGuard)`.
- WireGuard has no connection to lose and never gives up or restarts by itself,
  so nothing recovers until the user reconnects by hand.

The dead-peer recovery built for #373 (the root watcher `vpn-tunnel-watch`)
deliberately follows OpenVPN sessions only (PDR-DEAD-PEER-RECOVERY F9, D2).

### Proposed Solution

The watcher follows WireGuard sessions too, with the same behaviour as for
OpenVPN, decided for #373:

1. **Always reconnect** a dead WireGuard tunnel, with or without the kill
   switch, to the same profile.
2. **Kill switch off:** the reconnect takes the dead tunnel down at once
   (`wgproton0`, its routes, its DNS), so traffic falls back to the uplink,
   **not protected**, while it retries (deviation X1).
3. **Kill switch on:** traffic stays blocked until the tunnel is back.
4. `vpn status`, `vpn doctor` and `vpn config dead-peer-recovery` show and set
   it, as for OpenVPN.

### Success Criteria

1. **Fallback:** after a WireGuard peer dies with the kill switch off,
   traffic passes through the uplink within **4 minutes** of the death, with
   no action needed. Measured by the live gate, from the drop to the first
   HTTPS request answered over the uplink.
2. **Return:** once the server answers again, the tunnel is back within
   **5 minutes** (the backoff's longest wait plus a WireGuard connect).
3. **No false alarms:** a WireGuard tunnel that is alive but idle for 10
   minutes is never reconnected, and probed at most once a minute.
4. With the kill switch on, nothing leaves outside the tunnel, as today.
5. `vpn status` shows the same states for WireGuard as for OpenVPN: watching,
   not passing traffic, reconnecting, and the fallback with traffic NOT
   protected.
6. Nothing happens after the user's own `vpn disconnect`, for another
   program's WireGuard link, or while a `vpn speedtest` runs.

## 2. Background & Context

### What already exists

- **The watcher** (#379, #381, #385): a root process started by `vpn-connector`
  after an OpenVPN connect. Every 15 s it checks the tunnel's packet counters.
  It probes through the tunnel when packets go out and nothing comes back. It
  declares the tunnel dead after 90 s of failures with nothing received, then
  reconnects through `vpn-recovery`'s `attempt_reconnect`, with a backoff, a
  30 s grace after a route restore, a state file and the status lines.
- **The WireGuard session** (PDR-WIREGUARD): `vpn custom <profile>.conf` sets
  up `wgproton0` and writes a session record (`protocol=wireguard`, endpoint,
  port, DNS). It has its own kill switch and DNS guard, teardown and cleanup.
  `41-vpn-server-route` and `50-vpn-reconnect` already handle WireGuard
  sessions.
- **The probe** `tunnel_gateway_probe` already supports WireGuard: with no
  gateway route, it pings the session's DNS server, Proton's in-tunnel address
  (PDR-WIREGUARD D7).
- **The handshake age** is shown by `vpn status` ("Last handshake: 44s ago")
  and read by `wg_handshake_age` (as root, `wg show wgproton0
  latest-handshakes`).

### WireGuard facts that matter (checked on this machine, 2026-12-21)

- **Every profile has `PersistentKeepalive = 25`.** The client sends an empty
  keepalive packet whenever it has sent nothing for 25 s. The server does not
  answer a keepalive, so **on an idle, healthy tunnel nothing may come back**:
  received packets alone are no health signal for WireGuard, and an idle
  tunnel still shows a little outgoing traffic (one packet every 25 s).
- **Handshakes:** WireGuard renews its keys with a new handshake after 120 s
  (REKEY_AFTER_TIME), at the next packet it sends; with the keepalive, that is
  within about 25 s. On a live tunnel the handshake age therefore stays at or
  below about **145 s**, even when idle. On a dead one it only grows: the
  client retries the handshake every 5 s for 90 s, then at the next packet,
  and after 180 s (REJECT_AFTER_TIME) the old keys are refused and nothing
  passes.
- **The packet counters work** on `wgproton0`: they grew by about 40 packets
  in 10 s.
- **Each profile has a single `Endpoint`.** OpenVPN's profile had five server
  addresses and a random pick on reconnect. A dead WireGuard server stays dead
  for every reconnect to the same profile, so the fallback, or the kill
  switch's block, lasts until that server answers again or the user picks
  another one.
- **A WireGuard connect is quick:** the setup plus at most 10 s waiting for the
  first handshake (`WG_HANDSHAKE_TIMEOUT`). An OpenVPN connect takes up to
  about 2 minutes, so failed attempts cost much less.

## 3. Requirements

### Functional

- **W1 Start.** `vpn-connector` starts the watcher after a successful WireGuard
  connect too, as after an OpenVPN connect (same `sudo -n`, same warning if it
  is refused).
- **W2 Detection.** A WireGuard session is **dead** when both hold:
  - the probe through the tunnel (to the session's DNS server, Proton's
    in-tunnel address) has failed for at least 90 s, at least 3 times, with
    nothing received in that time: the OpenVPN rule;
  - the latest handshake is older than **150 s**, which a live tunnel never
    reaches (it stays at or below about 145 s).

  Received packets still mean healthy. **Keepalive-only traffic counts as
  idle:** a pass that sent only keepalives (at most a packet or two) is idle,
  probed at most once a minute, so an idle tunnel is not probed every pass.
  The handshake age is read only after a probe has failed. If it can't be
  read (`wg show` fails), it counts as unknown, never as dead.
  Detection therefore takes about 90 to 150 s after the peer dies.
- **W3 Recovery.** As for OpenVPN (PDR-DEAD-PEER-RECOVERY D4): the same gates,
  the shared reconnect lock with 50, the same kill switch behaviour (X1), the
  same backoff and the 30 s grace after a `41-vpn-server-route` restore (X2).
  *Corrected by the PDR (X3): 41 does not run for WireGuard, so no grace
  applies and the reconnect starts at once.* The reconnect uses the last profile
  (`vpn custom <profile>.conf`, through `vpn-recovery`'s path and hash
  checks).
  - **A clean fallback:** the cleanup before each attempt takes the dead
    session down completely, as `vpn cleanup` does today: `wgproton0` and
    its routes gone, the endpoint route restored as it was before the
    session (or removed), the VPN's DNS removed. A new connect starts only
    after that (the connector refuses while `wgproton0` exists).
  - **The kill switch on:** it stays on through the cleanup
    (`VPN_KEEP_KILL_SWITCH=1`). Each WireGuard connect refreshes it for the
    endpoint, as today, so the reconnect can reach the server.
  - **A profile that changed or is gone:** the hash check refuses it; the
    attempt fails and is logged, and the backoff goes on (the fallback or the
    kill switch's block stays) until the user connects by hand.
- **W4 Following the session.** The watcher adopts a new WireGuard session as
  it does an OpenVPN one. A switch between OpenVPN and WireGuard through `vpn`
  stops it first, as every connect does. A WireGuard setup still in progress
  (`pending`) is left alone.
- **W5 Status.** `vpn status` (plain and accessible) and `vpn doctor` show the
  watcher's state for a WireGuard session, with the same lines as for OpenVPN.
  `vpn doctor` warns when a WireGuard session has no watcher.
- **W6 Setting.** The existing `DEAD_PEER_RECOVERY` setting covers both
  protocols.
- **W7 Scope of control.** Only this tool's WireGuard session (the session
  record and `wg_is_ours`); another program's WireGuard link is never touched.
- **W8 DNS after the fallback and the return.** During the fallback, names
  resolve through the uplink's DNS (and Tailscale's, which has to come back
  after a WireGuard session). After the return, through the VPN's DNS again.
  The live gate checks both.

### Non-functional

- **Security:** the same rules as the watcher today. It runs as root with a
  clean environment and touches the user's files only as the user. The only
  new root reads are `wg show` and the session record.
- **Cost:** a healthy pass still starts no process. The handshake age (`wg
  show`) is read only once a probe has failed.
- **Tests:**
  - unit tests with a faked handshake age and counters: the age at 149 and
    151 s, no handshake yet, `wg show` failing, keepalive-only passes as idle;
  - the live gate extended to WireGuard, dropping the endpoint's replies, with
    the same watchdog and automatic teardown; it measures criteria 1 and 2;
  - an idle run: 10 minutes with nothing sent, no reconnect (criterion 3);
  - recorded live runs in both kill switch cases.

### Out of Scope

- **Switching to another WireGuard server** when the same one stays dead. That
  could be a later option, for OpenVPN too.
- **A WireGuard keepalive of its own.** The profiles' 25 s keepalive is kept as
  Proton writes it.
- **Detecting a WireGuard key** that the server rejects at connect time: the
  connect already fails and rolls back (PDR-WIREGUARD).

## 4. Options Considered

| Option | Notes |
| --- | --- |
| A. The handshake age alone (dead at about 180 s with no handshake) | The simplest signal, but slow: with the reconnect, about 3–4 minutes to the fallback, at the edge of criterion 1. |
| B. The OpenVPN rule (90 s of failed probes, nothing received) plus a handshake older than 150 s | **Recommended.** Detection in about 90–150 s, it reuses the code that ran live, and the handshake age rules out a false "dead". |
| C. A separate WireGuard watcher | Duplicates the lifecycle, the state file and the status; no gain. |

## 5. Risks & Open Questions

### Risks

- **A false "dead" on an idle tunnel:** covered by the idle rule (W2) and the
  keepalive. The live gate's idle run checks it.
- **One endpoint:** with the kill switch off, a dead server means a long
  fallback, unprotected. `vpn status` says so in red, as for OpenVPN.
- **Teardown while reconnecting:** the WireGuard teardown restores the
  previous endpoint route (PDR-WIREGUARD D4), and the connector refuses to
  set up while `wgproton0` exists. The live gate checks the routes after the
  fallback.
- **The user's `vpn disconnect` during a reconnect:** `vpn` stops the watcher
  and waits for it before its own stop (PDR-DEAD-PEER-RECOVERY D5), so the
  user's command has the last word.
- **Tailscale DNS:** WireGuard sessions have disturbed Tailscale's DNS
  before. W8's checks cover it.

### Open Questions for Doctor Hubert (answered 2026-12-21: all as recommended)

1. **Detection:** option B, the OpenVPN rule plus a handshake older than 150 s
   (about 90–150 s to detect)? Recommended: yes.
2. **The 150 s threshold fixed, not a setting?** Recommended: fixed (it
   follows from WireGuard's own timers).
3. **One setting for both protocols** (`DEAD_PEER_RECOVERY`)? Recommended: yes.
4. **A server that stays dead:** keep retrying the same profile with the
   usual backoff (every 5 minutes after the first three), with `vpn status`
   showing the fallback or the block, never giving up while the session is
   wanted, and leave switching servers for later? Recommended: yes, for now.
