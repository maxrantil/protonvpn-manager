# Session Handoff: #379, root watcher that detects a dead OpenVPN peer and recovers

**Date**: 2026-12-21 (previous: SESSION-HANDOFF-376-vpn-recovery-library-2026-12-20.md)
**Issue**: #379 feat(reconnect): root watcher that detects a dead OpenVPN peer and recovers
**PR**: #380 (PR 2 of 4 for #373, PDR D1 to D5)
**Branch**: `feat/issue-379-tunnel-watch`

## ✅ Completed Work

- **`src/vpn-tunnel-watch`**, a root watcher installed to `/usr/local/lib/protonvpn-manager/`.
  - **`start`** checks it runs as root, then starts `run` detached with `env -i` and `setsid -f`. The watcher and its directory must be root-owned.
  - **`run`** closes inherited descriptors (not 255) and sources `vpn-utils` and `vpn-recovery` after `root_owned_safe`. It sets every path itself. It takes `flock -n` on `/run/protonvpn-manager/tunnel-watch.lock`, writes `/run/protonvpn-manager-watch/pid` (644) and loops every 15 s on `/proc/uptime`, waiting with `read -t` on a FIFO opened per wait.
  - **Logging:** once the user is known, every refusal is logged to `reconnect.log`.
  - **`stop`** checks the PID belongs to the watcher (root owner, argv `WATCH_BIN run`). It sends TERM to the process group, waits up to 10 s, and sends KILL only if the group is still alive.
- **Detection (D3)** is the step function `watch_step`.
  - Packets received: healthy, with no process started.
  - Probes: once per pass while sending and receiving nothing; once a minute when fully idle.
  - Dead: 90 s since the first failure, with at least 3 failures and nothing received.
  - Also counted as failures: an interface gone while OpenVPN runs, and a gateway route lost after adoption (probe returns 2 while `W_GW` is known).
  - A counter going down, or a new interface index, starts a new baseline.
  - A gap over 45 s in `/proc/uptime` (suspend) starts detection over. The clock restarts after each reconnect attempt, which takes minutes.
- **Recovery (D4)** is `recover_attempt`.
  - Gates: `DEAD_PEER_RECOVERY`, speedtest, 41's lock and grace, and the backoff.
  - The kill switch is read every attempt. On means refresh, then `reconnecting`. Off means `fallback` (X1).
  - The reconnect runs `attempt_reconnect` under `reconnect.lock`; a busy lock (75) is not counted as an attempt.
  - The backoff is 1, 2, 5, then 5 minutes, and resets after 10 minutes connected.
  - The DNS check runs only after a failed fallback attempt.
