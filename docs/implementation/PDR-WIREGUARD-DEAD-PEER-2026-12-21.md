# PDR: Recover from a dead WireGuard peer, as for OpenVPN

**Document Version**: 0.1 (draft, before the core review)
**Date**: 2026-12-21
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Draft
**PRD**: `docs/implementation/PRD-WIREGUARD-DEAD-PEER-2026-12-21.md` (approved 2026-12-21, v0.2)
**Builds on**: PDR-DEAD-PEER-RECOVERY-2026-12-20 (D1–D8, X1, X2), PDR-WIREGUARD-2026-12-16

---

## 1. Summary

The watcher, `vpn-tunnel-watch`, learns to follow a WireGuard session. Almost
everything else is reused: the loop, the gates, the reconnect through
`vpn-recovery`, the backoff, the grace, the state file, the status lines and
the stops in `src/vpn`.

| Part | File | What changes |
| --- | --- | --- |
| Session identity | `src/vpn-tunnel-watch` `tw_session` | A WireGuard session is `<started>:wg` on `wgproton0`; fast path with builtins |
| Detection | `src/vpn-tunnel-watch` `watch_step`, `tw_check_dead` | Keepalive-only passes count as idle; dead also needs a handshake older than 150 s |
| Libraries | `src/vpn-tunnel-watch` `tw_load_libs` | Also sources a trusted `vpn-wireguard` (for `wg_handshake_age`) |
| Start | `src/vpn-connector` `connect_wireguard_profile` | `start_tunnel_watch` after a WireGuard connect |
| Session reader | `src/vpn-utils` | `openvpn_session_started` becomes `vpn_session_started` (both protocols) |
| Status | `src/vpn-manager` (both status modes), `src/vpn-doctor` | The watcher's lines and the doctor warning for a WireGuard session too |
| Live gate | `tests/live/dead-peer-gate.sh` | WireGuard: drop the endpoint's replies; check criteria 1, 2 and the DNS |

## 2. Findings that shape the design (code and live, 2026-12-21)

- **Keepalives:** all profiles set `PersistentKeepalive = 25`, and the server
  doesn't answer them. An idle, healthy tunnel sends one packet every 25 s and
  may receive nothing.
- **Handshake age:** `wg_handshake_age` (`src/vpn-wireguard`) reads `wg show
  wgproton0 latest-handshakes`; `_wg_run` runs it directly as root. It prints
  nothing when there's no handshake or `wg` fails.
