# PDR: Accessible output — labelled lines, units, prompts, progress

**Document Version**: 0.3 (revised after the review and the re-review; approved)
**Date**: 2026-12-25
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-25 by Doctor Hubert (v0.3), with deviations X1–X5
**PRD**: `docs/implementation/PRD-ACCESSIBLE-OUTPUT-2026-12-25.md` (approved 2026-12-25, v0.2)
**Issue**: #403

The PRD's open questions were decided as recommended:

- **Q1:** `--no-accessible` beats the variables and detection.
- **Q2:** the new prompt wording is for accessible mode only.
- **Q3:** a progress line every 10 seconds, not a user setting.
- **Q4:** `kilobytes` (1024-based, as today).
- **Q5:** three PRs under #403: flag and prompts; labelled lines and
  units; progress.
- **Q6:** the connector-only commands and `best-vpn-profile test` are
  included.
- **Q7:** the bracketed tags stay.

---

## 1. Summary

| PR | Part | File | What changes |
| --- | --- | --- | --- |
| 1 | The flag | `src/vpn`, `src/vpn-colors` | `--no-accessible` stripped with `--accessible`; the last one wins; the decision takes it first |
| 1 | Yes/no prompt | `src/vpn-colors`, `vpn-state`, `vpn-speedtest` | `vpn_ask_yes_no`: today's `[y/N]` prompt, or words; a terminal check first |
| 1 | Profile picker | `src/vpn-connector` | a terminal check first; the prompt in words |
| 2 | Counts | `src/vpn-colors` | `vpn_plural` (`1 day`, `2 days`) |
| 2 | Labelled lines and units | `vpn-state`, `vpn-speedtest`, `best-vpn-profile`, `vpn-connector`, `vpn` | an accessible branch next to each table's `printf` |
| 3 | Progress | `src/vpn-colors`, `vpn-connector`, `vpn-speedtest` | `vpn_progress_line`, `vpn_progress_start`, `vpn_progress_stop`; the connect loop's clock check; stops in `cleanup_on_exit` and the speedtest's `on_exit` |
| all | Tests | `tests/unit/test_accessible_output.sh` (new), `tests/fixtures/accessible/` (new), `tests/unit_tests.sh` | §6 |
| all | Docs | `vpn help`, README, CHANGELOG, `docs/MACHINE-VALIDATION.md` §17, the handoffs | §7 |

## 2. Findings that shape the design (code, 2026-12-25)

