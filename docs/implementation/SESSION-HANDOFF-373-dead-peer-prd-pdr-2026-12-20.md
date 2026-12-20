# Session Handoff: #373, PRD and PDR for dead-peer recovery

**Date**: 2026-12-20 (previous: SESSION-HANDOFF-374-openvpn-failure-reason-2026-12-20.md)
**Issue**: #373 fix(connector): a dead OpenVPN peer leaves the tunnel routes and blackholes traffic
**PR**: the docs PR from `docs/issue-373-dead-peer-prd` (the PRD and the PDR)
**Branch**: `docs/issue-373-dead-peer-prd`
**Next issue**: #376 (PR 1 of 4: the `vpn-recovery` library)

## ✅ Completed Work

- **PR #375 merged** (squash, `67d587e`) after all 11 checks passed. #374 is closed.
- **PRD** `docs/implementation/PRD-DEAD-PEER-RECOVERY-2026-12-20.md`, v0.2, approved by Doctor Hubert on 2026-12-20. His answers:
  - recovery is on by default, separate from `AUTO_RECONNECT`;
  - the 120 s deadline was replaced by X1 in the PDR;
  - the retry backoff is 1, 2, 5, then every 5 minutes;
  - a fallback does not survive a suspend;
  - WireGuard is out of scope.
- **PDR** `docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md`, v0.2, approved by Doctor Hubert on 2026-12-20, with deviation **X1**: with the kill switch off, the fallback happens at the first reconnect's `cleanup`, about 95 to 110 s after the peer dies.
- **Design in one paragraph**:
  - `vpn-connector` starts a root watcher (`vpn-tunnel-watch`) with `sudo -n` after a successful OpenVPN connect.
  - Every 15 s the watcher reads tun0's `rx_packets` and `tx_packets`, probing only when packets are going out and nothing is coming back. The tunnel is dead after 90 s, at least 3 failed probes, and no received packets.
  - On a dead tunnel it reconnects through the code moved out of 50 (`vpn-recovery`). With the kill switch off, that `cleanup` is the fallback.
  - Only the user's commands in `src/vpn` stop the watcher.
  - `vpn status` reads `/run/protonvpn-manager-watch/state`.
- **Issue #376** is open for PR 1.

### Findings worth keeping

- **At a ping-restart, OpenVPN's `--down` helper removes the VPN DNS** (`--up-restart`). Seen at 19:32 on 2026-12-20, when the tunnel recovered by itself in 10 s.
- **The DCO tun0 has working `rx_packets` counters.** Whether keepalives count in them is still to be measured (PR 2).
- **`/proc/uptime` includes time spent suspended**, which is CLOCK_BOOTTIME.
- **Profiles are already safe for root use.** `validate_profile_content` rejects `plugin`, `up` and similar directives, and the root session copy is written from the text that was validated.
- **The 11:00 incident on 2026-12-20 may also have lost the server route.** The kernel log shows `Dead loop on tun0`, but `dmesg -T` is skewed, so this is not confirmed.

## 🎯 Current Project State

**Tests**: no code changed (docs only). Pre-commit and rumdl pass on all three documents.
**Branch**: ✅ clean, rebased onto master `67d587e`, pushed.
**CI/CD**: 🔄 check the docs PR.
**Installed**:

- ⚠️ The installed copy is behind master: #374's `vpn-connector` change is not installed. Doctor Hubert runs `./install.sh`.
- ⚠️ The hand-installed `50-vpn-reconnect` predates the WireGuard session handling (`load_session`).

### Agent Validation Status

- **PRD**: general-purpose-agent scored 3.5. Applied:
  - the restart and DNS facts;
  - detection that can be tested;
  - the fallback scope;
  - the lifecycle;
  - the timing arithmetic.
- **PDR v0.1 core review**: architecture 3.5, security 3, performance 3, tests 2.5, code quality 3, documentation 3.8. Every finding is folded into v0.2; see PDR section 10. The main ones:
  - no watcher self-stop through internal cleanups;
  - the TERM-handler order on `vpn disconnect`;
  - no inherited lock descriptors;
  - `env -i`;
  - the corrected `/proc/uptime` wording;
  - no spawns on the healthy path;
  - test seams through `watch_step`;
  - the live gate on the `wireguard-gate` pattern.
- **Accepted risk** (PDR §4): any process of the user can trigger a root reconnect by killing the tunnel. It can use only a validated profile from the user's own locations, the same reach 50 has had since #227.

## 🚀 Next Session Priorities

1. #376 (PR 1): `src/vpn-recovery`, with 50 moved onto it and no behaviour change (TDD; the existing 50 tests unchanged).
2. PR 2: the watcher, the connector start and the `src/vpn` stops. Measure on an idle tunnel whether keepalives raise `rx_packets`.
3. PR 3 (status, setting, `doctor`, install, README), then PR 4 (the live gate).
4. After installing: on the next failed connect, check that `vpn_connect.log` shows OpenVPN's reason (#374). Also check `kill_switch.state` ownership the next time the kill switch is on (#370).

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue from #373's design (PRD and PDR approved 2026-12-20; docs PR from `docs/issue-373-dead-peer-prd`).
**Immediate priority**: #376, PR 1 of 4: move 50-vpn-reconnect's recovery code into a root-only `src/vpn-recovery` library with no behaviour change (about half a day).
**Context**: a root watcher will detect a dead OpenVPN peer and reconnect even with the kill switch off. With it off, the first reconnect's cleanup is the fallback to the uplink (X1).
**Reference docs**: docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md (D8, §6, §7), docs/implementation/SESSION-HANDOFF-373-dead-peer-prd-pdr-2026-12-20.md.
**Ready state**: master with the docs PR merged, if Doctor Hubert merged it. The installed copy is behind master (#374 not installed).
**Expected scope**: #376 implemented test-first, with a draft PR, agent validation and CI green.

## 📚 Key Reference Documents

- docs/implementation/PRD-DEAD-PEER-RECOVERY-2026-12-20.md
- docs/implementation/PDR-DEAD-PEER-RECOVERY-2026-12-20.md
- Issues #373, #376; PR #375
- docs/implementation/SESSION-HANDOFF-374-openvpn-failure-reason-2026-12-20.md
