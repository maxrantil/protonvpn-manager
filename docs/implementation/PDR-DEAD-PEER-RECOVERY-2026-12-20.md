# PDR: Recover from a dead OpenVPN peer instead of blackholing traffic

**Document Version**: 0.2 (revised after the core review; approved)
**Date**: 2026-12-20
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-20 by Doctor Hubert (v0.2, with deviation X1)
**PRD**: `docs/implementation/PRD-DEAD-PEER-RECOVERY-2026-12-20.md` (approved 2026-12-20, v0.2)
**Related Issues**: #373 (related: #227, #294, #308)

---

## 1. Summary

| Part | File | What |
| --- | --- | --- |
| Watcher | `src/vpn-tunnel-watch`, installed to `/usr/local/lib/protonvpn-manager/` (root, 755) | One per machine. It checks this tool's OpenVPN session every 15 s, detects a dead tunnel and recovers it |
| Recovery library | `src/vpn-recovery`, installed to `/usr/local/bin/` next to `vpn-utils` (root, 644, sourced only) | `as_user`, the user-config reader, the profile checks, the speedtest pause, the 41 wait and grace, and the reconnect. They move out of `50-vpn-reconnect` so that the hook and the watcher share them |
| Start | `src/vpn-connector` | After a successful OpenVPN connect: `sudo -n <watcher> start`, detached. Never for WireGuard |
| Stop | `src/vpn` (the user's commands) | `connect`, `disconnect`, `reconnect`, `kill-all`, `cleanup` and `emergency-reset` stop the watcher first, and wait for it to exit |
| Status | `src/vpn-manager` `show_status`, the accessible status, `vpn doctor` | Show the watcher's state; `doctor` warns when a session has no watcher |
| Setting | `~/.config/vpn/config` | `DEAD_PEER_RECOVERY=true` by default; set with `vpn config dead-peer-recovery on\|off` |
| Install | `install.sh` | Installs both files root-owned; no sudoers rule (as for WireGuard, PDR-WIREGUARD D2) |

**Terms.** The *uplink* is the wifi or wired link and its own default route
and DNS. A *dead* tunnel is defined in D3. In the *fallback*, this tool's
tunnel routes are gone and traffic uses the uplink, unprotected.

## 2. Findings that shape the design (live and code, 2026-12-20)

- **The DCO tunnel's counters work.**
  `/sys/class/net/tun0/statistics/rx_packets` grew 232492 → 232521 in 2 s. A
  bash `read` of it spawns no process. Whether OpenVPN's keepalives (`ping 10`)
  count in it with DCO is not known yet. PR 2 measures it on an idle tunnel,
  and D3 works either way.
- **No IPv6 routes on tun0.** Proton pushes `redirect-gateway ipv6`, but tun0
  has no IPv6 address, only `fe80::/64`. The kill switch's IPv6 guard and the
  leak protection handle IPv6, not tunnel routes.
- **A ping-restart removes the VPN DNS** (`--down` with `restart`) and re-adds
  it on success (19:32).
- **A reconnect removes the routes first.**
  - `50`'s reconnect runs `vpn-manager cleanup`, which deletes tun0 and with it
    the `/1` routes, then `vpn-connector custom`. The connector adds routes
    only after a successful start, and `cleanup_failed_connection_processes`
    stops each failed attempt's OpenVPN.
  - With the kill switch off, the IPv6 guard and DNS guard also go at that
    `cleanup`.
  - With the kill switch on, `VPN_KEEP_KILL_SWITCH=1` keeps it through
    `cleanup` (`release_vpn_network_state`, `clear_stale_vpn_state`; verified).
- **Profiles are already safe for root.**
  - `vpn-connector` rejects every directive that runs programs or loads plugins
    (`validate_profile_content`: `plugin`, `up`, `script-security`,
    `tls-verify` and others).
  - It writes the root-owned session copy from the same text it validated
    (`vpn-connector` around line 1119), so there is no window between the check
    and the copy.
  - A reconnect through the connector inherits all of this.
- **Clocks.** `/proc/uptime` is CLOCK_BOOTTIME and **includes** time spent
  suspended. `sleep` and `read -t` time out on the monotonic clock, which does
  not advance in suspend.
  - So a gap in `/proc/uptime` much longer than the check interval reveals a
    suspend.
  - Every watcher timing uses `/proc/uptime`, never `date +%s` differences.
    `dmesg -T` was skewed by suspend.
- **Who calls `vpn-manager`.**
  - The user's commands go through `src/vpn`.
  - Internal callers call `vpn-manager` directly: the connector (lines 539,
    1099, and 1285 on AUTH_FAILED), `50` and the watcher.
  - So stopping the watcher in `src/vpn` stops it for the user's commands and
    never for an internal cleanup.

## 3. Decisions

### D1 Start: one root watcher, started by the connector (PRD option A)

- **Starting it.** `vpn-connector` starts it at the end of a successful OpenVPN
  connect, after `save_reconnect_state`, with
  `sudo -n /usr/local/lib/protonvpn-manager/vpn-tunnel-watch start`.
  - That is the same `sudo` as the OpenVPN start seconds earlier, so it adds no
    prompt.
  - If `sudo -n` fails, for example with sudo limited to named commands,
    `connect` prints a warning and `status` and `doctor` show recovery as not
    running.
  - The README gives a sudoers line for such setups. No sudoers rule is
    installed, as for WireGuard.
- **`start` takes no other arguments.**
  1. It checks that it runs as root.
  2. It re-executes itself with `env -i` and a fixed `PATH`, passing only
     `SUDO_USER`.
  3. It checks `root_owned_safe` for itself, `/usr/local/bin`, `vpn-utils` and
     `vpn-recovery`. This is an inline copy, because it must run before those
     files are trusted, the same reason 40, 41 and 50 carry one.
  4. It sources them and sets every path constant after sourcing, as the hooks
     do.
  5. It detaches with `setsid` and closes all inherited descriptors.
- **One watcher.** It takes `flock -n` on
  `/run/protonvpn-manager/tunnel-watch.lock`. The directory is root 700 and
  checked with `-O` and `! -L`, as `acquire_lock` does. If the lock is held,
  the new watcher exits at once.
- **Descriptors.** The lock is held on fd 9. Every child (probe, `cleanup`,
  connector) is run with `9>&- 200>&-`, so a daemonized OpenVPN never inherits
  a lock (the pattern of `tunnel_gateway_probe`).
- **The user.** The user is `detect_real_user`. Files in the user's home are
  read only as the user (`as_user`).

### D2 What the watcher follows, and when it exits

- **Each check.** The watcher loads the session record and checks
  `openvpn_is_ours`. A session stays the same while the record's `started`
  value and the OpenVPN PID stay the same.
- **A new session** comes from its own reconnect, or from 50's: that
  reconnect's connector tries to start a watcher, finds the lock held, and
  exits. The watcher adopts the session and resets its detection counts, but
  not its backoff (D4).
- **No session, and the watcher is not recovering**: someone else stopped the
  VPN (for example, `vpn-manager cleanup` run directly), so the watcher exits.
- **A WireGuard record, or a `pending` setup** (`session_setup_in_progress`):
  the watcher does nothing that check.
- **The setting is turned off** (D7): the watcher writes `state=off` and exits.
  A reconnect it has in flight finishes first.

### D3 Detection (PRD F1)

The loop is deadline-based. Each pass waits for whatever remains of 15 s
(`read -t` on a pipe, not a `sleep` process), measured on `/proc/uptime`.

1. **The tunnel received something.** If `rx_packets` grew since the last pass,
   the tunnel is healthy: the failure record is cleared and nothing is sent. If
   the counter went down, or the interface index changed, the tunnel was
   recreated: the watcher starts over as for a new session.
2. **Idle.** If neither `rx_packets` nor `tx_packets` grew, nothing is being
   blackholed. The watcher probes at most every 60 s while idle.
3. **Otherwise it probes** with `tunnel_gateway_probe` (two pings, `-W1`):
   - 0: healthy, so clear;
   - 2 (inconclusive): ignored;
   - 1: a failure. The first failure records its time.
4. **Dead**, when all of these hold:
   - at least 90 s on `/proc/uptime` since the first failure, longer than
     `ping-restart 60`, so that OpenVPN's own restart comes first;
   - at least 3 failed probes;
   - `rx_packets` has not grown since the first failure. That is the PRD's
     second signal: the probes' replies would have raised it, so a gateway that
     ignores ICMP but forwards traffic is not called dead.
5. **Suspend.** If more than 45 s of `/proc/uptime` passed between two passes,
   the machine slept. The failure record and the backoff reset, which answers
   PRD question 4: a fallback does not survive a suspend. On resume, 41 has
   its grace period first (D4).

Dead is reached 90 to 105 s after the first lost packet.

### D4 Recovery (PRD F2 to F6, and X1)

On a dead tunnel, the watcher does this at each attempt:

1. **Gates**, re-read at every attempt:
   - the setting (D7);
   - a speedtest running (`speedtest_running`);
   - a `pending` setup;
   - 41's lock and its grace period (`wait_for_server_route`,
     `in_restore_grace`), 30 s for the watcher (X2);
   - its own backoff.

   If any of them blocks, it waits for the next pass. 50's `AUTO_RECONNECT` and
   `check_kill_switch` gates are **not** applied, by PRD F1 and question 1.
