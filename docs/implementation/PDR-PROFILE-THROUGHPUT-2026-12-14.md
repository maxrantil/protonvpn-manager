# PDR: Measure tunnel throughput and quarantine slow profiles (phase 1)

**Document Version**: 0.2 (revised after core review)
**Date**: 2026-12-14
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-14 (Doctor Hubert delegated the decisions to Claude after the core review)
**PRD**: `docs/implementation/PRD-PROFILE-THROUGHPUT-2026-12-14.md` (approved 2026-12-14, v0.2)
**Related Issue**: #297

---

## 1. Summary and delivery

Phase 1 ships as two PRs, each useful on its own:

| PR | What | Files |
| --- | --- | --- |
| **A, quarantine** | The quarantine list, one filter on every automatic selection path, the `vpn profiles quarantined/quarantine/restore` commands, and the `[quarantined]` mark in listings | new `src/vpn-quarantine` (library); `src/vpn-connector`; `src/best-vpn-profile`; `src/vpn`; `install.sh`; `uninstall.sh` |
| **B, speedtest** | `vpn speedtest`: measuring through the tunnel, the history, the proposal rule, `--report`, the restore trap, and pausing auto-reconnect | new `src/vpn-speedtest` (the command); new `src/vpn-throughput` (history and rule); `src/vpn`; `etc/NetworkManager/dispatcher.d/50-vpn-reconnect` (pause) |

Each module has one job (Unix philosophy). `vpn-quarantine` is a sourced library with no side effects on load. `vpn-speedtest` is the command.

## 2. Design, PR A: the quarantine list

### 2.1 `src/vpn-quarantine` (library)

- `QUARANTINE_FILE=${XDG_STATE_HOME:-$HOME/.local/state}/vpn/quarantine`, one basename per line with no extension (`se-66.protonvpn.udp`). It is read only when it is a regular file that isn't a symlink. Lines must match `^[A-Za-z0-9][A-Za-z0-9._-]{0,120}$`; anything else is ignored.
- `quarantine_name <path>`: the basename without `.ovpn` or `.conf`.
- `quarantine_list`: the valid names, deduplicated.
- `quarantine_filter`: reads paths on stdin and prints those not listed, in order. This is the **one filter function** (PRD FR5).
- `quarantine_is_listed <path>`.
- `quarantine_add <name>...` and `quarantine_remove <name>...|--all`: an atomic rewrite (temp file and rename, never through a symlink, mode 600).

### 2.2 Where the filter applies

- **`find_profiles_by_country`** (`vpn-connector`): both branches (all profiles, and per country) are piped through `quarantine_filter`. That covers `connect`, `connect <cc>`, `best`, `fast`, `random`, and the failover list built from them.
- **`detect_secure_core_profiles`**: its output goes through `quarantine_filter` (`vpn secure`).
- **`best-vpn-profile`'s own `list_profiles`** (used for `test`, `rank` with no stdin, and `vpn-doctor`): it sources `vpn-quarantine` when present and filters too.
- **Marked, not filtered**: `list_profiles` (`vpn list`), `interactive_profile_selection`, and `best-vpn-profile test` add `[quarantined]` after the name.
- **Explicit**: `vpn connect <profile path>` / `custom` is not filtered, but prints `Note: <name> is quarantined (vpn profiles restore <name>)`.
- **All of a country quarantined**: `connect <cc>` prints `All <cc> profiles are quarantined; see vpn profiles quarantined` and fails, instead of "No VPN profiles found".

### 2.3 Commands (`src/vpn`)

- `vpn profiles quarantined`: lists the entries. Names with no matching profile get `(no such profile)`.
- `vpn profiles quarantine <name>...`: each name must match an existing profile, otherwise it fails with no change.
- `vpn profiles restore <name>...|--all`.

### 2.4 Install

`install.sh` and `uninstall.sh` add `vpn-quarantine`, and in PR B `vpn-speedtest`, to their component lists.

## 3. Design, PR B: `vpn speedtest`

### 3.1 The run (`src/vpn-speedtest`)

1. **Arguments**: `<profile>...` (names or paths, resolved like `custom`), `--all`, `--upload`, `--yes` and `--report`. With `--all` and no `--yes`, it states the count and the expected time and asks for confirmation.
2. **Lock**: `flock -n` on `$XDG_RUNTIME_DIR/vpn/vpn_speedtest.lock`. Only one speedtest at a time. It is **not** the connect lock: the connector takes that lock for each connect, so holding it would deadlock.
3. **Pause auto-reconnect**: create `$XDG_STATE_HOME/vpn/reconnect.paused` holding the speedtest PID. `50-vpn-reconnect` reads it as the user (`user_cat`, like its config). If the file names a live process, it skips the event with `INFO Auto-reconnect paused (speedtest)`. A stale file (dead PID) is ignored and removed.
4. **Original state**: if this tool's VPN is up, record the profile path from `last_profile`, as `50` does; otherwise record "disconnected".
5. **Trap** on EXIT, INT and TERM, separate from the connector's because it runs in this process: disconnect when needed, then restore the original state, ignoring quarantine. Remove the pause file and release the lock. A failed restore prints an error and is recorded as `restore=failed` in the history.
6. **Each profile**:
   - **Connect**: `vpn-connector custom <path>` (the normal path: kill switch, DNS guard, Tailscale pause).
   - **Check the tunnel**: read the tunnel from `get_vpn_interface`, then check that it is up and that `ip -4 route get <target host's address>` goes through it. Otherwise record nothing and go on.
   - **Measure**: `measure_download` and optionally `measure_upload` (3.2).
   - **Record and disconnect**: append to the history, then `vpn disconnect`.