- **Sessions (D2).**
  - A new session (from the watcher's own reconnect, 50's or the user's) is adopted.
  - The watcher exits only after 30 s with no session and the reconnect lock free. 50's cleanup-then-connect gap no longer ends it.
  - It ignores WireGuard and pending sessions.
- **`vpn-recovery`** gains `recovery_setting_enabled`: `DEAD_PEER_RECOVERY=false`, with optional quotes, means off. The config is read as the user, only as a regular file, with `timeout 2`.
- **`vpn-connector`** gains `start_tunnel_watch`: `sudo -n <watcher> start` after an OpenVPN connect, never for WireGuard. If sudo refuses, it warns.
- **`src/vpn`** gains `stop_tunnel_watch`.
  - It runs first in connect, disconnect, reconnect, best, fast, secure, custom, kill, cleanup and emergency-reset.
  - It tries `sudo -n`, then asks for a password only on a terminal; otherwise it warns.
  - The file and its directory must be root's.
  - Its paths can be overridden (`VPN_TUNNEL_WATCH`, `VPN_TUNNEL_WATCH_PID`) for tests. sudo matches by path, so this grants nothing.
- **Install:** `install.sh` installs the watcher root-owned next to the DNS helper. `uninstall.sh` stops it, then removes it. shfmt covers it in CI and in pre-commit.

## 🎯 Current Project State

**Tests**: ✅

- `test_tunnel_watch` 115/115 (new; registered in `unit_tests.sh`):
  - the step function;
  - the recovery gates;
  - the session reader;
  - the reconnect lock: free, busy, and a holder that died;
  - `run` end to end in a sandbox: one instance, the PID file, TERM, exit, the setting off, no kill switch;
  - `stop`: the group, KILL escalation, reused, non-root and stale PIDs;
  - the real `vpn` commands against fake sudo, vpn-manager and vpn-connector;
  - the connector start;
  - the setting reader;
  - install.
- Other suites:
  - test_auto_reconnect 133
  - test_install_nm_dns 140
  - test_suite_safety 98
  - test_errexit_safety 23
  - test_hardening 106
- The full suite passed 146/146 before the review fixes. Rerun: see the PR.
- ShellCheck 0.12 (`-S warning`, without `-x`) and shfmt are clean.

**Branch**: ✅ pushed.
**CI/CD**: 🔄 see PR #380.
**Installed**: master (#378). This branch is not installed. The watcher has not run live yet; that is PR 4.

### Agent Validation Status

- **security-validator: 4.0.** Applied:
  - the watcher's directory is checked in `start`, `run` and `vpn`'s stop;
  - KILL only for a live group;
  - `sudo -n` first in `vpn`'s stop.

  Accepted and documented in the watcher's header:
  - a failing `is-enabled` reads as off. Only the state label is wrong, because the reconnect keeps any kill switch rules (`VPN_KEEP_KILL_SWITCH=1`);
  - a user can trigger root reconnects by killing the tunnel (PDR §4).
- **code-quality-analyzer: 4.0.** Applied:
  - rc 2 after a lost route counts as a failure;
  - a vanished interface counts as a failure;
  - the DNS check only after a failure;
  - an empty PID means no session;
  - no inherited sleep descriptor;
  - refusals are logged;
  - `/proc/uptime` read failures keep the last value;
  - `wait` renamed `delay`;
  - evergreen comments.
- **architecture-designer: 3.0.** Applied:
  - P1, the exit during 50's reconnect gap (30 s grace plus a lock check, with tests);
  - P3, `sudo -n` with a prompt only on a terminal.

  Documented: P2, a direct `vpn-manager stop` during recovery is reconnected.

  Deviations from the PDR:
  - the stop is also in best, fast, secure and custom;
  - the stop is skipped with no PID file;
  - the state file and `state=stopped` come in PR 3.
- **test-automation-qa: 3.0.** Applied:
  - `run` end to end;
  - two instances;
  - a lock holder that dies;
  - the KILL escalation;
  - the kill switch from on to off;
  - behavioural `vpn` command tests in place of `grep` checks;
  - polling in place of sleeps;
  - an EXIT trap that ends every background process;
  - stronger install checks.

## 🚀 Next Session Priorities

1. When CI on #380 is green: mark it ready and merge it (Doctor Hubert). Then run `./install.sh`; the watcher starts at the next `vpn connect`.
2. After installing, run a short live check: `vpn connect`, then confirm `/run/protonvpn-manager-watch/pid` exists and `reconnect.log` says `Dead-peer watch: watching tun0`.
3. PR 3 (PDR D6 and D7): the state file, `vpn status` lines, the `vpn doctor` warning, `vpn config dead-peer-recovery`, the notification, and the README with the sudoers note and the 50 upgrade note.
4. PR 4: the live gate (`tests/live/dead-peer-gate.sh`) and its record.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue from #379 (dead-peer watcher; PR #380).
**Immediate priority**: PR 3 of 4 for #373: open its issue, then add the watcher's state file, the `vpn status` and `vpn doctor` lines, `vpn config dead-peer-recovery` and the fallback notification (PDR D6, D7), test-first. About 1 day.
**Context**: the watcher runs as root from each OpenVPN connect and recovers a dead tunnel; today it reports only to reconnect.log.
**Reference docs**: docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md (D6, D7, §7), docs/implementation/SESSION-HANDOFF-379-tunnel-watch-2026-12-21.md.
**Ready state**: master with #380 merged, if Doctor Hubert merged it. Check that the installed copy matches master and that a watcher runs after `vpn connect`.
**Expected scope**: the PR 3 issue, the state file writer and reader with tests, the status, doctor and config changes, the README, and a draft PR.

## 📚 Key Reference Documents

- docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md
- docs/implementation/SESSION-HANDOFF-376-vpn-recovery-library-2026-12-20.md
- Issues #373, #379; PR #380
