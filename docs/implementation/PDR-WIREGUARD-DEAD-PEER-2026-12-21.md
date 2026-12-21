# PDR: Recover from a dead WireGuard peer, as for OpenVPN

**Document Version**: 0.2 (revised after the core review; approved)
**Date**: 2026-12-21
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-21 by Doctor Hubert (v0.2, with deviation X3)
**PRD**: `docs/implementation/PRD-WIREGUARD-DEAD-PEER-2026-12-21.md` (approved 2026-12-21, v0.2)
**Builds on**: PDR-DEAD-PEER-RECOVERY-2026-12-20 (D1-D8, X1, X2), PDR-WIREGUARD-2026-12-16

---

## 1. Summary

The watcher, `vpn-tunnel-watch`, learns to follow a WireGuard session. Almost
everything else is reused: the loop, the gates, the reconnect through
`vpn-recovery`, the backoff, the state file, the status lines and the stops
in `src/vpn`.

| Part | File | What changes |
| --- | --- | --- |
| Session identity | `src/vpn-tunnel-watch` `tw_session`, `tw_adopt` | A WireGuard session (`W_PROTO=wireguard`, id `<started>:wg`, on `wgproton0`); fast path with builtins |
| Detection | `src/vpn-tunnel-watch` `watch_step`, `tw_check_dead` | Keepalive-only passes count as idle; dead also needs a handshake older than 150 s |
| Handshake age | `src/vpn-tunnel-watch` `tw_handshake_age` | Inline: `wg show wgproton0 latest-handshakes` (no `vpn-wireguard` sourced) |
| Start | `src/vpn-connector` `connect_wireguard_profile` | `start_tunnel_watch` after a WireGuard connect (PR 2) |
| Session reader | `src/vpn-utils` | `vpn_session_started` for both protocols; `openvpn_session_started` kept as an alias |
| Status | `src/vpn-manager` (both modes), `src/vpn-doctor` | The watcher's lines and the doctor warning for a WireGuard session |
| Live gate | `tests/live/dead-peer-gate.sh` | WireGuard: drop the endpoint's replies; an `idle` mode; criteria 1-3 and the DNS |

## 2. Findings that shape the design (code and live, 2026-12-21)

- **Keepalives:** all profiles set `PersistentKeepalive = 25`, and the server
  doesn't answer them. An idle, healthy tunnel sends one packet at most every
  25 s, so 0 or 1 per 15 s pass, and may receive nothing. A dead tunnel's
  handshake retries go out about every 5 s, so about 3 per pass.
- **Handshake age:** `wg show wgproton0 latest-handshakes` prints the peer's
  public key and an epoch, never a private key. As root it runs directly. It
  prints nothing usable when there's no handshake or `wg` fails. A live
  tunnel's age stays at or below about 145 s (a rekey after 120 s, at the next
  packet). The live gate measures the real maximum once (D7).
- **Counters:** `/sys/class/net/wgproton0/statistics/{rx,tx}_packets` work.
- **The probe:** `tunnel_gateway_probe wgproton0` pings the session's DNS
  server (`SESSION_RECORD[dns]`, Proton's in-tunnel address).
- **Session checks:** `wg_is_ours` (`src/vpn-utils`) is the record's protocol
  plus a real WireGuard link named `wgproton0`. Checking the link type starts
  `ip`.
- **41 does not run for WireGuard.** `41-vpn-server-route` exits at `pre_gate`
  (line 73) unless `/var/run/openvpn.pid` names a live process, before its
  WireGuard branches.
  - It never restores a WireGuard endpoint route and never writes a restore
    record.
  - So `in_restore_grace` and `wait_for_server_route` never hold back a
    WireGuard reconnect, and X2's grace doesn't apply.
  - This corrects the approved PRD's W3, which said 41 handles WireGuard (§8,
    X3).
- **50 handles WireGuard:** `load_session` takes the interface from the
  record, `vpn_is_healthy` and `tunnel_gateway_probe` work for it, and it
  shares `reconnect.lock` with the watcher.