### 3.2 Measuring

```bash
curl --interface "$tun" --proto =https --max-redirs 0 -A "protonvpn-manager-speedtest" \
     --max-time "$SPEEDTEST_SECONDS" -o /dev/null -s -w '%{size_download} %{speed_download}' "$SPEEDTEST_DOWN_URL"
```

- `size_download` under 1 MB counts as failed. `speed_download` (bytes/s) × 8 / 10⁶ gives Mbit/s, with one decimal.
- **Upload**: `head -c 10000000 /dev/urandom | curl ... --data-binary @- "$SPEEDTEST_UP_URL"` with `%{size_upload} %{speed_upload}`.
- **URLs**: they must start with `https://`, contain no whitespace and be at most 300 characters. Otherwise the run refuses to start.
- **RTT**: one TCP connect time from `curl -w '%{time_connect}'` on the download, in ms. It's empty when the transfer fails.

### 3.3 History and the proposal rule (`vpn-quarantine`)

- `throughput_append <epoch> <name> <down> <up> <rtt>` writes to `$XDG_STATE_HOME/vpn/throughput.tsv`: an atomic append (a temp copy and rename), mode 600, keeping the last 5000 lines.
- `throughput_report` prints, per profile, the median download and upload of the last 3 samples within 30 days, and the number of distinct local days.
- `throughput_proposals` applies the PRD's FR4:
  - a profile qualifies when its median is below `SLOW_FRACTION` (0.3) of the median of all profiles' medians;
  - at least 2 of its samples fall on 2 different local days;
  - the optional floors `MIN_DOWNLOAD_MBPS` and `MIN_UPLOAD_MBPS` also count;
  - if more than half of the measured profiles qualify, nothing is proposed.
- The arithmetic runs in `awk`, given validated numbers only.

### 3.4 Commands

`vpn speedtest ...` runs. `vpn speedtest --report` prints the report and the proposals, and suggests `vpn profiles quarantine <name>` for each proposal.

## 4. Security and safety

| Concern | Handling |
| --- | --- |
| Traffic outside the tunnel | `curl --interface <tunnel>`; the route is checked before each transfer; a dropped tunnel ends that profile |
| Target URLs from config | `https://` only, no redirects, a length cap; `curl --proto =https` |
| State files | User-private files (mode 600), atomic writes, never through a symlink, validated on read |
| Quarantine names | Strict pattern; must match an existing profile to be added |
| Auto-reconnect during a run | The pause file (a live-PID check); the hook reads it as the user |
| Interrupts | The trap restores the original state; a failed restore is reported |

## 5. Testing (fakes only)

- **PR A**:
  - `tests/unit/test_quarantine.sh`: the list (validation, atomic writes, symlink refusal, the commands), `quarantine_filter`, and the name and extension handling.
  - Every selection path skips quarantined profiles: `find_profiles_by_country` with and without a country, `detect_secure_core_profiles`, and `best-vpn-profile`'s list. An explicit profile still connects, with the note; all of a country quarantined gives its message.
  - A static test: every consumer of `get_cached_profiles` either filters or marks.
- **PR B**:
  - `tests/unit/test_speedtest.sh`: a fake `curl` (sizes and speeds from the test, failures, a hang), a fake connector and manager, and a fake `ip`.
  - The measurement: Mbit/s, the minimum transfer, and the route check refusing a non-tunnel route.
  - History trimming and validation; the proposal rule (the medians, distinct days, the relative threshold, the more-than-half guard, the floors); URL validation.
  - The pause file and `50` skipping while it names a live PID.
  - The restore after a normal end, after INT and TERM (signals in a sandbox), and a failed restore reported.
  - The profile directory is byte-identical afterwards.
- **Registration**: both test files go in `unit_tests.sh` `focused_suites`.

## 6. Deviations from the PRD, and changes after the core review (v0.2)

- **D1**: NF3 says "the run holds the connect lock". The connector takes that lock on each connect, so the run holds its own lock instead. The connector takes fd 200 only in its own process, never inherited.
  - `vpn connect` and `vpn custom` refuse to start while that lock is held, with "a speedtest is running".
  - So the user can't interleave a connect between profiles.
