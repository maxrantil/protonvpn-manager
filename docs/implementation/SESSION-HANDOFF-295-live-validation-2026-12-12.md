# Session Handoff: #295 live validation (§10) passed

**Date**: 2026-12-12 (previous: SESSION-HANDOFF-295-pre-reboot-2026-12-10.md)
**Issue**: #295 (DNS leak while connected)
**PR**: #296 (draft) fix(dns): keep the VPN's DNS in force while connected
**Branch**: `feat/issue-295-dns-leak`
**Installed**: yes. This branch has been installed on the machine since 2026-12-12 11:31.

## ✅ Completed Work

- **Reboot checked**: booted 2026-12-12 11:17, kernel `7.3.8-artix1-1` matches `/usr/lib/modules`, and `ipt_REJECT` loads.
- **Install (§1)**: Claude ran `./install.sh` with Doctor Hubert's go-ahead.
  - "Installation complete!", and the drop-in, `40-vpn-dns-repair` and `vpn-dns-update` are all installed.
  - The tunnel that was up during the install predated it, so it showed `DNS guard: off`. After a reconnect: `DNS guard: on`, no warning, resolv.conf on `10.96.0.1`.
- **§10 steps 1-4 (script)**: all passed (`Result: all passed`), and the restore was clean (drop-in back, no `.dnsval`, no `DNSVAL` rules, kill switch as before).
  - Step 2 reproduced the #295 leak: NetworkManager rewrote resolv.conf to the router (172.20.10.1). The guard rejected lookups in 24 ms, and the hook put the VPN's DNS back after 154 ms. No port-53 packets left wlan0.
  - The script waits at `sudo -v` for a password through dmenu (`dmenupass`). The first run looked hung until Doctor Hubert answered it.
- **Step 5 (disconnect)**: passed. Guard off with no rules, resolv.conf back on Tailscale (`100.100.100.100`), lookup and MagicDNS work.
- **Step 6 (kill -9)**: passed, with a doc correction.
  - The warning appeared, nothing leaked, and `vpn cleanup` restored everything: curl over IPv4 and IPv6 returned 200, and the browser works.
  - **Finding**: all 44 profiles set `persist-tun`, so the dead tun0 stays up with the VPN's routes. The lookup timed out after 20 s instead of being rejected in about 1 s, and all traffic goes into the dead tunnel until cleanup.
  - After the first cleanup the browser needed a reload: it still held state from the dead tunnel. The tool had left nothing behind.
  - §10 step 6 corrected (commit `db73a6b`). Follow-up **#306**: the `vpn status` crash warning should name the dead tunnel, and cleanup should remove the leftover host route to the VPN server.
- **Step 7a/7b (hook vs a leftover guard)**: both passed.
  - Kill switch off: the hook removed the guard on reload.
  - Kill switch on: the guard stayed (fail closed), and both were removed afterwards.
  - Final state was verified clean: no `VPN_` rules in either family, no openvpn.
- **CI blocker found and handled separately**: ShellCheck `stable` moved to 0.12.0 and failed every PR.
  - #303 / **PR #305** pins v0.11.0. It's green, and devops-deployment-agent gave it 4.5/5.
  - **#304** tracks fixing the 40 findings and adopting 0.12.0.

## 🎯 Current Project State

**Tests**: ✅ No code changed this session (76/76 unit, SESSION-HANDOFF-295-fr5-r3-2026-11-23.md)
**Branch**: ✅ Clean after this handoff commit
**CI/CD**: ✅ PR #305 (ShellCheck pin) merged as `1c01976`; #296 rebased on master and every check green on `04aff16`. #296 marked ready on 2026-12-12.
**Machine**: VPN disconnected at the end of step 7, with guards and kill switch off. Doctor Hubert reconnects with `vpn connect se`.

### Agent Validation Status

- architecture-designer 4.2, security-validator 4.0, code-quality-analyzer 3.8 → fixed (unchanged, from SESSION-HANDOFF-295-docs-2026-11-24.md)
- documentation-knowledge-manager: 4.2/5 on the step 6 correction, no blockers. Applied: short checklist items with a checkable `time` figure, the explanation moved to a paragraph, "stalls" instead of "goes into the dead tunnel"
- devops-deployment-agent: 4.5/5 on PR #305 (the pin)

## 🚀 Next Session Priorities

1. **Doctor Hubert reviews and merges PR #296** (squash). The body says `Fixes #295`, with the live results.
2. After the merge, check that #295 closed.
3. By hand (Doctor Hubert): add the guard-removal lines to `~/vpn-recover.sh` (TROUBLESHOOTING Scenario 4).
4. Next: #294 (resume from suspend), then the #297 PRD, then #298-#302, #304 and #306.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then start #294 (after a resume from suspend the VPN never comes back and normal internet doesn't return either).
**Immediate priority**: confirm PR #296 (#295 DNS leak) is merged and #295 closed, then reproduce and plan #294 (½-1 day).
**Context**: #295 passed its live check on 2026-12-12 and #296 is ready. The memory notes say resume tears down tun0, and the kill switch stays off by decision (2026-11-15).
**Reference docs**: docs/implementation/SESSION-HANDOFF-295-live-validation-2026-12-12.md, issue #294, docs/MACHINE-VALIDATION.md
**Ready state**: branch `feat/issue-295-dns-leak` installed on the machine. Start #294 from a fresh master once #296 is merged.
**Expected scope**: a root-cause analysis for #294 and a failing test. Ask Doctor Hubert before any live suspend test.

## 📚 Key Reference Documents

- `docs/MACHINE-VALIDATION.md` §10 (step 6 corrected)
- `docs/implementation/PDR-VPN-DNS-PERSISTENCE-2026-11-17.md`
- PR #296, PR #305; issues #303, #304, #306