1. **The decision is made once, in `vpn-colors`, when a script sources
   it** (#174 D3). `src/vpn` strips `--accessible` into the shell variable
   `_VPN_ACCESSIBLE_FLAG_HERE=1`, never exported. `vpn_accessible_resolve`
   takes that flag first, before the root branch. A `--no-accessible` can
   use the same variable with the value `0`.
2. **`_vpn_accessible_set 0` leaves `VPN_ACCESSIBLE_MODE` in the
   environment.** No script reads that variable except through
   `vpn-colors`. A child reuses the exported `VPN_ACCESSIBLE_RESOLVED=0`
   (as root, when `VPN_ACCESSIBLE_PARENT` is its parent), so the left-over
   value doesn't turn the mode back on.
3. **Three of the scripts don't source `vpn-colors`:**
   - `vpn-state` is a library, sourced by `vpn` and `vpn-doctor`; both
     have sourced `vpn-colors` first;
   - `vpn-speedtest` runs under `set -uo pipefail`, without `-e`, and
     `vpn-colors` runs `set -euo pipefail` when sourced;
   - `best-vpn-profile` runs under `set -euo pipefail`. It starts itself
     again per probe (`bash "$SELF" __measure`, 16 in parallel), so
     anything sourced at its top runs per probe.
4. **The tables:**

   | Output | Code |
   | --- | --- |
   | `vpn state` | `state_list`: `printf '  %-8s %s'`, `'  %-40s %8s %5s'`, `'  %-40s %s\n'` |
   | `vpn state clean` | `state_clean`: `'  %-40s'`, `' %8s'` |
   | `vpn speedtest --report` | `show_report`: a `printf` header and an `awk` `printf` per row |
   | `best-vpn-profile test` | `printf '%-10s %s\n'` |
   | `vpn-connector list detailed` | `list_profiles`: `"  %-3d %-30s %-15s%s%s%s\n"` |
   | `vpn-connector interactive` | `"  %-3d %s%s%s\n"` |
   | `vpn-connector countries` | `"  %-3s (%d profiles)\n"` |

   `quarantine_mark` prints `[quarantined]` after a space. Secure Core is
   tagged `[SECURE CORE]`, and `list detailed` writes the two countries as
   `(CH ${MARK_ARROW} SE)`.
5. **Sizes and ages:** `_state_human` (`B`, `K`, `M`, `G`, one decimal,
   1024-based) and `_state_age` (`s` under 120 s, `m` under 2 h, `h`
   under 48 h, then `d`). They are used by `state_list` and `state_clean`
   only.
6. **The prompts:**
   - `state_clean`: `[[ ! -t 0 ]]` check, then
     `read -r -p "Remove these N items? [y/N] "`, accepting `y`, `yes`
     (`${answer,,}`);
   - `vpn-speedtest` `main`: `read -r -p "Continue? [y/N] "` only on a
     terminal, accepting `^[Yy]$`; without a terminal it says
     `Not started.` on stdout and returns 1;
   - `interactive_profile_selection`: `echo -n "Select ..."` and
     `read -r selection`, with no terminal check.
7. **The connect loop** (`monitor_connection_establishment_with_backoff`)
   polls 4 times a second and counts polls against `CONNECT_TIMEOUT`. It
   doesn't know the attempt number: `connect_openvpn_profile` runs the
   attempts and calls it with the profile name only.
   `test_exponential_backoff.sh` extracts the function with `sed` and
   stubs `sleep`, `check_connection_progress` and
   `detect_accessibility_mode`.
8. **The other waits are one blocking call each:**
   - the latency check is `best=$(select_fastest_profile ...)`, in
     `connect_by_country`, `best_server_connect` and the Secure Core path;
   - the speedtest's per-profile work is `measure_profile`; its connect is
     `run_child /dev/null vpn-connector custom`;
   - its reconnect is `timeout 60 vpn-connector custom "$ORIGINAL"` in
     `restore_original`, which ignores INT, TERM and HUP.

   Nothing runs while each call waits, so a progress line needs a second
   process.
9. **Tests can pin every input:**
   - `vpn-state` takes `STATE_NOW` and `VPN_STATE_SYSTEM_ROOT`
     (`test_vpn_state.sh`);
   - the throughput file takes `SPEEDTEST_NOW`;
   - `best-vpn-profile` takes a stubbed `ping` on `PATH`
     (`test_latency_selection.sh`);
   - `test_accessible_mode.sh` copies `src/` with stubs and runs as root
     in `unshare -r`.

## 3. Decisions

### D1. `--no-accessible` (PR 1; PRD R1)

- **`vpn_strip_accessible_flag`** keeps its name (its comment updated)
  and also removes each exact `--no-accessible` before `--`. Each flag sets
  `_VPN_ACCESSIBLE_FLAG_HERE`: `1` for `--accessible`, `0` for
  `--no-accessible`. The last one wins.
- **`vpn_accessible_resolve`:** the first test (`vpn-colors` line 71,
  today `== 1`) becomes "the flag is set here and not exported" with a
  value matching `^[01]$`, and calls
  `_vpn_accessible_set "$_VPN_ACCESSIBLE_FLAG_HERE"`. Nothing else
  changes:
  - with `0` there are no variables to read, no detection and no notice;
  - as root, `_vpn_accessible_set` exports `VPN_ACCESSIBLE_PARENT` as
    today, so root children reuse the `0` (finding 2);
  - with the flag's `0` only, `VPN_ACCESSIBLE_MODE`, `SCREEN_READER` and
    `SCREEN_READER_MODE` are also unset for this run's children, so no
    child that decides again (one not handed the decision) turns it back
    on. No script reads them outside `vpn-colors`; rerun with
    `grep -rn 'VPN_ACCESSIBLE_MODE\|SCREEN_READER' src/ | grep -v '^src/vpn-colors'`
    (2026-12-25: only `vpn help`'s text and a comment in `vpn-manager`).
- **`NO_COLOR` the user set** stays honoured with `--no-accessible`: the
  flag turns off the accessible wording, not the user's colour choice.
- **The notice** reads `[INFO] Accessible output is on (screen reader
  detected); --no-accessible or VPN_ACCESSIBLE_MODE=0 turns it off`.
- **`vpn help`**, under Global options, after the `--accessible` lines:

  ```text
    --no-accessible     - Normal output for this run, even with a screen reader
  ```

### D2. One yes/no prompt (PR 1; PRD R4)

In `vpn-colors`, next to the marks:

```bash
# Ask a yes/no question on the terminal. Args: $1 = the question, without
# "?". Returns 0 for y or yes (any case, spaces and a CR trimmed), 1 for
# anything else (Enter, end of input), 2 when stdin is not a terminal
# (nothing printed). Callers capture the status: under set -e a bare call
# would exit, and `if ! vpn_ask_yes_no` would lose the difference 1/2.
vpn_ask_yes_no() {
    local answer="" prompt="$1? [y/N] "
    [[ -t 0 ]] || return 2
    if vpn_accessible_mode; then
        prompt="$1? Type yes or no, then Enter. Default is no: "
    fi
    # read -p prints the prompt (on stderr) only on a terminal: checked above
    read -r -p "$prompt" answer || answer=""
    answer=${answer//[[:space:]]/}
    case ${answer,,} in
        y | yes) return 0 ;;
    esac
    return 1
}
```

**Every caller** uses one idiom:

```bash
rc=0
vpn_ask_yes_no "Continue" || rc=$?
case $rc in
    0) ;;
    2) err "Not started: no terminal to ask on (use --yes)"; return 1 ;;
    *) say "Not started."; return 1 ;;
esac
```

- **The normal prompt keeps today's bytes:** `read -p` writes it to
  stderr, as now.
- **`state_clean`** calls it. Return 2 keeps today's message
  (`Nothing removed: no terminal to ask on (use --yes)`, stderr, return
  1), and return 1 keeps `Nothing removed`.
- **`vpn-speedtest`:**
  - return 2: `err "Not started: no terminal to ask on (use --yes)"`,
    return 1. That moves the message to stderr like `vpn state`'s. It is
    one of the PRD's two every-mode changes.
  - return 1: `say "Not started."`, as today.
  - `yes` is now accepted, the other every-mode change.
- **`interactive_profile_selection`** (not yes/no):
  - its first line is the terminal check (`[[ -t 0 ]]`, stdin only):
    without one it prints
    `No terminal to ask on: connect with vpn connect <country> or vpn
    custom <profile>` on stderr and returns 1, before listing anything;
  - in accessible mode the prompt is `Type a profile number from 1 to N,
    or q to quit, then Enter: `;
  - the answer is checked as today (a number in range, or `q`); end of
    input on a terminal is `Selection cancelled`.

### D3. Counts (PR 2; PRD R2, R3)

`vpn_plural <n> <word> [<plural>]` in `vpn-colors` sets `REPLY` to
`1 day` or `2 days` (plural default `<word>s`; `entry`/`entries` passes
the plural). It forks nothing: these are loops over files and profiles.

- `REPLY` follows `vpn-state`'s convention (`_state_human`,
  `_state_display`). Callers copy it at once, before any `read`.
- **Not exported** with `export -f`, like the other new functions: every
  script that uses them sources `vpn-colors` itself (D4).

### D4. Labelled lines and units (PR 2; PRD R2, R3)

**One record printer per table** (`_state_print_file`,
`_state_print_place`, `_state_print_plan_entry`, `print_report_row`, ...)
holds both layouts, so callers don't repeat the mode test. Its normal
branch is today's `printf`, moved unchanged.

- The mode is asked through `vpn_accessible_mode`. In `vpn-state` it goes
  through one helper, `_state_accessible`, written as an `if` that
  returns 1 when `vpn_accessible_mode` isn't defined, so the library also
  works when sourced alone.
- **No new forks per record:** the word helpers set `REPLY` and are never
  called inside `$( )`. The normal branch keeps today's calls (such as
  `$(quarantine_mark ...)`).