2. **The kill switch**, read now with `vpn-kill-switch is-enabled`:
   - On: `vpn-kill-switch refresh` for the current uplink. The state becomes
     `reconnecting`.
   - Off: the state becomes `fallback` **now**. The `cleanup` in step 4 takes
     the routes, the IPv6 guard and the DNS guard down (X1).
3. **Takes `/run/protonvpn-manager/reconnect.lock`** (`flock -n`, shared with
   50). If 50 holds it, the attempt waits for the next pass.
4. **Reconnects** with `attempt_reconnect` from `vpn-recovery`:
   `vpn-manager cleanup`, then `vpn-connector custom <last profile>`, both with
   `VPN_KEEP_KILL_SWITCH=1`. This is the same code 50 runs today, with the
   profile's path checks and hash, and the connector's own profile validation.
   - The attempt is recorded in `reconnect.attempts`, so 50's cooldown sees it.
   - 50's `MAX_ATTEMPTS` cap does not apply to the watcher, which has its own
     backoff.
5. **Success:** the connector restores the routes and DNS, and the watcher
   adopts the new session (D2), with the state `connected`.
6. **Failure:** the next attempt follows the backoff: 1, 2, 5 minutes, then
   every 5 minutes on `/proc/uptime` (PRD question 3). The backoff goes back to
   the start only after 10 minutes of `connected`, so that a flapping uplink
   does not reconnect on every short success.