- **Reconnect:** `validate_profile` accepts `.conf`. `attempt_reconnect` runs
  `vpn-manager cleanup`, then `vpn-connector custom <profile>`, which parses
  the profile strictly (`_wg_profile_parse`). It refuses symlinks, the
  `PreUp`/`PostUp`/`PreDown`/`PostDown`/`Table`/`FwMark`/`SaveConfig` keys,
  unknown or duplicate keys, and an endpoint that isn't a public IPv4 address.
- **Cleanup:** `full_cleanup` runs `wg_cleanup` (`wgproton0` and its routes
  down, the endpoint route restored from the record's `prev_via`/`prev_dev`),
  then `clear_stale_vpn_state`.
  - That clears every `*.protonvpn` resolvconf entry, `wgproton0.protonvpn`
    included, but only once `wgproton0` is gone, which `wg_cleanup` ensures
    first.
  - `release_vpn_network_state` also turns the DNS and IPv6 guards off, even
    with `VPN_KEEP_KILL_SWITCH=1`, as for OpenVPN; the kill switch covers
    those leaks when it is on.
- **The kill switch:** each WireGuard connect refreshes it for the endpoint
  (`_wg_connect_kill_switch`) before the routes. The watcher's own refresh
  before an attempt is redundant for WireGuard and harmless.

## 3. Decisions

### D1 Session identity (PRD W4, W7)

- **New state:** `W_PROTO` (`openvpn` or `wireguard`), set at adoption.
  `W_PID` is only set for OpenVPN. The id `TW_SID` is `<started>:<pid>` for
  OpenVPN and `<started>:wg` for WireGuard.
- **Fast path, builtins only, in this order:**
  - For `W_PROTO=wireguard`, the session is unchanged while
    `$SYS_NET/wgproton0` exists (`[[ -e ]]`) and the record's `started=` is
    unchanged (`tw_record_started`).
  - Otherwise, today's OpenVPN check (`/proc/<pid>/comm`).

  The fast path doesn't check the link type (`wg_is_ours` starts `ip`), so a
  different `wgproton0` replacing ours is caught at the next slow check. A
  new session always changes `started=`.
- **Slow path:** `protocol=openvpn` as today. `protocol=wireguard`,
  `state=up` and `wg_is_ours` give `<started>:wg` on `wgproton0`. A pending
  WireGuard setup, a record that isn't ours, or a `wgproton0` with no record
  is `other` or `none`: no reconnect.
- **Switching protocols:** OpenVPN to WireGuard, or the other way round, is a
  new session and adopted. `src/vpn` stops the watcher first on a user's
  switch anyway.
- **Adoption** of a WireGuard session sets `W_GW` to the session's DNS server,
  for the DNS check after a fallback.

### D2 Detection (PRD W2, criterion 3)

- **Idle for WireGuard:** a pass with nothing received and at most
  `TW_WG_IDLE_TX=2` packets sent since the previous pass is idle.
  - The delta is taken per pass (a new `W_TX_PASS`), not since the last probe.
  - An idle pass gets no probe more often than once a minute.
  - Handshake retries from a dead tunnel, about 3 per pass, are not idle.
  - OpenVPN keeps today's rule.
- **Dead** for WireGuard means the OpenVPN rule (90 s, at least 3 failed
  probes, nothing received) **and** `tw_handshake_age > TW_WG_DEAD_HANDSHAKE`
  (150; exactly 150 is not dead).
  - The check lives in `tw_check_dead`, after the existing condition, only for
    `W_PROTO=wireguard`.
  - The age is read only when the OpenVPN rule already holds, so a healthy
    pass starts no process.
  - **The interface gone** (the branch without counters) skips the handshake
    requirement: `wg show` has nothing to read there, and the tunnel is dead.
- **Unknown age:** an empty or non-numeric age (no handshake, `wg` failed) is
  unknown, never dead. It is logged once per incident, read again at most
  once a minute, and the probes continue.
- **Constants:** both live in the watcher and are fixed (PRD answer 2). They
  carry the `TW_` prefix, apart from `vpn-wireguard`'s `WG_*`.

### D3 Handshake age, inline

- The watcher has its own `tw_handshake_age`: `wg show wgproton0
  latest-handshakes` on the fixed interface. It returns the age in seconds,
  or nothing.
- **No `vpn-wireguard` in the watcher:** a 600-line library with key handling
  would widen the long-lived root process for one read.
- The watcher never runs a `wg show` that prints keys, nor `wg showconf`, and
  never logs `wg` output.

### D4 Start (PRD W1)

- `connect_wireguard_profile` calls `start_tunnel_watch` after the kill switch
  step and before the notification, as `handle_connection_success` does for
  OpenVPN.
- **Delivered in PR 2,** with the live gate. PR 1's WireGuard code stays
  dormant until the live runs pass (§7).

### D5 Recovery (PRD W3, W8)

- **The OpenVPN path, unchanged:**
  - the same gates, the shared lock (50 or the watcher, never both: a busy
    lock gives 75 and a retry);
  - the backoff;
  - X1 with the kill switch off;
  - the kill switch kept, and refreshed by the connector, with it on.
- **No grace for WireGuard:** 41 doesn't run for it (§2), so a WireGuard
  reconnect starts as soon as the peer counts as dead. The gate checks stay
  in place; they never hold.
- **Cleanup, test-first:** after `vpn-manager cleanup` on a WireGuard session,
  there must be no `wgproton0`, no tunnel route, no `wgproton0.protonvpn`
  resolvconf entry, and the endpoint route restored or removed. If the DNS
  entry stays, `full_cleanup` gets `wg_dns down` for a WireGuard record.
- **A stale endpoint route:** the route `wg_teardown` restores may be stale
  after a network change. The next connect saves and replaces it, which a
  test checks.
- **The DNS check after the fallback** uses `W_GW`, the session's DNS server.
- **A refused profile** (changed, missing, or refused by the parser, e.g. a
  `PostUp` line): the attempt fails, nothing runs, the backoff goes on and
  the reason is logged.
- **A server that stays dead** (PRD answer 4): the same profile is retried
  with the usual backoff, never given up while the session is wanted, and
  there's no server switch.

### D6 Status, doctor and setting (PRD W5, W6)

- **`vpn_session_started`** returns the record's `started=` for an OpenVPN or
  WireGuard session. `openvpn_session_started` stays as a one-line alias for
  an older `vpn-manager` or `vpn-doctor`. The callers in `vpn-manager` and
  `vpn-doctor`, and the test stubs, move to the new name.
- **`vpn status`:** the WireGuard branches of `show_status` and
  `show_status_accessible` call `show_watch_state <mode> yes` after the
  WireGuard lines, as the OpenVPN branch does.
- **`vpn doctor`:** the WireGuard branch of `check_process_health` gets the
  same "Dead-peer recovery is not running" warning.
- **The setting:** `DEAD_PEER_RECOVERY` and `vpn config dead-peer-recovery`
  cover both protocols unchanged (W6); the watcher reads them as today.
- **The stops** (PRD criterion 6) stay in `src/vpn`, for every command,
  whatever the protocol.

### D7 Live gate (PRD criteria 1-3, W8)

- **The protocol** comes from the session record: OpenVPN as today; WireGuard
  drops the record's `endpoint`. The endpoint must pass `ipv4_public` before
  it reaches `iptables`. With no session, the gate refuses.
- **Never the profile:** the gate never reads the WireGuard profile, which
  holds the private key, and never prints the session directory.
- **It measures:**
  - criterion 1: the drop to the first HTTPS answer over the uplink, at most
    240 s, kill switch off;
  - criterion 2: the drop's removal to `connected`, at most 300 s;
  - DNS during the fallback and after the return, Tailscale's included.
- **A new `idle` mode:** 10 minutes on a healthy session with no drop.
  - It passes when the watcher never reports `not-passing` or
    `reconnecting`, which is criterion 3.
  - It reports the largest handshake age it saw, sampled every 5 s, to
    confirm the 150 s margin.
- **Supporting evidence:** `reconnect.log` after a day of normal WireGuard use,
  with no "the peer is dead" line without a real outage.

## 4. Security

- **New root input:** when it reconnects a WireGuard session, the root watcher
  now has the connector parse the user's WireGuard profile.
  - The parser is strict (§2), and the user can already run the same
    connector with sudo, so no privilege is gained.
  - A test checks that a `PostUp` line or a bad endpoint makes the attempt
    fail with nothing run.
- **Accepted limit:** `validate_profile` hashes the profile as the user, and
  the connector reads it again, so the user could swap it in between. The
  path checks and the parser are the real gate; the hash is an integrity aid.
  The same holds for OpenVPN today.
- **Handshake reads** print public keys only, and the watcher never logs them
  (D3).
- **The gate** validates the endpoint before any `iptables` command and never
  reads the profile.
- **With the kill switch off,** the WireGuard teardown restores the endpoint
  route and traffic goes out unprotected while it retries: accepted (X1).

## 5. Performance

- **A healthy pass:** unchanged, with no process started. The WireGuard fast
  path is `[[ -e ]]` plus reading the record.
- **An idle WireGuard tunnel:** a probe at most once a minute.
- **A failing tunnel:** one `wg show` per pass once the OpenVPN rule holds; an
  unknown age, at most once a minute.

## 6. Testing

- **Isolation (the machine runs WireGuard):** no unit test touches the real
  `/run/protonvpn-manager-session`, `/sys/class/net/wgproton0` or `wg`.
  - `SESSION_DIR`, `SYS_NET` and the run directories are set into `$W`.
  - A fake `wg` in `$W/bin` fails the test if a test reaches it unplanned.
  - The `steps` harness takes the interface as a variable (`tun0` or
    `wgproton0`).
- **Unit:**
  - **The session:** the WireGuard id and its fast path with an empty PATH;
    the fast path without `$SYS_NET/wgproton0` and with a changed `started=`;
    a pending setup; `wgproton0` with no record or a foreign one, which gives
    no reconnect; OpenVPN to WireGuard and back, with `W_PID` reset.
  - **Idle:** tx deltas of 0, 1, 2 and 3 per pass; rx with tx 2 is healthy;
    OpenVPN is unaffected.
  - **The handshake age:** 149, 150 and 151 s; 0; empty; non-numeric; `wg`
    failing. The unknown age is logged once and read again at most once a
    minute.
  - **Dead:** only with both signals; with the interface gone, without the
    handshake.
  - **The fallback DNS check:** `W_GW` is the session's DNS.
  - **The existing assertions that change:** "WireGuard or pending: other" and
    `wg=other` are rewritten. The `openvpn_session_started` stubs move to the
    new name, and a check confirms that no caller uses the old one.
- **Integration:**
  - The connector starts the watcher after a WireGuard connect, with the
    warning when `sudo -n` is refused (PR 2).
  - `vpn status` (both modes) and `vpn doctor` show the watcher for a
    WireGuard session.
  - `vpn-manager cleanup` on a WireGuard session leaves no
    `wgproton0.protonvpn` entry, using the DNS helper log of
    `test_wireguard_connect` (D5).
  - A stale restored endpoint route doesn't stop the next connect.
  - A reconnect with a `PostUp` profile fails with nothing run.
  - The watcher and 50 never reconnect at once (75).
  - No grace for WireGuard: no 41 restore record, so the reconnect isn't held.
- **Live (PR 2):** the gate's `off`, `on` and `idle` modes on WireGuard, plus a
  day of `reconnect.log`, recorded in `docs/MACHINE-VALIDATION.md` §14.

## 7. Delivery (one issue and one PR each)

1. **The watcher, dormant for WireGuard.**
   - Code: D1-D3, D5, D6, with the unit and integration tests. The watcher
     follows a WireGuard session only if one is adopted, and nothing starts
     it for WireGuard yet.
   - Docs: `docs/ARCHITECTURE_OVERVIEW.md` (the component line and the
     dead-peer flow).
2. **The start, the gate and the live runs.**
   - Code: D4 and D7.
   - Docs:
     - the README dead-peer section, the feature bullet and the component
       line, all of which say OpenVPN only today;
     - `docs/MACHINE-VALIDATION.md` §14, with the WireGuard runs and its
       precondition;
     - `CHANGELOG.md`;
     - the `vpn` help, if it names OpenVPN.

**Rollback:** `vpn config dead-peer-recovery off`, or reinstall the previous
release.

## 8. Deviations from the PRD

- **X3 (corrects a fact in the approved PRD).** W3 says 41 restores the
  WireGuard endpoint route and records it, so the 30 s grace (X2) applies. It
  doesn't: 41 exits before its WireGuard code (§2).
  - **For WireGuard:** no grace; the reconnect starts as soon as the peer
    counts as dead. That is faster, and the gate's criteria are measured with
    it.
  - **Not fixed here:** 41 doesn't restore a WireGuard endpoint route after a
    network change. A stale route makes the tunnel look dead, so the watcher
    recovers it within about 3 minutes. A faster fix in 41 itself is a
    possible follow-up issue.
- **Tighter than the PRD:** the handshake age is read only once the whole
  OpenVPN rule holds, not after any failed probe (same result, fewer reads).
- **Criterion 3, live:** the gate's 10-minute `idle` mode, with a day of
  `reconnect.log` as supporting evidence.
- **The gate** reads the endpoint from the session record. The PRD only said
  "the endpoint's replies".
- **Delivery:** the start (W1) ships in PR 2 with the gate, not PR 1, so no
  WireGuard user runs the watcher before it passed live.

## 9. Requirement trace

| PRD | Decision |
| --- | --- |
| W1 start | D4 (PR 2) |
| W2 detection | D2, D3 |
| W3 recovery | D5, X3 |
| W4 following the session | D1 |
| W5 status, doctor | D6 |
| W6 one setting | D6 |
| W7 scope of control | D1 |
| W8 DNS | D5, D7 |
| Criterion 1, 2 | D7 |
| Criterion 3 | D2, §6, D7 (`idle`) |
| Criterion 4 (kill switch on) | D5 |
| Criterion 5 (status) | D6 |
| Criterion 6 (stops, speedtest, foreign link) | D6, D1, D5 gates |
| NFR security, cost, tests | §4, §5, §6 |
| Answers 1-4 | D2, D2 constants, D6, D5 |

## 10. Agent Review (2026-12-21, v0.1)

| Agent | Score | Folded into v0.2 |
| --- | --- | --- |
| architecture-designer | 3 | X3 (41 doesn't run for WireGuard); the cleanup and DNS finding; the stale endpoint route; the redundant refresh; 50's shared lock; the inline handshake read; the rename alias; the start moved to PR 2 |
| security-validator | 4 | §4 restated (root has the profile parsed; the hash gap accepted); no key-printing `wg`; the gate validates the endpoint; X1 stated for WireGuard |
| code-quality-analyzer | 3.5 | `W_PROTO` and the fast-path order; the per-pass idle delta; the handshake check in `tw_check_dead`, skipped without an interface; the unknown age logged once and rate-limited; `TW_` constants; the alias |
| test-automation-qa | 3.5 | isolation from the live WireGuard session; the harness by interface; boundaries 149/150/151 and tx deltas 0-3; the rewritten assertions; the cleanup DNS test; the `idle` mode and the handshake maximum |
| documentation-knowledge-manager | 3.5 | the requirement trace; W6 and answer 4 as decisions; the deviations; the docs for each PR; rollback; the gate's protocol choice |

## 11. Approval

Approved by Doctor Hubert on 2026-12-21 (v0.2). Delivery starts with PR 1 (§7).