**`vpn-state`:** `_state_size_words` and `_state_age_words` beside
`_state_human` and `_state_age`, with the same thresholds:

- sizes: `20 bytes`, `1 byte`, `2.2 kilobytes`, `1.0 megabytes`,
  `1.0 gigabytes`;
- ages: `30 seconds`, `1 minute`, `14 minutes`, `40 hours`, `446 days`.

Examples leave out each line's indentation, which stays as today.

| Line | Normal (today) | Accessible |
| --- | --- | --- |
| A directory | `config   /home/m/.config/vpn (not created yet)` | `config directory: /home/m/.config/vpn, not created yet` |
| A place problem | `! <problem>: <fix>` | `Problem with the config directory: <problem>. Fix: <fix>` |
| A file | `config/locations    2.2K    6d  (49 entries)` | `config/locations: 2.2 kilobytes, changed 6 days ago, 49 entries` |
| A file problem | `! <problem>: <fix>` | `Problem with config/locations: <problem>. Fix: <fix>` |
| A system entry | `/run/...    (<note>)` | `/run/...: <note>` |
| No settings | `(none: run vpn setup)` | `None yet: run vpn setup` |
| Total | `Total 13.4K; 0 problems; vpn state clean frees 1.0K, clean --all 5.0K` | `Total 13.4 kilobytes; 0 problems; vpn state clean frees 1.0 kilobytes, clean --all frees 5.0 kilobytes` |
| Plan entry | `state/x.log    4.2K  (<note>)` | `state/x.log: 4.2 kilobytes, <note>` |
| Plan total | `3 items, 9.0K` | `3 items, 9.0 kilobytes in all` |
| Removed | `Removed 3 items (9.0K)` | `Removed 3 items, 9.0 kilobytes` |