- **The kill switch toggled during recovery.** It is read at every attempt and
  every pass. Turning it on during a `fallback` makes the next attempt refresh
  and keep it on, with the state `reconnecting`. Turning it on goes through
  `vpn-kill-switch enable`, which blocks at once, so there is no window. Turning
  it off moves `reconnecting` to `fallback`.
- **F4, the state is never assumed.** In `fallback` no OpenVPN of this tool
  runs: the `cleanup` stopped it. It cannot restore routes on its own, so the
  routes and OpenVPN's state cannot diverge. Every pass checks for a session.
- **Fallback DNS.** After the first attempt's `cleanup`, the watcher checks
  that `resolv.conf` no longer names the VPN's DNS server, and logs a warning if
  it does.
- **Time to traffic (PRD criterion 1)**, with the kill switch off:
  - the uplink carries traffic about 95 to 110 s after the peer died (dead plus
    `cleanup`);
  - a working tunnel follows when a connect succeeds: the connector's three
    attempts take about 126 s, so its first chance ends near 240 s.

  Criterion 1 ("working internet within 4 minutes") is met by the uplink.

### D5 Stopping (PRD F7)

- **The user's commands stop it first.** `src/vpn` runs
  `sudo -n <watcher> stop` for `connect`, `disconnect`, `reconnect`,
  `kill-all`, `cleanup` and `emergency-reset`, **before** calling
  `vpn-manager` or the connector.
- **`stop` checks what it signals.** It reads
  `/run/protonvpn-manager-watch/pid`. It checks that the PID is a root process
  whose `comm` and `cmdline` are the watcher's. Then it sends TERM to the
  watcher's process group, which includes a reconnect in flight, and waits up
  to 10 s for the group to exit, escalating to KILL.
- **The user's command runs last.** The connector's TERM handler may run
  `vpn-manager stop` with the inherited `VPN_KEEP_KILL_SWITCH=1`. Because the
  user's own `vpn-manager stop` or `cleanup` runs only after the group has
  exited, its normal release of the kill switch comes last.
- **Internal cleanups never stop the watcher.** The connector's own cleanups
  (including AUTH_FAILED), 50's reconnect and the watcher's reconnect call
  `vpn-manager` directly. No environment variable or parent-PID check is
  involved.
