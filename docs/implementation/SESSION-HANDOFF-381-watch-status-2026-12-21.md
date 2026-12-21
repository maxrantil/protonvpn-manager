# Session Handoff: #381, the dead-peer watcher's state in vpn status, doctor and config

**Date**: 2026-12-21 (previous: SESSION-HANDOFF-379-tunnel-watch-2026-12-21.md)
**Issue**: #381 feat(status): show the dead-peer watcher's state in vpn status, doctor and config
**PR**: #382 (PR 3 of 4 for #373, PDR D6 and D7)
**Branch**: `feat/issue-381-watch-status`

## ✅ Completed Work

- **The watcher writes its state.** `vpn-tunnel-watch` writes `/run/protonvpn-manager-watch/state` (644) after every pass and on every state change.
  - It writes before the bar redraws, and uses builtins only, so a healthy pass still starts no process.
  - Keys: `version`, `state`, `since`, `attempt`, `next`, `session` and `updated` (uptime).
  - On exit it writes `stopped`; with `DEAD_PEER_RECOVERY=false` it writes `off`.
  - Every change sends `dwmblocks` the `RTMIN+4` signal. Entering `fallback` also sends a desktop notification as the user, with a clean environment, but only when `/run/user/<uid>/bus` exists. It doesn't on this machine.
- **The reader** is `watch_state_current` in `vpn-utils`.
  - It requires a regular, root-owned file of at most 1 KiB with every key, each once and valid, and no leading zeros.
  - The state counts only if it was refreshed within 45 s of `/proc/uptime` (not more than 5 s ahead), is not `stopped` or `off`, and belongs to the current session.
  - A file caught mid-write is read again once, after 0.1 s.
  - `VPN_WATCH_STATE_FILE` overrides the path for readers; root never reads the file.
- **`vpn status`**, plain and accessible, shows:
  - watching;
  - `CONNECTED, NOT PASSING TRAFFIC (since HH:MM)`;
  - `RECONNECTING (attempt N; the kill switch blocks traffic until the VPN is back)`;
  - `NOT CONNECTED, traffic NOT protected: it bypasses the VPN through <uplink> (reconnecting, attempt N, next try at HH:MM)`, also with no OpenVPN running;
  - off, from the setting;
  - "not running", with its consequence.
- **`vpn doctor`** warns under VPN process health when an OpenVPN session has no watcher, unless recovery is off.
- **`vpn config dead-peer-recovery on|off|status`** (alias `dpr`). `vpn config` is now routed from `vpn`; before, it only worked as `vpn-manager config`.
- **Docs:**
  - the README section, cross-linked from auto-reconnect, with a settings list and the sudoers line;
  - the architecture overview: the watcher, its flow and its runtime files;
  - `vpn config` in the troubleshooting and machine-validation docs;
  - the CHANGELOG and `vpn help`.
- **Test isolation from the installed watcher**, which the full suite caught: the connector's watcher path is now overridable (`VPN_TUNNEL_WATCH`).
  - These point it, the PID file and the state file into sandboxes: the test framework, `test_dns_persistence`, `test_process_detection`, `test_wireguard_connect` and `test_vpn_doctor`.
  - The fake sudo had only recorded the calls; the user's real watcher was untouched.
- **Live:** the watcher from #380 (PID 24241) started with the user's 09:26 `vpn connect`. It logged `watching tun0` and `passing traffic` and stayed quiet.

## 🎯 Current Project State

**Tests**: ✅ The full suite passes 146/146, and its log never mentions the watcher.

- `test_tunnel_watch` 177:
  - the writer, the notification and the bar;
  - the reader's rejections and edges;
  - the status lines, plain and accessible, with exact times;
  - the real `show_status` and `show_status_accessible` with the real reader and `NO_COLOR`;
  - doctor and config.