The notes are today's text (`49 entries`, `a backup: cannot be undone`),
now after a comma instead of in brackets.

**`vpn-speedtest`:** it sources `vpn-colors` after its libraries, then runs
`set +e`, with a comment (finding 3). `-u` and `pipefail` are on in both,
so only `-e` needs undoing. A test pins it: the speedtest goes on after a
failing command. Under `vpn` it reuses the exported decision; run
directly, it decides once.

| Line | Accessible |
| --- | --- |
| Report row | `se-45.protonvpn.udp: 1 sample on 1 day, download 29.6 megabits per second, upload not measured` (or `upload 9.1 megabits per second`) |
| Report header | none |
| Report note | `Upload not measured for some profiles; add --upload to measure it, 10 megabytes per profile` |
| Per-profile heading `== name` | `Testing se-45.protonvpn.udp` |
| Result `down 29.6 Mbit/s, up 9.1 Mbit/s` | `download 29.6 megabits per second, upload 9.1 megabits per second` |

The report rows stay in `awk`, with `-v acc=1|0`. Counts are pluralised
in `awk`, since `vpn_plural` is in bash.

**`best-vpn-profile test`:** it sources `vpn-colors` inside the `test`
branch only, never at the top, with `# shellcheck source=src/vpn-colors`
(the file is tab-indented; shfmt doesn't check it). The 16 probe workers
must not each run the decision (finding 3). A test counts `pgrep` calls:
none from the workers. The row is `se-45.protonvpn.udp: round trip 23
milliseconds`, with no header line.

**`vpn-connector`:**

Indentation stays as today (left out below).

| Command | Accessible |
| --- | --- |
| `list detailed` | `1. se-45.protonvpn.udp: server 1.2.3.4, country SE`; `2. ch-se-01: server 1.2.3.5, entry country CH, exit country SE, Secure Core`; `server address unknown` for no remote; `, quarantined` last |
| `interactive` | `1. se-45.protonvpn.udp, Secure Core, quarantined` (what applies) |
| `countries` | `SE: 12 profiles` (`1 profile`) |

`quarantine_mark` takes the mode into account: `[quarantined]` after a space, or
`, quarantined` in accessible mode. That one helper covers `list detailed`
and `interactive`.

**`vpn list`** (`src/vpn`): `name, quarantined` in accessible mode.

### D5. Progress (PR 3; PRD R5)

In `vpn-colors`:

- **`vpn_progress_interval`** sets `REPLY` to `_VPN_PROGRESS_INTERVAL`
  when it matches `^[1-9][0-9]?$` and is at most 60 (no leading zero, so
  no octal surprise in `(( ))`), otherwise 10. The variable is for tests
  only, said in a comment and not documented. Accepted risk: it can only
  change how often a line prints.
- **`vpn_progress_line <message> <elapsed> [<limit>] [<extra>]`** prints
  `[PROGRESS] <message>: <elapsed> seconds so far` or
  `[PROGRESS] <message>: <elapsed> of <limit> seconds`, then
  `, <extra>` when given.
- **`vpn_progress_start <message> [<limit>]`:** in accessible mode only.
  It first calls `vpn_progress_stop` (one ticker at a time), then starts
  one background subshell and keeps its PID in `_VPN_PROGRESS_PID`.
  `vpn-colors` sets that variable with `: "${_VPN_PROGRESS_PID:=}"`, so
  being sourced twice doesn't lose a running ticker. The subshell:
  - is started as `( ... ) 7>&- 200>&- 201>&- &`. It holds neither the
    speedtest's lock (fd 7) nor the connector's (fds 200, 201), so a
    ticker can never make the next run "busy";
  - sets `interval`, `owner`, `start=$SECONDS` and its pipe before the
    loop (`set -u`), and runs `set +e` first: it inherits `-e`, and a
    `read -t` timeout returns over 128;
  - **has no child process.** It opens one never-ready pipe once
    (`exec {fd}<> <(:)`) and waits with `read -t "$interval" -u "$fd"`
    (in `_vpn_progress_wait`, which tests replace), not `sleep`. If the
    `exec` fails, the subshell exits and there is simply no progress
    line;
    - opening a pipe read-write through `/dev/fd` works on Linux, the
      only platform here (Artix/Arch); `{fd}` needs bash 4.1, and the
      tool runs on bash 5;
    - the pipe stays open after the `:` behind it has exited, because the
      ticker holds both ends (a test pins this);
  - takes elapsed time as `SECONDS - start`, so it stays right across a
    suspend or a blocked stdout;
  - checks `kill -0 "$owner"` before each line and exits when the owner
    is gone. The owner is the caller's `$BASHPID`, passed in;
  - writes to the caller's stdout. Callers start it outside any `$( )`.

  In normal mode it does nothing.
- **`vpn_progress_stop`:** `kill -KILL` on `_VPN_PROGRESS_PID`, then
  `wait` on that PID only (`|| true`), then `_VPN_PROGRESS_PID=""`. It is
  idempotent and always returns 0.
  - KILL, not TERM: a ticker started after `trap '' INT TERM HUP` (the
    speedtest's `restore_original`) inherits the ignored signals.
  - The ticker has no child, so KILL leaves nothing behind: no `sleep`
    holding stdout or a lock.
  - Prototype (2026-12-25, bash 5): with TERM ignored, stop took 3 ms, and
    no child was left.

**Callers:**

- **Connect loop:** no ticker, because it already wakes 4 times a
  second.
  - `connect_openvpn_profile` passes `attempt` and `max_attempts` as the
    monitor's 2nd and 3rd arguments. They are optional (the backoff test
    calls it with one): without them the line leaves out
    `, attempt a of n`.
  - At the start, `start=$SECONDS` and `next=start+interval`. On each
    poll, in accessible mode, when `SECONDS >= next` it prints
    `vpn_progress_line "Still connecting to <profile>" <elapsed>
    <timeout> "attempt a of n"` and moves `next` on by the interval.
    `<timeout>` is `CONNECT_TIMEOUT` (35 by default, the PRD's example).
  - A stage line (`configuring`, `verifying`) moves `next` to
    `SECONDS + interval`, so a progress line never follows a stage line
    at once.
  - Visual mode is untouched (the dots).
- **Latency check:** in the three callers, `vpn_progress_start "Still
  checking latency"` before `best=$(select_fastest_profile ...)` and
  `vpn_progress_stop` right after it, before any branch on the result.
- **Speedtest:**
  - `measure_profile` starts `"Still testing <name>"` after its heading
    and stops it on each of its return paths;
  - `restore_original` starts `"Still reconnecting to <name>" 60` before
    its `timeout 60` call, and stops it as soon as that returns.
- **Cleanup:** `vpn_progress_stop` is also called from the connector's
  `cleanup_on_exit` (which `handle_connect_signal` runs) and the
  speedtest's `on_exit` (its EXIT path, since `restore_original` ignores
  INT, TERM and HUP). An error or Ctrl-C leaves no ticker, and none
  prints after the prompt returns. The owner check is a second guard, for
  a killed owner.

### D6. What stays

- The normal output of every command, byte for byte, except D2's two
  every-mode changes.
- Machine output (PRD R2's list), logs, state files, exit statuses (apart
  from D2's interactive picker without a terminal, which already failed).
- `announce_connection_status`, the marks, `vpn status`, `vpn logs`.

## 4. Security

- **New input:**
  - the `--no-accessible` argument, an exact match like `--accessible`;
  - `_VPN_PROGRESS_INTERVAL`, matched against `^[1-9][0-9]?$` and at
    most 60.

  Neither reaches a command line, `eval` or a path.
- **Root:** unchanged from #174. Root ignores the variables and
  detection. A forged `VPN_ACCESSIBLE_RESOLVED`/`VPN_ACCESSIBLE_PARENT`
  pair can still only switch the wording, now also to off.
- **The ticker:**
  - a subshell of the caller, with fds 7, 200 and 201 closed;
  - no child process; it reads no files and writes only to stdout;
  - stopped with KILL, so ignored signals can't keep it alive;
  - exits by itself when its owner dies.

  Root is in accessible mode only when its own `vpn --accessible` hands
  it down (`sudo vpn --accessible connect`). Then the ticker is root's own
  subshell and ends with its owner; hooks and the watcher never start one.
- **Prompts:** the answer is trimmed and matched against `y` and `yes`
  only. `read -r` is unchanged, and the question is passed to `read -p`
  as an argument, never as a format string.
- **Interactive picker:** refusing without a terminal removes a path where
  a script's stdin chose a profile by number.

## 5. Performance

- **Normal mode:** no new process. Each record printer makes one variable
  test. The connect loop adds one `vpn_accessible_mode` test per poll, as
  it already does for the dots.
- **Accessible mode:**
  - the connect loop compares `$SECONDS` per poll (no fork);
  - each other wait costs one subshell, plus one short-lived process for
    its pipe (`<(:)`), per wait, not per tick;
  - stopping costs one `kill` and one `wait`, and returns at once (no
    `sleep` to wait out).
- **Detection:** at most one `pgrep` per run, none with `--no-accessible`
  and none from `best-vpn-profile`'s probe workers (tests count them).
- **`vpn-speedtest`** sources `vpn-colors` once per run. Under `vpn` the
  decision is reused, so no detection runs.
- **Budget** (a test): interval 5 and a 1-second stubbed wait. Stop
  returns in under 0.5 seconds, and no line prints.

## 6. Testing

**One new file,** `tests/unit/test_accessible_output.sh`:

- it has the 2-line ABOUTME header and is registered in
  `tests/unit_tests.sh`, next to `test_accessible_mode.sh`;
- every case runs under `timeout`;
- fresh temp directory per case; only the EXIT trap deletes.

**Sandbox:** the sandboxes of `test_vpn_state.sh`, `test_speedtest.sh`,
`test_latency_selection.sh` and `test_accessible_mode.sh` are reused:

- a copy of `src/` in a temp directory, with stubs first on `PATH`
  (`pgrep` and `gsettings` counting their calls);
- `env -i` with a pinned `HOME` and `XDG_*`, `TERM=dumb`, `COLUMNS=80`,
  `LINES=24`, `NO_COLOR` unset, `LC_ALL=C.UTF-8` (falling back to
  `C` if it isn't installed), `LC_NUMERIC=C`, `TZ=UTC`, `STATE_NOW` and
  `SPEEDTEST_NOW`;
- temp paths are replaced with a fixed token before comparing.

**Fixtures:**

- in `tests/fixtures/accessible/`, `normal/` and `accessible/`, one
  `.out` per output;
- compared with `diff`;
- written only with `UPDATE_FIXTURES=1`, which refuses to run when `CI`
  is set;
- each must be non-empty and hold no `command not found` and no
  `No such file`, which would mean a broken stub.

**Order (TDD):**

1. **Characterisation, PR 1's first commit, before any production
   change.** The `normal/` fixtures are captured from today's code:
   - `vpn state` (all groups, a problem, a missing place);
   - `vpn state clean --dry-run` and `clean --all --dry-run`;
   - `vpn speedtest --report`, with and without upload;
   - `best-vpn-profile test`;
   - `vpn-connector list detailed`, `interactive` (the list, then `q` on
     a pty) and `countries`;
   - `vpn list` with a quarantined profile;
   - `vpn status` and `vpn logs` (D6).

   They pass at once, and guard D6 for all three PRs.
2. **Red, per PR:**

   | PR | Tests (PRD success criteria) |
   | --- | --- |
   | 1 | the flag matrix (criterion 1): `--no-accessible` is not taken for "unset" (it sets `0`, which decides); `--no-accessible` with stubbed Orca and with `VPN_ACCESSIBLE_MODE=1`, both orders, after `--`, and as root in `unshare -r` with an inherited `VPN_ACCESSIBLE_MODE=1`; `pgrep` called 0 times with the flag and at most once without it; no notice; an inherited `NO_COLOR` still gives no colour; the help line |
   | 1 | prompts (criterion 5): stdin `/dev/null` for each of the three, under `timeout 5`, exits 1 with the message on stderr |
   | 1 | prompts on a pty (`script -qec`, skipped if `script` is missing): input fed after a delay (`(sleep 0.3; echo yes) \| script ...`), CRs stripped; `yes`, `YES` and `y` with spaces around it start the stubbed speedtest, `n` and Enter don't; the accessible prompt has no `[`, `]` or `/`; stdout piped while stdin is a pty still asks |
   | 1 | the speedtest goes on after a failing command (`set +e` after sourcing) |
   | 2 | the `accessible/` fixtures (criterion 2); per line, no two spaces after the first non-space; no ESC byte |
   | 2 | the unit regex (criterion 3) on the fixtures' value text, not on paths or `[PROGRESS]` tags; a known-bad line (`2.2K`) must fail it; `vpn_plural` at 0, 1 and 2 |
   | 2 | `best-vpn-profile`'s probe workers call `pgrep` 0 times |
   | 3 | the connect loop, extracted like `test_exponential_backoff.sh`, with `sleep` replaced by a shell function that adds 1 to `SECONDS` (set to 0 first) and the interval at 2: a line at exactly 2, 4, ...; a stage line moves the next one; a timeout under the interval prints none; visual mode prints none; with the attempt arguments and without them |
   | 3 | the ticker, with `_vpn_progress_wait` replaced by a read from a FIFO the test controls: N released ticks give exactly N lines; stop before a tick prints none; no line after stop returns; stop with no ticker returns 0; a dead owner ends it (a bounded `kill -0` poll); started after `trap '' TERM`, stop still returns in under 0.5 s; no child process is left; normal mode starts nothing; a start from inside a function is still stopped; the pipe works after its `:` has exited |
   | 3 | the real `_vpn_progress_wait` at interval 1: over about 2.5 seconds, 2 lines (it survives `read -t`'s timeout status); then the budget (§5) |
   | 3 | the speedtest: a slow stubbed connector prints `Still testing` lines; the restore prints `Still reconnecting ...: N of 60 seconds`; an INT during a test leaves no ticker |

3. **Unchanged:** `test_accessible_mode.sh`, `test_vpn_state.sh`,
   `test_speedtest.sh`, `test_latency_selection.sh`,
   `test_connection_feedback.sh`, `test_exponential_backoff.sh` and
   `test_color_output.sh` (criterion 7). If one asserts today's
   speedtest `Not started.` on stdout without a terminal, it is updated
   in PR 1 with the reason in the commit message.

**Criterion 8 (by ear)** is a manual section,
`docs/MACHINE-VALIDATION.md` §17 (§16 is the last today). It covers
`vpn --accessible state`, `speedtest --report` and a connect to a slow or
unreachable profile (`CONNECT_TIMEOUT=20`), read by Orca or `espeak`.

## 7. Delivery and docs

- **Branches:** `feat/issue-403-no-accessible-prompts`,
  `feat/issue-403-labelled-lines`, `feat/issue-403-progress`. Each starts
  from master after the one before merges (CI runs only against master).
- **CHANGELOG:** PR 1 under Added and Fixed; PRs 2–3 under Added.
- **`vpn help`:** PR 1 (the flag).
- **README accessibility section:** the flag in PR 1, labelled lines and
  units in PR 2, progress in PR 3.
- **MACHINE-VALIDATION §17:** added in PR 3, run on the machine before
  #403 closes.
- **ShellCheck:** each PR runs the 0.12 binary (`-S warning`, CI's
  version) on the changed files: pre-commit's 0.11 misses some warnings.
  It must pass on the `{fd}` and `7>&- 200>&- 201>&-` forms.
- **Handoff per PR:** `SESSION-HANDOFF-403-<part>-<date>.md`, added with
  `git add -f`, because CI needs one per PR; linted first (MD032).

## 8. Deviations from the PRD

X1 and X2 change wording the PRD didn't list, so they need Doctor Hubert's
approval with this PDR.

- **X1.** The speedtest's per-profile heading `== name` becomes
  `Testing <name>`. The PRD didn't list it, but `==` is read as "equals
  equals", and it is in the same output.
- **X2.** `vpn state`'s notes in brackets, and `(none: run vpn setup)`,
  become comma clauses and `None yet: run vpn setup`. Same reason: the
  brackets.
- **X3.** Without a terminal, the speedtest's message moves from stdout
  to stderr (D2), like `vpn state`'s.
- **X4.** The connect line's `, attempt a of n` is left out when the
  monitor is called without attempt numbers. Only tests do that.
- **X5.** `--no-accessible` also unsets the three variables for this
  run's children (D1). The PRD asked only that it beat them here.

The PRD left the exact wording of `vpn state`'s total, problem, plan and
removed lines to the PDR. D4 fixes it; that is not a deviation.

## 9. Requirement trace

| PRD | PDR | Tests (§6) |
| --- | --- | --- |
| R1, criterion 1 | D1 | PR 1 flag matrix |
| R2, criterion 2 | D3, D4 | PR 2 fixtures, the two-space rule |
| R3, criterion 3 | D3, D4 | PR 2 unit regex and its negative case |
| R4, criterion 5 | D2 | PR 1 prompts (`/dev/null` and pty) |
| R5, criterion 6 | D5 (test variable `_VPN_PROGRESS_INTERVAL`) | PR 3 loop, ticker, speedtest |
| R6 | §7 | PR 1 help line |
| Criterion 4 | D6 | characterisation (§6, step 1) |
| Criterion 7 | §6 step 3 | the existing files, unchanged |
| Criterion 8 | §6, §7 | MACHINE-VALIDATION §17 |

## 10. Agent Review (2026-12-25, v0.1)

| Agent | Score | Applied in v0.2 |
| --- | --- | --- |
| architecture-designer | 3.5 | `vpn-colors` confirmed as the home; ticker stopped from `cleanup_on_exit` and the speedtest's exit handler; owner `$BASHPID`; one ticker at a time; attempt arguments optional and tested both ways; `set +e` pinned by a test |
| security-validator | 3.5 | KILL, because the restore's ignored TERM would make a TERM stop hang; no `sleep` child; fds 7, 200, 201 closed; interval without leading zero; `--no-accessible` unsets the variables for children; the inherited `NO_COLOR` test |
| performance-optimizer | 3.5 | stop returns at once (no `sleep` to wait out, prototyped: 3 ms); budget test reshaped; no `$( )` per record; `pgrep` counts (at most 1, 0 with the flag, 0 from probe workers) |
| test-automation-qa | 3.5 | characterisation as PR 1's first commit; FIFO-gated ticker for exact line counts; `SECONDS` stub as a function from 0; pty feeding and CR stripping; full pinning; `UPDATE_FIXTURES` refused under CI; broken-stub check; negative regex case; `vpn status` and `vpn logs` captured |
| code-quality-analyzer | 3.5 | `if` instead of `&&` in `vpn_ask_yes_no`; one status-capture idiom for its callers; one record printer per table; `REPLY` kept (codebase convention) and copied at once; no `export -f`; ABOUTME on the new test |
| documentation-knowledge-manager | 4.2 | every success criterion traced; deviations X4–X5; README in each PR; §17 numbering; the handoff's `git add -f` and MD032 |

Not taken:

- **Write the ticker to stderr** (architecture). The approved PRD puts
  it on stdout, with the lines around it. Callers start it outside
  `$( )`, and stop never blocks.
- **Rename `vpn_strip_accessible_flag` and `_VPN_ACCESSIBLE_FLAG_HERE`**
  (code quality). The comment is updated instead, so #174's tests and
  docs keep their names.
- **Move `set -euo pipefail` out of `vpn-colors`** (architecture). That
  changes every script that sources it. `vpn-speedtest` is the only
  sourcer without `-e`, and it undoes it.

Re-review of v0.2:

| Agent | Score | Applied in v0.3 |
| --- | --- | --- |
| security-validator | 4.3 | the flag test as `^[01]$`, with a test that `--no-accessible` decides; elapsed from `SECONDS`; stop in `on_exit` and right after the restore's `timeout 60`; Linux and bash 4.1 named; tests for a pipe whose `:` exited and a start inside a function |
| code-quality-analyzer | 4.2 | `set +e` in the ticker (a `read -t` timeout returns over 128), with a test on the real wait; variables set before the loop; no ticker if the pipe can't open; `_state_accessible` as an `if`; the grep command written out; ShellCheck 0.12 in each PR |
| documentation-knowledge-manager | 4.6 | the test variable in §9; 35 seconds named as the default; PR 3's exit handlers in §1; X1–X2 marked for approval; this table |

## 11. Approval

Approved 2026-12-25 by Doctor Hubert (v0.3), including the wording changes
X1 and X2.