- **On exit** (EXIT trap), the watcher removes its PID file and writes
  `state=stopped`.

### D6 State file and status (PRD F8)

- **Paths.**
  - `/run/protonvpn-manager-watch/` is a root directory, mode 755, checked with
    `-O` and `! -L`.
  - It holds `state` and `pid`, both root 644, and nothing sensitive.
  - The lock stays in the root-only `/run/protonvpn-manager`.
  - The split is deliberate: the user must read the state but not the locks.
- **`state` format.** It is written atomically (`mktemp` in the directory, then
  `mv`) in the session-record format:
  - `version=1`;
  - `state=connected|not-passing|reconnecting|fallback|off|stopped`;
  - `since=<epoch>` (for display only);
  - `attempt=<n>`, the number of reconnects since the tunnel was declared dead;
  - `next=<epoch>` (for display);
  - `session=<started>`;
  - `updated=<uptime s>`.
- **Reading it.** `show_status` uses the same rules as `session_record_load`: a
  root-owned regular file, every line a known key, each key once, at most
  1 KiB. The file counts as **stale**, so that recovery shows as not running,
  when any of these holds:
  - `updated` is more than 45 s behind `/proc/uptime`;
  - `session` is not the current session's `started` value;
  - the state is `stopped`.
- **Display.** These lines come on top of today's lines:
  - `not-passing`: `⚠ VPN Status: CONNECTED, NOT PASSING TRAFFIC (since HH:MM)`
  - `reconnecting`: `⚠ VPN Status: RECONNECTING (attempt N, kill switch on, traffic blocked)`
  - `fallback`: `✗ VPN Status: NOT CONNECTED, traffic NOT protected (using <uplink>; reconnecting, attempt N, next try HH:MM)`
  - A session with stale or no state:
    `Dead-peer recovery is not running` (and in `vpn doctor`).
  - `off`: `Dead-peer recovery: off`.

  The accessible status uses the same words without symbols.
- **Notification and log.** The change to `fallback` sends one `notify_event`.
  Every state change goes to `reconnect.log`, as the user, as 50 does.

### D7 Setting (PRD question 1)

- **The key.** It is `DEAD_PEER_RECOVERY`, deliberately not
  `AUTO_RECONNECT_*`, because it does not depend on `AUTO_RECONNECT`. It is on
  unless the config holds exactly `DEAD_PEER_RECOVERY=false`. Any other value
  counts as on.
- **Reading it.** The config is read as the user only at start, at the first
  failed probe and before each attempt, never on a healthy pass. The read
  checks the file as the user with `test -f` and `! -L`, then runs
  `timeout 2 as_user head -c 4096`, so a FIFO cannot hang the watcher.
  `vpn-recovery`'s config parser accepts the key only by an exact match.
- **Setting it.** `vpn config dead-peer-recovery on|off|status` is its own
  `case` branch next to `auto-reconnect`, in the help and in the usage text.
  Turning it on takes effect at the next connect. Turning it off takes effect
  at the next failed probe.

### D8 `vpn-recovery` and `50-vpn-reconnect`

- **What moves.** Unchanged, these move into `vpn-recovery`: `as_user`,
  `user_cat`, `validate_profile`, `speedtest_running`, `wait_for_server_route`,
  `in_restore_grace`, `attempt_reconnect`, `log_event` and the config parser.
- **What stays in 50.** `check_cooldown` (wall clock, `MAX_ATTEMPTS`) stays,
  with its behaviour unchanged. Moving it onto `/proc/uptime` is outside this
  PRD.
- **How 50 sources it.** 50 checks `root_owned_safe` on `vpn-recovery`, as it
  does for `vpn-utils`. If the file is missing or untrusted, 50 logs an ERROR
  to `reconnect.log` and exits, rather than exiting silently.
- **An older installed 50** does not source the library. It still uses the
  same lock and attempts files, so it stays safe alongside the watcher. The
  README's upgrade note says to reinstall 50 by hand.

## 4. Security

- **Root code.** It is root-owned and installed by `install.sh`. The watcher
  runs with `env -i` and trusts no argument besides `start` and `stop`, no
  environment variable and no user-writable path (D1).