- **D2, security BLOCKER, the pause**: there is **no PID file**.
  - The speedtest holds `flock` on `$XDG_RUNTIME_DIR/vpn/vpn_speedtest.lock` for the whole run, and the kernel releases it when the process dies. There's no stale state and no PID reuse.
  - `50-vpn-reconnect` tests it **as the user** with `as_user flock -n <file> true`, but only when the file is a regular file and not a symlink (`as_user test -f`/`! -L`). The test runs **before** its step 4.5 (the kill switch refresh). A held lock means "paused".
- **D3, security BLOCKER, `last_profile`**: every `custom` connect rewrites `last_profile` and its hash (`save_reconnect_state`).
  - The run saves both files first, and the trap restores them byte for byte. If restoring the connection fails, the files are still restored.
  - A SIGKILL can't be trapped. This is documented: `vpn connect` then fixes the reconnect target.
- **D4, the trap**:
  - **Idempotent**: a `RESTORED` flag means it runs once.
  - **Uninterruptible**: INT, TERM and HUP are ignored while it restores.
  - **Exit code**: 130 or 143 after INT or TERM.
  - It restores only when the run changed something.
- **D5, curl hardening**:
  - `-q --noproxy '*' --fail`, and a `%{http_code}` of 200 is required.
  - The target host is resolved once, **inside** the tunnel (after connect, with the DNS guard up). `ip -4 route get <that IP>` must say `dev <tunnel>`, and curl is pinned with `--resolve <host>:443:<IP>`. The route check and the connection then use the same address.
  - Resolution fails closed: no address, no measurement.
- **D6, fail-safe filter**:
  - The connector guards with `type quarantine_filter`. A missing library or an unreadable or invalid list means no filtering, with no error.
  - `quarantine_filter` always exits 0, so `pipefail`/`set -e` can never break selection.
  - `find_profiles_by_country` is split into `find_profiles_raw` (today's body) and a wrapper that pipes it through the filter, which covers **both** branches, including the early return for "all profiles".
- **D7, state files**: every read-modify-write (quarantine add and remove, history append and trim) holds `flock` on `<file>.lock`. The state dir must be user-owned and not group- or other-writable. Temp files are created in the same directory, so the rename is atomic.
- **D8, matching**: quarantine names match case-insensitively, as selection lowercases names. A `.ovpn` and a `.conf` with the same base name are both quarantined (documented).
- **D9**: `vpn reconnect` picks a server afresh, so it skips quarantined profiles. The auto-reconnect hooks reuse `last_profile` through `custom`, which is explicit and allowed, with the note (documented).
- **D10**: the history and the rule live in `src/vpn-throughput`, so `vpn-quarantine` stays single-purpose. The speedtest reads its tunnel from `get_vpn_interface`; `50` still hardcodes `tun0` (noted).
- **D11, tests** (test-automation review):
  - **A clock**: `SPEEDTEST_NOW` (default `date +%s`) and `TZ`. The day tests use fixed epochs under `TZ=UTC` and `TZ=Pacific/Auckland`: samples that straddle local midnight, and samples at exactly 30 days.
  - **Fakes**: PATH stubs plus environment overrides (`VPN_CONNECTOR`, `VPN_MANAGER`, `XDG_STATE_HOME` and `XDG_RUNTIME_DIR` under the work dir). The tests assert on a call log, and the suite safety rules apply (no real `sudo` or `curl`).
  - **Signals**: `vpn-speedtest` runs in the background with a fake connector that blocks, gets INT or TERM, and the call log must show the disconnect, then the restore, then the lock released. That's also tested with a hung fake `curl`, which its own timeout bounds.
  - **Static allowlist**: every consumer of `get_cached_profiles` filters, marks, or is a named exception.
  - **Edge cases**: case and extension variants; a cache built before quarantining; failover never picking a quarantined profile; concurrent runs; history trimming and hostile lines; the rule at exactly 0.3, with a single profile, and at exactly half.
  - **Integrity**: a checksum of the whole profile tree before and after.

## 7. Agent Review (2026-12-14, v0.1)

| Agent | Score | Blockers, resolved in v0.2 |
| --- | --- | --- |
| architecture-designer (with security) | 3.5 | the user PID file read by a root hook → a lock (D2); `last_profile` overwritten by test connects → saved and restored (D3) |
| test-automation-qa | 3 | no clock → `SPEEDTEST_NOW` and `TZ`; signal tests unspecified, fake injection unstated → D11 |

The filter coverage was checked against the code: every automatic path goes through `find_profiles_by_country` or `detect_secure_core_profiles`, plus `best-vpn-profile`'s own list.

## 8. Approval

- [x] PDR approved after the core review (Doctor Hubert delegated the decisions, 2026-12-14)
