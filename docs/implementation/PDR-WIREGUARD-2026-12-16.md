# PDR: WireGuard connections alongside OpenVPN

**Document Version**: 0.3 (revised after the core review and the security re-score)
**Date**: 2026-12-16
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-17 by Doctor Hubert (v0.3); delivery issues #355-#361
**PRD**: PRD-WIREGUARD-2026-12-16.md v0.2 (approved 2026-12-16)
**Related Issues**: #223, #301

---

## 1. Summary

WireGuard is brought up by this tool itself, without `wg-quick`, on a fixed interface `wgproton0`, with OpenVPN's routing model:

- the endpoint `/32` goes through the uplink gateway;
- `0.0.0.0/1` and `128.0.0.0/1` go through the tunnel, in the main table;
- there are no policy rules, so Tailscale's rule 5270 stays first.

A root-owned **session record** (`vpn.state`) is written for both protocols, and every consumer chooses its branch from it: the kill switch, the root hooks, cleanup, status and doctor. The name `wgproton0` is reserved for this tool.

The work lands in seven small PRs (§7). WireGuard stays refused for users until the last one, and the live gate runs on that PR's branch before it is marked ready.

## 2. Decisions

### D1 Session record

`/run/protonvpn-manager-session/vpn.state` is written by the connector (root, through `write_session_file`), mode 640, owner root, group the user's (`session_group`, #330). The user can read it but never write it.

It holds `KEY=value` lines:

- for both protocols: `version=1`, `protocol` (`openvpn` or `wireguard`), `interface` (the real device: `tun0`, or `wgproton0`), `started` (epoch), and `state` (`pending` or `up`);
- for WireGuard also: `endpoint`, `port`, `address` and `dns`.

**Readers** (`session_record_get` in `vpn-utils`):

- the record counts only if the directory passes `path_private <dir> 022` and the file passes `is_root_private`;
- the file is read **once** into a variable (at most 4 KiB, CRLF stripped) and validated from that copy:
  - `interface` must match `^(wgproton0|tun[0-9]{1,3})$` exactly;
  - `endpoint` and `dns` must pass `is_unicast_ipv4`;
  - `port` must pass `is_port`;
  - `address` must be IPv4/32 and not `127.0.0.0/8`;
  - `started` must be numeric.
- The record never names the profile: the reconnect hook keeps using the existing reconnect state (`last_profile` with its integrity hash).
- **A record is never trusted alone (PR 1 review):** a crash or kill leaves `state=up` behind. Readers (PR 2) count a session as running only when `vpn_is_ours` confirms it: this tool's OpenVPN process, or the `wgproton0` link. A `pending` record on a live session (the `up` rewrite failed, which warns) counts as running too when `vpn_is_ours` confirms it, apart from the 15 s setup grace for the hooks (D8).

**State rules:**

| Situation | Meaning |
|---|---|
| No record, and no `wgproton0` link | OpenVPN on `tun0`, as today (sessions started before the update) |
| Record invalid or missing, and a `wgproton0` WireGuard link exists | **Unknown, half-built**: the guards and the kill switch stay closed; only an explicit `vpn cleanup` removes it (D9) |

### D2 Library and install

A new `src/vpn-wireguard` holds the WireGuard functions. **PR 1** adds it to `install.sh`/`uninstall.sh` and to the hooks' trusted paths. Every consumer checks `declare -F` and falls back to OpenVPN behaviour when the library is missing, as with the version-skew guards (#307).

- **`wg_profile_parse <file>`** (with `set +x` inside):
  - it refuses a symlink and reads the profile with one open of at most 64 KiB, stripping CRLF;
  - the allowlist is PRD FR1. Keys must match `^[A-Za-z0-9+/]{43}=$`. Key names are compared without case, so `postup` and `PostUp` are both refused. One `[Interface]` and one `[Peer]` only.
  - `Endpoint` must be an `is_unicast_ipv4` address and a port from 1 to 65535. `Address` is IPv4/32; an IPv6 part is dropped with a note (FR4). `MTU` is clamped to 1280-1420 (default 1420).
  - **`DNS` is required**: a profile without it is refused, because DNS would otherwise go nowhere safe. Proton's current configs list two servers (`DNS = 10.2.0.1, 2a07:b944::2:1`) and two addresses (`Address = 10.2.0.2/32, 2a07:b944::2:2/128`). The parser keeps the IPv4 entries and drops the IPv6 ones with a note, rather than refusing.
  - `PersistentKeepalive` is accepted (Proton sets 25) and carried into the `setconf` text.
  - It prints the record values on stdout and the `setconf` text on fd 3. The text holds only the private key, peer key, optional preshared key, endpoint, `AllowedIPs = 0.0.0.0/0` and `PersistentKeepalive = 25`.
