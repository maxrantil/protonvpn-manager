# PDR: `--accessible` on every command

**Document Version**: 0.3 (revised after the review and the re-review; approved)
**Date**: 2026-12-23
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-23 by Doctor Hubert (v0.3), with deviations X1–X3
**PRD**: `docs/implementation/PRD-ACCESSIBLE-FLAG-2026-12-23.md` (approved 2026-12-23, v0.2)
**Issue**: #174

The PRD's open questions were decided as recommended:

- **Q1:** `NO_COLOR` alone keeps the symbols.
- **Q2:** detection is kept, runs only when nothing else decides, and
  never as root.
- **Q3:** `VPN_ACCESSIBLE_MODE` is the main variable. `SCREEN_READER` and
  `SCREEN_READER_MODE` are accepted, and `0`, `false` and `no` mean off.
- **Q4:** no words in the normal output.
- **Q5:** two PRs under #174, Stage 1 first.

---

## 1. Summary

| Stage | Part | File | What changes |
| --- | --- | --- | --- |
| 1 | Bold colours | `src/vpn-colors` | `BOLD_RED`, `BOLD_GREEN`, `BOLD_YELLOW`, `BOLD_CYAN`, `BOLD_GRAY`, empty with `NO_COLOR` |
| 1 | Hard-coded codes | `src/vpn-connector`, `vpn-manager`, `vpn`, `vpn-utils` | each `\033[1;3Xm` becomes its variable, each `\033[0m` `${NC}` (130 and 130) |
| 1 | Tests | `tests/unit/test_color_output.sh` (new), `tests/fixtures/color/` (new), `.gitattributes` | characterisation before the change; the grep for escape codes |
| 2 | The decision | `src/vpn-colors` | `vpn_accessible_resolve` and `vpn_accessible_mode`, run when it is sourced, then the colours and the marks |
| 2 | The flag | `src/vpn` | `vpn_strip_accessible_flag` before `vpn-colors` is sourced |
| 2 | Marks | `src/vpn-colors` | `MARK_*`: the symbol, or the bracketed word; `print_title` without its underline in accessible mode |
| 2 | Callers | `vpn-connector`, `vpn-manager`, `vpn-doctor`, `vpn-kill-switch`, `vpn`, `vpn-validators` | about 56 lines with symbols use the marks; the connector and manager ask `vpn_accessible_mode` |
| 2 | Tests | `tests/unit/test_accessible_mode.sh` (new) | the PRD's success criteria 4–7 |
| both | Docs | README, CHANGELOG, `vpn help`, the handoffs | §7 |

## 2. Findings that shape the design (code, 2026-12-23)

1. **Every hard-coded code is in a double-quoted `echo -e` or `echo -ne`.**
   There are none in single quotes, `printf`, heredocs, or as `\e[` or
   `\x1b`, and none in other `src/` files. Replacing the literal
   `\033[1;31m` with `${BOLD_RED}` in the same string keeps the bytes.
2. **The codes in use:**
   - bold: `1;31` (41), `1;32` (25), `1;33` (49), `1;36` (14), `1;90` (1);
   - the reset `0m` (130).

   `vpn-colors`' `RED` is `0;31`, so bold variables are needed.
3. **Every script that prints sources `vpn-colors` before its first
   output.** None prints a code before sourcing it:
   - `vpn` through `vpn-error-handler` (line 39);
   - the connector at line 124;
   - the manager at line 56;
   - `vpn-doctor` and `vpn-kill-switch` before `vpn-utils`.

   **So `vpn-colors` is where the mode is decided.** It is the one file all
   of them load early, and it needs nothing else. It also runs
   `set -euo pipefail` when sourced, so its code must be safe under it.
4. **Root paths:**
   - `50-vpn-sleep` runs `vpn disconnect` as root, so `src/vpn` runs as
     root;
   - the dispatcher, `vpn-recovery` and the watcher run `vpn-connector`
     and `vpn-manager` directly as root;
   - `sudo` resets the environment.
5. **Today's detection runs per call.** The connector calls
   `detect_accessibility_mode` per progress line and on every 1 s tick of
   its wait loop (lines 1507, 1520). It forks `gsettings` and two `pgrep`
   each time, about 90 forks for a 30 s connect.