- `test_vpn_doctor` 39, including both the warning and the quiet-with-a-watcher cases.
- `test_dns_persistence` 41.
- ShellCheck 0.12 (`-S warning`, without `-x`) and shfmt are clean.

**Pre-existing, not fixed here:** `test_process_detection` fails 2 status cases while a real VPN runs. It reads the real `/var/run/openvpn.pid`, as its own comment says, and it fails the same way on master. CI has no VPN.
**Branch**: ✅ pushed.
**CI/CD**: 🔄 see PR #382.
**Installed**: master with #380. This branch is not installed.

### Agent Validation Status

- **code-quality-analyzer: 4.0.** Applied:
  - the state is written before the bar redraws;
  - `:-` defaults, and the reader requires every key;
  - a stale `off` counts as ended;
  - `vpn status` guards against an older `vpn-utils`;
  - a comment on the retry cost.
- **security-validator: 4.0.** No way for the user to influence root. Applied:
  - `notify-send` runs under `env -i` with the user's HOME;
  - no leading zeros in numbers.

  Accepted: the in-place write, which fails closed with one retry, and the 644 state file, which holds nothing `vpn status` doesn't show.
- **ux-accessibility-i18n-agent: 3.5.** Applied: wording that says what each state means, consistent terms, and `next try at` in both modes.
  - Not taken: "unencrypted". It would be inaccurate, since HTTPS stays encrypted; "bypasses the VPN" is used instead.
- **documentation-knowledge-manager: 4.0.** Applied:
  - the architecture overview;
  - cross-links from auto-reconnect and the features list;
  - a settings list;
  - the upgrade command in a code block;
  - `vpn config` in the other docs;
  - the CHANGELOG split.
- **test-automation-qa: 3.5.** Applied:
  - isolation of three more suites;
  - status end to end with the real reader and `NO_COLOR`;
  - the retry case and the reader's edges;
  - exact times and the accessible sentences;
  - doctor quiet with a watcher;
  - the config alias and errors.

## 🚀 Next Session Priorities

1. When CI on #382 is green: mark it ready and merge it (Doctor Hubert), then run `./install.sh`. `vpn status` then shows `Dead-peer recovery: watching`, after the next `vpn reconnect` or connect, because the running watcher is #380's code and writes no state.
2. PR 4 (PDR §6, §7 step 4): the live gate `tests/live/dead-peer-gate.sh` and its record in `docs/MACHINE-VALIDATION.md`. It needs:
   - a separate root watchdog;
   - one iptables rule, tagged per run, that drops only the server's IP and port;
   - restoring the user's kill switch and settings afterwards;
   - registration in `by_hand`.

   Open its issue first. Memory: never test live without automatic teardown.
3. Optional follow-up: make `test_process_detection` independent of a live VPN.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue from #381 (dead-peer watcher state in status, doctor and config; PR #382).
**Immediate priority**: PR 4 of 4 for #373: open its issue, then write the live gate `tests/live/dead-peer-gate.sh` (PDR §6), with a separate root watchdog and a tagged iptables drop of the server only. Run it with Doctor Hubert and record the run in docs/MACHINE-VALIDATION.md. About 1 day.
**Context**: the watcher detects a dead tunnel, reconnects, falls back to the uplink with the kill switch off, and reports its state in vpn status and vpn doctor.
**Reference docs**: docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md (§6, §7), docs/implementation/SESSION-HANDOFF-381-watch-status-2026-12-21.md, tests/live/wireguard-gate.sh (the pattern).
**Ready state**: master with #382 merged, if Doctor Hubert merged it. Check that the installed copy matches master and that `vpn status` shows "Dead-peer recovery: watching".
**Expected scope**: the PR 4 issue, the live gate with its safety tests, a supervised live run, the record, and a PR.

## 📚 Key Reference Documents

- docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md
- docs/implementation/SESSION-HANDOFF-379-tunnel-watch-2026-12-21.md
- Issues #373, #381; PR #382
