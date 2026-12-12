# Session Handoff: #295 ready for the live §10 run after a reboot

**Date**: 2026-12-10 (previous: SESSION-HANDOFF-295-docs-2026-11-24.md)
**Issue**: #295 (DNS leak while connected) open; #294 open
**PR**: #296 (draft) fix(dns): keep the VPN's DNS in force while connected
**Branch**: `feat/issue-295-dns-leak`
**Installed**: unchanged. Nothing from this branch is installed yet.

## ✅ Completed Work

No code changes. Planning and housekeeping only:

- **Decisions by Doctor Hubert** ("all sounds good" to the 2026-11-24 open points):
  - The hook log fallback is a **follow-up**, not part of PR #296.
  - All five follow-up issues were opened:
    - #298 merge the three config readers into one
    - #299 remove the development-mode fallback in `50-vpn-reconnect` (it runs as root)
    - #300 a log file for the hooks when there's no syslog, plus the cosmetic false "could not remove" warning
    - #301 exempt the WireGuard interface in the DNS guard (blocked by #223)
    - #302 connect-order test with the kill switch off
- **New feature request, #297**: "feat(profiles): measure tunnel throughput and quarantine slow profiles".
  - Doctor Hubert's case: one server uploads at about 2 MB/s, many others are very slow, and `best` ranks by ping only.
  - Labelled `needs-prd`, so it goes PRD → PDR → implementation.
  - Parked until PR #296 is merged.
  - **Don't run any speed or config tests without asking.** Doctor Hubert needs an uninterrupted connection for other work.
- **Reboot check**: Doctor Hubert said they had rebooted, but:
  - `uptime -s` showed 2026-11-29 17:36.
  - The machine was still running kernel 7.3.5.
  - Only the 7.3.6 modules (upgraded 2026-11-30) are on disk.
  - `modinfo -n ipt_REJECT` failed.

  This handoff was written so Doctor Hubert can reboot now.

## 🎯 Current Project State

**Tests**: ✅ No code changed since 76/76 (unit suite, SESSION-HANDOFF-295-fr5-r3-2026-11-23.md)
**Branch**: ✅ Clean and pushed (this handoff commit included)
**CI/CD**: ✅ All checks green on `9eec5f6` (the commit with this handoff needs a re-check)
**Machine before reboot**:

- VPN connected (openvpn via `/run/protonvpn-manager-session`)
- resolv.conf on `10.96.0.1`
- no syslog (`/dev/log` missing)

### Agent Validation Status

Unchanged since SESSION-HANDOFF-295-docs-2026-11-24.md:

- architecture-designer 4.2, no blockers
- documentation-knowledge-manager 4.6
- security-validator 4.0
- code-quality-analyzer 3.8 → fixed after review

None re-run: no code changed.

## 🚀 Next Session Priorities (do these in order)

1. **Check that the reboot took**, before anything else:
   - `uptime -s`: should be 2026-12-10 or later.
   - `uname -r`: should be `7.3.6-artix1-1`, or whatever is in `ls /usr/lib/modules`.
   - `modinfo -n ipt_REJECT`: should print a path.

   If any fails, stop and tell Doctor Hubert the machine needs a reboot. Don't install.
2. **Check CI on PR #296** (`gh pr checks 296`). It should be green.
3. **Ask Doctor Hubert whether the network may go down now.** Don't assume it: they often do work that can't be interrupted.
4. **Install** (Doctor Hubert runs it, as the normal user, not sudo):
   - `cd ~/workspace/protonvpn-manager && ./install.sh`
   - This reloads NetworkManager's DNS settings, so DNS may drop briefly.
   - Check with MACHINE-VALIDATION §1: "Installation complete!", the drop-in `/etc/NetworkManager/conf.d/protonvpn-manager-dns.conf`, and `/etc/NetworkManager/dispatcher.d/40-vpn-dns-repair`.
   - Then `vpn connect se`, and check that `vpn status` shows `DNS guard: on` with no DNS warning.
5. **§10 of `docs/MACHINE-VALIDATION.md`.** Doctor Hubert runs it. Claude must never run it from a session.
   - **Steps 1-4 (script)**: save it to `~/dns-validation.sh` and run it as the normal user.
     - It takes about 30 s and puts everything back when it exits (240 s watchdog).
     - It has never been run before, so expect script bugs as well as product bugs.
   - **Steps 5-7 by hand**:
     - Step 5: disconnect.
     - Step 6: `kill -9` of openvpn, a crash.
     - Step 7: the hook removes a leftover guard with the kill switch off, and keeps it with the kill switch on.

     Step 7 briefly blocks all traffic.
   - Ask Doctor Hubert to paste the output of each step.
   - Check outcomes (resolv.conf, `vpn-kill-switch dns-guard status`, iptables). Logs won't help, since there's no syslog.
6. **Fix whatever §10 finds**:
   - TDD: a failing test first, then the fix.
   - Use the sandboxed fakes in `tests/fakes/`. Never use real connections.
   - Run `shellcheck -S warning` before pushing: CI is stricter than pre-commit.
   - Then re-run the failed step.
7. **Mark PR #296 ready**: `gh pr ready 296`. It needs `Fixes #295` in the body and a handoff file in `docs/implementation/` (CI requires one).
8. **By hand (Doctor Hubert)**: add the 3 guard-removal lines per family to `~/vpn-recover.sh` (TROUBLESHOOTING Scenario 4).

**After #296 merges**:

- #294: after a resume from suspend, the VPN never comes back and normal internet doesn't return either. It's a bug.
- Then the #297 PRD.
- The #298-#302 follow-ups whenever there's time.

### Escape hatch if §10 breaks the network

`docs/MACHINE-VALIDATION.md` "If something fails" and "Escape hatches":

- `sudo vpn-kill-switch emergency` removes every guard.
- `sudo resolvconf -u` rebuilds resolv.conf.
- Or `~/vpn-recover.sh`.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue #295 (DNS leak; all code and docs are done on draft
PR #296, and the last step is the live check, docs/MACHINE-VALIDATION.md §10).
**Immediate priority**: first check that the reboot took: `uptime -s` shows today, `uname -r` is in
`/usr/lib/modules`, and `modinfo -n ipt_REJECT` works. Then ask me before anything interrupts the network.
I run `./install.sh` and §10. You read my output and fix failures with TDD.
**Context**: follow-ups #298-#302 and the feature #297 (slow-profile quarantine, needs a PRD) are filed and
parked until #296 merges. There's no syslog here, so check outcomes, not logs.
**Reference docs**: docs/implementation/SESSION-HANDOFF-295-pre-reboot-2026-12-10.md, docs/MACHINE-VALIDATION.md §1 and §10
**Ready state**: branch `feat/issue-295-dns-leak` is clean and pushed; nothing from it is installed yet
**Expected scope**: branch installed, §10 passed (or its failures fixed and re-run), PR #296 marked ready

## 📚 Key Reference Documents

- `docs/MACHINE-VALIDATION.md` §1 (install), §10 (DNS), "If something fails", "Escape hatches"
- `docs/implementation/PDR-VPN-DNS-PERSISTENCE-2026-11-17.md` (approved; §5 live steps, §8 deviations)
- `docs/TROUBLESHOOTING-KILL-SWITCH.md` Scenarios 4-5
- `docs/implementation/SESSION-HANDOFF-295-docs-2026-11-24.md` (agent results, environment findings)
- Issue #295, PR #296; follow-ups #297-#302