6. **Tests that constrain the change:**
   - `test_connection_feedback.sh` greps `announce_connection_status` for
     `echo -ne` and `\r`;
   - `test_exponential_backoff.sh` stubs `detect_accessibility_mode`;
   - `test_status_output.sh` forces `NO_COLOR` and empty colour variables,
     so it can't capture colour.
7. **Other marks:** `○` (`vpn-manager`) and `⚠` in two forms (`⚠️` with
   the emoji selector, and plain `⚠`).

## 3. Decisions

### D1 Stage 1: colour through `vpn-colors` (PRD R1)

- **`vpn-colors`** adds, in both branches of its `NO_COLOR` test, and
  exports them, not read-only (it is sourced twice in some paths):

  | Variable | Value (empty with `NO_COLOR`) |
  | --- | --- |
  | `BOLD_RED` | `'\033[1;31m'` |
  | `BOLD_GREEN` | `'\033[1;32m'` |
  | `BOLD_YELLOW` | `'\033[1;33m'` |
  | `BOLD_CYAN` | `'\033[1;36m'` |
  | `BOLD_GRAY` | `'\033[1;90m'` |

- **The conversion:** `sed -i -E`, one anchored substitution per code, on
  the four files (not `vpn-colors`). Then:
  - `grep -c '\\033\['` is 0 in them;
  - 130 `${NC}`;
  - `git diff` shows only substitutions.
- **`vpn-utils`'** one use (`clear_stale_vpn_state`) writes
  `${BOLD_YELLOW:-}` and `${NC:-}`. Its callers have all sourced
  `vpn-colors`, and its fixture sources `vpn-colors` first.

### D2 Stage 1: characterisation, then the grep (PRD R1; success criteria 1–3)

**One capture function** writes every output to a directory:
`capture_all <dir>`.

- **The fixtures** are its output in `tests/fixtures/color/`, written only
  with `UPDATE_FIXTURES=1`. A normal run captures to a temp directory and
  compares with `diff -r`.
- **The environment is pinned:**
  - `env -i`, fixed `PATH` with stubs first;
  - `HOME` and the `XDG_*` directories in a temp directory;
  - `VPN_CONFIG_DIR`, `TERM=dumb`, `COLUMNS=80`, `LC_ALL=C.UTF-8`,
    `TZ=UTC`;
  - the temp path is replaced with a fixed token before comparing.
- **Each fixture** must be non-empty and hold at least one ESC byte. That
  guards against a broken stub.
- **`.gitattributes`:** `tests/fixtures/color/* -text`, so the
  whitespace hooks leave the raw bytes alone.

**The outputs:**

| Output | How |
| --- | --- |
| `vpn help` | `src/vpn help` |
| `vpn list` | sandbox profiles |
| connector progress | `announce_connection_status`, sourced, each stage |
| connector messages | `list_profiles` and the "blocked" messages, sourced, with stubs |
| `show_status` | a copy of `test_status_output.sh`'s harness, colour on, `date` stubbed |
| an error | `vpn-error-handler`'s error function |
| `vpn kill-switch status` | `test_kill_switch.sh`'s sandbox (`unshare -r` where needed) |
| `vpn-utils`' stale kill-switch line | `vpn-colors` sourced first |
| `vpn doctor --no-network` | no byte fixture (versions and counts vary); colour present, then absent with `NO_COLOR` |

**TDD order:**

1. The fixtures are written from today's code, and the test passes.
2. **The grep test, failing first:**
   `grep -nE '\\033\[|\\e\[|\\x1[bB]|\\u001[bB]'` over `src/*`, minus
   `vpn-colors` and lines whose first non-blank character is `#`. Its
   current hits (the 130 lines) are the red evidence, kept in the handoff.
3. **The conversion,** with the fixtures matching byte for byte.
4. **With `NO_COLOR=1`,** none of the outputs has an ESC byte:
   `LC_ALL=C grep $'\x1b'` on raw bytes, with a positive control that the
   check fails on a known-bad string.

### D3 Stage 2: the decision, in `vpn-colors` (PRD R3)

**When `vpn-colors` is sourced,** before it sets any colour, it calls
`vpn_accessible_resolve`. That function decides eagerly, in the script's
top-level shell, never lazily in a subshell, and exports the result.

