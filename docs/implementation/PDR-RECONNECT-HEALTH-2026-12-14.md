# PDR: Let auto-reconnect tell a wedged tunnel from a recovering one

**Document Version**: 0.2 (revised after core review; implemented)
**Date**: 2026-12-14
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-14 (Doctor Hubert delegated the decisions to Claude after the core review)
**PRD**: `docs/implementation/PRD-RECONNECT-HEALTH-2026-12-14.md` (approved 2026-12-14, v0.2)
**Related Issue**: #308

---

## 1. Summary

| Part | File | What |
| --- | --- | --- |
| `tunnel_gateway_probe <tunnel>` | `src/vpn-utils` | One ping to the VPN gateway through the tunnel. Returns 0 (passes), 1 (fails) or 2 (inconclusive: no usable gateway) |
| `restore_grace_active <record> <grace>` | `src/vpn-utils` | True if the restore record is a valid epoch less than `<grace>` s old |
| Restore record | `etc/NetworkManager/dispatcher.d/41-vpn-server-route` | After rc 10 only: `rate_write` of the epoch to `/run/protonvpn-manager/server-route.restored` |
| `reconnect_decision` | `etc/NetworkManager/dispatcher.d/50-vpn-reconnect` | Prints `healthy`, `grace` or `reconnect`. `main` acts on it after `acquire_lock` and a short wait for `41`'s lock |
| Config | `50-vpn-reconnect` `load_config` | `AUTO_RECONNECT_GRACE`, 0-600, default 90 |

`vpn_is_healthy`, `40-vpn-dns-repair` and the connector don't change.

## 2. Findings that shape the design (live, 2026-12-14)

- **Proton uses `topology subnet`**: `tun0` is `inet 10.96.0.41/16` with no `peer`. The PRD's peer target (FR4) would never exist, so the probe would always be inconclusive.
- **The gateway answers ICMP**: the gateway is in the tunnel's own redirect route, `ip -4 -o route show 0.0.0.0/1 dev tun0` (`0.0.0.0/1 via 10.96.0.1`), and `ping -c1 -W2 -I tun0 10.96.0.1` answers in 125 ms.
- So the probe targets that gateway (deviation **D1**). This also settles the PRD's R1: no TCP fallback is needed.

## 3. Design

### 3.1 `vpn-utils`

```bash
# 0 the tunnel passes traffic, 1 it doesn't, 2 inconclusive (no usable gateway)
tunnel_gateway_probe() {
    local tunnel=$1 gw
    # the "via" of "0.0.0.0/1 via <gw>" (ip leaves "dev <tunnel>" out)
    gw=... ; is_unicast_ipv4 "$gw" || return 2
    timeout 3 ping -n -c1 -W2 -I "$tunnel" "$(ipv4_canonical "$gw")" > /dev/null 2>&1 9>&- 8>&- 200>&-
}

# True if <record> holds a valid epoch (rate_times rules) under <grace> s old
restore_grace_active() { ... }
```

- The tunnel name is validated with the interface pattern (`^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,14}$`).
- `ping`'s output is never logged.
- `restore_grace_active` reads at most one line, refuses a symlinked or non-regular file, and is false for grace 0.

### 3.2 `41-vpn-server-route`

In `run_hook`, on rc 10 (a restore, none failed), it runs
`rate_write "$RESTORED_FILE" "$(date +%s)"`, with
`RESTORED_FILE=$RUN_DIR/server-route.restored` among the fixed paths. On rc 2 or 0 it writes nothing. The skew guard adds `rate_write`.

### 3.3 `50-vpn-reconnect`

**`reconnect_decision`** prints one word:

1. If `vpn_is_healthy` holds and `tunnel_gateway_probe` returns 0 or 2 → `healthy` (an inconclusive probe never reconnects).
2. Else, if `restore_grace_active "$RESTORED_FILE" "$GRACE"` holds and `openvpn_is_ours` holds → `grace`.
3. Else → `reconnect`.

**`main`**, after step 4.5 (the kill switch refresh):

1. `acquire_lock`, as today. It now runs before the health check (FR3).
2. **Wait for `41`**: if `server-route.lock` is a regular file and not a symlink, open it read-only and `flock -w 1` it. If `41` is mid-restore, `50` waits at most 1 s, then goes on.
3. **Decide**: `healthy` exits quietly (as today); `grace` logs `INFO Recovering after a server route restore; not reconnecting (grace ${GRACE}s)` and exits; `reconnect` logs `INFO Tunnel not passing traffic; reconnecting` when the tunnel was up but the probe failed, then continues with the cooldown, profile validation and reconnect, unchanged.

**Version skew**: when the installed `vpn-utils` lacks `tunnel_gateway_probe` or `restore_grace_active`, `reconnect_decision` falls back to today's rule (`vpn_is_healthy` only). The hook keeps working with an older install.

**Config** (`load_config`): `AUTO_RECONNECT_GRACE` joins the `grep -E` whitelist and the `case`. The value must match `^[0-9]{1,3}$` and be ≤ 600, otherwise it falls back to 90.

### 3.4 Ordering and events

