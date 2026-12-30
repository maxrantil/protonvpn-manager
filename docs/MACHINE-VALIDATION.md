# Validating the November 2026 changes on your machine

These changes were tested with mocks and an isolated network namespace, but
never against a real ProtonVPN connection. This checklist checks the parts
that only your machine can: real DNS, real servers, real `sudo`.

Work through it top to bottom. Each step says what you should see. If a step
doesn't match, stop and collect the logs listed in
[If something fails](#if-something-fails).

Changes covered: #231 hardening, #233 fastest server, #234 DNS and session
files, #235 clean-up, #236 faster connect, #237 tests/CI, #241 kill switch
clean-up, #243 IPv6/DNS leaks, #245 country selection, #247 and #255 test-suite
safety, #295 DNS guard and NetworkManager DNS (§10), #294 VPN recovery after
a resume (§11), #308 auto-reconnect (§9), #297 speedtest (§12).

**Live results, 2026-12-15** (Artix, OpenVPN 2.7 with DCO, an iPhone hotspot
over wifi and USB): §9, §11 and §12 pass. §9 found #328 (auto-reconnect turned
the kill switch off), #330 (session files became `root:root`) and #332 (the
kill switch allowed only one of the profile's servers); all three are fixed.

---

## 0. Prerequisites

```bash
sudo pacman -S --needed openvpn openresolv iproute2 iptables git
```

- [ ] `command -v resolvconf` prints a path. If it doesn't, DNS can't be routed
      through the VPN, and `vpn connect` will warn about it.

## 1. Update and install

```bash
cd ~/path/to/protonvpn-manager
git checkout master && git pull
./install.sh            # as your normal user, NOT with sudo
```

- [ ] The installer ends with "Installation complete!"
- [ ] The DNS helper is root-owned and not writable by others:
      ```bash
      stat -c '%U %a %n' /usr/local/lib/protonvpn-manager /usr/local/lib/protonvpn-manager/vpn-dns-update
      ```
      Expect `root 755` for both.
- [ ] `/etc/protonvpn-manager.conf` contains `VPN_USER=<your username>`.
- [ ] Every installed script is root-owned:
      `ls -l /usr/local/bin/vpn*` shows `root root` and `-rwxr-xr-x`.
- [ ] With NetworkManager and openresolv, the installer prints
      `Installed: /etc/NetworkManager/dispatcher.d/40-vpn-dns-repair` and
      `Installed: /etc/NetworkManager/conf.d/protonvpn-manager-dns.conf`, or
      `Skipping NetworkManager DNS setup: <reason>`. Both files are
      `root root`, mode 755 (hook) and 644 (drop-in):
      ```bash
      stat -c '%U %G %a %n' /etc/NetworkManager/dispatcher.d/40-vpn-dns-repair /etc/NetworkManager/conf.d/protonvpn-manager-dns.conf
      ```
- [ ] Running `./install.sh` again prints `Unchanged: .../protonvpn-manager-dns.conf`.
- [ ] With NetworkManager running, the installer also prints
      `Installed: /etc/NetworkManager/dispatcher.d/41-vpn-server-route`, with
      or without `--no-nm-dns`. The hook is `root root`, mode 755:
      ```bash
      stat -c '%U %G %a %n' /etc/NetworkManager/dispatcher.d/41-vpn-server-route
      ```

## 2. Profiles and credentials

- [ ] The `.ovpn` files are in `~/.config/vpn/locations/`.
- [ ] `~/.config/vpn/vpn-credentials.txt` has the OpenVPN username on line 1
      and the password on line 2, and is mode 600 (`stat -c %a` prints `600`).

Profiles that run scripts are now rejected. Stock ProtonVPN profiles don't, but
if you uncommented `up /etc/openvpn/update-resolv-conf` in any of them, comment
it out again. DNS is handled by the new helper now.

## 3. Latency measurement (fastest server)

```bash
vpn latency test se
```

- [ ] A table of RTT values in milliseconds, lowest first.
- [ ] If you see `Note: no server answered ping`, your network blocks ICMP and
      TCP timing is used instead. That still works, but it's less accurate.
      Worth noting.

## 4. Connect (speed, fastest server, DNS)

```bash
cat /etc/resolv.conf > /tmp/resolv.before     # remember the normal DNS
time vpn connect se
```

- [ ] It prints `Checking latency to N servers...`, then `Fastest server: se-XX (NN ms; ...)`.
- [ ] No warning about DNS or resolvconf.
- [ ] It reports `Connected` a few seconds after the tunnel is up. The old code
      could add up to 8 seconds of waiting.
- [ ] `vpn status` shows CONNECTED with a ProtonVPN external IP.

DNS while connected:

```bash
cat /etc/resolv.conf
resolvconf -l | grep -A3 protonvpn
```

