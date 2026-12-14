# PDR: Let the VPN recover by itself after suspend or a wifi reconnect

**Document Version**: 0.3 (Q1-Q3 decided)
**Date**: 2026-12-14
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-14. Doctor Hubert delegated Q1-Q3 to Claude, "long-term thinking: slow is fast" (§9)
**PRD**: `docs/implementation/PRD-RESUME-SERVER-ROUTE-2026-12-14.md` (approved 2026-12-14, v0.2)
**Related Issue**: #294 (related: #306)
**Root cause**: `docs/implementation/ISSUE-294-RESUME-ROOT-CAUSE-2026-12-12.md`

---

## 1. Summary

| Part | File | What |
| --- | --- | --- |
| Shared helpers | `src/vpn-utils` | `is_ipv4` and `is_root_private` move here from `vpn-kill-switch`, which already sources `vpn-utils`. New: `path_private <path> <mask>`, `run_dir_private <dir>`, `rate_exceeded`/`rate_record <file> <max> <window>` (from `40`'s `rate_limited`) |
| `openvpn_is_ours` | `src/vpn-utils` | The "this tool's OpenVPN" half of `vpn_is_healthy`, split out. `vpn_is_healthy`'s results don't change |
| `vpn_restore_server_route <iface>` | `src/vpn-utils` | The routing logic. One call; return code and tab-separated output lines (2.2) |
| `41-vpn-server-route` | `etc/NetworkManager/dispatcher.d/` | The root hook: events, trust, locks, uplink, rate limit, logging |
| `40-vpn-dns-repair` | same | Uses the shared rate limiter and `run_dir_private`. Behaviour unchanged; its tests guard the refactor |
| Installer | `install.sh`, `uninstall.sh` | Installs and removes `41` by default (2.4) |

`50-vpn-reconnect`, `50-vpn-sleep` and `vpn-connector` don't change.
`vpn-kill-switch` changes only by losing its two helpers to `vpn-utils`.

**Implementation order** (TDD at each step; step 1 is its own PR, see Q3 in §9):

1. Shared helpers, and move `40` onto them.
2. `openvpn_is_ours`.
3. `vpn_restore_server_route` (the existing RED test).
4. The `41` hook.
5. The installer.
6. Integration and end-to-end tests.
7. Docs (§6).
8. Live check (§5.7).

## 2. Design

### 2.1 Shared helpers and `openvpn_is_ours` (FR2)

- **`openvpn_is_ours`**: `vpn_is_healthy`'s checks up to and including the
  cmdline match (PID file, live root openvpn, our `--config`).
  - `vpn_is_healthy` becomes `openvpn_is_ours && <tunnel up>`.
  - Its header comment (callers, meaning) is updated.
  - Both functions are exported (`export -f`).
  - A static test checks that `vpn_is_healthy` still calls `openvpn_is_ours`.
- **`path_private <path> <mask>`**: true when the path exists, isn't a symlink,
  is owned by uid 0, its mode matches `^[0-7]{3,4}$`, and `mode & mask == 0`.
  - `is_root_private` becomes `path_private "$1" 022`, the same as today.
  - The session profile uses mask `077`.
- **`run_dir_private <dir>`**: `40`'s block of `umask 077`, `mkdir -p`, a
  directory, not a symlink, `-O`, and mode `& 022 == 0`.
- **`rate_exceeded <file> <max> <window>`** (read-only) and
  **`rate_record <file> <max> <window>`**: `40`'s `rate_limited` and
  `write_times` split into a check and a record.
  - `40` calls `rate_exceeded || rate_record`, which keeps today's behaviour:
    a limited run isn't recorded.
- **`root_owned_safe`** stays inline in each hook, because it runs before
  `vpn-utils` is sourced.

### 2.2 `vpn_restore_server_route <iface>` (FR1, FR2, FR4, NF1)

It reads `VPN_SESSION_PROFILE` and `VPN_TUNNEL_INTERFACE`, which the caller
sets. It doesn't check trust (the hook does) and works without root, so unit
tests run it against a fake `ip`. Every `ip` call is guarded (`if`, `|| true`),
so it's safe under `set -euo pipefail`. An `ip` failure means "skip", never an
abort.

**Validation**:

- `<iface>` must match `^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,14}$` (no leading `-`) and
  must not be the tunnel.
- An **address** is `is_ipv4` (base-10 octets, 0-255) and unicast:
  - first octet 1-223;
  - not `127/8`, `0/8` or `169.254/16`.
- A **gateway** passes the same checks.

**Steps**:

1. If `<iface>` is invalid, return **1** and run no `ip` call.
2. **Gateway**: from `ip -4 -o route show default dev <iface>`, tokenized with
   `read -ra`. Pick the route with the lowest `metric` (compared as `10#`;
   missing means 0) that has a valid `via`. `onlink` is accepted. If there's
   none, print `skip<TAB>-<TAB>-<TAB><iface>` and return 0.
3. **Addresses**: read at most 64 KiB of the profile. Strip `\r` and comments
   (`#`, `;`), and take field 2 of lines whose first field is exactly `remote`.
   Keep valid addresses only, deduplicated in order.
   - With no address (no profile, hostnames only, IPv6 only), print
     `skip<TAB>-<TAB>-<TAB><iface>` and return 0.
4. **Per address**: tokenize the first line of `ip -4 -o route get <addr>` for
   `dev` and `via`.
   - **Needs the route**: `dev` is the tunnel, or `dev` isn't `<iface>`, or
     `via` isn't `<gw>` (a stale or foreign route).
   - **Left alone**: the route goes via `<gw>` on `<iface>`, or the address is
     **on-link** (`dev <iface>` with no `via`: a server in the local subnet).
   - When needed: `ip -4 route replace <addr>/32 via <gw> dev <iface>`. On
     success it prints `restored<TAB><addr><TAB><gw><TAB><iface>`; on failure
     `failed<TAB>...`.
5. **Return codes**:
   - 0: nothing changed;
   - **10**: at least one route was restored and none failed;
   - **2**: at least one `replace` failed;
   - 1: invalid argument.

The output format, one line per event, `verb<TAB>addr<TAB>gw<TAB>dev`, is
documented in the function header. The hook logs it as is and never parses
prose. There's no dry-run mode.

### 2.3 Hook `41-vpn-server-route` (FR1, FR3, FR5-FR7, NF1-NF3)

**Shape**:

- It's a separate hook (PRD R1), modelled on `40`: `set -euo pipefail`, a fixed
  `PATH`, an ABOUTME pair, and it always exits 0.
- The logic sits in top-level functions (`event_ok`, `session_trusted`,
  `pick_uplink`, `hook_log`, `main`), with one `main "$@"` call at the end.
  Tests extract the functions the way `test_dns_repair_hook.sh` does.
- There are **no environment overrides**: every path is a fixed assignment made
  after sourcing.
- NetworkManager runs dispatcher scripts one at a time, in name order. `41` runs
  after `40` and before `50`.

**Order of checks** (cheapest first):

1. **Event**: `ACTION` must be `up`, `dhcp4-change` or `connectivity-change`;
   everything else (`down`, `pre-down`, `dhcp6-change`, `reapply`, `vpn-*`, ...)
   exits (FR7).
   - For `up` and `dhcp4-change`, `$1` must match the interface pattern and
     must not be `lo`, the tunnel, or a virtual device (`/sys/devices/virtual/net/$1`
     exists).
   - For `connectivity-change`, `$1` is ignored.
2. **Pre-gate, before sourcing** (NF2): `/var/run/openvpn.pid` must be a
   non-empty regular file and `/run/protonvpn-manager-session` must be a
   directory, or exit. This makes events with no VPN nearly free.
3. **Source** `/usr/local/bin/vpn-utils` after `root_owned_safe` on the
   directory and the file. No development-mode fallback.
   - Then a **version-skew guard**: `declare -F openvpn_is_ours vpn_restore_server_route path_private > /dev/null || exit 0`.
     An older installed `vpn-utils` means do nothing.
4. **Session trust**: the session directory `path_private ... 022`, and
   `profile.ovpn` `path_private ... 077`, also a regular file.
5. **`openvpn_is_ours`**, or exit.
6. **`run_dir_private /run/protonvpn-manager`**, or log and exit. This comes
   before any file in it is opened.
7. **`50` busy** (FR3, R2): only if `reconnect.lock` is a regular file and not a
   symlink, open it with `exec 8<` (read-only, never created; a FIFO can't pass
   `-f`). If `flock -n 8` fails, exit.
   - `50` takes its lock only at its step 6, after its kill switch refresh. The
     window before that is harmless: `50` hasn't touched the session yet.
8. **Own lock**: `exec 9> server-route.lock` (guarded as in `40`), then
   `flock -n 9`. If it's already held, exit.
   - Lock 9 is held for the rest of the run: the profile read, the `ip` calls
     and the log write.
   - Children get `8<&- 9>&-` (`ip`, `logger`), so they don't inherit the lock.
9. **Uplink** (D2): from `ip -4 -o route show default`, the route with the
   lowest metric whose `dev` isn't the tunnel and isn't virtual, and which has a
   valid `via`. If there's none (`up` can come before the default route), log
   `skip` and exit. A later `dhcp4-change` or `connectivity-change` retries.
10. **Rate limit**: if `rate_exceeded server-route.times 3 30`, log and exit.
    The next event after the window retries. A limited run is a dead end only
    when no further event arrives, which is documented.
11. **Call** `vpn_restore_server_route "$uplink"` once. On rc 10 or 2, call
    `rate_record` and log every output line. On rc 0, log nothing (no churn).
    A missing gateway and the rate-limit skip are logged.

**Logging** (FR6):

- Each line goes to `logger -t vpn-server-route` and is appended to
  `/run/protonvpn-manager/server-route.log`.
- The log file must be regular, not a symlink, mode 600 (`umask 077`), written
  under lock 9.
- Once per run, if it's over 200 lines, it's trimmed with
  `tail -n 200 > tmp && mv`.

**Cost** (NF2):

- No VPN: exit at step 2 after two `stat`s and no fork.
- With a VPN: 2 fixed `ip` calls (uplink, gateway) plus 1 or 2 per address.
- No sleep and no network I/O, so the run is bounded far below NetworkManager's
  dispatcher timeout (about 20 s).

**Recovery time**:

- In the lab, OpenVPN recovered within 5 s of the route coming back, both
  before and after its restart.
- The pushed `ping-restart 60` and OpenVPN's handshake retransmits mean the 90 s
  target holds without signalling OpenVPN.
- Q2 covers a `SIGUSR1` nudge if the live check misses it.

### 2.4 Installer (FR5)

- `nm_dns_skip_reason`'s first check becomes a helper, `nm_running`.
- **`install_server_route_hook`**:
  - It runs after `install_nm_dns` whenever `nm_running` is true, also with
    `--no-nm-dns` (Q1).
  - It uses `ensure_root_dir` and `install_root_file 755`, like `40`.
  - If it fails, it only warns.
- `--uninstall-nm-dns` leaves `41` alone and says so.
- `--help` states that `--no-nm-dns` doesn't skip `41`.
- `uninstall.sh` removes `41`, and any `.41-vpn-server-route.tmp`.

### 2.5 Interplay

- **`50-vpn-reconnect`** (opt-in, D3). On the same event `41` restores the route
  first. `50` then sees tun0 DOWN, which isn't healthy, and reconnects (cleanup
  and connect).
  - Users who opted into `50` get a new connection instead of the recovered one.
    Both end connected.
  - `50` isn't changed. Teaching `vpn_is_healthy` to recognise a wedged or
    recovering tunnel is deferred to a follow-up issue (the PRD's out-of-scope
    item).
  - A hook test covers the `41`-then-`50` order: `41` restores, then `50` is
    entered with the lock free.