**Reusing a parent's decision:**

- **Not root:** an exported `VPN_ACCESSIBLE_RESOLVED` from the parent
  `vpn` is reused, and nothing is decided again.
- **Root:** an inherited decision is ignored unless the parent is a root
  `src/vpn` that handed it down: `VPN_ACCESSIBLE_PARENT` equals `$PPID`.
  So an exported `VPN_ACCESSIBLE_RESOLVED=1` (or `VPN_ACCESSIBLE_MODE=1`)
  from a user's run can't reach a root hook through `sudo -E` or an
  inherited environment.

**The rule (PRD R3):**

1. **The flag:** `_VPN_ACCESSIBLE_FLAG_HERE=1`, a shell variable that
   `src/vpn` sets in its own process and never exports: on.
2. **As root (`EUID` 0):** off. The three variables and detection are
   ignored there, so hooks and `sudo` children print as today (PRD R5).
   Only the flag in the same process (`sudo vpn --accessible`), or a
   decision handed down by that root `src/vpn`, turns it on for root.
3. **The variables** `VPN_ACCESSIBLE_MODE`, `SCREEN_READER`,
   `SCREEN_READER_MODE`:
   - if any is on (set to anything but empty, `0`, `false` or `no`, in any
     case): on;
   - else if any is explicitly off (`0`, `false`, `no`): off, and no
     detection;
   - empty or unset: not decided.
4. **Detection** (moved from the connector):
   - `gsettings ... screen-reader-enabled`, only if `gsettings` exists and
     `DBUS_SESSION_BUS_ADDRESS` is set, under `timeout 1` (only if
     `timeout` exists);
   - one `pgrep -x 'orca|fenrir'`;
   - `${TERM:-} == linux` with `brltty` installed.
5. **Otherwise:** off.

**When the result is on:**

- `VPN_ACCESSIBLE_RESOLVED=1`, `VPN_ACCESSIBLE_MODE=1` (as PRD R2 says, for
  any child reading it) and `NO_COLOR=1` are exported;
- as root, `VPN_ACCESSIBLE_PARENT=$$` is exported too, so that root
  children of this `src/vpn` reuse the decision;
- if detection decided, one line goes to stderr, once per run: `[INFO]
  Accessible output is on (screen reader detected); VPN_ACCESSIBLE_MODE=0
  turns it off`.

**When off:** `VPN_ACCESSIBLE_RESOLVED=0` is exported, and the user's own
`NO_COLOR` is left as it was.

**Errexit-safe:**

- every check is inside `if` or `||`;
- `vpn_accessible_resolve` ends with `return 0`;
- `${VAR:-}` throughout.

**The interface:**

- **`vpn_accessible_mode`:** true if `VPN_ACCESSIBLE_RESOLVED` is 1. It
  never detects, since the decision is made when `vpn-colors` is sourced.
- **The connector's `detect_accessibility_mode`** becomes a wrapper around
  it. The test that stubs the old name keeps working, and the wait loop
  costs a variable test per tick.
- **The manager's `show_status`** uses `vpn_accessible_mode`.
- **Compatibility:** `NO_COLOR` alone no longer makes the connector
  accessible (Q1). `VPN_ACCESSIBLE_MODE=0` no longer means on (today any
  non-empty value does). Both go in the CHANGELOG.

### D4 Stage 2: the flag (PRD R2)

`vpn_strip_accessible_flag` is defined in `src/vpn` and called after
`source vpn-utils` and the root block, before `source vpn-error-handler`
(which sources `vpn-colors`):

```bash
# Removes every exact --accessible (none after --), sets _VPN_ACCESSIBLE_FLAG_HERE;
# the kept arguments are in VPN_ARGS
vpn_strip_accessible_flag() {
    local arg after_dd=0
    VPN_ARGS=()
    for arg in "$@"; do
        if ((after_dd == 0)) && [[ $arg == --accessible ]]; then
            _VPN_ACCESSIBLE_FLAG_HERE=1
            continue
        fi
        if [[ $arg == -- ]]; then
            after_dd=1
        fi
        VPN_ARGS+=("$arg")
    done
    return 0
}
unset VPN_ACCESSIBLE_RESOLVED VPN_ACCESSIBLE_PARENT _VPN_ACCESSIBLE_FLAG_HERE
vpn_strip_accessible_flag "$@"
set -- "${VPN_ARGS[@]}"   # bash 5: an empty array is fine under set -u
```