- **The user's files.** Only the config and the last profile are read from the
  user's home, only as the user, and with a timeout.
  - The profile passes 50's path and hash checks, then the connector's
    directive check.
  - The connector writes the root copy from the validated text (§2).
  - **Accepted:** any process of the user can now cause a root reconnect
    without sudo, by killing the tunnel. That reconnect uses only a validated
    profile from the user's own locations, which is the same reach 50 has had
    since #227.
- **Kill switch on means no fallback.** The fallback is a side effect of
  `cleanup`, and `VPN_KEEP_KILL_SWITCH=1` keeps the kill switch through it
  (verified).
  - The IPv6 and DNS guards are removed even then: the kill switch covers
    those leaks (the comment in `vpn-utils`).
  - The live test checks IPv6 and port 53 during a reconnect with the kill
    switch on.
- **Stopping by PID.** The PID is checked against root ownership, `comm` and
  `cmdline` before any signal, so a reused PID is never signalled.
- **State file.** It is root-written and world-readable, holds only states and
  times, and is parsed line by line, never sourced.
- **The kill switch off, from the first attempt.** Real-IP traffic, IPv6 and
  DNS use the uplink. This is X1, approved. It only happens after the 90 s
  dead window, which is longer than OpenVPN's own 60 s recovery.

## 5. Performance

- **A healthy pass** spawns nothing. It reads `rx_packets`, `tx_packets` and
  `/proc/uptime` with bash `read`, loads the session record and checks the PID
  with builtins, and waits with `read -t`. The PR 2 tests assert no spawn on the
  healthy path.
- **An idle tunnel** gets at most one probe a minute, of 1.5 s, with two pings
  and `-W1`.
- **A failing tunnel** gets one probe per pass, 3 to 7 probes before it counts
  as dead.
- **Memory:** one sleeping bash process.

## 6. Testing

### Seams

`vpn-tunnel-watch` is sourceable (`[[ ${BASH_SOURCE[0]} == "$0" ]] && main`).
The following default to the real paths and are overridden after sourcing, as
50's tests do:

- `SYS_NET`, `PROC_DIR`, `UPTIME_FILE`;
- `RUN_DIR`, `WATCH_DIR`;
- `TW_INTERVAL` (0 in tests);
- the functions `tunnel_gateway_probe`, `session_record_load`,
  `openvpn_is_ours`, `attempt_reconnect` and `kill_switch_enabled`.

The logic is a pure step function, `watch_step`. It takes rx, tx, the probe
result, the uptime, the session identity, the setting and the kill switch, and
returns the new state and an action. The loop around it is thin.

### Unit tests (fakes; registered in `unit_tests.sh` `focused_suites`)

- **Detection:**
  - rx growth clears;
  - an idle tunnel is probed at most once a minute;
  - an inconclusive probe is ignored;
  - 89 s against 90 s;
  - fewer than 3 probes;
  - rx growth during the window;
  - the counter resetting or the interface index changing.
- **Suspend:** an uptime gap of 44, 45 and 46 s.
- **Backoff:** 1, 2, 5, then 5 minutes against a fake uptime; the reset after
  10 minutes connected; no reset on a short success.
- **Adoption and exits:**
  - a new session started by the watcher, by 50 and by the user;
  - the record changing between the load and the PID check;
  - no session while not recovering, so the watcher exits;
  - the setting off, so the watcher exits after a reconnect in flight finishes.
- **Kill switch:**
  - off gives `fallback` at the attempt, before the connect result (X1);
  - on gives `reconnecting` with a refresh and never `fallback`;
  - toggled both ways mid-recovery.
- **State file:**
  - the writer;
  - the reader rejects a bad key, a duplicate, a non-root owner, a symlink,
    more than 1 KiB, `updated` older than 45 s, a session mismatch and a
    `stopped` state.
- **Config:** `true`, `false`, junk and a missing file; a FIFO as the config
  times out.

### Integration tests

- **The gates in order:** setting, speedtest, pending, 41 lock, grace,
  backoff, kill switch, then the lock and the reconnect.
- **Lock contention:**
  - 50 holds it, so the watcher waits;
  - the watcher holds it, so 50 skips;
  - a holder killed mid-recovery releases it;
  - no lock is inherited by a fake daemon child (checked through its
    `/proc/<pid>/fd`).
- **Start and stop:**
  - two starts at once give one watcher;
  - `start` with extra arguments is refused;
  - `stop` with a stale or reused PID signals nothing;
  - `stop` waits for the group;
  - the order holds: the watcher group has exited before `vpn-manager stop`.
