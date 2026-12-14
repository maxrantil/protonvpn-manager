# Issue #294: root cause of "no VPN and no internet after resume"

**Date**: 2026-12-12
**Issue**: #294
**Branch**: `feat/issue-294-resume-recovery`
**Status**: cause confirmed in a lab and on the machine (2026-12-12). The fix has been tested in the lab only.

## Summary

The wifi reconnect on resume drops OpenVPN's host route to the VPN server
(`<server>/32 via <gateway> dev wlan0`). The Proton profiles set `persist-tun`, so
on OpenVPN's ping-restart it keeps tun0 together with its `0.0.0.0/1` and
`128.0.0.0/1` routes, and it never re-adds the host route. Its own packets to the
server then go into tun0 ("Dead loop on virtual device tun0"), so the tunnel can
never come back. All other traffic follows the same `/1` routes into the dead
tunnel, which is why plain internet doesn't return either.

Re-adding the host route via the current gateway is enough: OpenVPN recovers by
itself, even after it has already restarted. That is fix option 1 in #294, the
direction decided on 2026-11-17.

## Evidence

### Lab (2026-12-12), no live network touched

- **Setup**: a real OpenVPN 2.7.10 server and client in a throwaway user and
  network namespace (`unshare -rn`).
  - The client config matches the Proton profile's relevant options: `client`,
    `persist-tun`, `nobind`, and a pushed `redirect-gateway def1`.
  - The resume is simulated by setting the client's "wifi" veth down and up and
    restoring its address and default route, as NetworkManager does.
  - `keepalive 2 8` shortens ping-restart from Proton's 60 s to 8 s.

| Run | After wifi is back | `ip route get <server>` | Tunnel |
| --- | --- | --- | --- |
| No fix | host route gone | `dev tun0` | Dead. OpenVPN ping-restarts and never completes again within 35 s |
| Host route re-added at once | `<server>/32 via gw dev wl0` | `dev wl0` | Recovers at once |
| Host route re-added 15 s later, after the restart | `dev wl0` | `dev wl0` | Recovers: second `Initialization Sequence Completed` |

The client log after its restart shows step 3 of the suspected cause directly:

```text
SIGUSR1[soft,ping-restart] received, process restarting
Preserving previous TUN/TAP instance: tun0
Initialization Sequence Completed
```

There is no `net_route_v4_add` after the restart. OpenVPN adds the host route
only on the first connect, so if anything removes it, nothing puts it back.

### Live (earlier, from #294 and the memory notes)

- 2026-11-17 probe: after resume, tun0 stays UP for about 1 min with ping failing,
  then goes DOWN. The `/1` routes stay for 4.5 min, until `vpn reconnect`.
- Kernel: `Dead loop on virtual device tun0`, then
  `tun0: deleting peer ... reason 2`. The machine runs OpenVPN with **DCO**
  (`ovpn-dco device [tun0] opened`). There the kernel itself encrypts the tunnel
  and sends the outer UDP packets. "Dead loop" is the kernel finding those packets
  routed back into tun0, which is exactly what a missing host route causes.
- 2026-12-12 connect log: OpenVPN adds `149.50.216.193/32 via 172.20.10.1` once,
  at "Initialization Sequence Completed".

### Live check (2026-12-12 to 2026-12-14)

A root probe logged the routing state every 5 s across a real suspend. Kernel
times are seconds since boot; boot was at 2026-12-12 11:17:55.

| Time | Event |
| --- | --- |
| 13:48:52 (9057.20) | elogind: "The system will suspend now!" |
| 13:48:52 (9057.21) | `Dead loop on virtual device tun0`, ten times |
| 13:48:52 (9057.27) | `wlan0: deauthenticating ... by local choice (DEAUTH_LEAVING)` |
| (9262.80) | `tun0: deleting peer ... reason 2`, during resume |
| 13:52:20 (9265.22) | System returned from suspend |
| 13:52:25 | Probe: `openvpn=alive tun0=DOWN route_get=[149.50.216.193 via 10.96.0.1 dev tun0] hostroute=[] default=[] https=000` |
| 13:52:45 (9290.37) | Suspended again, 25 s after resume, before wifi was back |
| 2026-12-14 10:11 | Resumed. The probe's 1 h deadline had passed, so it exited without acting. Doctor Hubert reconnected by hand |

What this confirms and corrects:

- **Confirmed**: after resume OpenVPN is still running, its host route to the
  server is gone, the server routes into tun0, and nothing gets out.
- **Correction**: the route goes **when the machine goes to sleep**, not on
  resume. NetworkManager takes wifi down as part of going to sleep, which
  removes the wlan0 routes, and the "Dead loop" starts at that moment. So a
  wifi `up` event always follows a resume, which is the point where a hook can
  re-add the route.
- **Not exercised live**: the fix. Wifi hadn't come back during the 25 s before
  the second suspend (no default route), and on the next resume the probe had
  already timed out. That is a flaw in the probe: its deadline is wall-clock
  time, and wall-clock time keeps running while the machine sleeps. The lab
  result stands for the fix itself.