(`vpn_strip_accessible_flag` sets `_VPN_ACCESSIBLE_FLAG_HERE=1`, not
exported.)

- **`unset` first:** a value left in the shell's environment never leaks
  in, and `src/vpn` always decides afresh.
- **Exact match only:** `--accessible=1` and `-a` stay arguments. After
  `--`, `--accessible` is kept, and the command treats it as an argument
  (e.g. the connect loop takes it as a country, as any unknown word).
- **The `status` special case goes:** `vpn status --accessible` and
  `vpn s --accessible` arrive as `status`, with the mode on.
- **`vpn --accessible` alone** reaches the default branch, which prints
  the usage.

### D5 Stage 2: marks (PRD R4; deviation X1)

`vpn-colors` sets, after the decision:

| Variable | Normal | Accessible |
| --- | --- | --- |
| `MARK_OK` | `✓` | `[SUCCESS]` |
| `MARK_FAIL` | `✗` | `[ERROR]` |
| `MARK_WARN` | `⚠` | `[WARNING]` |
| `MARK_WARN_EMOJI` | `⚠️` | `[WARNING]` |
| `MARK_INFO` | `ℹ` | `[INFO]` |
| `MARK_PROGRESS` | `⟳` | `[PROGRESS]` |
| `MARK_NONE` | `○` | `[NONE]` |

- **Where:** the 56 lines with these symbols (a grep in the PR lists them)
  use the marks.
- **Normally the bytes are the same,** by the Stage 1 fixtures, which are
  captured before Stage 2's edits. That includes a doctor capture with
  fixed stubs for the mark lines.
- **`vpn-utils` and `vpn-validators`** use `${MARK_*:-<symbol>}`, since they
  can be sourced alone.
- **`print_title`** in accessible mode prints the title alone: no `=`
  underline, no box.
- **`announce_connection_status`** keeps its two branches. The accessible
  one prints the bracketed lines. The visual one, with its carriage
  return, is never taken in accessible mode.

### D6 Stage 2: where it doesn't apply (PRD R5)

- **Root:** the three variables and detection are ignored (D3 step 2), so:
  - `50-vpn-sleep`'s `vpn disconnect`;
  - the dispatcher's and the watcher's direct calls;
  - `vpn-recovery`;

  all print as today, even if a variable reaches them (`sudo -E`, an
  inherited environment).
- **`sudo vpn --accessible ...`:** the flag still works.
- **`sudo` children of a user's run** (`tunnel-watch stop`): their
  environment is reset, and their one line prints as today.
- **Logs:** `log_message` and `log_vpn_event` contain no symbols or colour
  today, and the marks aren't used in them. A test checks a `log_message`
  line is the same in both modes.
- **Unchanged:** state files, the watcher's state, exit statuses.

## 4. Security

- **No new privilege, files or input.** The flag is compared exactly. The
  variables are read as on or off only.
- **Root ignores the user's environment for this** (D3 step 2). A user
  variable can't change what a root hook prints or logs.
- **Detection** runs `gsettings` and `pgrep` as the user only, bounded by
  `timeout 1`.
- **Exports:** `NO_COLOR`, `VPN_ACCESSIBLE_MODE` and
  `VPN_ACCESSIBLE_RESOLVED` reach the run's children (openvpn, the
  speedtest). That is intended: they affect only printing. When the mode
  is off, `NO_COLOR` is left as the user set it.

## 5. Performance

- **Today:** about 90 detection forks per 30 s connect (finding 5).
- **After:** at most one `gsettings` (only with a session bus, bounded to
  1 s) and one `pgrep` per `vpn` run, and none when a flag or variable
  decides. Children reuse the exported decision. The connector's wait loop
  tests a variable.
- **Budget:** `vpn state` stays under 0.2 s with detection stubbed (it was
  0.05 s), and a test counts detection forks across a stubbed connect: at
  most 2.

## 6. Testing

