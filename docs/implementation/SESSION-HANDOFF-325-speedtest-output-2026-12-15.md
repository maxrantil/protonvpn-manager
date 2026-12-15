# Session Handoff: #325, speedtest output after the live check

**Date**: 2026-12-15 (previous: SESSION-HANDOFF-323-keep-openvpn-log-2026-12-15.md)
**Issue**: #325
**PR**: opened this session
**Branch**: `fix/issue-325-speedtest-output`

## ✅ Completed Work

- **Live checks with Doctor Hubert** (master installed at 09:25):
  - **§11 (#294) passes.** On a phone hotspot, the resume came about 90 s after the suspend. 5 s later the route to the server was on `tun0` (the bug state). OpenVPN's `ping-restart` fired, the 41 hook moved the route back to `wlan0` within 3 s, the peer was reached at 09:30:55, and pages loaded at 09:31:03. Same OpenVPN process; no `vpn` command was typed.
  - **§12 (#297)**: the run, the restore and the history (with RTT) are correct. Ctrl-C restored the connection but showed nothing, which led to this issue.
- **Root cause**: `measure_mbps` called `run_child ... > "$out" 2> /dev/null`. The redirect covered the function call, so a trap that fired during the transfer printed into the temporary file. Reproduced in a pty with the test fakes.
- **Fix** (`src/vpn-speedtest`):
  - `run_child <out> <cmd>` redirects only the child;
  - `restore_original` is split out of the trap; the run restores before the report and says "Back on ...";
  - the temporary measurement file is removed on interrupt;
  - the report explains an empty Up column;
  - the profile lookup no longer prints a broken pipe.
- **Tests**: `test_speedtest.sh` 34/34, 6 new (upload hint, no stray errors, restore before the report, TERM mid-transfer shows the restore and leaves no file, TERM mid-connect).

## 🎯 Current Project State

**Tests**: ✅ speedtest 34/34; full suite and safety contract run before the push.
**Branch**: the PR is open; merge after green CI.

### Agent Validation Status

- A contained fix in one script, with reproduction-first tests. No security surface changed: the same lock, and no new files outside RUN_DIR.

## 🚀 Next Session Priorities

1. Doctor Hubert: reinstall (`./install.sh`), then repeat the §12 Ctrl-C check; expect "Reconnecting to ..." and "Back on ...".
2. §9: the installed `50-vpn-reconnect` is from 2026-11-17 (pre-#299). Update it by hand (`sudo install ...`, see §9) or remove it if auto-reconnect stays off.
3. §12 again on another day: `vpn speedtest --report` should propose clearly slow profiles.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then finish the live checks with Doctor Hubert (§12 Ctrl-C after reinstalling, then §9).
**Immediate priority**: reinstall master, repeat the §12 Ctrl-C check, then update or remove the stale 50-vpn-reconnect hook and run §9 (30-60 min).
**Context**: §11 (#294) passed live on 2026-12-15; #325 fixed the speedtest output found in §12.
**Reference docs**: docs/MACHINE-VALIDATION.md §9, §12
**Ready state**: master is clean once #325 is merged; the VPN is connected.
**Expected scope**: §9 and §12 recorded; fixes for anything they find.

## 📚 Key Reference Documents

- docs/MACHINE-VALIDATION.md; issues #325, #297, #294