- `41` runs before `50` on each event, and NetworkManager runs dispatcher scripts in sequence. A restore from `41`'s `dhcp4-change` is seen by `50` on the next `up` or `connectivity-change`; the grace is absolute from that restore.
- Detection is event-driven, with no timer (PRD R2).

## 4. Security

| Concern | Handling |
| --- | --- |
| Probe traffic | Through `-I tun0` to the VPN's own gateway only, so never outside the tunnel; subject to the kill switch |
| Inputs to `ping` | The gateway passes `is_unicast_ipv4` and is canonicalised; the tunnel name is validated |
| The record file | Written by root through `rate_write` (atomic, mode 600) in the private run dir; read only when regular and not a symlink; validated like `rate_times` |
| The wait on `41`'s lock | Read-only open, regular files only (no FIFO hang), at most 1 s |
| Config | Whitelisted key, numeric range checked (root arithmetic) |

## 5. Testing

- **Unit, `vpn-utils`** (`test_server_route_restore.sh` style, fake `ip` and `ping`):
  - the probe passes, fails, or is inconclusive (no route, a hostile gateway);
  - an invalid tunnel name;
  - `9>&-` is honoured;
  - `restore_grace_active`: inside and outside the window, grace 0, a missing, corrupt, future or symlinked record.
- **Unit, `41`**: rc 10 writes the record, mode 600; rc 2 and rc 0 don't (`test_server_route_hook.sh`).
- **Unit, `50`** (`test_auto_reconnect.sh`, extracted `reconnect_decision` with stubs):
  - healthy plus probe ok, and healthy plus inconclusive → `healthy`;
  - healthy plus probe failing with no grace → `reconnect`, and with grace → `grace`;
  - unhealthy with and without grace;
  - grace but not ours → `reconnect`;
  - an old `vpn-utils` → today's rule;
  - the config range checks;
  - static: the decision runs after `acquire_lock`.
- **Integration** (`test_server_route_hook_chain.sh`): `41` restores (the record is written), then `50`'s `reconnect_decision` on the same sandbox gives `grace`; after the window, `reconnect`.
- **Live** (MACHINE-VALIDATION §9, opt-in auto-reconnect): a resume where the log shows `grace` and no second connect.

## 6. Deviations from the PRD, and changes after the core review

- **D1**: FR4's probe target is the VPN gateway from the tunnel's `0.0.0.0/1` route, not the `peer` field. Proton's `topology subnet` has no peer (§2). It's the same "tunnel's own far end", and it answers ICMP.
- **D2, security BLOCKER**: one grace per incident. A flapping link must not keep extending the grace.
  - The record is `"<epoch> <OpenVPN PID>"`, and grace applies only to the same PID.
  - `41` (`restore_record_update`) re-arms it only for a new OpenVPN process, or once the record is 600 s old.
  - It must be root-owned and not group- or other-writable (`restore_record_read`, `path_private` 022).
- **D3, security and architecture**: the probe sends **two** pings (`-c2 -i0.5 -W2`, `timeout 4`), so one lost reply doesn't look like a dead tunnel. `--` comes before the address.
- **D4, architecture**: the healthy fast path (`reconnect_decision`) runs **before** `acquire_lock`, so a probe never holds `50`'s lock while `41` might need to restore. Only when the decision isn't `healthy` does `reconnect_after_check` take the lock, wait for `41`, and check the grace.
- **D5, architecture BLOCKER**: if `41` still holds its lock after 1 s, `50` logs that and does **not** reconnect. The wait's file descriptor exists only in a subshell.
- **D6, architecture**: `reconnect_decision` prints `healthy`, `wedged` or `down`, and never logs. A `down` tunnel isn't probed.
- **D7, architecture**: `50` now acts on `connectivity-change` with an empty interface. Its old interface filter dropped every such event, although the action was already whitelisted.
- **Config**: `AUTO_RECONNECT_GRACE` must be written plainly (`^(0|[1-9][0-9]{0,2})$`, at most 600). A leading zero is rejected, because bash would read it as octal (security).
- **Tests, test-automation review**:
  - The flow order is checked by running the real functions with stubs that write to a trace, not by grep.
  - The grace window is tested at its exact boundaries through an explicit `now`.
  - A real held lock bounds the wait to about 1 s, and a planted FIFO is skipped.

## 7. Documentation

- README "Sleep / network hooks": the `50` paragraph (grace, probe).
- MACHINE-VALIDATION §9: the grace check.
- CHANGELOG.

## 8. Agent Review (2026-12-14, v0.1)

| Agent | Score | Blockers, resolved in v0.2 |
| --- | --- | --- |
| architecture-designer | 3.5 | `50` proceeding after a 1 s timeout would tear down `41`'s rescue → D5 |
| security-validator | 3.5 | leading-zero octal → plain values and `10#`; the grace could be re-armed forever → D2 |
| test-automation-qa | 3.5 | order proved only by grep → a trace of the real flow; no grace clock → an explicit `now` |

Code-quality, performance and documentation reviews: at the PR.

## 9. Approval

- [x] PDR approved after the core review (Doctor Hubert delegated the decisions, 2026-12-14)
