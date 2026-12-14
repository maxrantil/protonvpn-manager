# PRD: Let the VPN recover by itself after suspend or a wifi reconnect

**Document Version**: 0.2 (draft, revised after agent review)
**Date**: 2026-12-14
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Draft, awaiting agent review and Doctor Hubert's approval
**Related Issue**: #294 (related: #306, #295)

---

## 1. Executive Summary

### Problem Statement

After a suspend and resume, the VPN never comes back and **plain internet doesn't
return either**. Everything is dead until the user runs `vpn reconnect` or
`vpn cleanup`.

This is the default setup: kill switch off, auto-reconnect off. To the user it
looks like "the internet died", and nothing says why.

The cause is confirmed in a lab and on the machine
(`ISSUE-294-RESUME-ROOT-CAUSE-2026-12-12.md`):

1. While connected, OpenVPN's only path to the VPN server is a host route,
   `<server>/32 via <wifi gateway> dev wlan0`.
2. When the machine goes to sleep, NetworkManager takes the wifi down and the
   kernel removes every wlan0 route, including that one.
3. The Proton profiles set `persist-tun`, so OpenVPN keeps tun0 and its
   `0.0.0.0/1` and `128.0.0.0/1` routes across its restart and never re-adds the
   host route.
4. OpenVPN's own packets to the server go into tun0 ("Dead loop on virtual device
   tun0"). The tunnel can't come back, and all other traffic follows the `/1`
   routes into it.

### Proposed Solution

When the wifi or wired link comes back, a NetworkManager dispatcher hook re-adds
the VPN server's host route through the link's new gateway. This is fix option 1
in #294, decided on 2026-11-17.

OpenVPN then reconnects by itself within its normal restart cycle. Until it does,
all other traffic stays routed into the tunnel, so nothing goes out unprotected,
and no kill switch is needed.

### Success Criteria

1. After a suspend and resume with the default settings (kill switch off,
   auto-reconnect off), the VPN is back without any user action within
   **90 s of the wifi reconnecting**.
2. While it's recovering with OpenVPN still running, no traffic except
   OpenVPN's own goes out outside the tunnel. That is the same exposure as
   while connected. (OpenVPN exiting is out of scope.)
3. Behaviour is unchanged when the VPN is down, when the tunnel isn't this tool's,
   and when nothing is broken: no route is added.
4. `install.sh` installs the fix by default, with no opt-in.

## 2. Background & Context

### Current State

- **OpenVPN** 2.7 with DCO (the kernel handles the tunnel) and the pushed
  `ping 10, ping-restart 60`. Its host route is added once, on the first connect
  (lab log: no `net_route_v4_add` after a restart).
- **`40-vpn-dns-repair`**: installed by `install.sh` and runs as root. It reacts
  only to `dns-change`, while this tool's VPN is up.
- **`50-vpn-reconnect`**: opt-in, installed by hand and never by `install.sh`. It
  acts only with `AUTO_RECONNECT=true` and the kill switch on. It's off here by
  decision (2026-11-15). Even when on, `vpn_is_healthy` counts the wedged tun0 as
  healthy while it is still UP (about 1 min after resume).
- **`50-vpn-sleep` (elogind)**: not installed, also gated on the kill switch.
- **Session profile**: `/run/protonvpn-manager-session/profile.ovpn`, root-owned,
  mode 600. It holds the server addresses as `remote <IPv4> <port>` lines; Proton
  lists one IP on several ports, with `remote-random`.

### Problem Discovery

- 2026-11-15 to 11-17: repeated "internet died" after resume, filed as #294, with a
  4.5 min probe timeline in the issue.
- 2026-12-12: the lab reproduction showed that re-adding the route recovers the
  tunnel, even after OpenVPN's restart.
- 2026-12-12: the live probe confirmed the cause on the machine. The route is gone
  from the moment the machine goes to sleep.

## 3. Requirements

### Functional

- **FR1: restore the route.** It runs on these NetworkManager events:
  - **`up` and `dhcp4-change`**: the interface is `$1`.
  - **`connectivity-change`**: `$1` is empty, as with `dns-change`. The interface
    is the one with the lowest-metric IPv4 default route that isn't the tunnel.

  It acts only when this tool's OpenVPN is running. Then, for each server address
  in the session profile that needs it (FR2), it runs
  `ip -4 route replace <server>/32 via <the interface's default gateway> dev <interface>`.
  `up` can arrive before the interface has a gateway. In that case the later
  `dhcp4-change` or `connectivity-change` is the second chance; there's no retry
  loop.