Both test files are registered in `tests/unit_tests.sh`. They use `pgrep`,
`gsettings` and `timeout` stubs first on `PATH`, so the host's real
screen reader can't change results. Each stub appends its name and
arguments to a calls file, which the fork-count and "never runs" checks
read.

**Stage 1** (`tests/unit/test_color_output.sh`):

1. The fixtures match (D2), each non-empty and with ESC bytes.
2. With `NO_COLOR=1`: no ESC byte in any output, the doctor's included
   (with a positive control).
3. The grep (D2) finds nothing.

**Stage 2** (`tests/unit/test_accessible_mode.sh`):

4. **Stripping** (`vpn_strip_accessible_flag` directly, and through
   `src/vpn` with the connector, manager and kill switch stubbed to print
   their arguments):
   - first, middle and last positions;
   - kept after `--`;
   - `--accessible=1` and `-a` kept;
   - `vpn --accessible` gives the usage.
5. **Routing:**
   - `vpn connect se --accessible` gives the connector `se`;
   - `vpn kill-switch --accessible on` makes `src/vpn` call the kill switch
     with `enable`;
   - `vpn connect se --kill-switch --accessible` keeps the kill switch;
   - `vpn status --accessible` and `vpn s --accessible` give the plain
     status;
   - `vpn profiles restore --accessible x`, `vpn speedtest --report
     --accessible` and `vpn state clean --accessible --dry-run` don't see
     the flag.
6. **Values:**
   - each variable at `1` and `yes`: on;
   - at `0`, `false`, `FALSE`, `no`: off, and the `pgrep` stub never runs;
   - empty: not decided, so detection runs;
   - `VPN_ACCESSIBLE_MODE=0 SCREEN_READER=1`: on (any on wins).
7. **Root** (`unshare -r`):
   - `SCREEN_READER=1`, or the `pgrep` stub saying orca: off, output as
     today;
   - `VPN_ACCESSIBLE_RESOLVED=1`, `VPN_ACCESSIBLE_MODE=1` and
     `_VPN_ACCESSIBLE_FLAG_HERE=1` in the environment of a direct
     connector or manager run: off, output as today. A stale
     `VPN_ACCESSIBLE_PARENT` that isn't `$PPID` is ignored too;
   - `src/vpn --accessible` as root: on, and its root children reuse the
     decision.
8. **Detection:**
   - the `pgrep` stub reporting orca turns it on, with the one stderr
     notice;
   - `gsettings` runs only with `DBUS_SESSION_BUS_ADDRESS` set, under
     `timeout` (recorded by the stub);
   - unset `TERM` under `set -u` is fine;
   - across a stubbed connect, at most 2 detection forks.
9. **Agreement:**
   - `SCREEN_READER=1 vpn-connector ...` and `vpn-manager status` run
     directly: colours off, marks words, `vpn_accessible_mode` true;
   - a `VPN_ACCESSIBLE_RESOLVED=1` in the environment is ignored by
     `src/vpn`, and an inherited `NO_COLOR=1` alone doesn't make marks
     words;
   - with the mode off, `NO_COLOR` isn't exported by `vpn-colors`.
10. **Accessible output,** on raw bytes, stdout and stderr:
    - none of:
      - ESC;
      - U+2500 to U+257F (bytes E2 94 80 to E2 95 BF);
      - a carriage return;
      - `✓ ✗ ⟳ ⚠ ℹ ○`, U+FE0F, `•`, `→`, `…`, `—`;
      - a run of 4 or more of `= - _ *`;
    - with a positive control;
    - on:
      - `vpn help`, `list`, `state`, `doctor --no-network`;
      - `kill-switch status`;
      - `status` (the status harness);
      - the connector's progress.
11. **Normal output:** the Stage 1 fixtures still match.
12. **Help:** `vpn help` names `--accessible`, `VPN_ACCESSIBLE_MODE`,
    `SCREEN_READER` and `SCREEN_READER_MODE`.
13. **Logs:** a `log_message` line is the same with the mode on and off.
14. **Unchanged:** `test_status_output.sh`, `test_connection_feedback.sh`
    and `test_exponential_backoff.sh` pass without edits.

Style: ShellCheck 0.12 `-S warning` and shfmt `-i 4 -ci -sr` on every
edited and new file.

## 7. Delivery and docs

