# PRD: WireGuard connections alongside OpenVPN

**Document Version**: 0.2 (revised after review)
**Date**: 2026-12-16
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-16 by Doctor Hubert (v0.2)
**Related Issues**: #223 (WireGuard support), #301 (DNS guard exemption, blocked by #223); history: #265 and PR #267 (the WireGuard fence)

---

## 1. Executive Summary

### Problem Statement

The tool connects through OpenVPN only. Proton offers WireGuard too. It is faster, uses less battery, and has a simpler protocol. WireGuard profiles (`.conf`) are recognised today but refused (`refuse_wireguard`, #265).

They were fenced off after two live failures:

1. **2025-12-25**: `wg-quick up` connected, but nothing resolved or loaded until `wg-quick down` (#223, investigation comment).
2. **2026-11-13**: the same thing cut Doctor Hubert's network, the Claude session included, until a recovery script removed the tunnel.

**Root cause** (#265, reproduced): `wg-quick` installs a full tunnel with policy routing. Its rule `5209: not from all fwmark 0xca6c lookup 51820` comes before Tailscale's rule `5270: lookup 52`. All traffic therefore enters the WireGuard table first, including DNS to Tailscale's resolver 100.100.100.100, which only Tailscale can reach.

`wg-quick` also calls `resolvconf` in a way that clashes with this machine's DNS (`signature mismatch`).

OpenVPN does not have this problem. It routes `0.0.0.0/1` and `128.0.0.0/1` in the main table (rule 32766), after Tailscale's table, and keeps a `/32` host route to its server through the physical gateway.

### Proposed Solution

Bring up WireGuard with the **same routing model as OpenVPN**, set up by this tool itself rather than by `wg-quick`:

- create the interface with a fixed name, `wgproton0`;
- load only the keys and peer from a root-owned, rewritten copy (`wg setconf`);
- assign the address and set the MTU;
- add a `/32` route to the endpoint through the current gateway;
- **then** route `0.0.0.0/1` and `128.0.0.0/1` through the interface in the main table;
- wait for the first handshake, or roll everything back.

No fwmark rules and no `wg-quick`: nothing adds a policy rule, so Tailscale's table stays first.

The connector writes a root-owned **session record** (`wg.state`: protocol, interface, endpoint IP and port, profile). The root hooks, the kill switch, cleanup and status read the active VPN from it, never from the environment or the user's config.

Everything that protects an OpenVPN connection then extends to WireGuard: the kill switch, the DNS guard and DNS helper, the IPv6 guard, the Tailscale handling, auto-reconnect, resume recovery (`41`), status and doctor. Each place that assumes `tun0` and an OpenVPN process learns the WireGuard case; Appendix A lists them.

### Success Criteria

1. Connecting a WireGuard profile gives a working connection: pages load, DNS answers through the tunnel, and Tailscale names and `100.100.100.100` keep working. This is proven in a namespace lab.
2. **Live gate**: one live pass with Doctor Hubert, run from a detached script that tears the tunnel down on a timer unless confirmed. It covers connect, DNS, Tailscale, the kill switch, a resume and an auto-reconnect.
3. With the kill switch on, nothing leaves outside the tunnel except to the endpoint on its UDP port. That includes DNS and IPv6, and the same leak checks as for OpenVPN pass.
4. `vpn disconnect`, `vpn cleanup`, `vpn status`, `vpn doctor`, auto-reconnect and recovery after a resume work for WireGuard as they do for OpenVPN. A half-built or crashed setup is cleaned up.
5. OpenVPN behaviour is unchanged: the full suite and the live checks stay green.
6. An unusable profile is refused before anything changes, with a message naming the problem. Examples: an invalid endpoint (`wg-SE-374.conf` has port `518200` today), a missing or malformed key, a hostname endpoint, or script hooks.
7. A connect whose handshake never completes, for example because of a bad or expired key, rolls back within a bounded time (about 10 s). It never leaves a routed black hole.

---

## 2. Background

- Proton's WireGuard configs come from the account dashboard: one file per server, with the private key inside. The key may expire, depending on the download option. Each has `Address = 10.2.0.2/32`, `DNS = 10.2.0.1`, `AllowedIPs = 0.0.0.0/0, ::/0` and an `Endpoint` IP and port (51820).
- WireGuard has no session and no process. The interface exists from setup until teardown, and survives a resume. The first handshake only happens once traffic is sent. "Connected and passing traffic" is read from the handshake age (`wg show latest-handshakes`, root only) or from a probe of the tunnel gateway (`tunnel_gateway_probe`, #308).
- After a resume, the `/32` to the endpoint can be gone, as it is for OpenVPN (#294). The rekey to the endpoint then loops into `wgproton0` and the handshake never completes. `41` must restore the `/32`, as it does for OpenVPN.
- The code to rewrite or replace:
  - `connect_wireguard_profile` (`wg-quick`-based, unreachable today), which is **rewritten**, not reused;
  - `validate_wireguard_config`;
  - the `wg-quick` availability check (`vpn-connector:483`), which goes away;
  - the interface name derived from the file name (`vpn-connector:1575`), which is replaced by the fixed name.
- The existing code to build on: the session directory, `vpn_restore_server_route`, the kill switch's server rules, the DNS helper and guards.
- A full two-ended lab is possible without root: an unprivileged user and network namespace can create `wireguard` links (checked on this machine, 2026-12-16).

## 3. Requirements

### Functional

- **FR1 Validate and connect.**
  - Allowlist parser: one `[Interface]` with `PrivateKey` (44-character base64), an IPv4 `Address` and an optional `MTU` and `DNS`. One `[Peer]` with `PublicKey` (and an optional `PresharedKey`, both 44-character base64), `AllowedIPs`, and an `Endpoint` given as an IPv4 address and a port from 1 to 65535.
  - Refused: hostname endpoints, script hooks (`PreUp`, `PostUp`, `PreDown`, `PostDown`), `Table`, `FwMark`, more than one peer, and unknown keys.
  - The `wg setconf` copy holds only the keys, the peer, the endpoint and `AllowedIPs = 0.0.0.0/0`. It is written with `umask 077` into the root-owned session directory and removed on disconnect.
  - The key material never appears in logs or process arguments, and is never passed as a `wg set` argument.
  - Order: interface; `setconf`; address and MTU (the profile's, or 1420, kept within 1280-1420); up; endpoint `/32` via the gateway; the `0/1` and `128/1` routes; then a handshake wait of about 10 s while probing the gateway.
  - No default route at connect: refuse. Handshake timeout: roll back in reverse order, with a message that lists the likely causes (expired or revoked key, wrong endpoint, blocked UDP).
- **FR2 DNS.** The profile's `DNS` goes through the existing DNS helper (resolvconf entry `wgproton0.protonvpn`, Tailscale pause and restore), not `wg-quick`. Every reader of `tun0.protonvpn` learns the new name. The DNS guard exempts `wgproton0`, the name taken from the session record (#301).
- **FR3 Kill switch.**
  - The interface comes from the session record, not a fixed `tun0`.
  - The allowed server is the endpoint IP, on UDP and its port; the WireGuard branch of `get_vpn_server_allow` reads it from `wg.state`.
  - Every rule that applies to OpenVPN applies here: refuse without a server (#334), keep across a reconnect (#328), refresh on network change.
- **FR4 IPv6.** IPv4 only through the tunnel. The `setconf` copy carries no `::/0`, IPv6 parts of `Address` are dropped with a note, and the IPv6 guard stays on, with a test.
- **FR5 Health and status.**
  - "Running" means `wgproton0` exists, is up and matches the session record.
  - "Healthy" means a handshake within 180 s, or a gateway probe that answers (an idle link with an old handshake is not "down").
  - `vpn status` shows the profile, interface, endpoint, handshake age and counters, reading them as root through `sudo -n`. `vpn doctor` checks the same. A missing handshake is reported as "no handshake", with likely causes, not as "key expired".
- **FR6 Disconnect and cleanup.**
  - Teardown runs in reverse order: routes, the endpoint `/32`, the interface, DNS, the guards, the session copy and record.
  - The kill switch is handled as on the OpenVPN path.
  - `vpn cleanup` removes a half-built or stale `wgproton0` and its routes, and only that one: other WireGuard links on the system, which are not this tool's, are left alone.
- **FR7 Resume and auto-reconnect.**
  - `41-vpn-server-route` restores the endpoint `/32` from `wg.state` after a resume or a gateway change.
  - `50-vpn-reconnect` uses FR5's health check and reconnects the recorded profile with the kill switch kept.
- **FR8 Choosing WireGuard.** In this first release, a WireGuard profile is chosen explicitly, by name or path, like a custom profile. `vpn connect <country>` keeps selecting OpenVPN profiles. Country selection, latency ranking, quarantine, the speedtest and a protocol preference for WireGuard are a later PRD, once WireGuard has been used for a while.
- **FR9 One VPN at a time.** The existing block (`vpn-connector:1012-1040`) applies, but it counts this tool's `wgproton0` and OpenVPN only, not any WireGuard link. Tailscale uses a tun device by default and is not affected either way. `clear_stale_vpn_state` (`vpn-utils:259`) likewise counts only `wgproton0` as this tool's VPN.

### Non-functional

- No systemd and no `wg-quick`. The tool uses `ip` and `wg` from wireguard-tools.
- Root actions keep the existing hardening:
  - trusted paths only and root-owned session copies;
  - the root hooks read the protocol and interface only from the root-owned session record;
  - every value that reaches a root command is validated first (interface name, `is_ipv4`, `is_port`, key format).
- A connect or rollback finishes within a bounded time (about 15 s).
- Every change has tests first. The lab tests run without root and without touching the host network, and are registered in the suite.
- About 10 files change (Appendix A). The PDR plans it in small PRs.

### Out of Scope

- Downloading configs or generating keys through Proton's API.
- Choosing WireGuard by country, its latency ranking, quarantine, the speedtest, and a protocol preference (left for a later PRD, see FR8).
- Split tunnelling, NetShield, port forwarding, and Proton's "VPN Accelerator" or "Moderate NAT" options (config comments only).
- IPv6 through the tunnel; running two VPNs at once.

## 4. Options Considered

| Option | Verdict |
|---|---|
| **A. Own setup, main-table routes like OpenVPN** (proposed) | Tailscale stays first, and the existing guards, `41` and the kill switch apply once they read the interface from the session record. The tool owns the setup and teardown code, all of it testable in a namespace lab. |
| B. `wg-quick` with `Table = off` plus our own routes | Still runs `wg-quick`'s `resolvconf` and hook handling, and leaves two owners of one interface. |
| C. `wg-quick` plus an extra rule that puts Tailscale first | Depends on Tailscale's rule priorities and keeps the DNS clash. It fixes symptoms only. |
| D. Keep WireGuard refused | No work, but no WireGuard. This remains the answer if the live gate fails. |

## 5. Risks & Open Questions

- **R1 Live testing can cut the network** (it did twice). The live gate runs only after the lab passes, from a detached script with a timed teardown, and with Doctor Hubert present.
- **R2 The "tun0" assumption is wide** (Appendix A). A missed place is a leak or a false "down". The PDR turns the appendix into a checklist with a test per item.
- **R3 Hostname endpoints** are refused, not resolved as root.
- **R4 MTU**: a wrong MTU stalls large transfers silently. The default is 1420, the lab sends a large ping, and the live gate loads a large page.
- **Q1 (for Doctor Hubert): configs.** Your one WireGuard profile has an invalid port (`518200`) and a commented-out `DNS` line. The live gate needs a fresh download of one or two configs (SE, DK) from the Proton dashboard. That's a step for you, which can wait until the lab work is done.

## 6. Testing

- **Unit:**
  - the allowlist parser (invalid port, hooks, `Table`, multiple peers, hostnames, IPv6-only, malformed keys, a CRLF file);
  - the `setconf` copy's content;
  - the setup, rollback and teardown command order against fakes;
  - the kill switch and DNS guard rules for `wgproton0`;
  - the FR5 health decision.
- **Lab** (`unshare -rn`, no root): two network namespaces joined by a veth pair, with WireGuard on both ends and a fake "Tailscale" rule and table at priority 5270. The checks:
  - traffic passes through the tunnel, and the 5270 table is still consulted first;
  - a large ping passes (MTU);
  - the kill switch blocks everything else;
  - a bad key rolls back cleanly;
  - removing the endpoint `/32` stalls the handshake and restoring it recovers (#294's lab);
  - teardown and `vpn cleanup` leave nothing behind.
- **Live gate** (see the Success Criteria): a new MACHINE-VALIDATION section.

## 7. Phases (for the PDR to refine)

1. **MVP**: FR1-FR7 and FR9, with the lab and the live gate. WireGuard is chosen explicitly (FR8), and the fence's refusal is lifted for explicit profiles only.
2. **Later PRD**: WireGuard in country selection, latency ranking, quarantine, the speedtest, and a protocol preference.

## 8. Agent Review (2026-12-16)

The general-purpose review of v0.1: the core design is sound, so approve with changes. Its findings were folded into this v0.2:

- the `tun0` and OpenVPN assumptions are listed (Appendix A);
- the root-owned session record is the endpoint source for `41`, `50`, the kill switch and cleanup;
- route ordering, the handshake wait and rollback;
- health that tolerates an idle link, and "no handshake" instead of "key expired";
- the `setconf` copy carries no IPv6, and keys are parsed against an allowlist and never passed as arguments;
- a fixed interface name;
- MTU;
- the DNS entry name;
- FR8 cut from the MVP, the first two phases merged, a live gate added, and the 1 s target dropped.

## 9. Approval

- [x] Doctor Hubert approved this PRD on 2026-12-16 (next: PDR-WIREGUARD-2026-12-16.md, then the GitHub issues)

## Appendix A: places that assume OpenVPN or `tun0` (from the review)

- `src/vpn-kill-switch`: the `VPN_INTERFACE` default (`:71`, `:1013`), `profile_allow_for` (`.ovpn` syntax), and `get_vpn_server_allow` (`openvpn.log` `:287`, the server route `:331`).
- `src/vpn-utils`:
  - `clear_stale_vpn_state` (`:259`, `pgrep -x openvpn || ip link show tun0`, any WireGuard link);
  - the resolvconf entry `tun0.protonvpn` (`:329`);
  - `:366`;
  - `vpn_is_healthy` and `openvpn_is_ours` (`:432`, the PID file and `comm`);
  - `:667`;
  - the `openvpn.log` parsing in `vpn_restore_server_route` and the stale-route cleanup (`:829-832`).
- `etc/NetworkManager/dispatcher.d/40-vpn-dns-repair`: `:53`, `:57`, `:102`, `:181`.
- `41-vpn-server-route`: `:73`, `:103-105`, `:201` (`openvpn_is_ours`, the PID file).
- `50-vpn-reconnect`: `:70`, `:74`, `:347-349` (`openvpn_is_ours`, the PID file, the restore-grace PID).
- `src/vpn-connector`:
  - the one-VPN block `:1012-1040`;
  - `connect_wireguard_profile`;
  - the `wg-quick` check `:483`;
  - the interface name `:1575`.
- `src/vpn-manager` and `vpn status` and `vpn doctor`, wherever they read `tun0` or the OpenVPN PID.