- **Internal callers:** an internal `vpn-manager cleanup` (as on AUTH_FAILED)
  does not stop the watcher.
- **The connector:** it starts the watcher after a successful OpenVPN connect,
  never for WireGuard, and only warns when `sudo -n` fails.
- **50 after the move:**
  - its existing tests (`test_auto_reconnect`, `test_server_route_hook`) pass
    unchanged;
  - a missing or untrusted `vpn-recovery` gives an ERROR log line;
  - an old-style 50 and the watcher share the lock and the attempts file.
- **Status, accessible status and `doctor`:** each state, plus stale and
  missing.
- **Gates:** ShellCheck 0.12 (`-S warning`) and shfmt cover the two new files.

### End-to-end, live (`tests/live/dead-peer-gate.sh`, in `by_hand`)

The gate follows the pattern of `tests/live/wireguard-gate.sh`.

- **A separate root watchdog** starts before any rule. If the script dies, by
  a signal, SIGKILL or a lost terminal, it removes the rule and runs
  `vpn cleanup` within 6 minutes.
- **The rule.** One iptables rule with a unique comment per run, dropping only
  the current server's IP and port. It is removed by that comment.
- **Kill switch off:**
  - `not-passing` comes after about 90 s, then `fallback`;
  - the uplink works, the `/1` routes are gone, and `resolv.conf` holds no VPN
    DNS;
  - after the rule is removed, the state goes back to `connected` within the
    backoff.
- **Kill switch on:**
  - a public IPv4 probe, an IPv6 probe and a port 53 probe outside the tunnel
    all fail throughout;
  - the state is `reconnecting`, then `connected`.
- **Teardown** restores the user's kill switch, `AUTO_RECONNECT` and
  `DEAD_PEER_RECOVERY` settings.
- **The run is recorded** in `docs/MACHINE-VALIDATION.md`.

## 7. Delivery (one issue and one PR each, in order)

1. **`vpn-recovery`, with 50 moved onto it**, and no behaviour change.
   - Tests: 50's existing tests unchanged, the loud-fail test, the install
     test.
   - Docs: `docs/ARCHITECTURE_OVERVIEW.md`.
2. **The watcher, the connector start and the `src/vpn` stops (D1 to D5).**
   - Tests: the unit tests, and the integration tests for start, stop,
     internal callers, locks and the connector.
   - Also the idle keepalive measurement (§2).
3. **The state file, status, `doctor`, the setting and the notification (D6,
   D7), and `install.sh`.**
   - Docs:
     - the README hooks note, around line 265;
     - the auto-reconnect section, around lines 1121-1140, with a new
       dead-peer subsection, the sudoers line and the upgrade note for 50;
     - the status section, around line 1020;
     - the config list;
     - the `vpn` help;
     - `CHANGELOG.md`.
4. **The live gate (§6) and its record** in `docs/MACHINE-VALIDATION.md`.

**Rollback:** `vpn config dead-peer-recovery off`, or reinstall the previous
release.

## 8. Deviations from the PRD

- **X1 (approved by Doctor Hubert, 2026-12-20).** The fallback happens when
  recovery starts, about 95 to 110 s after the peer died, not after 120 s of
  failed reconnects. This replaces two parts of the PRD:
  - question 2's answer (120 s);
  - F3's "remove only the tunnel routes, leave the server host route": the
    first attempt's full `cleanup` removes tun0 with all of its routes, the
    IPv6 and DNS guards, and the server host route.
  - **Why:** keeping a dead tunnel's routes for another 120 s only blackholes
    traffic longer, and a reconnect needs the `cleanup` anyway.
  - **Cost:** with the kill switch off, traffic is unprotected from the first
    attempt, even when the next connect would have succeeded. The user chose
    availability over protection by turning the kill switch off.
  - **Alternative not taken:** hold off the `cleanup` until 120 s.