- **`wg_setup`, `wg_teardown`, `wg_rollback`** follow D3 and D4. Every `ip` and `wg` call uses fixed argument positions and `--` where supported. They run with absolute paths, as root (`sudo -n` from the connector, directly in the hooks).
- **`wg_handshake_age <if>`** prints the seconds since the last handshake, or nothing, from `wg show wgproton0 latest-handshakes`.
- **`wg_is_ours`**: a valid record says `wireguard`, and `wgproton0` exists as a `wireguard` link.

**Privileges**: `ip`, `wg` and the DNS helper run through the same `sudo -n` the OpenVPN path uses. The tool ships no sudoers rules; the README notes that `wg` joins `ip`/`openvpn`.

### D3 Setup order

Each step is checked, and a failure runs `wg_rollback`, which undoes the completed steps in reverse.

**Before anything changes**: the one-VPN check, and a check that `wgproton0` does not already exist. Either one refuses without touching anything (a live session's record included).

0. **Record** `state=pending`, with this run's `started` epoch and the parsed values.
1. `ip link add wgproton0 type wireguard`.
2. **Key in, key out.** Write `wg.conf` to the session directory with `umask 077`, mode 600, owner root and **group root** (`write_session_file` gains a group argument; tested). Run `wg setconf wgproton0 <session>/wg.conf`, then **delete `wg.conf` at once**: the key is held by the kernel from here on.
3. `ip -4 address add <address> dev wgproton0`, then `ip link set wgproton0 mtu <mtu> up`.
4. **Kill switch before the routes** (if it is on): refresh it with the pending record, which allows the endpoint on UDP and its port and lets traffic out through `wgproton0` (D5). The old server stays allowed until step 8.
5. **Endpoint route.** Save any existing route to `<endpoint>/32` into the record as validated fields (`prev_via` passes `is_unicast_ipv4`, `prev_dev` matches the interface pattern; the command is rebuilt from them, never replayed as text), then `ip -4 route replace <endpoint>/32 via <gw> dev <uplink>`, using the lowest-metric default route (`default_routes`). With no default route, refuse.
6. `ip -4 route replace 0.0.0.0/1 dev wgproton0`, and the same for `128.0.0.0/1`.
7. **DNS** through the existing `vpn-dns-update`, with `script_type=up dev=wgproton0 foreign_option_1="dhcp-option DNS <dns>"`. The value is read from the record and re-checked with `is_unicast_ipv4` right before use. Then the IPv6 guard and the DNS guard, as in `apply_leak_protection`.
8. **Handshake wait.** The DNS server is first checked to route through `wgproton0` (`ip -4 route get <dns>`). The parser allows a private DNS, as Proton's 10.2.0.1 is, but one on the LAN would leak; such a profile rolls back. Ping `<dns>` (`ping -c 1 -W 1 -I wgproton0`) and poll `wg_handshake_age` every 0.2 s, for at most 10 s. On success, record `state=up`, refresh the kill switch for the new session (dropping the old server), and check DNS with `vpn_dns_state`, which warns when NetworkManager rewrote `resolv.conf` (#295).

### D4 Rollback and teardown

- **Rollback** (any step fails, or the handshake times out) undoes in reverse:
  - DNS entry, guards (the Tailscale DNS restore included), routes, the endpoint `/32` (restored from `prev_via`/`prev_dev`, otherwise deleted), the interface, then the record, **only if its `started` is this run's**;
  - **if the kill switch was on, it stays on**, re-allowing the previous server, so a failed switch never opens traffic.
- **Teardown** (disconnect):
  1. set the record to `pending`;
  2. remove DNS, the `0/1` and `128/1` routes, the interface, then the endpoint `/32`;
  3. delete the record.

  The kill switch then follows today's rules: released by `vpn disconnect`, kept with `VPN_KEEP_KILL_SWITCH=1`.
- Every step tolerates an already-removed part; teardown run twice is a no-op.

### D5 Kill switch

- **Interface.** `VPN_INTERFACE` comes from the record. An environment value is honoured only when `EUID != 0`, which is the tests' case.
- **What it allows.** `get_vpn_server_allow` gets a WireGuard branch: the record's endpoint on UDP and its port. `profile_allow_for` stays `.ovpn`-only and is not called for WireGuard.
- **Surviving a reconnect.** The root-written `kill_switch.server` record gains the interface (`<ip> <proto> <ports> <iface>`). A refresh while no record exists, between a hook's disconnect and its reconnect, keeps the last interface rather than falling back to `tun0`.
- #328, #332 and #334 apply to both protocols. Rules use only the udp/tcp matches (#291).

### D6 DNS guard and DNS readers

- The exemption list (lo, `tun+`, `tailscale0`) gains the record's interface, which closes #301.
- `40-vpn-dns-repair` (`:53`, `:57`, `:102`, `:181`) and `vpn_dns_state` (`vpn-utils:329`, `:366`) take the tunnel and the entry name `<interface>.protonvpn` from the record.

### D7 Health (PRD FR5)

- **`vpn_is_ours`**: `openvpn_is_ours`, or `wg_is_ours`, depending on the record.
- **`vpn_is_healthy` for WireGuard**: `wg_is_ours`, the link is up, and either the last handshake is under 180 s old or `tunnel_gateway_probe` answers. The probe target is the record's `dns` when the `0/1` route has no `via`.
- `reconnect_decision` (#308) is unchanged on top.
- `vpn status` and `vpn doctor` read the handshake age through `sudo -n`. Doctor reports "no handshake" with the likely causes.

### D8 Root hooks

- `41` and `50` gate on `vpn_is_ours` and take the tunnel interface from the record.
- **A setup in progress is left alone**: with `state=pending` and `started` under 15 s old, the hooks do nothing; an older pending record counts as half-built (D1).
- `vpn_restore_server_route` and the stale-route cleanup get their addresses from `session_server_addresses`: the `remote` lines of `profile.ovpn`, or the record's endpoint. Their `iface != tunnel` check uses the record's interface.
- **The restore grace (#308) keys on the session**: the grace file stores the record's `started` epoch for both protocols, instead of the OpenVPN PID. A stale grace from an earlier session never matches.
- `50` reconnects as today, through `vpn-connector custom` with the hash-checked `last_profile`, which dispatches by extension.

### D9 Cleanup

- `clear_stale_vpn_state` counts `wgproton0` as this tool's VPN only with a valid record. Today it counts any WireGuard link, so other links are no longer counted; this is a visible change on the OpenVPN side, noted in the CHANGELOG.
- A `wgproton0` with no valid record keeps the protection closed (D1) and is never removed automatically.
- An explicit `vpn cleanup` removes a `wgproton0` WireGuard link with `wg_teardown`, because the name is reserved, and says so. It also deletes a leftover `wg.conf` (a kill between D3 steps 2a and 2c).

### D10 Listing

`.conf` profiles stay out of country selection, latency ranking, quarantine and the speedtest (PRD FR8). From PR 7 on, `vpn connect <name>` and `vpn-connector custom <path>` accept them.

## 3. Appendix A coverage

| Appendix A item | Decision | PR |
|---|---|---|
| `vpn-kill-switch:71`, `:1013` (`VPN_INTERFACE`) | D5 | 2 |
| `profile_allow_for`; `get_vpn_server_allow` `:287`, `:331` | D5 (WireGuard branch; `.ovpn` parser unchanged) | 5 |
| `vpn-utils:259` (`clear_stale_vpn_state`) | D9 | 2 (OpenVPN), 4 (WireGuard) |
| `vpn-utils:329`, `:366` (entry name, DNS state) | D6 | 2 |
| `vpn-utils:432` (`vpn_is_healthy`, `openvpn_is_ours`) | D7 | 2, 6 |
| `vpn-utils:667`, `:829-832` (server addresses, stale routes) | D8 (`session_server_addresses`) | 2, 6 |
| `40-vpn-dns-repair:53`, `:57`, `:102`, `:181` | D6 | 2 |
| `41-vpn-server-route:73`, `:103-105`, `:201` | D8 | 2, 6 |
| `50-vpn-reconnect:70`, `:74`, `:347-349` (grace PID) | D8 (`started` key) | 2, 6 |
| `vpn-connector:1012-1040`, `connect_wireguard_profile`, `:483`, `:1575` | D4, D9; rewritten | 4 |
| `vpn-manager` and `vpn status`/`vpn doctor` PID and `tun0` reads | D7 | 2, 6 |
| FR4 (IPv6 in `Address`) | D2 (dropped with a note, tested) | 1 |

## 4. Security

The private key exists on disk only between steps 2a and 2c of D3, and only in a root-only file (600, root:root, `umask 077`). It never appears in an argument, in xtrace (`set +x` in the parser and setup), in logs, or in the gate's output.

The other guarantees:

- Profile values reach root commands only after validation (D2), and from the record's validated copy (D1), never from the profile at the point of use.
- The hooks trust the record only through D1's directory and file checks, read it once, and never take a profile path from it.
- The kill switch is never off between steps: D3 step 4 adds the new allows before the routes move, and rollback keeps it on. Teardown releases it only as `vpn disconnect` does today.
- `vpn_dns_state` checks DNS after setup; a missing `DNS` refuses the profile.

## 5. Performance

Setup is about 12 `ip`/`wg` calls plus the handshake, so a connect takes about 1-2 s on a working network. Rollback is bounded by the 10 s handshake deadline. The hooks add one `wg show` call (about 5 ms).

## 6. Testing

- **Unit** (`tests/unit/test_wireguard.sh`, registered in `focused_suites` in PR 1):
  - **parser cases:**
    - a valid profile;
    - an invalid port (`518200`), port 0 or 65536;
    - a `PostUp` in mixed case or behind CRLF;
    - `Table = off`, two `[Interface]` sections, two peers;
    - a hostname endpoint, IPv6 only, an IPv6 part in `Address`;
    - a key without padding, a missing `DNS`;
    - a symlinked profile, and the 64 KiB cap;
  - **record and `setconf` text:** the record's content; the `setconf` text holds only allowed keys;
  - **D3 and D4 against fake `ip`/`wg`/`sudo`:**
    - the command order;
    - the key never on a command line (the fake logs argv);
    - `wg.conf` is 600 root and gone after step 2;
    - rollback from every step;
    - a teardown twice and after a half-done setup;
    - an existing `wgproton0` is refused without deletion;
    - the fake sudo never touches a real interface.
- **PR 2 golden test**: with OpenVPN only, the kill switch rules, `vpn status`, `vpn_dns_state` and the hook decisions are byte-identical before and after.
- **Kill switch** (PR 5): with WireGuard, the allow rules and the interface from the record; `kill_switch.server` keeps the interface across a missing record; an iptables failure rolls back the rules; reapply is idempotent; only the udp/tcp matches are used.
- **Lab** (`tests/integration/test_wireguard_lab.sh`, PR 3):
  - **Setup:** it runs under `unshare -rmn`, as `test_server_route_lab` does. The server end lives in a nested `unshare -n sleep`, entered with `nsenter -t PID -n` and reached by a veth pair; the helper is killed by PID in a trap. The whole lab is wrapped in `timeout 120`.
  - **Refusal:** it aborts if its network namespace inode equals the host's.
  - **Polling:** handshakes are polled at 0.2 s steps with a 10 s deadline, with `PersistentKeepalive = 1` in the lab; there are no fixed sleeps.
  - **Checks:**
    - traffic passes through the tunnel;
    - 100.100.100.100 resolves via a fake rule 5270 and table 52, and connecting still works when table 52 is absent or rule 5270 is duplicated (setup adds no rules);
    - a 1400-byte ping passes (MTU);
    - the kill switch is on before connect and stays on;
    - IPv6 has no route through the tunnel;
    - a wrong server key times out and rolls back;
    - removing the endpoint `/32` stalls the handshake, and `vpn_restore_server_route` recovers it;
    - teardown and `vpn cleanup` leave nothing behind.
  - **Skip policy:** when `wg`, user namespaces or the module (probed with `ip link add type wireguard` inside `unshare -rn`) are missing, it skips with a `::warning`. CI fails if `CI` is set, wireguard-tools is installed and the probe still fails, so the lab can't be skipped silently.
- **Hooks** (PR 6): the endpoint from the record; `vpn_is_ours`; the grace keyed on `started`, with no PID.
- **Live gate** (`tests/live/wireguard-gate.sh`, never run by the suite, PR 7):
  - a detached watchdog (`setsid`) that runs `vpn cleanup` after 45 s is started **before** setup;
  - it tears down at once if the DNS check fails;
  - `~/vpn-wg-keep` is read once and deleted;
  - it prints no key and no endpoint;
  - after teardown it checks that Tailscale DNS (100.100.100.100) answers again.
- **CI**: the new files are covered by ShellCheck 0.12 and the shfmt check (the files pattern in pre-commit and the workflow is extended).

## 7. Delivery (one issue and one PR each, in order)

1. **Library, parser and record.**
   - `src/vpn-wireguard` (`wg_profile_parse`), installed, and on the trusted paths;
   - `vpn.state` written for OpenVPN connects (`protocol=openvpn`, `started`, the real interface);
   - read nowhere yet. Gate: the parser tests, and OpenVPN behaviour unchanged.
2. **Readers.** `session_record_get`, `vpn_is_ours`, `session_server_addresses`, `VPN_INTERFACE` from the record, the grace keyed on `started`, and the interface in `kill_switch.server`, used by the kill switch, 40, 41, 50, cleanup, status and doctor. OpenVPN only. Gate: the golden test, and `test_suite_safety`.
3. **`wg_setup`, `wg_teardown`, `wg_rollback` and the lab.** Gate: the lab green, or skipped with the warning, and Doctor Hubert has seen it run once on his machine.
4. **Connector, disconnect and cleanup.** The rewritten `connect_wireguard_profile`, `vpn-manager stop`, `vpn cleanup`, and the one-VPN check. Gate: a test that `refuse_wireguard` still blocks users, and that cleanup never touches a non-`wgproton0` link.
5. **Kill switch, DNS guard and IPv6** for WireGuard (D5, D6; closes #301). Gate: the kill switch tests above.
6. **Health, hooks, status and doctor** (D7, D8). Gate: the hook tests.
7. **Release.**
   - Lift `refuse_wireguard` for explicit profiles; README, CHANGELOG, MACHINE-VALIDATION §13, and the gate script.
   - **The live gate runs on this branch with Doctor Hubert, using a fresh Proton config, before the PR is marked ready.**

## 8. Deviations from the PRD

- The record is named `vpn.state`, not `wg.state`. It is written for both protocols, so consumers branch on one source, and it never names the profile (D1).
- `DNS` is required in a WireGuard profile (the PRD had it optional): without it, DNS would leave unprotected.
- `clear_stale_vpn_state` stops counting WireGuard links that are not `wgproton0` (D9), a small OpenVPN-side change.

## 9. Agent Review (2026-12-16, v0.1)

- **architecture-designer**: approve with changes. Folded in:
  - the kill switch ordering in setup (D3 steps 0, 4 and 8);
  - the grace keyed on `started` (D8);
  - the interface kept in `kill_switch.server` (D5);
  - the "unknown, half-built" state (D1, D9);
  - FR5 health (D7);
  - the Appendix A table (§3);
  - the deviations (§8);
  - install and trusted paths in PR 1;
  - the gate before PR 7 is ready;
  - saving the endpoint `/32`'s previous route (D3 step 5).
- **security-validator**: 3/5 on v0.1. Folded in:
  - the key file and its lifetime (D3 step 2, §4);
  - no window with the kill switch off (D3, D4);
  - the record's directory check and single read, an exact interface regex, and no profile path in the record (D1);
  - `is_unicast_ipv4` values and the key regex (D2);
  - `DNS` required, with a DNS check after setup;
  - the gate watchdog started first, with no secrets in its output;
  - no automatic removal of a `wgproton0` without a record.
- **test-automation-qa**: the lab is feasible (checked in a throwaway `unshare -rmn`). Folded in:
  - the lab recipe;
  - the skip policy with a CI guard;
  - polling instead of sleeps;
  - registration and the refusal outside the namespace;
  - the negative tests;
  - per-PR gates;
  - the gate's DNS and Tailscale checks;
  - CI lint coverage.
- performance-optimizer, code-quality-analyzer and documentation-knowledge-manager will review each PR at implementation (their scope is code, not design).

**Security re-score of v0.2: 4/5** (all 8 findings resolved). Its four new items are folded into v0.3:

- the pre-checks come before step 0, and rollback removes only its own record (D3, D4);
- the previous route is kept as validated fields (D3 step 5);
- `wg.conf` gets group root, and cleanup deletes a leftover one (D3 step 2, D9);
- the hooks ignore a pending setup (D8).

## 10. Approval

- [x] Doctor Hubert approved this PDR on 2026-12-17. Issues: #355 (PR 1) to #361 (PR 7)