- **FR2: only when broken.** A server address needs the route when
  `ip -4 route get <server>`:
  - goes into the tunnel interface (the resume case), or
  - goes through a gateway or interface other than the current default gateway
    of the event's interface. That covers a stale `/32 via <old gateway>` left
    after moving to another network or roaming without a link flush.

  It adds nothing when:
  - the server already goes through the current gateway;
  - the interface has no default gateway (logged);
  - there's no trusted session profile;
  - the running OpenVPN isn't this tool's. A new `openvpn_is_ours` helper is
    split out of `vpn_is_healthy` for this, with its own unit test.
    `vpn_is_healthy`'s results stay unchanged.
- **FR3: independent of the kill switch and auto-reconnect.** It must work with
  both off (the default), and must not get in their way when they're on. It
  doesn't run while `50-vpn-reconnect` holds `reconnect.lock`, because that hook
  is then rewriting the session and its routes (R2).
- **FR4: only the addresses that need it.** Duplicate `remote` lines (one IP on
  several ports) give a single route. Profiles that use `remote-random` across
  different IPs get a route only for the addresses FR2 selects, and each one is
  logged.
- **FR5: installed by default.** `install.sh` installs and uninstalls it, like
  `40-vpn-dns-repair`. It must not depend on the opt-in `50-vpn-reconnect`.
- **FR6: logged.** Each restore, and each skip for a missing gateway, is logged
  with the server, gateway and interface:
  - to syslog, like the other hooks;
  - to a root-private file under `/run/protonvpn-manager`, because this machine
    has no syslog and `logger` output is lost.
- **FR7: interfaces and events.** It acts on any non-loopback, non-tunnel,
  non-virtual interface with a default route (at least `wl*`, `en*`, `eth*` and
  `wwan*`), and never on the tunnel itself. It ignores `down`, `pre-down`,
  `dhcp6-change`, `reapply` and `vpn-*`.

### Non-functional

- **NF1: security.** It runs as root with no user context and never touches the
  user's home.
  - The session directory and `profile.ovpn` must pass the root-private,
    non-symlink checks (`session_file_trusted` in `vpn-kill-switch`,
    `root_owned_safe` in `40-vpn-dns-repair`).
  - It sources only `/usr/local/bin/vpn-utils`, after `root_owned_safe`, with no
    development-mode fallback. `50-vpn-reconnect` has that fallback and isn't the
    template.
  - Only IPv4 literals reach `ip`. Gateways from `ip` output must match an IPv4
    pattern, and interface names `^[a-zA-Z0-9_-]{1,15}$`. It calls `ip -4` and
    passes `--` before arguments that come from outside.
  - It takes its own `flock`, and is rate limited against bursts of events.
- **NF2: fast and quiet.** A few `ip` calls per event, no network I/O, no sleep.
  NetworkManager dispatcher hooks must finish quickly.