## Why the existing recovery paths don't help

- **`50-vpn-reconnect` (NetworkManager hook)**: it exits unless both
  `AUTO_RECONNECT=true` and the kill switch are on, and both are off here by
  decision (2026-11-15). Even with them on, `vpn_is_healthy` reports healthy while
  the dead tun0 is still UP (about 1 min after resume). The hook would exit at
  step 5 and get no second chance.
- **`50-vpn-sleep` (elogind hook)**: not installed here, also gated on the kill
  switch.
- **OpenVPN itself**: with `persist-tun` it never re-adds routes (lab above).

## Not yet proven (lab limits)

1. **DCO**: the lab used `disable-dco` because a user namespace can't load the ovpn
   kernel module. The routing decision is the same: the kernel looks up the server
   address in the main table either way. The "Dead loop" message is the DCO form
   of the same loop.
2. **How NetworkManager drops the route**: the lab drops it by setting the link
   down. On the machine it may instead be the address flush on disassociation.
   Either way the result is the same: the route is gone.
3. **Server address**: the server keeps its address across the restart. Proton
   profiles list one IP on several ports with `remote-random`, so a `/32` per IP
   in the profile covers every port OpenVPN may try.

**Live check to close these** (needs Doctor Hubert's go-ahead): after a resume,
before reconnecting, run `ip route get <server>`. Expect `dev tun0`, then
`sudo ip route replace <server>/32 via <gw> dev wlan0` should bring the tunnel
back within one ping-restart (60 s).

## Failing test (TDD RED)

`tests/unit/test_server_route_restore.sh`, registered in `tests/unit_tests.sh`,
tests a new `vpn-utils` function `vpn_restore_server_route <iface>`:

1. When the session server routes into tun0, it runs
   `ip route replace <server>/32 via <iface gateway> dev <iface>`.
2. It adds one route per address, not one per `remote` line.
3. It leaves routing alone when the server already routes outside the tunnel.
4. It adds nothing when the interface has no default gateway.
5. It adds nothing without a session profile.
6. It passes only IPv4 literals from `remote` lines to `ip`, because it runs as root.
7. It refuses an invalid interface name.

Current result: 7/7 fail (the function doesn't exist yet).

The test pins the behaviour, not where it's called from. The PRD/PDR decide:

- which dispatcher hook calls it, and on which events (`up`, `connectivity-change`);
- how it's gated: only when this tool's OpenVPN runs, regardless of
  `AUTO_RECONNECT` or the kill switch;
- whether `vpn_is_healthy` should stop counting a wedged tun0 as healthy;
- IPv6 remotes;
- how it relates to #306 (cleanup removes the leftover host route).

## Appendix: lab script

Run from a scratch directory with self-signed `server.crt`/`server.key` and
`client.crt`/`client.key` (EC P-256). Each config pins the other side's
`peer-fingerprint`. Usage: `unshare -rn bash run.sh`, `FIX=1 unshare -rn bash run.sh`,
or `FIX=1 FIX_DELAY=15 unshare -rn bash run.sh`.

`server.conf`:

```text
dev tun
proto udp
local 198.51.100.1
port 1194
topology subnet
server 10.8.0.0 255.255.255.0
push "redirect-gateway def1"
keepalive 2 8
cert server.crt
key server.key
dh none
peer-fingerprint <client sha256>
disable-dco
verb 3
```

`client.conf`:

```text
client
dev tun
proto udp
remote 198.51.100.1 1194
nobind
persist-tun
cert client.crt
key client.key
peer-fingerprint <server sha256>
disable-dco
verb 4
```

`run.sh` (core steps):

```bash
ip link set lo up
unshare -n sleep 300 & SPID=$!
S() { nsenter -t "$SPID" -n -- "$@"; }
ip link add wl0 type veth peer name gw0 netns "$SPID"
S ip link set lo up; S ip addr add 10.0.0.1/24 dev gw0; S ip link set gw0 up
S ip addr add 198.51.100.1/32 dev lo
ip addr add 10.0.0.2/24 dev wl0; ip link set wl0 up
ip route add default via 10.0.0.1 dev wl0
S openvpn --config server.conf --log server.log --daemon --writepid server.pid
openvpn --config client.conf --log client.log --daemon --writepid client.pid
# ...wait for "Initialization Sequence Completed"...
ip link set wl0 down; sleep 1; ip link set wl0 up             # the resume
ip addr add 10.0.0.2/24 dev wl0; ip route add default via 10.0.0.1 dev wl0
[[ ${FIX:-0} == 1 ]] && { sleep "${FIX_DELAY:-0}"; ip route replace 198.51.100.1/32 via 10.0.0.1 dev wl0; }
# then poll: ip -4 route get 198.51.100.1; ping -c1 -W1 10.8.0.1
```