- **X2 (asked for by Doctor Hubert, 2026-12-21, #385).** The watcher waits
  30 s after a server route restore by `41-vpn-server-route`, not 41's 90 s
  (`50-vpn-reconnect` keeps 90 s).
  - **Found live (#383):** during a dead peer, NetworkManager's connectivity
    check fails and 41 restores the routes. With 90 s, the recovery started
    at about 195 s in two of four runs, close to PRD criterion 1 (240 s).
  - **Why 30 s is enough:** the watcher acts only after 90 s of failures,
    after a resume too (detection starts over), so 41's resume grace has
    mostly run out by then. During a dead peer the restore is a reaction to
    the dead tunnel, not its cure.

## 9. Requirement trace

| PRD | Decision |
| --- | --- |
| F1 detection, without NM events, `AUTO_RECONNECT` or the kill switch | D3, D4 step 1 |
| F2 reconnect under the safeguards | D4 steps 1, 3 and 4, D8 |
| F3 fallback with the kill switch off | D4 step 2, X1 |
| F4 the state is never assumed | D4 |
| F5 kill switch on: no fallback, refresh; turned on during a fallback | D4 step 2, D4 toggle rule |
| F6 return | D4 step 5, D2 |
| F7 stop | D5 |
| F8 status, notification, log, stale state | D6 |
| F9 only this tool's OpenVPN | D1 (never for WireGuard), D2 |
| NFR security | D1, §4 |
| NFR lifecycle (crash, suspend) | D1 lock, D5 EXIT trap, D6 staleness, D3 step 5, `doctor` |
| NFR cost | D3, §5 |
| NFR no systemd | D1 |
| NFR installed by default | §1, PR 3 |
| NFR tests | §6 |
| Criterion 1 (4 minutes) | D4 time to traffic |
| Criterion 2 (no action on a short outage) | D3 step 4 (90 s > 60 s) |
| Criterion 3 (kill switch on, nothing leaks) | D4 step 2, §4, live gate |
| Criterion 4 (four states) | D6 |
| Criterion 5 (disconnect, not ours, speedtest) | D5, D2, D4 step 1 |
| Q1 on by default | D7 |
| Q2 120 s | replaced by X1 |
| Q3 backoff | D4 step 6 |
| Q4 suspend | D3 step 5 |

## 10. Agent Review (2026-12-20, v0.1)

Each agent's score for v0.1, and what was folded into v0.2:

### architecture-designer (3.5)

- no self-stop through internal cleanups (D5 moved to `src/vpn`);
- 50's reconnect no longer stops the watcher;
- a backoff of its own on `/proc/uptime`, with the `MAX_ATTEMPTS` cap not applied;
- every gate of 50 listed or explicitly dropped;
- descriptors closed for children;
- `sudo -n` documented;
- `doctor` warning;
- paths settled;
- the X1 cost stated;
- the time to `fallback` stated.

### security-validator (3)

- the profile path to root (already blocked by `validate_profile_content` and the copy from validated text, §2; the residual risk accepted in §4);
- inherited locks;
- the `VPN_RECOVERY` variable removed;
- the order of the TERM handler and the user's stop (D5);
- `env -i`;
- the FIFO and timeout on the config read;
- state file 755/644 with `updated` and staleness;
- no sudoers rule, as for WireGuard;
- IPv6 and DNS in the live gate;
- the kill switch re-read at every attempt.

### performance-optimizer (3)

- the `/proc/uptime` wording corrected;
- a deadline-based loop with an elapsed-time dead rule;
- no spawns on a healthy pass;
- the probe gated by tx and capped at once a minute when idle;
- `-W1`;
- a 10-minute stability window for the backoff;
- a counter reset treated as a new tunnel.

### test-automation-qa (2.5)

- seams and `watch_step`;
- the race, lock, toggle, staleness, suspend boundary, start and backoff cases;
- the live gate on the `wireguard-gate` pattern (root watchdog, tagged rule, server IP only, settings restored, `by_hand`);
- the tests for each PR;
- a unit test for X1.

### code-quality-analyzer (3)

- `as_user` moves (it is only in 50);
- an inline `root_owned_safe` copy, justified;
- 50 fails loudly;
- the config key's exact match and its own `case` branch;
- config read only when needed;
- the `set -e` loop rules (the EXIT trap; `watch_step` returns its status);
- descriptors;
- paths;
- the cooldown's clock left as it is in 50;
- the key's name justified;
- ShellCheck and shfmt gates.

### documentation-knowledge-manager (3.8)

- X1 flagged with its cost and the alternative, also replacing F3's route scope;
- the requirement trace;
- `attempt N` defined;
- one run-directory rule;
- the docs for each PR;
- terms defined;
- `silent` renamed to `not-passing`;
- rollback;
- test registration.

## 11. Approval

Approved by Doctor Hubert on 2026-12-20 (v0.2), with deviation X1. Delivery starts with PR 1 (section 7).