| Stage | File | Change | Checked by |
| --- | --- | --- | --- |
| 1 | CHANGELOG | Fixed: "`NO_COLOR` is honoured by every command" | review |
| 1 | `docs/implementation/SESSION-HANDOFF-174-color-2026-12-23.md` | the handoff, with the grep's red evidence (`git add -f`, linted first) | CI handoff check |
| 2 | `vpn help` | a "Global options" block after the usage line: `--accessible`, the variables, how to turn it off | test 12 |
| 2 | README | the accessibility line (which documents `SCREEN_READER=1`) replaced by a "Screen reader use" section: the flag, the main variable and the accepted ones, any-on-wins, `0`/`false`/`no` off, detection and its notice, root and `sudo`, an example | review |
| 2 | CHANGELOG | Added: the flag. Fixed: `vpn connect se --accessible` no longer takes the flag as a country. Changed: `NO_COLOR` alone keeps the symbols and the progress line; `VPN_ACCESSIBLE_MODE=0` means off | review |
| 2 | `docs/implementation/SESSION-HANDOFF-174-accessible-2026-12-23.md` | the handoff | CI handoff check |
| 2 | MACHINE-VALIDATION | an optional Orca checklist: `vpn --accessible status`, `list`, `connect se`, `state` read aloud in order | manual |

## 8. Deviations from the PRD

- **X1.** Marks are variables set when `vpn-colors` is sourced, not a
  helper function (PRD R4 says "one helper"). There's no fork per use, and
  they follow the same decision as the colours.
- **X2.** Root ignores the three variables and detection; only the flag
  counts (PRD R3 lists them without a root rule). PRD R5 asks for hooks
  "as today", and this guarantees it even when a variable reaches root.
- **X3.** Accessible mode also drops `print_title`'s `=` underline, and
  prints a one-line notice when detection decided. Both follow PRD R4's
  "plain text": an underline is read as "equals equals …", and a mode
  switched on silently can't be found.

## 9. Requirement trace

| PRD | PDR | Tests (§6) |
| --- | --- | --- |
| R1 colour through vpn-colors | D1, D2 | 1–3 |
| R2 the flag | D4 | 4, 5 |
| R3 one decision | D3 | 6–9 |
| R4 accessible output | D5 | 10, 11 |
| R5 where it doesn't apply | D6 | 7, 13 |
| R6 help and docs | §7 | 12 |
| Success criteria 1–3 | D2 | 1–3 |
| Success criteria 4–7 | D3–D5 | 4–14 |

## 10. Agent Review (2026-12-23, v0.1)

| Agent | Score | Applied in v0.2 |
| --- | --- | --- |
| architecture-designer | 3.5 | the decision in `vpn-colors`, so the marks, the colours and `vpn_accessible_mode` agree in a script run directly; `VPN_ACCESSIBLE_MODE` exported; the flag function errexit-safe |
| security-validator | 3.5 | `50-vpn-sleep` runs `src/vpn` as root (finding 4); root ignores the variables and detection (X2); log test |
| performance-optimizer | 3.5 | resolved eagerly at source time, never in a subshell; one `pgrep`; `gsettings` only with a session bus, `timeout 1`; budget and fork-count test |
| test-automation-qa | 3.5 | pinned environment, one capture function, `UPDATE_FIXTURES`, non-empty and ESC checks; a colour status harness; doctor without a byte fixture; kill-switch sandbox; precise grep with red evidence; positive controls |
| code-quality-analyzer | 3.8 | marks ordering; `vpn-utils` fixture sources `vpn-colors`; not read-only; helpers errexit-safe; anchored `sed` and counts; `○`; `.gitattributes` |
| documentation-knowledge-manager | 4.2 | any-on-wins as PRD R3 says; empty means undecided; deviations X1–X3; kill-switch routing words; a help test; handoff names |
| ux-accessibility-i18n-agent | 3.5 | the separator underline (X3); the detection notice (X3); the deny list (separators, `•`, `→`, `…`, `—`, U+FE0F), on stderr too; README section; Orca checklist |

The accessibility review also asks for five things outside the approved
PRD:

- tables in `vpn list`, `state`, `speedtest` and `best` as labelled lines;
- units spelled out;
- plain prompt wording instead of `[y/N]`;
- a progress line every N seconds during long waits;
- a `--no-accessible` flag.