- **NF3: no new leak window.** It adds no path beyond the one that exists while
  connected, and only while this tool's OpenVPN runs and the tunnel still holds
  the `/1` routes. If OpenVPN later exits, the `/32` is left behind like any
  other leftover host route (#306).
- **NF4: shell standards**: ABOUTME header, `set -euo pipefail`, ShellCheck clean
  under CI's settings (SC2034 included).

### Out of Scope

- Making `vpn_is_healthy` notice a wedged tunnel. It's related, and the PDR should
  look at it for `50-vpn-reconnect`, but it isn't needed for FR1.
- Removing the leftover host route after `vpn cleanup` or `kill -9` (#306).
- IPv6 server addresses (all 44 Proton profiles use IPv4).
- A desktop notification when the VPN drops.
- Dropping `persist-tun` from the profiles (option 2 in #294: an unprotected gap,
  and unproven).
- OpenVPN exiting instead of restarting (seen once, 2026-11-15). Without a running
  OpenVPN, FR2 adds nothing.

## 4. Options Considered

| Option | Recovers by itself | Unprotected gap | Notes |
| --- | --- | --- | --- |
| **1. Hook re-adds the host route (chosen)** | Yes, within one restart cycle | None (traffic stays in the dead tunnel until it's back) | Small, targeted, matches the confirmed cause |
| 2. Remove `persist-tun` from the session profile | Probably | Yes: the `/1` routes go during the restart | Unproven; changes behaviour on every restart |
| 3. Keep it manual (`vpn reconnect`) | No | None, but no internet at all | Today's behaviour; the bug |
| 4. Reconnect on resume (`50-vpn-reconnect`/`50-vpn-sleep`) | Yes | None with the kill switch, which is off by decision | Needs the kill switch and auto-reconnect; heavier (a new connection) |

## 5. Risks & Open Questions

- **R1: hook placement** (PDR). The recommendation is a separate hook, for
  example `41-vpn-server-route`, installed beside `40-vpn-dns-repair`. `40` exits
  on every event except `dns-change` and has its own rate limiter. One job per
  hook.
- **R2: race with `50-vpn-reconnect`** when someone has it on. `50` runs
  `vpn-manager cleanup` and `vpn-connector`, which rewrite the session profile
  and the `/32` while the new hook may be reading them. FR3 handles this: the
  new hook doesn't run while `50` holds `reconnect.lock`. The PDR confirms the
  lock order, and that a `4x` hook running first doesn't make `50` tear down a
  tunnel that is recovering.
- **R3: which gateway.** The event interface's own default route (`ip -4`),
  with the lowest metric if there are several.
  - A default route with no `via` (a point-to-point link): skip and log.
  - Wifi and Ethernet both up: each event restores through its own interface;
    the PDR checks that the lower metric wins.
  - The fixture's `172.20.10.1` is an iPhone hotspot, so hotspot gateways are a
    real case.
- **R4: when the dispatcher runs.** A resume brings `up` and `connectivity-change`.
  The fix must be idempotent, since `ip route replace` may run twice.
- **R5: kill switch on.** The kill switch allows the VPN server by destination
  (IP, protocol and ports from the trusted session profile; see
  `get_vpn_server_allow`), not by gateway or source. So the restored route should
  pass after a network change without a kill switch `refresh`, which only `50`
  runs. This is an assumption: the PDR proves it with a test (kill switch on,
  new gateway, restored route allowed).
- **Q1: should `vpn status` say "recovering"** while the route is back but OpenVPN
  hasn't reconnected yet? This PRD says no; it would be a separate change.

## 6. Testing (TDD)

- **Unit**: `tests/unit/test_server_route_restore.sh` already exists, with 7
  failing cases for `vpn_restore_server_route <iface>` in `vpn-utils`, against a
  fake `ip`. Add hook tests: events, gating on this tool's OpenVPN, the kill
  switch on and off, logging.
- **Integration**: the namespace lab (`unshare -rn`, real OpenVPN with
  `persist-tun`), with the real hook code run on a simulated wifi bounce. The
  tunnel must recover, and nothing may be added when the VPN is down. This only
  runs where unprivileged user namespaces are available; CI skips it with a
  stated reason.
- **Installer**: `test_install_nm_dns.sh` checks that the hook is installed and
  uninstalled.
- **Live**: a new section in `docs/MACHINE-VALIDATION.md`: suspend while
  connected, resume, and expect the VPN back within 90 s. Verify by outcome:
  `ip route get <server>` shows the wifi device and the tunnel is back. The
  root-private hook log is supporting evidence. The
  probe's time limit must count ticks rather than wall-clock time (the clock ran
  during a 44 h sleep on 2026-12-12).

## 7. Agent Review (2026-12-14)

general-purpose-agent: 3.5/5 on v0.1, all 12 findings applied in v0.2.

- **Blockers fixed**:
  - `connectivity-change` arrives with no interface (FR1);
  - "server routes outside the tunnel" missed a stale route via an old gateway
    (FR2).
- **Should-fix applied**:
  - trusted-file and sourcing rules, and input patterns (NF1);
  - wider interface match (FR7);
  - the race with `50` (FR3, R2);
  - only the addresses that need it (FR4);
  - NF3 and criterion 2 limited to OpenVPN still running;
  - the `openvpn_is_ours` helper (FR2);
  - a log file, because this machine has no syslog (FR6), and verify the live
    check by outcome.
- **Nits applied**: gateway edge cases (R3), a separate hook (R1), the
  ignored-event list (FR7).
- **Checked against the code**: the R5 concern (the kill switch tying the server
  allowance to a gateway) doesn't apply. The allowance is by destination; it
  stays an assumption for the PDR to test.

## 8. Approval

- [ ] Doctor Hubert approves the PRD (FR1-FR6, the scope, option 1)
- [ ] Then the PDR, with the core agents (R1-R5 resolved)