- [ ] The nameserver is the VPN's (usually `10.2.0.1`), not your router.
- [ ] A DNS leak test (e.g. <https://dnsleaktest.com>, extended test) shows
      **only** ProtonVPN servers.

Root-owned session files:

```bash
ls -l /run/protonvpn-manager-session/
```

- [ ] `profile.ovpn` and `credentials` are `-rw------- root <your group>`.
- [ ] `openvpn.log` is `-rw-r----- root <your group>`, and you can read it
      without sudo: `tail -3 /run/protonvpn-manager-session/openvpn.log`.

## 5. Disconnect and cleanup

```bash
vpn disconnect
diff /tmp/resolv.before /etc/resolv.conf && echo "DNS restored"
ls /run/protonvpn-manager-session/
time vpn cleanup
```

- [ ] `DNS restored` is printed (no diff).
- [ ] `profile.ovpn` and `credentials` are gone from the session directory.
- [ ] `vpn cleanup` finishes in well under a second when nothing is running.
- [ ] With a connection up, `vpn cleanup` takes about a second, not about 8.
      Try it: `vpn connect se`, then `time vpn cleanup`.

## 6. Kill switch

```bash
vpn connect se --kill-switch
vpn kill-switch status
```

- [ ] Status shows ENABLED, plus one rule per port for the VPN server IP,
      limited to the profile's protocol (`-p udp -m udp --dport ...`). This
      also works after a kernel upgrade without a reboot.
- [ ] Browsing works, and DNS still resolves (through the VPN).
- [ ] DNS to the router is blocked:
      ```bash
      ip route show default        # note the gateway IP, e.g. 192.168.1.1
      dig +time=2 +tries=1 @192.168.1.1 example.com   # should time out
      ```
- [ ] `vpn disconnect` turns the kill switch off (also with auto-reconnect
      enabled: only the sleep and network hooks keep it), and normal browsing
      works again.

Switching country with the kill switch on (verified 2026-11-10, `se` → `dk`;
use any country you have profiles for):

- [ ] `vpn connect dk --kill-switch` while connected is refused
      ("1 OpenVPN process already running"). The current connection and
      the kill switch stay as they were.
- [ ] `vpn disconnect`, then `vpn connect dk --kill-switch`, connects. The
      kill switch allows only the new server's IP (`sudo iptables -S
      VPN_KILL_SWITCH`), not the old one.

## 7. Failover to the next-fastest server

This adds a "server" that answers ping but isn't an OpenVPN server: a copy
of a real profile (OpenVPN rejects a profile without its CA before it tries
the server) with every `remote` pointing at your default gateway (your
router). The router answers ping faster than any real server, so `se-999`
is ranked first. A public address such as 1.1.1.1 doesn't work: real
servers are often faster, and then the failover never happens.

Clear the latency cache first: the ranking reuses recent measurements, so
an older result for `se-999` (or for the real servers) can change the order.

```bash
gw=$(ip route show default | awk '{print $3; exit}')
src=$(ls ~/.config/vpn/locations/se-*.ovpn | head -1)
sed -E "s/^remote .*/remote $gw 1194/" "$src" > ~/.config/vpn/locations/se-999.ovpn
echo "CONNECT_TIMEOUT=10" >> ~/.config/vpn/config
vpn latency clear
vpn latency test se   # se-999 should be at the top
vpn connect se
```

- [ ] `vpn connect se` prints `Fastest server: se-999 (... ms; N of the servers
      answered)` with N above 1.
- [ ] After about 10 s it prints
      `Server did not answer; trying the next fastest: se-XX`, then connects
      to a real server.

Clean up afterwards:

```bash
vpn disconnect
rm ~/.config/vpn/locations/se-999.ovpn
sed -i '/^CONNECT_TIMEOUT=10$/d' ~/.config/vpn/config
vpn latency clear
```

## 8. Smaller checks

- [ ] `vpn secure` with no Secure Core profiles (names like `ch-se-01` or
      `se-au-01`) prints an error. It does **not** connect to a regular
      server. With Secure Core profiles it connects to one of them.
- [ ] A profile that runs scripts is rejected:
      ```bash
      cp "$(ls ~/.config/vpn/locations/se-*.ovpn | head -1)" ~/.config/vpn/locations/se-998.ovpn
      printf 'up /bin/true\n' >> ~/.config/vpn/locations/se-998.ovpn
      vpn custom ~/.config/vpn/locations/se-998.ovpn   # expect "directives that would run commands"
      rm ~/.config/vpn/locations/se-998.ovpn
      ```
- [ ] `vpn help` no longer lists `download-configs` or `service`.
- [ ] `vpn doctor` runs without errors about missing `bc`. While
      disconnected it still runs every check and prints the summary.

## 9. Optional: sleep and network hooks

`install.sh` doesn't install these two (it does install `40-vpn-dns-repair`,
see §10, and `41-vpn-server-route`, see §11). Only do this if you want
auto-reconnect. The sleep hook (`50-vpn-sleep`) is optional: it disconnects
before every suspend. `41` and `50-vpn-reconnect` already recover a resume.
`install.sh` never updates a hook you installed by hand: install it again
after an update. Run `vpn kill-switch on` again after an update too, so the
rules allow all of the profile's servers (#332).

> **2026-12-15:** passed with `50-vpn-reconnect` and the kill switch, without
> `50-vpn-sleep`.
>
> - **Resume:** `Recovering after a server route restore` was logged, with no
>   second connect. The route moved from wifi to USB tethering.
> - **Dropped tunnel, twice:** reconnected in 5-6 s, and nothing loaded until
>   the tunnel was up. The kill switch stayed on. After a resume, `41` restores the server route first, and
`50` then leaves the recovering tunnel alone for `AUTO_RECONNECT_GRACE`
seconds (default 90; #308).

- [ ] With auto-reconnect on: suspend and resume while connected. Expect
      `Recovering after a server route restore; not reconnecting` in
      `~/.local/state/vpn/reconnect.log` and no second connect, and the VPN back
      within 90 s.

```bash
sudo install -o root -g root -m 755 etc/elogind/system-sleep/50-vpn-sleep /lib/elogind/system-sleep/
sudo install -o root -g root -m 755 etc/NetworkManager/dispatcher.d/50-vpn-reconnect /etc/NetworkManager/dispatcher.d/
vpn config auto-reconnect on      # requires the kill switch to be enabled
```

- [ ] Suspend and resume while connected with `--kill-switch`: it reconnects.
      Check `~/.local/state/vpn/sleep-hook.log` and `journalctl -t vpn-sleep`.
- [ ] Network hook (auto-reconnect must be on, see above; start disconnected):
      simulate a dropped tunnel, then bring the network back. It reconnects with
      the kill switch still on, and nothing leaks in between.
      (`nmcli device reconnect` doesn't exist in nmcli 1.58; use disconnect + connect.)
      ```bash
      dev=$(nmcli -t -f DEVICE,STATE device | awk -F: '$2=="connected"{print $1; exit}')
      vpn connect se --kill-switch
      sudo pkill -x openvpn            # traffic is now blocked, not leaked
      nmcli device disconnect "$dev" && nmcli device connect "$dev"
      ip link show tun0                # back within a few seconds
      sudo tail -1 /run/protonvpn-manager/reconnect.attempts   # "<epoch seconds>:success"
      ```
- [ ] Wait out the cooldown (30 s by default), then repeat the `pkill` and the
      nmcli pair: the second drop must reconnect too (#248). Afterwards
      `find ~/.local/state/vpn ! -user "$USER"` prints nothing.

## 10. DNS while connected: guard, NetworkManager, crash recovery (#295)

This checks that the VPN's DNS stays in force while NetworkManager rewrites
DNS, that nothing leaves on port 53 outside the tunnel, and that a crash
doesn't leave DNS broken. Steps 1-4 run as one script that restores
everything when it ends; steps 5-7 are done by hand.

Before you start:

- [ ] **Reboot if the kernel was upgraded since boot** (`uname -r` isn't in
      `ls /usr/lib/modules`). Until then REJECT may not load (#291): the guard
      falls back to DROP and prints `Note: REJECT is unavailable ...`, and
      step 1 reports slow lookups to the router.
- [ ] This branch is installed (§1), and the installer installed the drop-in,
      `40-vpn-dns-repair` and `41-vpn-server-route`.
- [ ] Connected with this tool (`vpn connect se`), and `vpn status` shows
      `DNS guard: on` and no DNS warning.
- [ ] Note whether a syslog daemon runs (`ls /dev/log`). Without one, the
      hooks' `logger` messages (`vpn-dns-repair`, `vpn-dns-update`) are lost,
      so the checks below look at resolv.conf and the firewall, not logs.

### Steps 1-4 (script)

Save the script, then run it as your normal user (it calls sudo itself). It
aborts unless this tool's VPN is up, resolv.conf is on the VPN's DNS and the
guard is on. On exit, Ctrl-C or after 240 s (watchdog) it removes its
counters, puts the drop-in back, restores the kill switch to how it was, turns
the guard back on and runs `resolvconf -u`. It stops at the first failed
lookup.

```bash
cat > ~/dns-validation.sh <<'EOF'
#!/bin/bash
# MACHINE-VALIDATION §10 steps 1-4 (#295). Restores everything on exit.
set -uo pipefail
dropin=/etc/NetworkManager/conf.d/protonvpn-manager-dns.conf
aside=/etc/NetworkManager/conf.d/.protonvpn-manager-dns.conf.dnsval  # dot files are ignored
hook=/etc/NetworkManager/dispatcher.d/40-vpn-dns-repair
dev=$(ip route show default | awk '{print $5; exit}')
gw=$(ip route show default | awk '{print $3; exit}')
fail=0 wd="" ks0=off
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
stop() { bad "$*"; exit 1; }
vpn_ns() { resolvconf -l tun0.protonvpn 2>/dev/null | awk '$1=="nameserver"{print $2}' | sort; }
cur_ns() { awk '$1=="nameserver"{print $2}' /etc/resolv.conf | sort; }
on_vpn_dns() { [[ -n $(vpn_ns) && $(vpn_ns) == "$(cur_ns)" ]]; }
lookup() { timeout 5 getent hosts example.com >/dev/null || stop "lookups fail ($1)"; }
now_ms() { echo $(($(date +%s%N) / 1000000)); }
counted() { # port-53 packets that left $dev, IPv4 + IPv6
	local n=0 t c
	for t in iptables ip6tables; do
		c=$(sudo "$t" -t mangle -L DNSVAL -v -x -n 2>/dev/null | awk 'NR>2{s+=$1} END{print s+0}')
		n=$((n + c))
	done
	echo "$n"
}
leak_probe() { { printf 'x' >"/dev/udp/$gw/53"; } 2>/dev/null; sleep 0.5; } # one byte to the router's DNS port
guard() { vpn kill-switch dns-guard status 2>/dev/null | head -1; }

# Pre-check
sudo -v || exit 1
[[ -n $dev && $dev != tun* && -n $gw ]] || { echo "ABORT: no default route outside the tunnel"; exit 1; }
pgrep -f '(^|/)openvpn .*--config /run/protonvpn-manager-session/' >/dev/null ||
	{ echo "ABORT: this tool's VPN is not running"; exit 1; }
on_vpn_dns || { echo "ABORT: resolv.conf is not on the VPN's DNS"; exit 1; }
[[ $(guard) == on ]] || { echo "ABORT: DNS guard is not on"; exit 1; }
[[ -e $aside ]] && { echo "ABORT: leftover $aside; run: sudo mv -T $aside $dropin && sudo nmcli general reload conf"; exit 1; }
[[ -f $dropin && -x $hook ]] || { echo "ABORT: drop-in or hook missing (install the branch)"; exit 1; }
command -v dig >/dev/null || { echo "ABORT: dig not installed (pacman -S bind)"; exit 1; }
sudo iptables -S OUTPUT | grep -q -- '-j VPN_KILL_SWITCH$' && ks0=on

restore() {
	trap '' INT TERM HUP # a second Ctrl-C must not cut the restore short
	trap - EXIT
	[[ -n $wd ]] && kill "$wd" 2>/dev/null
	sudo -v || echo "WARNING: no sudo; restore may be incomplete"
	if [[ -e $aside ]]; then
		sudo mv -T "$aside" "$dropin" && sudo nmcli general reload conf ||
			echo "WARNING: drop-in not restored; run: sudo mv -T $aside $dropin && sudo nmcli general reload conf"
	fi
	if [[ $ks0 == on ]]; then
		vpn kill-switch on >/dev/null || echo "WARNING: kill switch not re-enabled; run: vpn kill-switch on"
	else
		vpn kill-switch off >/dev/null || echo "WARNING: kill switch not disabled; run: vpn kill-switch off"
	fi
	vpn kill-switch dns-guard on >/dev/null || echo "WARNING: DNS guard not back on; run: vpn kill-switch dns-guard on"
	for t in iptables ip6tables; do
		sudo "$t" -t mangle -D POSTROUTING -o "$dev" -j DNSVAL 2>/dev/null
		sudo "$t" -t mangle -F DNSVAL 2>/dev/null
		sudo "$t" -t mangle -X DNSVAL 2>/dev/null
	done
	sudo resolvconf -u
	if on_vpn_dns; then echo "Restored: resolv.conf on the VPN's DNS"; else echo "WARNING: resolv.conf is not on the VPN's DNS; run: sudo resolvconf -u"; fi
	[[ $fail == 0 ]] && echo "Result: all passed" || echo "Result: FAILURES above"
}
trap restore EXIT
trap 'exit 1' INT TERM HUP
(sleep 240 && echo "Watchdog: 240 s passed, restoring" && kill -TERM $$) &
wd=$!

echo "== 1. Port-53 counters on $dev; DNS to the router ($gw) while connected"
for t in iptables ip6tables; do
	command -v "$t" >/dev/null || continue
	{ sudo "$t" -t mangle -N DNSVAL &&
		sudo "$t" -t mangle -A DNSVAL -p udp --dport 53 &&
		sudo "$t" -t mangle -A DNSVAL -p tcp --dport 53 &&
		sudo "$t" -t mangle -I POSTROUTING -o "$dev" -j DNSVAL; } ||
		stop "could not add the $t counters (reboot after a kernel upgrade?)"
done
c0=$(counted)
t0=$(now_ms)
dig +time=3 +tries=1 "@$gw" example.com >/dev/null 2>&1 && bad "dig @$gw answered"
ms=$(($(now_ms) - t0))
((ms < 1500)) && ok "DNS to the router fails fast (${ms} ms)" ||
	bad "DNS to the router took ${ms} ms (DROP fallback? reboot)"
(($(counted) == c0)) && ok "0 port-53 packets left $dev" || bad "port-53 packets left $dev"
lookup "step 1"

echo "== 2. Drop-in removed: NetworkManager rewrites resolv.conf, the hook repairs it"
c0=$(counted)
sudo mv -T "$dropin" "$aside" && sudo nmcli general reload conf || stop "could not move the drop-in aside"
sudo nmcli general reload dns-full
saw_wrong=0 back_ms="" wrong_ns=""
t0=$(now_ms)
for _ in $(seq 30); do
	if on_vpn_dns; then
		[[ $saw_wrong == 1 && -z $back_ms ]] && back_ms=$(($(now_ms) - t0))
	else
		saw_wrong=1
		[[ -n $wrong_ns ]] || wrong_ns=$(cur_ns | head -1)
	fi
	sleep 0.1
done
if [[ $saw_wrong == 1 ]]; then
	echo "info: NetworkManager rewrote resolv.conf (nameserver ${wrong_ns:-none})"
	if [[ -n $wrong_ns ]]; then # what lookups met while resolv.conf was wrong
		t1=$(now_ms)
		dig +time=3 +tries=1 "@$wrong_ns" example.com >/dev/null 2>&1 && bad "the rewritten nameserver $wrong_ns answered"
		ms=$(($(now_ms) - t1))
		((ms < 1500)) && ok "lookups to $wrong_ns fail fast (${ms} ms)" || bad "lookups to $wrong_ns took ${ms} ms"
	fi
else
	echo "WARN: resolv.conf never looked wrong (repaired within 0.1 s, or not rewritten): step 2 tested little"
fi
on_vpn_dns && ok "resolv.conf on the VPN's DNS after 3 s${back_ms:+ (back after ${back_ms} ms)}" ||
	bad "resolv.conf still off the VPN's DNS after 3 s: $(cur_ns | tr '\n' ' ')"
[[ -n $back_ms ]] && ((back_ms > 2000)) && bad "repair took over 2 s"
(($(counted) == c0)) && ok "0 port-53 packets left $dev" || bad "port-53 packets left $dev"
sudo resolvconf -u
lookup "step 2"
sleep 10 # the hook allows 3 runs in 10 s; let that window pass

echo "== 3. Drop-in on: resolv.conf never changes"
sudo mv -T "$aside" "$dropin" && sudo nmcli general reload conf || stop "could not put the drop-in back"
sleep 3 # let NetworkManager hand its DNS to openresolv first
snap=$(cat /etc/resolv.conf)
changed=0
sudo nmcli general reload dns-full
for _ in $(seq 30); do
	[[ $(cat /etc/resolv.conf) == "$snap" ]] || changed=1
	sleep 0.1
done
[[ $changed == 0 ]] && ok "resolv.conf unchanged through reload dns-full" || bad "resolv.conf changed"
on_vpn_dns && ok "still on the VPN's DNS" || bad "off the VPN's DNS"
lookup "step 3"

echo "== 4. Kill switch on/off x guard on/off (only off/off may reach the router)"
for ks in on off; do
	for g in on off; do
		if [[ $ks == on ]]; then vpn kill-switch on >/dev/null; else vpn kill-switch off >/dev/null; fi
		vpn kill-switch dns-guard "$g" >/dev/null
		lookup "kill switch $ks, guard $g"
		ok "kill switch $ks, guard $g: lookups work"
		c0=$(counted)
		leak_probe
		d=$(($(counted) - c0))
		if [[ $ks == off && $g == off ]]; then
			((d > 0)) && ok "  counter works: the probe reached $dev with both off" ||
				bad "  probe not counted with both off (counter broken?)"
		else
			((d == 0)) && ok "  probe blocked" || bad "  probe left $dev"
		fi
	done
done
vpn kill-switch dns-guard on >/dev/null
[[ $(guard) == on ]] && ok "guard back on and first in OUTPUT" || bad "guard not on/first"
EOF
chmod 700 ~/dns-validation.sh && ~/dns-validation.sh
```

- [ ] Every line is `PASS:`, `info:` or a step-2 `WARN:` (see below), and it ends with `Result: all passed`
      and `Restored: resolv.conf on the VPN's DNS`. A `WARN:` in step 2 means
      the rewrite wasn't seen; run the script again once.
- [ ] No `WARNING:` lines from the restore. If there are, run the command
      each one names.
- [ ] Afterwards: `vpn status` shows `DNS guard: on` and no DNS warning;
      `vpn kill-switch status` is as it was before;
      `ls -a /etc/NetworkManager/conf.d/` shows `protonvpn-manager-dns.conf`
      and no `.dnsval` file; `sudo iptables -t mangle -S | grep DNSVAL`
      prints nothing.

Step 4 sends one byte (no query) to the router's port 53 with the kill switch
and the guard both off. That's the check that the counter can see a packet at
all; the other three cases must count none. The probe is IPv4 only; the
counters also count IPv6, so any IPv6 DNS that leaves shows up too. The
counters see all port-53 traffic on the interface, so another program's DNS
could add to them; with the guard or kill switch on, that is blocked too.

Wifi re-activation is left out until #294 is fixed: it kills the tunnel.

### Step 5: disconnect

```bash
vpn disconnect
vpn kill-switch dns-guard status
cat /etc/resolv.conf
getent hosts example.com
```

- [ ] The guard status is `off`, and `sudo iptables -S | grep VPN_DNS_GUARD`
      (and `ip6tables`) prints nothing.
- [ ] resolv.conf is back to the router (or `100.100.100.100` with Tailscale
      DNS), and the lookup works.
- [ ] With Tailscale: within about 10 s, MagicDNS works again:
      `getent hosts "$(tailscale status --json | jq -r .Self.DNSName)"`.

### Step 6: kill -9 (crash)

```bash
vpn connect se
sudo pkill -9 -x openvpn          # OpenVPN dies without cleaning up
sleep 2
vpn status
time getent hosts example.com
vpn cleanup
vpn kill-switch dns-guard status
getent hosts example.com
```

- [ ] `vpn status` warns `A crashed VPN tunnel (tun0) still takes all traffic:
      nothing gets through, DNS included. Fix: vpn cleanup` (#306). Without
      `persist-tun`, where tun0 goes away with OpenVPN, it warns
      `DNS is blocked by a leftover DNS guard. Fix: vpn cleanup` instead.
- [ ] The lookup fails without an answer, and nothing leaves outside the
      tunnel. `time` shows about 20 s with `persist-tun`, about 1 s without.
- [ ] After `vpn cleanup`: the guard status is `off`, `resolvconf -l
      tun0.protonvpn` prints nothing, `vpn status` shows no DNS warning,
      and the lookup works. `vpn cleanup` printed
      `Removed the route to the last VPN server (<ip>)`, and `ip route` no
      longer lists `<server-ip> via <router>` (#306).

Why the timing differs: with `persist-tun` (Proton's profiles have it) the
dead tun0 stays up with the VPN's routes, so the lookup goes into it and times
out; without it, tun0 goes away with OpenVPN and the guard rejects the lookup.
Until `vpn cleanup`, all other traffic stalls too, which is why `vpn status`
names the crashed tunnel. A browser may need a reload afterwards.

### Step 7: a leftover guard removed by the hook (kill switch off)

Start after step 6, with no VPN running. With no VPN DNS entry and the kill
switch off, the `40-vpn-dns-repair` hook removes a leftover guard on the next DNS change:

```bash
vpn kill-switch status              # must be DISABLED for this step
vpn kill-switch dns-guard on        # a leftover guard, as after a resume
getent hosts example.com            # fails: DNS fails closed
sudo nmcli general reload dns-full
sleep 2
vpn kill-switch dns-guard status
getent hosts example.com
```

- [ ] After the reload the guard status is `off` and the lookup works.

The same with the kill switch on: the guard must stay (fail closed). With no
VPN the kill switch blocks all traffic, so there is no internet until the
last line:

```bash
vpn kill-switch on --force      # no VPN: everything is blocked
vpn kill-switch dns-guard on
sudo nmcli general reload dns-full
sleep 2
vpn kill-switch dns-guard status    # still on
vpn kill-switch off && vpn kill-switch dns-guard off
```

- [ ] The guard status after the reload is `on`; after the last line both
      are off and `getent hosts example.com` works.

Reconnect afterwards: `vpn connect se`.

## 11. VPN recovery after a resume (#294)

Before this, a resume left OpenVPN running but unable to reach its server,
and there was no internet at all until `vpn reconnect`. Now the
`41-vpn-server-route` hook restores the server's route when the wifi comes
back. This needs a real suspend, and the kill switch and auto-reconnect stay
**off**, as usual. It does not need `50-vpn-reconnect`.

- [ ] The installed `vpn-utils` matches the hook (otherwise the hook does
      nothing and logs `older than this hook`):
      `bash -c 'source /usr/local/bin/vpn-utils && declare -F vpn_restore_server_route default_routes'`
      prints both names.
- [ ] Connect and note the server: `vpn connect se`, then
      `grep 'Peer Connection Initiated' /run/protonvpn-manager-session/openvpn.log | tail -1`
      (the address after `[AF_INET]`).
- [ ] Suspend for at least 1 minute, then resume. Don't type anything; wait
      90 seconds after the wifi is back.
- [ ] Without any command from you:
      ```bash
      ip route get <server-ip>           # "dev <your wifi interface>", not "dev tun0"
      curl -sI https://example.com | head -1
      sudo cat /run/protonvpn-manager/server-route.log
      ```
      The page loads over the VPN, and the log has
      `Restored the VPN server route: <server-ip> via <gateway> dev <interface>`.
- [ ] Note which events the log shows before the restore (a `No uplink` or
      `No gateway` line means `up` came before DHCP; the restore came on a
      later `dhcp4-change` or `connectivity-change`).
- [ ] Optional: suspend on one network and resume on another (a phone
      hotspot): the route moves to the new gateway, and the VPN comes back.
- [ ] If it doesn't come back within 90 s, collect the log and
      `tail -30 /run/protonvpn-manager-session/openvpn.log`, then `vpn reconnect`.

> **2026-12-15:** passed on a phone hotspot. The resume left the route on
> `tun0`, `41` moved it back within 3 s, OpenVPN's own `ping-restart`
> reconnected, and pages loaded 16 s after the resume. No command was typed.

If you watch it with a script, count loop ticks rather than wall-clock time:
the clock keeps running while the machine sleeps.

---

## 12. Speedtest and quarantine (#297)

- [ ] `vpn speedtest <two or three profiles>` while connected: each one is
      connected and measured in turn; afterwards you are back on the original
      server (`vpn status`), and `~/.local/state/vpn/last_profile` names it again.
- [ ] Ctrl-C during a measurement: the same restore happens.
- [ ] The same two from a WireGuard connection (#418), with the kill switch
      on: it says at the end that the kill switch went off.
- [ ] `vpn speedtest --report` lists the medians. On another day, run it again
      for the same profiles; a clearly slow one is then proposed.
- [ ] `vpn profiles quarantine <name>`, then `vpn connect <its country>` never
      picks it; `vpn list` marks it; `vpn profiles restore <name>` brings it back.

> **2026-12-15:** the run, the restore, the history (with RTT) and Ctrl-C
> passed. Ctrl-C restored silently at first; #325 fixed that, moved the
> restore before the report, and explained an empty Up column. Not yet run:
> the proposal on a second day, and quarantine.

## 13. WireGuard (#223, #361)

Needs `wireguard-tools` and a fresh Proton WireGuard config (`.conf`, with
NetShield off or on, IPv4 endpoint), saved as mode 600. Disconnect first.

```bash
tests/live/wireguard-gate.sh ~/.config/vpn/locations/<profile>.conf
```

The script arms a root watchdog first: whatever happens, `vpn cleanup` runs
45 s later, so a broken DNS or route cannot lock you out. It prints no key and
no server address. To keep the session for the checks below, `touch
~/vpn-wg-keep` before running it (used once, then deleted).

- [ ] The gate passes: connect, DNS, traffic through `wgproton0`, a handshake,
      no policy rules added, IPv6 blocked (the guard on, a ping fails), `vpn doctor`, then teardown with
      the routes, record and link gone and DNS (Tailscale's too) back.
- [ ] With `~/vpn-wg-keep`: `vpn status` shows WireGuard and the handshake;
      `vpn kill-switch on`, then `vpn status` again; suspend and resume
      (§11): the tunnel comes back; `vpn disconnect` leaves the kill switch
      and DNS as for OpenVPN.
- [ ] A revoked or expired key: the connect rolls back after about 10 s and
      names the likely causes; `ip link show wgproton0` finds nothing.

> **2026-12-18:** the gate passed on this machine (wg-SE-174, phone
> hotspot, Tailscale running), after two fixes to the gate itself (it read
> DISCONNECTED as connected, and checked IPv6 routes instead of the guard).
> The kept session, status and the kill switch worked.
>
> **2026-12-19:** suspend and resume passed: the WireGuard session came back
> with a fresh handshake and traffic through `wgproton0`. A rejected key is
> covered by the namespace lab (a wrong server key times out and rolls back);
> not yet run live.

## 14. Dead-peer recovery (#373, #383, #390, #392, #395)

Needs an OpenVPN or WireGuard session of this tool with the dead-peer
watcher running (`vpn status` shows `Dead-peer recovery: watching`; a fresh
connect starts it). Run each case in a terminal of its own: the "on" case
blocks all traffic, this session's too, until the VPN is back. The scripts use
the installed programs: the package's, or those of `./install.sh`. The "on" case
also reads `vpn status` for 150 s while it reconnects (#455, #457).

```bash
vpn reconnect                      # or: vpn custom <WireGuard profile>
tests/live/dead-peer-gate.sh off   # the kill switch must be off
tests/live/dead-peer-gate.sh on    # turns the kill switch on for the run
tests/live/dead-peer-gate.sh idle  # 10 min, nothing dropped: no false alarm
tests/live/dead-peer-gate.sh resume          # WireGuard, kill switch off: suspends 240 s
tests/live/dead-peer-gate.sh resume-healthy  # WireGuard: suspends 240 s, nothing dropped
tests/live/dead-peer-gate.sh uplink-off      # Wi-Fi off and on during a recovery, kill switch off
tests/live/dead-peer-gate.sh uplink-on       # the same with the kill switch on for the run
```

The gate reads the session's protocol from its record. It drops the replies
from every server address (OpenVPN: the profile's `remote` lines;
WireGuard: the record's endpoint, never the profile with its key), one
tagged iptables INPUT rule each: packets still go out, nothing comes back,
as with a dead server. `idle` changes nothing. A root watchdog, armed first, removes
those rules and puts the kill switch back after 15 minutes whatever happens;
it leaves as soon as the run is done. It prints only the server addresses.

The resume modes (#392) **suspend the machine** with `rtcwake` and wake it
by themselves; the gate says so, with the time, before it suspends. Close
what shouldn't sleep first. They need deep sleep (`/sys/power/mem_sleep`
lists `deep`): the runner switches to it for the run and back afterwards,
also on Ctrl-C or a failure, because s2idle wakes on interrupts (17 s
instead of 240, 2026-12-23). They also refuse to start when the network
doesn't carry traffic (the uplink's gateway or HTTPS failing): use a
stable network, not a phone hotspot that sleeps. They run the drop, the suspend, the
measurements and the clean-up in one root process started before the
suspend, so nothing after the wake asks for a sudo password. The watchdog
counts suspended time (`/proc/uptime`): 15 minutes; it also puts the old
sleep mode back. Times are uptime seconds: `T0` is when the uplink's
gateway first answers after the wake.

The uplink modes (#395) **turn Wi-Fi off** during a recovery, until the
watcher logs "no network", then on again (at most 200 s off), and check
that the next attempt starts within 30 s of the uplink working, with "the
uplink works again" in `reconnect.log`. They refuse to run over SSH, when
the uplink isn't Wi-Fi, without NetworkManager, or when the network isn't
usable. The gate turns Wi-Fi on first when it ends; the watchdog (20
minutes here) retries it. If Wi-Fi stays off:
`sudo rfkill unblock wifi; sudo nmcli radio wifi on`.

If the machine doesn't wake by itself, press the power button: the runner
goes on and cleans up. If anything is left over:

```bash
sudo iptables -S INPUT | grep dead-peer-gate   # leftover drop rules
sudo iptables -S INPUT | grep -F -- '--comment dead-peer-gate' | sed 's/^-A /-D /' |
    while read -r -a spec; do sudo iptables "${spec[@]}"; done
sudo rtcwake -m disable                         # a leftover wake alarm
cat /sys/power/mem_sleep                        # [s2idle] deep is this machine's normal
echo s2idle | sudo tee /sys/power/mem_sleep     # only if it still says [deep]
```

- [ ] `off`: not passing traffic noticed, then the fallback within 240 s;
      the tunnel routes and the VPN's DNS gone; the uplink carries traffic;
      `vpn status` says traffic is NOT protected; after the drop is removed
      the VPN comes back by itself.
- [ ] `on`: reconnecting, never a fallback; no IPv4, IPv6 or DNS out while
      reconnecting; `vpn status` says RECONNECTING; the VPN comes back by
      itself and the kill switch is off again.
- [ ] `idle`: 10 minutes with no false alarm; for WireGuard the largest
      handshake age seen stays under 150 s.
- [ ] WireGuard: `off`, `on` and `idle` as above, and a day of normal use
      with no "the peer is dead" line in `reconnect.log` without a real
      outage.
- [ ] `resume` (WireGuard, kill switch off): the fast rule fires; HTTPS over
      the uplink within 60 s of `T0`; after the drop is removed the VPN
      comes back by itself, traffic through the tunnel, DNS resolving.
- [ ] `uplink-off` and `uplink-on`: "no network" seen while Wi-Fi is off,
      nothing growing the backoff then, "the uplink works again", the next
      attempt within 30 s of the uplink working, the VPN back, traffic
      through the tunnel, DNS resolving; with the kill switch on, nothing
      out over IPv4, IPv6 or DNS while reconnecting.
- [ ] `resume-healthy` (WireGuard): the endpoint's route intact, no false
      alarm and no reconnect in the 3 minutes after the wake (a lost
      endpoint route, X3, is reported and needs the tunnel back instead).

> **2026-12-21** (se-au-01, five server addresses, phone hotspot, Tailscale
> running, OpenVPN with DCO):
>
> - `off`, first run: not passing after 24 s, fallback at 115 s, back 12 s
>   after the drop was removed. The uplink check failed: it ran 1 s after
>   the fallback, while DNS changed hands, and the drop was removed at once.
>   The gate now keeps the drop and gives the uplink 30 s.
> - `off`, second run: all checks passed. Not passing after 21 s, fallback
>   at 198 s, the uplink working 1 s later (199 s after the drop), back 15 s
>   after the drop was removed. The fallback came late because
>   NetworkManager's connectivity check failed during the drop, so
>   `41-vpn-server-route` restored the server routes and the watcher
>   honoured 41's 90 s grace (12:40:29 restore, 12:40:41 dead, 12:42:09
>   fallback). Inside the 240 s target, but with little margin; a shorter
>   grace for the watcher is a follow-up to decide.
> - `on`: not passing after 18 s, reconnecting at 108 s, no IPv4, IPv6 or
>   DNS out while reconnecting, back 12 s after the drop was removed, the
>   kill switch off again, Tailscale DNS answering. `vpn status` did not say
>   RECONNECTING: the reconnect's new session hid the watcher's state.
>   Fixed in #383.
> - `on` again, with the fix installed: all checks passed. Not passing
>   after 30 s, reconnecting at 193 s (41's grace again: a server route
>   restore during the drop), `vpn status` said RECONNECTING, nothing out
>   over IPv4, IPv6 or DNS, back 9 s after the drop was removed, the kill
>   switch off again.
>
> **2026-12-21, WireGuard** (wg-SE-174, phone hotspot, Tailscale running):
>
> - `idle`: all checks passed. 10 minutes with no false alarm; the largest
>   handshake age seen was 120 s, under the watcher's 150 s. Right after the
>   connect, `vpn status` said "not running" for a moment (the watcher had
>   not written its first state yet); it now says "starting".
> - `off` (2026-12-22): not passing after 27 s, fallback at 132 s, the uplink
>   working 1 s later (133 s after the drop), back 6 s after the drop was
>   removed, Tailscale DNS answering. One check failed: the tunnel routes
>   were seen during the first reconnect attempt, which puts them back while
>   it waits up to 10 s for a handshake. The gate now gives them 20 s.
> - `on` (2026-12-22): not passing after 21 s, then the watcher stopped at
>   124 s and nothing reconnected. With the kill switch on, 50-vpn-reconnect
>   (auto-reconnect on) acted on a NetworkManager event, took the session
>   down, failed while the drop held, and gave up; the watcher, not yet
>   recovering, took the missing session for a stop and exited. Fixed in
>   #390: after a failed reconnect by 50 the watcher takes over.
> - `on` again, with that fix (2026-12-22): all checks passed. Not passing
>   after 21 s; 50-vpn-reconnect acted again and failed (16:57:02), the
>   watcher took over (16:57:05), its first attempt failed while the drop
>   held, the next succeeded after the 60 s backoff: back 75 s after the
>   drop was removed. Reconnecting at 97 s, nothing out over IPv4, IPv6 or
>   DNS, `vpn status` said RECONNECTING, the kill switch off again.
> - `off` again, with the route check fixed (2026-12-22): all checks passed.
>   Not passing after 31 s, fallback at 151 s (the 150 s handshake rule
>   sets the pace for WireGuard), the routes gone and the uplink working at
>   once, back 9 s after the drop was removed, Tailscale DNS answering.
>
> **2026-12-22, the resume modes** (#392, wg-SE-174, iPhone hotspot,
> Tailscale running, `s2idle` suspend):
>
> - `resume`: invalid run. The machine woke at once instead of after 240 s:
>   the watcher logged no resume, so the gap was under 45 s. It recovered
>   by the 90 s rule (handshake 161 s old) just as the gate's 120 s wait
>   ran out, so the gate reported no fallback. The gate now measures how
>   long the machine slept and calls an early wake an invalid run.
> - `resume-healthy`: no verdict on the watcher. It slept 621 s; afterwards
>   the hotspot's gateway didn't answer for over 2 minutes (the phone's
>   hotspot had switched itself off), so the fast rule correctly stayed off,
>   and the 90 s rule fell back and retried. The internet stayed down until
>   the hotspot was back: no default route, nothing the VPN held. Keep the
>   phone's Personal Hotspot screen open during these runs.
> - Nothing was left over: no drop rules, `rtcwake -m show` said
>   "alarm: off".
>
> **2026-12-23, the resume modes again** (same setup):
>
> - Second try: s2idle woke after 17 s (`resume`) and 359 s
>   (`resume-healthy`): both invalid. After the second, the hotspot again
>   passed nothing for minutes. The gate now sleeps deep (PDR X2).
> - `resume` with deep sleep: slept 245 s, then the hotspot's gateway
>   didn't answer for over 120 s: no verdict. The watcher behaved as
>   designed: the fast rule stayed off (uplink down), the 90 s rule fell
>   back, retries after 60, 120 and 300 s failed for lack of a network.
> - **Control, no VPN at all** (`vpn disconnect`, deep sleep 240 s): the
>   hotspot's gateway was still silent 600 s after the wake. The outage
>   after a suspend is this hotspot's (or the Wi-Fi's after a sleep), not
>   the tool's. The live resume gate can't pass on this network: run it on
>   a network that comes back after a sleep.
> - `idle` with the fast rule installed: all checks passed. 10 minutes
>   with no false alarm; the largest handshake age seen was 116 s.
> - `off` with the fast rule installed: all checks passed. Not passing
>   after 30 s, fallback at 135 s, the routes gone and the uplink working
>   1 s later, back 6 s after the drop was removed, Tailscale DNS
>   answering. The 90 s rule fired (106 s, handshake 154 s old): the
>   handshake was young when the drop began, so the fast rule (over 180 s)
>   would have come later. Whichever is first wins, as designed.
> - Still to do: a `resume` and `resume-healthy` pass on a network that
>   comes back after a sleep (not this hotspot).
>
> **2026-12-23, the uplink retry (#395)** (same machine and hotspot,
> WireGuard wg-SE-174, branch feat/issue-395-uplink-retry installed):
>
> - `idle`: all checks passed. No false alarm in 10 minutes; the largest
>   handshake age seen was 117 s.
> - `uplink-off`: all checks passed. Not passing after 33 s, fallback at
>   124 s. With Wi-Fi off the watcher saw no network 1 s later, and
>   nothing grew the backoff. Wi-Fi came on (drop removed) after 22 s, the
>   uplink worked 11 s later; the watcher logged it, started the next
>   attempt 5 s after (target 30 s) and reconnected 20 s after. Traffic
>   through the tunnel and DNS worked.
> - `uplink-on`: all checks passed. Not passing after 30 s, reconnecting
>   (kill switch on) at 138 s, no IPv4, IPv6 or DNS leak while
>   reconnecting. No network seen 3 s after Wi-Fi off, the backoff kept;
>   the uplink worked 5 s after Wi-Fi on, the next attempt started 8 s
>   later and reconnected 21 s after. Kill switch back off at the end.
> - `off`: all checks passed. Not passing after 30 s, fallback at 151 s,
>   routes gone at once, the uplink carrying traffic 2 s later, back 6 s
>   after the drop was removed, Tailscale DNS answering.
> - `on` wasn't run separately: `uplink-on` runs its leak checks with the
>   kill switch on.

## 15. vpn state (#186)

No `sudo`; nothing here touches the VPN until step 5.

1. [ ] `vpn state`:
   - the older versions' files show under **Older versions**:
     `openvpn.log`, `reconnect.attempts`, `reconnect.lock`, and in the cache
     `credentials`, `sessions`, `locks`, `migration-backup`,
     `totp-used-codes`, `rate-limit-*`;
   - your backups in `~/.config/vpn` show under **Unknown**;
   - a problem names its fix.
2. [ ] `time vpn state`: under 1 s.
3. [ ] `vpn state clean --all --dry-run`: the list, and nothing removed.
4. [ ] `vpn state clean --all`, answering `y`. Then `vpn state` shows only
   settings, connection state, history, locks and unknown files.
5. [ ] The tool still works after the clean:
   - `vpn connect` connects;
   - `vpn disconnect` disconnects, with Tailscale DNS back (`tailscale
     status`, and resolv.conf naming 100.100.100.100);
   - with auto-reconnect on, a suspend and resume reconnects (§11).

> **2026-12-23, results** (Artix, branch feat/issue-186-vpn-state
> installed):
>
> - `vpn state` listed everything:
>   - the ten older versions' entries;
>   - the two backups in `~/.config/vpn` under Unknown;
>   - one problem, `reconnect.log` at 644 (from an older version).
> - `clean --all` removed the 18 listed items (645K) and nothing else.
>   Afterwards `vpn state` showed only settings, connection state, history,
>   locks and the two backups, with 0 problems.
> - `vpn connect` refused while a WireGuard connection was up, as it should.
>   `vpn disconnect` worked.
> - Then `vpn connect` (OpenVPN se-56) connected, with the latency cache
>   rebuilt. `vpn disconnect` disconnected, and resolv.conf named
>   100.100.100.100 again (Tailscale DNS back).
> - `time vpn state`: 0.05 s.
> - The suspend and resume step wasn't run. Auto-reconnect reads only the
>   connection-state files, which clean never removes.

## 16. Error messages say what to do next (#191)

PRD-ACTIONABLE-ERRORS success criterion 6. Disconnect first. Nothing is
connected beyond one failed authentication.

1. [ ] A wrong password, with your real file untouched:

   ```bash
   t=$(mktemp -d) && command cp -a ~/.config/vpn/. "$t/"
   sed -i '2s/.*/wrong-password/' "$t/vpn-credentials.txt"
   VPN_CONFIG_DIR="$t" vpn connect se
   rm -rf "$t"
   ```

   It ends with `Authentication failed: Proton refused the username or
   password in …`, then the OpenVPN / IKEv2 credentials from
   account.protonvpn.com, not your Proton login. Check that the page's
   labels match the text (Account → OpenVPN / IKEv2 username).
2. [ ] `vpn connect xx`: `Countries you can connect to:` lists the
   countries of your OpenVPN profiles (`be, dk, se` here), and nothing
   connects.
3. [ ] `vpn --accessible connect xx`: the same, as plain text, with no
   colour and no symbols. Try it in a screen reader if you want to.
4. [ ] `vpn-connector countries` lists every country, `BE` included.

## 17. Accessible output by ear (#403)

PRD-ACCESSIBLE-OUTPUT success criterion 8. Listen with Orca, or pipe a
command to `espeak`: `vpn --accessible state 2>&1 | espeak`. Steps 4
and 5 drop the connection and turn the kill switch off: if you use it, run
`vpn kill-switch on` once you are connected again.

**Passed 2026-12-27**, all seven steps, with `espeak` (Orca is not installed
on this machine). The bracketed words were fine to listen to, so they stay.

1. [x] Install the current version (`vpn` is the installed copy), and check
   that it has the new flag:

   ```bash
   git checkout master && git pull && ./install.sh
   vpn help | grep -- --no-accessible
   ```

2. [x] `vpn --accessible state`: every line makes sense on its own, without
   counting columns; sizes and ages are words ("2.2 kilobytes, changed 6
   days ago"); no bracket or punctuation gets in the way.
3. [x] `vpn --accessible speedtest --report`: each profile's line says what
   each number is. (No measurements yet: it says so. Step 5 makes some.)
4. [x] A connect to a slow or unreachable profile, with progress lines. A
   copy of the settings, so yours stay as they are:

   ```bash
   vpn disconnect
   t=$(mktemp -d) && command cp -aL ~/.config/vpn/. "$t/"
   printf '\nCONNECT_TIMEOUT=20\n' >> "$t/config"
   p=$(ls "$t"/locations/*.ovpn | head -1)
   sed -i -E 's/^remote .*/remote 192.0.2.1 1194/' "$p"
   VPN_CONFIG_DIR="$t" vpn --accessible custom "$p"   # espeak: add 2>&1 | espeak
   rm -rf "$t"
   ```

   It takes over a minute (3 attempts). "Still connecting to ..., 10 of 20
   seconds, attempt 1 of 3" is read about 10 seconds after the line before
   it, and the count starts again for attempts 2 and 3. After the last
   failure, no line comes once the prompt is back.
5. [x] Connect to an OpenVPN profile first, then test another profile and
   press Ctrl-C in the middle. (From a WireGuard connection: §12, #418.)
   With espeak, keep it alive through the Ctrl-C:

   ```bash
   vpn disconnect
   vpn connect <country>
   vpn --accessible speedtest <profile>
   vpn --accessible speedtest <profile> 2>&1 | (trap '' INT; exec espeak)
   ```

   "Still testing ..." is read during the test. After Ctrl-C,
   "Reconnecting to ..." and "Back on ..." are read ("Still reconnecting to
   ..." too, if it takes 10 seconds), and then nothing more.
6. [x] The bracketed words (`[PROGRESS]`, `[INFO]`) are fine to listen to.
   If they get in the way, say so: they were kept on purpose (PRD Q7).
7. [x] `vpn --accessible state --no-accessible`: the normal table.

## 18. The pacman package (#167)

PRD-AUR-PACKAGE success criterion 9: moving from `install.sh` to the package.
Do this after the checks in a virtual machine (criteria 7 and 8; PDR §8 says
how). Steps 2 to 4 need the VPN and the kill switch off.

1. [x] Note what is on now: `vpn setup --status` and `vpn status`.
2. [x] `vpn disconnect`, then build and install the package:

   ```bash
   git switch master && git pull
   mkdir -p /tmp/vpn-package && ./scripts/test-package.sh /tmp/vpn-package
   sudo pacman -U /tmp/vpn-package/protonvpn-manager-0.0.0-1-any.pkg.tar
   ```

   It names the old copy in `/usr/local` and the command that removes it.
3. [x] `/usr/bin/vpn doctor` warns about the old copies, and about a sudo rule
   that still names `/usr/local`, if you have one.
4. [x] `/usr/bin/vpn setup --remove-old`, then `hash -r`. `command -v vpn` is
   `/usr/bin/vpn`, and `vpn setup --status` shows what was on in step 1. Your
   own scripts that call `/usr/local/bin/vpn-...` need the `vpn` command
   instead (README, "Moving from install.sh to the package").
5. [x] `vpn connect <country>` with OpenVPN. Then `vpn disconnect` and
   `vpn custom <WireGuard profile>`. Both times the external IP and DNS are the VPN's, `vpn doctor` finds no problem.
6. [x] With the VPN up, suspend and resume: the connection comes back (§11).
7. [x] With the VPN and the kill switch on, `sudo pacman -R protonvpn-manager`
   refuses and names what to run; the VPN stays up. After `vpn disconnect` it
   works, and the internet and DNS are your network's own.
8. [ ] `./install.sh` puts the checkout's version back, if you want that. The
   reconnect and sleep hooks are gone then: install the ones step 1 showed as
   on again by hand.

> **2026-12-28 and 2026-12-29** (Artix, elogind, phone hotspot): steps 1 to 7
> passed; step 8 was not run.
>
> - Steps 1 to 4: all 25 old files handled, the setup as before. Two of the
>   user's own scripts called the removed `/usr/local/bin/vpn-kill-switch`;
>   they use `vpn kill-switch is-enabled` now (#441).
> - Step 5: OpenVPN se-45, then WireGuard SE-174. `vpn status` could show the
>   previous connection's external IP: fixed (#444).
> - Step 6: after a 12-hour suspend with the kill switch on, WireGuard was
>   back about 10 s after the resume, with no command typed. A timed 90 s
>   suspend the same morning proved nothing: the hotspot was gone for
>   18 minutes, and the VPN was then connected by hand.
> - Step 7: refused with the VPN and the kill switch on, and the VPN stayed
>   up. It worked after `vpn disconnect`: the network's own internet and DNS,
>   nothing left in `/etc`, the files in `~/.config/vpn` unchanged. Installed
>   again, `vpn setup --status` was as before.

## Running the test suite on this machine

`cd tests && ./run_tests.sh` is safe while you work, also next to a running VPN:
every suite runs with a temporary HOME and a `sudo` that refuses, `cleanup` and
`kill` are skipped while a session runs, and `tests/unit/test_suite_safety.sh`
checks all of this with a fake OpenVPN (#250). Two parts can still use the real
VPN:

- `tests/test_exit_codes.sh` connects with your real profiles and credentials.
  It is skipped unless you ask for it:
  `vpn disconnect && VPN_LIVE_TESTS=1 ./tests/test_exit_codes.sh`
- The process safety tests run the real `vpn cleanup`. They are skipped while
  a VPN is running.

`tests/integration/test_server_route_lab.sh` (#294) starts a real OpenVPN
client and server, but only inside a throwaway user and network namespace
(`unshare -rmn`): no root, no host network. It is skipped where user
namespaces or `openvpn` are missing.

`tests/cleanup_tests.sh`, `health_command_functionality_tests.sh`,
`command_completion_tests.sh` and `emergency_reset_vs_cleanup_tests.sh` run the
real `vpn cleanup`, `kill` and `emergency-reset` too. They are part of the unit
suite, use a temporary HOME with sudo blocked, and are skipped while a VPN is
running (#271).

In tests the PID file (`VPN_PID_FILE`, normally `/var/run/openvpn.pid`) and the
session directory (`VPN_SESSION_DIR`) are inside the temporary directory, and
`curl` is blocked, so nothing looks up your external IP (#273). One limit
remains: a user-owned OpenVPN started in the middle of a test run can be ended
by a test. The root-owned one this tool starts cannot (sudo is blocked). How
the suite is organised: `tests/README_TESTING.md`.

## If something fails

Collect these and paste them into a new Claude session:

```bash
vpn doctor
vpn logs 100
tail -50 ~/.local/state/vpn/vpn_connect.log
tail -50 /run/protonvpn-manager-session/openvpn.log
grep vpn-dns-update /run/protonvpn-manager-session/openvpn.log   # the DNS helper (also syslog)
sudo cat /run/protonvpn-manager/dns-repair.log
sudo cat /run/protonvpn-manager/server-route.log
cat /etc/resolv.conf
resolvconf -l
vpn kill-switch dns-guard status
sudo iptables -S OUTPUT; sudo ip6tables -S OUTPUT
sudo iptables -S VPN_KILL_SWITCH 2>/dev/null
ls -l /etc/NetworkManager/conf.d/ /etc/NetworkManager/dispatcher.d/
```

Also say which step failed, and what you saw versus what was expected.

## Escape hatches

These go in `~/.config/vpn/config`, one per line.

| Setting | Effect |
|---|---|
| `DNS_MODE=none` | Don't touch DNS (and no warning) |
| `KILL_SWITCH_ALLOW_LAN_DNS=true` | Let DNS reach the router while the kill switch is on and the tunnel is down (leaks DNS). While connected the DNS guard still blocks it; see `BLOCK_DNS_LEAKS` |
| `BLOCK_DNS_LEAKS=false` | No DNS guard while connected: router and LAN-only names resolve again (leaks DNS) |
| `SERVER_SELECTION=random` | `vpn connect` picks a random server, as before |
| `FAILOVER_SERVERS=1` | No failover: retry the same server |
| `CONNECT_TIMEOUT=35` | Seconds to wait per server (5-300) |
| `ALLOW_PROFILE_SCRIPTS=true` | Allow `up`/`down`/… in profiles you trust |
| `BLOCK_IPV6=false` | Don't block IPv6 outside the tunnel while connected (leaks IPv6) |
| `TAILSCALE_DNS=keep` | Keep Tailscale's DNS while connected (leaks DNS; with the kill switch, no names resolve) |

To leave NetworkManager's DNS handling as it was: `./install.sh --no-nm-dns`
(or `./install.sh --uninstall-nm-dns` to undo only that part). Neither removes
the `41-vpn-server-route` hook; to remove it:
`sudo rm /etc/NetworkManager/dispatcher.d/41-vpn-server-route`.

To go back to the version from before these changes:

```bash
git checkout 2465731 && ./install.sh   # master as of 2026-11-05
```