- **Counters:** `/sys/class/net/wgproton0/statistics/{rx,tx}_packets` work.
- **The probe:** `tunnel_gateway_probe wgproton0` pings the session's DNS
  server (Proton's in-tunnel address, `SESSION_RECORD[dns]`), because
  WireGuard's routes have no gateway.
- **Session checks:** `wg_is_ours` (`src/vpn-utils`) is the record's protocol
  plus a real WireGuard link named `wgproton0`.
- **41's grace:** `41-vpn-server-route` already restores the endpoint route
  for a WireGuard session and writes its restore record under the session's
  token (`started`). `in_restore_grace` (through `vpn_is_ours`) therefore
  works for WireGuard as it is.
- **Reconnect:** `vpn-recovery`'s `validate_profile` accepts `.conf`, and
  `attempt_reconnect` runs `vpn-manager cleanup`, then `vpn-connector custom
  <profile>`, which routes to `connect_wireguard_profile`.
- **Cleanup:** `vpn-manager cleanup` (`full_cleanup`) runs `wg_cleanup`, which
  takes `wgproton0` and its routes down and restores the endpoint route from
  the record. It needs checking: does it also remove the WireGuard DNS entry
  (`wg_dns down`) as reliably as the OpenVPN one (D5)?
- **The kill switch:** each WireGuard connect refreshes it for the endpoint
  (`_wg_connect_kill_switch`), so a reconnect under the kept kill switch can
  reach the server.

## 3. Decisions

### D1 Session identity (PRD W4, W7)

- **Slow path:** `tw_session`'s full check accepts a record with
  `protocol=wireguard` and `state=up` when `wg_is_ours` holds. The session is
  then `TW_SID=<started>:wg` and `TW_IF=wgproton0`. A `pending` WireGuard
  setup stays `other`, as today.
- **Fast path, builtins only:** when `W_PID == wg`, the session is unchanged
  while `$SYS_NET/wgproton0` exists and the record's `started=` is unchanged
  (`tw_record_started`).
- **Mixed sessions:** an OpenVPN session followed by a WireGuard one, or the
  other way round, is a new session and adopted. `src/vpn` stops the watcher
  first on a user's switch anyway.
- **Adoption** of a WireGuard session sets `W_GW` to the session's DNS server,
  for the DNS check after a fallback.

### D2 Detection (PRD W2, criterion 3)

- **Idle:** for WireGuard, a pass with nothing received and at most
  `WG_IDLE_TX=2` packets sent (keepalives) counts as idle: no probe more often
  than once a minute, as for OpenVPN.
- **Dead** for WireGuard means the OpenVPN rule (90 s, at least 3 failed
  probes, nothing received) **and** `wg_handshake_age > WG_DEAD_HANDSHAKE=150`.
  - The age is read only when the OpenVPN rule already holds, so a healthy
    pass still starts no process.
  - An empty age (`wg` failed, or no handshake) is unknown, never dead. The
    watcher logs it once and keeps probing.
- **Constants:** both live in the watcher and are fixed (PRD answer 2).

### D3 Libraries

- `tw_load_libs` also sources `$VPN_DIR/vpn-wireguard`, after the same
  `root_owned_safe` check, when it exists. Without it, WireGuard sessions
  stay `other`, as today.

### D4 Start (PRD W1)

- `connect_wireguard_profile` calls `start_tunnel_watch` after the kill switch
  step and before the notification, as `handle_connection_success` does for
  OpenVPN.
- The watcher reads the record itself and needs nothing from the connector.

### D5 Recovery (PRD W3, W8)

- **The OpenVPN path, unchanged:**
  - the same gates, the shared lock and the backoff;
  - 30 s of grace (X2);
  - X1 with the kill switch off;
  - the kill switch kept and refreshed with it on.
- **To verify, test-first:** `vpn-manager cleanup` on a WireGuard session must
  remove `wgproton0`, its routes and its DNS entry, and restore the endpoint
  route. If the DNS entry stays, `full_cleanup` gets `wg_dns down` for a
  WireGuard record.
- **The DNS check after the fallback** uses `W_GW`, the session's DNS server,
  as for OpenVPN.
- **A changed or missing profile:** `validate_profile` refuses it. The attempt
  counts as failed, the backoff goes on, and the reason is logged. That is
  today's behaviour, stated here.

### D6 Status and doctor (PRD W5)

- **`vpn_session_started`** (renamed from `openvpn_session_started`) returns
  the record's `started=` for an OpenVPN or WireGuard session. The callers in
  `vpn-manager` and `vpn-doctor` change with it.
- **`vpn status`:** the WireGuard branches of `show_status` and
  `show_status_accessible` call `show_watch_state <mode> yes` after
  `show_wireguard_status`, as the OpenVPN branch does.
- **`vpn doctor`:** the WireGuard branch of `check_process_health` adds the
  same "Dead-peer recovery is not running" warning when no watcher state is
  current.

### D7 Live gate (PRD criteria 1, 2, W8)

- **Sessions:** `dead-peer-gate.sh` accepts a WireGuard session. The address to
  drop is the record's `endpoint`, read from the session record (root-owned,
  readable by the user's group). It never reads the profile, which holds the
  private key.
- **What it measures:** criterion 1, the drop to the first HTTPS answer over
  the uplink (≤ 240 s, kill switch off), and criterion 2, the drop's removal
  to `connected` (≤ 300 s). It checks DNS during the fallback and after the
  return, including Tailscale's.
- **Criterion 3**, no false alarm when idle, is covered by unit tests. Live, it
  is checked by reading `reconnect.log` after a day of normal WireGuard use:
  no "the peer is dead" line without a real outage. The result is recorded.

## 4. Security

- No new root input: the endpoint comes from the root-written session record,
  and `wg show` runs as root on a fixed interface name.
- `vpn-wireguard` is sourced only after `root_owned_safe`, as the other
  libraries are.
- The gate never reads the WireGuard profile, which holds the private key.

## 5. Performance

- A healthy pass: unchanged, with no process started.
- An idle WireGuard tunnel: a probe at most once a minute.
- A failing tunnel: one `wg show` per pass once the OpenVPN rule holds.

## 6. Testing

- **Unit** (`test_tunnel_watch`, with faked `/sys`, record and `wg_handshake_age`):
  - the WireGuard session id and its fast path with an empty PATH;
  - a pending setup is `other`; OpenVPN ↔ WireGuard counts as a new session;
  - keepalive-only passes are idle;
  - the handshake age at 149 and 151 s, empty, and `wg` failing;
  - dead only with both signals;
  - `W_GW` set to the session's DNS.
- **Integration:**
  - the connector starts the watcher after a WireGuard connect;
  - `vpn status` (both modes) and `vpn doctor` show the watcher for a
    WireGuard session;
  - `vpn-manager cleanup` on a WireGuard session removes its DNS entry (D5);
  - `vpn_session_started` for both protocols.
- **Live:** the gate in both kill switch cases on WireGuard, plus the idle
  record (D7), in `docs/MACHINE-VALIDATION.md` §14.

## 7. Delivery (one issue and one PR each)

1. The watcher (D1–D3, D5), the connector start (D4), status and doctor (D6),
   and the unit and integration tests.
2. The gate for WireGuard (D7) and the live record.

## 8. Agent Review

Pending.

## 9. Approval

Pending.