These are listed for Doctor Hubert's decision (§11).

Re-review of v0.2:

| Agent | Score | Applied in v0.3 |
| --- | --- | --- |
| security-validator | 4.3 | as root, an inherited decision is reused only when handed down by a root `src/vpn` parent (`VPN_ACCESSIBLE_PARENT` is `$PPID`); the flag is a shell variable, not exported; test 7 covers inherited variables as root |
| code-quality-analyzer | 4.5 | the same root rule; plain `set -- "${VPN_ARGS[@]}"`; stubs record their calls in a file |

## 11. Implementation notes

**Stage 1 (2026-12-23):**

- **Fixtures (D2):** five real outputs:
  - `vpn help`;
  - `show_status`;
  - the connector's progress (`announce_connection_status`);
  - `list_profiles`;
  - the auto-reconnect and dead-peer config messages.

  `vpn-kill-switch` and `vpn-error-handler` have no hard-coded codes (they
  already use `vpn-colors`), so they have nothing to characterise. The
  identical bytes elsewhere rest on four checks instead of a fixture per
  path (the codes are spread over about 35 functions):
  - `BOLD_*` and `NC` are exactly the old literals;
  - no literal is left;
  - every use is in a double-quoted `echo -e`, where the variable expands
    to the same bytes;
  - a one-time check in the PR: master with the same substitution applied
    equals the new files, for all four files.
- **Counts:** 74 + 48 + 7 + 1 = 130 resets became `${NC}`; no literal is
  left.
- **Pre-commit:** `trailing-whitespace`, `end-of-file-fixer` and
  `mixed-line-ending` skip `tests/fixtures/`. The progress fixture has
  real carriage returns and trailing spaces. `.gitattributes` marks them
  `-text`.
- **Red evidence:** before the conversion, the grep found 130 lines, and
  the `NO_COLOR` and `BOLD_*` checks failed. 13 of 17 passed.

**Stage 2 (2026-12-23):**

- **The flag's own variable** (`_VPN_ACCESSIBLE_FLAG_HERE`) counts only
  when it isn't exported (`${var@a}` has no `x`). An exported one came from
  the environment, so a root process can't be steered with it either.
- **`MARK_BULLET`:** `•` normally, `-` in accessible output, for the
  doctor's recommendations. It wasn't in D5's table.
- **Lines left with their symbol:** the visual status lines that already
  carry a word tag (`[OK] ✓ VPN Status`, `[WARN] ⚠ ...`), and
  `announce_connection_status`' visual branch. They print only in the
  visual output: accessible `vpn status` uses the plain report, and the
  connector the bracketed lines.
- **`MARK_WARN_EMOJI`** carries its own trailing space, so `⚠️  X` keeps
  its two spaces normally and becomes `[WARNING] X`.
- **`show_status`** checks `declare -F vpn_accessible_mode` first, so the
  tests that extract it without `vpn-colors` keep working.
- **`test_wireguard_connect.sh`:** its accessible status check now sets
  `VPN_ACCESSIBLE_MODE` before sourcing `vpn-manager`, as a real
  `VPN_ACCESSIBLE_MODE=1 vpn status` does. The decision is made when
  `vpn-colors` is sourced, not per call.
- **The help fixture** gained the "Global options" block, and nothing
  else in it changed. The other four fixtures are unchanged, so the marks
  print the same bytes normally.
- **Review of the code:**

  | Agent | Score | Applied |
  | --- | --- | --- |
  | code-quality-analyzer | 3.8 | must-fix: as root the decision reached only the direct child; the reuse branch now hands it on (`VPN_ACCESSIBLE_PARENT=$$`), with a three-level test. Also: the doctor's `⊘` and the profile list's `→` (`MARK_SKIP`, `MARK_ARROW`); a note that marks hold no `%` or backslash |
  | security-validator | 4.0 | no must-fix. The same hand-down; the `PARENT` check described as a convenience, not a trust boundary; README notes that every exact `--accessible` before `--` is the flag |

## 12. Approval

Approved 2026-12-23 by Doctor Hubert (v0.3), with deviations X1–X3. The
accessibility review's further items (§10) went into follow-up issue #403.