- **Kill switch on** (R5). The server rule is
  `-d <ip> [-p <proto> --dport <port>] -j ACCEPT`, by destination only, with no
  `-o` and no `-s` (`vpn-kill-switch`, rules 436/441). The restored route passes
  after a network change without `refresh`.
  - Extra `/32`s to other profile addresses stay blocked by the kill switch,
    which allows only the connected server.
- **What's outside the tunnel** (NF3). After resume, tun0 is DOWN, but OpenVPN
  keeps the `/1` routes: the #294 probe showed `tun0=DOWN vpn_routes=2`, and
  the live check routed the server via tun0 while it was DOWN. So all other
  traffic stays in the dead tunnel, and the hook adds `/32` paths only to the
  profile's server addresses.
  - With the kill switch off, a profile with several different server IPs gets
    a bypass to each one that needs it (FR4). All are Proton servers, and the
    Proton profiles in use list one IP.
- **DCO**: no difference. The server address is looked up in the main table.
- **OpenVPN exits later**: the `/32` is left behind (#306).
- **Known limit**: an uplink without internet (Ethernet with no upstream) that
  wins on metric gets the route. That's the same path the kernel would use
  anyway.

## 3. Security

| Threat | Mitigation |
| --- | --- |
| Planted session dir or profile | `path_private` 022 (dir) and 077 (profile), regular file, no symlink |
| Planted code | Only root-owned `/usr/local/bin/vpn-utils`, no fallback; version-skew guard |
| Planted FIFO or symlink in `RUN_DIR` (dispatcher hang) | `run_dir_private` before any open; `reconnect.lock` opened only if regular and not a symlink; log refused unless regular |
| Option injection into `ip` (D1) | Interface pattern with no leading `-`; addresses and gateways pass `is_ipv4` and the unicast checks; uplink names from `ip` output are validated again inside the function |
| Injection through profile or `ip` output | 64 KiB cap, comment strip, exact `remote` key, tokenized parsing, no shell interpolation |
| Environment from NetworkManager | Fixed `PATH`, no overrides; only `$1` and `$2`, both validated |
| Another process's OpenVPN | `openvpn_is_ours` |
| Event storms | Own flock; 3 restores per 30 s; no-op runs neither recorded nor logged |
| TOCTOU | Session dir and profile are writable only by root; `50`'s rewrite is excluded by its lock; lock 9 held across read, act and log |
| Traffic outside the tunnel | 2.5 (NF3) |

## 4. Traceability

| PRD | Design | Tests |
| --- | --- | --- |
| Success criterion 1 (VPN back within 90 s) | 2.3 (recovery time) | 5.6, 5.7 |
| Success criterion 2 (no leak while recovering) | 2.5 NF3 | 5.6 |
| Success criterion 3 (no change when nothing's broken) | 2.2 step 4; 2.3 steps 2 and 5 | 5.1, 5.3 |
| Success criterion 4 (installed by default) | 2.4 | 5.4 |
| FR1 (events, interface) | 2.3 steps 1 and 9; D2 | 5.3 |
| FR2 (only when broken, `openvpn_is_ours`) | 2.2 step 4; 2.1; 2.3 step 5 | 5.1, 5.2 |
| FR3 (kill switch, `50`'s lock) | 2.3 step 7; 2.5 | 5.3 |
| FR4 (only addresses that need it) | 2.2 steps 3 and 4 | 5.1 |
| FR5 (installed by default) | 2.4 | 5.4 |
| FR6 (logged) | 2.3 logging | 5.3 |
| FR7 (interfaces, events) | 2.3 step 1 | 5.3 |
| NF1 (security) | §3 | 5.1, 5.3 |
| NF2 (fast) | 2.3 cost | 5.3 (pre-gate) |
| NF3 (no new leak) | 2.5 | 5.6 |
| NF4 (shell standards) | 2.3 shape | ShellCheck `-S warning` |
| R1 (placement) | 2.3 (separate hook) | – |
| R2 (`50`) | 2.3 step 7; 2.5; D3 | 5.3 |
| R3 (gateway) | 2.3 step 9; D2 | 5.1, 5.3 |
| R4 (idempotent) | `replace`; 2.2 step 4 | 5.1 |
| R5 (kill switch) | 2.5 | 5.3 |

## 5. Testing (TDD, never on the live VPN)

Every new script is registered in `tests/unit_tests.sh` `focused_suites`, and in
`test_suite_safety.sh`'s isolated-suite list where `test_isolated_suites_are_registered`
requires it.

### 5.1 Unit: `tests/unit/test_server_route_restore.sh` (exists, RED)

- **Fake `ip`**: made per address (`route_get.<addr>`, falling back to
  `route_get`), honouring `show default dev X`, and with a `replace` failure
  switch.
- **Cases**: the 7 existing cases, plus:
  - **Stale and foreign routes**: a stale route through an old gateway; a route
    through another link (`dev eth0`).
  - **Untrusted values**: a hostile gateway in `ip` output; gateways that are
    `0.x`, `127.x`, `224+`, `256` or empty, or have leading zeros.
  - **Gateway selection**: the lowest metric wins; a missing metric counts as 0;
    a default with no `via` means `skip`.
  - **Several addresses**: one restored, one left alone; an on-link server left
    alone.
  - **Profile parsing**: `\r` line endings; commented `remote` lines; IPv6-only
    and hostname-only profiles give `skip`.
  - **`ip` failures**: `route get` empty or failing means a skip;
    `replace` failing gives rc 2 and `failed`.
  - **Return codes and arguments**: rc 10 on restore, rc 0 on no-op; the
    tunnel as `<iface>` gives rc 1; a 15-character name passes and a
    16-character one fails; a leading `-` fails.

### 5.2 Unit: shared helpers and `openvpn_is_ours`

- **Existing `vpn_is_healthy` cases** in `test_hardening.sh` and
  `test_process_detection.sh` stay unchanged. Add `openvpn_is_ours` true with
  tun0 DOWN, and the static "calls `openvpn_is_ours`" check.
- **`path_private`**: the masks, a symlink, a wrong owner, odd modes.
- **`rate_exceeded`/`rate_record`**: window expiry and future timestamps.
- **`40`'s existing suite** passes unchanged after it moves onto the shared
  helpers.
- **Kill switch suites** pass unchanged after `is_ipv4` and `is_root_private`
  move.

### 5.3 Hook: `tests/unit/test_server_route_hook.sh` (new)

Functions are extracted from the hook, as in `test_dns_repair_hook.sh`. The
sandbox has a fake `ip`, `logger` and `pgrep`, a real `flock`, and a fake
openvpn process (a sleeping process with our argv and a PID file).

- **Static checks**: fixed paths after the `source` line; fixed `PATH`; the
  event check comes before `source`; no `${VAR:-}` overrides.
- **Events**: each ignored event; `lo`, `tun0` and a virtual interface (via a
  fake sysfs root extracted in the function under test); a hostile `$1`; a
  hostile `$1` with `connectivity-change`.
- **Gating**: the pre-gate (no PID file, no session dir) runs no fork; someone
  else's openvpn; an untrusted session dir or profile (owner, mode, symlink); an
  old `vpn-utils` without the new functions.
- **Locks**:
  - `reconnect.lock` held (exit); it's never created; a FIFO or symlink
    `reconnect.lock` is skipped without hanging.
  - `41`'s own lock held.
  - The lock fd doesn't leak into `ip` (`fd9-open`, as in the DNS hook test).
  - A symlinked or foreign `RUN_DIR`.
- **Uplink**: wifi and Ethernet both up (the lowest metric wins); no uplink
  (`up` before the default route); a later `dhcp4-change` restores.
- **Rate limit**: the 4th restore within 30 s is skipped; no-op runs don't
  count; the window expires.
- **Logging**: the lines in the log file, mode 600, a symlinked log refused, the
  trim at 200 lines, no-ops not logged.
- **Always exits 0**, also when the function returns 2.
- **`41` then `50`**: after `41` restores, `50`'s lock is free and the session
  is untouched.
- **Kill switch (R5)**: with the kill switch on, the generated rules for the
  server contain `-d` and no `-o`/`-s`.

### 5.4 Installer: `tests/unit/test_install_nm_dns.sh`

- `41` is installed root 755 through `install_root_file` when NetworkManager
  runs, also with `--no-nm-dns`. Without NetworkManager it's skipped, and a
  failed install only warns.
- `--uninstall-nm-dns` leaves `41` and says so.
- `uninstall.sh` removes `41` and its tmp file.
- `50-vpn-reconnect` is still never installed.

### 5.5 Integration: `tests/integration/test_server_route_hook_chain.sh` (new)

The hook's `main` runs against a fake `ip` that keeps routing state and a real
`flock`, through the whole chain: event, gates, uplink, function, record, log.

Sequences:

- resume (`up` with no gateway, then `dhcp4-change`);
- network change (stale gateway);
- an event storm (rate limit).

### 5.6 End to end: `tests/integration/test_server_route_lab.sh` (new)

- **Setup**:
  - `unshare -rmn` with tmpfs bind mounts over `/run` and `/usr/local/bin`,
    holding fixtures built inside the namespace (files owned by real root would
    show up as `nobody`).
  - A veth uplink, and a real OpenVPN server and client with `persist-tun` and
    `disable-dco`.
  - The **real hook** runs on the simulated wifi bounce.
- **Assertions are on state**: after the hook, `ip route get <server>` leaves
  the tunnel (immediately); a bounded poll of up to 24 ticks of 5 s each (120 s)
  sees the tunnel answer again. With OpenVPN stopped, nothing is added.
- **Cleanup**: a trap kills the namespace's children.
- **Skips**: probe `unshare -rmn true` and `openvpn` as `test_suite_safety.sh`
  does. If either is missing, print `SKIP: <reason>` and exit 0. In CI the skip
  reason is printed loudly.
- **Not a live test**: the host network is never touched.

### 5.7 Live: `docs/MACHINE-VALIDATION.md` §11 (manual, not in the suite)

1. Install, then `vpn connect se`.
2. Suspend for at least 1 min and resume.
3. Without typing anything, expect within 90 s of the wifi coming back:
   - `ip route get <server>` shows `dev wlan0`;
   - an HTTPS request succeeds;
   - a `restored` line in `/run/protonvpn-manager/server-route.log`.
4. Record which NetworkManager events arrived (`up`, `dhcp4-change`,
   `connectivity-change`), using the log timestamps.
5. Optionally, repeat on another network or hotspot.
6. Any probe used counts ticks, not wall-clock time.
7. Fallback: `vpn cleanup` or `~/vpn-recover.sh`.

## 6. Documentation impact

- **`README.md`**:
  - the `etc/` bullet (around L264): add `41-vpn-server-route`, installed by
    `install.sh`;
  - "Sleep / network hooks" (around L1069-1088): a `41` paragraph covering what
    it does, `server-route.log`, and that resume recovers by itself;
  - around L1003 and L1251: resume no longer needs `vpn cleanup`, which stays
    the fallback.
- **`docs/TROUBLESHOOTING-KILL-SWITCH.md`**:
  - new Scenario 5, "no internet after resume";
  - Scenario 4 (around L127) and the DNS-hook note (around L144) get a pointer
    to it.
- **`docs/MACHINE-VALIDATION.md`**:
  - §9 (around L208): "install.sh installs 40 and 41";
  - the escape-hatches table and the §10 uninstall text;
  - the new §11.
- **`CHANGELOG.md`**: under [Unreleased], a `### Fixed` entry for #294; the hook
  is installed by `install.sh` and removed by `uninstall.sh`.
- **`install.sh --help`**: `--no-nm-dns` doesn't skip `41`.
- **Code**: the `vpn_is_healthy` header comment and the
  `vpn_restore_server_route` output format.
- **Phase doc and session handoff**, per CLAUDE.md.

## 7. Deviations from the PRD

- **D1**: NF1's "`--` before outside arguments". `ip route` has no `--` for these
  subcommands. Strict validation takes its place: no leading `-`, IPv4 unicast
  checks, and the uplink validated again.
- **D2**: FR1 and FR2 take the interface from the event (`$1`), and R3 says each
  event restores through its own interface. The design instead uses the kernel's
  preferred uplink (the lowest-metric default) for every event, and `$1` only
  decides whether to run. **This supersedes** R3 and FR2's "event's interface"
  wording: restoring through a link the kernel doesn't prefer would create a
  second path.
- **D3**: R2 asked that `41` running first doesn't make `50` tear down a
  recovering tunnel. It does for users who opted into `50`, who get a reconnect
  instead (2.5). Accepted because `50` is opt-in and both paths end connected.
  The `vpn_is_healthy` change is deferred to a follow-up issue.

### Changes made during implementation (PR #310, after its agent review)

- **D4**: `skip` output. For "no usable address" the gateway is given
  (`skip<TAB>-<TAB><gw><TAB><iface>`). Only "no gateway" has `-` for both,
  which is how the hook tells the two apart. 2.2 step 3 had `-` for both.
- **D5**: `rate_record <file> <max>` takes two arguments. #307 dropped the
  unused window.
- **D6, added safeguard**: the hook restores only while OpenVPN's redirect
  routes (`0.0.0.0/1` and `128.0.0.0/1` through the tunnel) are still in
  place (security review). Without them OpenVPN would reconnect with nothing
  routed through it. Then the hook logs the problem and leaves the fix to
  `vpn reconnect`.
- **D7**: server addresses. Every `remote` IPv4 unicast address that needs
  it gets a route, private ranges included, for self-hosted servers
  (FR4 as approved). The Proton profiles list one IP. With the kill switch
  on, only the connected server is let through anyway.
- **D8**: leading zeros. Addresses and gateways reach `ip` in plain decimal
  (`ipv4_canonical`), because `ip` may read `010` as octal.
- **D9**: one parser for default routes. `default_routes [iface]` in
  `vpn-utils` serves both the hook's uplink choice and the restore function's
  gateway (architecture and code-quality reviews). A metric too long to be a
  number counts as the worst.
- **D10**: the pre-gate checks the PID file names a running process (with
  `read` and `-d /proc/<pid>`, no fork). The hook trims its log on every
  write, gives `logger` 2 s, and logs an unexpected return code and an old
  `vpn-utils` (performance and code-quality reviews).
- **Docs**: the troubleshooting section is Scenario 6 (Scenario 5 was
  taken), and it opens with `vpn reconnect`.
- **R5 test**: `test_hardening.sh` (13b/13c) asserts the exact
  `-A VPN_KILL_SWITCH -d <ip> -p <proto> -m <proto> --dport <port> -j ACCEPT`
  rule. `test_server_route_hook.sh` also checks that the rule templates have
  no `-o` or `-s`.
- **Known limits**:
  - Bridges, bonds and VLANs are virtual devices, so an uplink of that kind
    is not handled (`vpn reconnect` still is).
  - A profile with only hostnames or IPv6 servers logs a warning on each
    network event (bounded by the 200-line log).
  - The end-to-end test (`test_server_route_lab.sh`) skips on CI runners
    without unprivileged user namespaces or `openvpn`, with a warning.

## 8. Risks

- **NetworkManager might not send `up` after resume**: `dhcp4-change` and
  `connectivity-change` are the fallbacks. §5.7 records which events arrive.
- **A rate-limited restore with no later event**: no recovery until the next
  event. Unlikely, since a resume brings several events; documented.
- **Recovery slower than 90 s live**: Q2.
- **Refactoring `40` and the kill switch onto shared helpers**: guarded by
  their existing suites (5.2).

## 9. Decisions (2026-12-14, delegated by Doctor Hubert)

Doctor Hubert asked Claude to decide these with long-term thinking: "fast is
slow and slow is fast".

- **Q1: install `41` also with `--no-nm-dns`. Yes.**
  - The route problem doesn't depend on DNS handling. Coupling the hook to a
    DNS flag would surprise anyone later.
  - No separate opt-out flag until someone needs one.
  - `--help` and the README say that `--no-nm-dns` leaves `41` installed.
- **Q2: `SIGUSR1` to OpenVPN after a restore. No.**
  - The tool acts on OpenVPN as little as possible; every extra action is
    something to maintain and debug for good.
  - The lab recovered within 5 s without it.
  - §5.7 measures the time live. Add the signal only if the live check misses
    the 90 s target, and then on that evidence.
- **Q3: share the helpers. Yes, as a separate refactor PR first** (this changes
  the v0.2 proposal of doing it in the same PR).
  - Merges are squashed. A refactor mixed into the feature could not be
    reviewed, reverted or bisected on its own.
  - **PR A (refactor, no behaviour change)** does §1 step 1. It moves `is_ipv4`
    and `is_root_private` to `vpn-utils`, adds `path_private`,
    `run_dir_private`, `rate_exceeded` and `rate_record`, and moves `40` and
    the kill switch onto them. Its existing suites must pass unchanged. Its issue is #307.
  - **PR B (#294)** does §1 steps 2-8, on master after PR A is merged.

## 10. Agent Review (2026-12-14, v0.1)

| Agent | Score | Blockers, resolved in v0.2 |
| --- | --- | --- |
| architecture-designer | 4.0 | – |
| documentation-knowledge-manager | 4.0 | §6 too thin → per-file list |
| code-quality-analyzer | 3.8 | Copied helpers → shared (2.1, Q3); dry-run environment flag → single call with return codes (2.2) |
| test-automation-qa | 3.5 | Test overrides would weaken the hook → function extraction, no overrides (2.3, 5.3); no integration or end-to-end of the hook → 5.5 and 5.6 |
| security-validator | 3.5 | `reconnect.lock` opened before the `RUN_DIR` checks (FIFO hang) → reordered, regular-file check (2.3 steps 6-7) |
| performance-optimizer | 3.5 | – |

**Should-fix items applied**:

- interface pattern without a leading `-`, and unicast address checks;
- profile parsing like `profile_allow_for`;
- the 077 mask for the profile;
- the pre-gate before sourcing;
- the version-skew guard;
- tokenized `ip` parsing with failures as skips;
- `9>&-` for children;
- log trimming once per run, under the lock;
- `nm_running` and the `--help` text;
- full traceability;
- recovery budget in ticks;
- D2 supersedes R3;
- the deferred `vpn_is_healthy` change recorded;
- an on-link server left alone;
- virtual interfaces detected through sysfs.

**Checked against the code, not taken as given**:

- **security-validator**: "after resume tun0 is DOWN, so the `/1` routes are
  already gone" is **wrong**. The #294 probe showed `tun0=DOWN vpn_routes=2`,
  and the live check routed via tun0 while it was DOWN. NF3 holds (2.5).
- **R5**: the kill switch rules (`-d` with optional proto and dport, no `-o` or
  `-s`) confirm the server is allowed by destination only.

**Open**:

- **SIGUSR1** (performance) → Q2.
- **Prefer the connected IP over all remotes** (security) → kept as FR4
  (approved). With the kill switch on, other IPs stay blocked anyway.

## 11. Approval

- [x] PDR approved 2026-12-14 (D1-D3; Q1-Q3 decided in §9)
- [x] Follow-up issue #308: `vpn_is_healthy` recognises a wedged or recovering tunnel (D3)
- [x] Issue #307 and PR A (#309): shared hook helpers (refactor, no behaviour change)
- [x] PR B: #294 implementation on `feat/issue-294-resume-recovery` (PR #310, TDD, §1 order); rebase on master after PR A
- [ ] Phase doc and session handoff after each PR
