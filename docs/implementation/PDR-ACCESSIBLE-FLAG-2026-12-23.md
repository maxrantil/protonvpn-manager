# PDR: `--accessible` on every command

**Document Version**: 0.1 (draft, for the six-agent review)
**Date**: 2026-12-23
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Draft
**PRD**: `docs/implementation/PRD-ACCESSIBLE-FLAG-2026-12-23.md` (approved 2026-12-23, v0.2)
**Issue**: #174

The PRD's open questions were decided as recommended:

- **Q1:** `NO_COLOR` alone keeps the symbols.
- **Q2:** detection moves to `vpn-utils` and runs only when nothing else
  decides, never as root.
- **Q3:** `VPN_ACCESSIBLE_MODE` is the main variable. `SCREEN_READER` and
  `SCREEN_READER_MODE` are accepted, and `0`, `false` and `no` mean off.
- **Q4:** no words in the normal output.
- **Q5:** two PRs under #174, Stage 1 first.

---

## 1. Summary

| Stage | Part | File | What changes |
| --- | --- | --- | --- |
| 1 | Bold colours | `src/vpn-colors` | `BOLD_RED`, `BOLD_GREEN`, `BOLD_YELLOW`, `BOLD_CYAN`, `BOLD_GRAY`, empty with `NO_COLOR` |
| 1 | Hard-coded codes | `src/vpn-connector`, `vpn-manager`, `vpn`, `vpn-utils` | each `\033[1;3Xm` becomes its variable, each `\033[0m` becomes `${NC}` |
| 1 | Tests | `tests/unit/test_color_output.sh` (new), `tests/fixtures/color/*.out` (new) | characterisation, written before the change; the grep for escape codes |
| 2 | The flag | `src/vpn` | strips `--accessible` before dispatch; resolves the mode once |
| 2 | The decision | `src/vpn-utils` | `vpn_accessible_resolve`, `vpn_accessible_mode`, detection moved from the connector |
| 2 | Marks | `src/vpn-colors` | `MARK_OK`, `MARK_FAIL`, `MARK_WARN`, `MARK_INFO`, `MARK_PROGRESS`: the symbol, or the bracketed word |
| 2 | Callers | `vpn-connector`, `vpn-manager`, `vpn-doctor`, `vpn-kill-switch`, `vpn`, `vpn-validators` | symbols through the marks; the connector and manager use `vpn_accessible_mode` |
| 2 | Tests | `tests/unit/test_accessible_mode.sh` (new) | the PRD's success criteria 4–7 |
| both | Docs | README, CHANGELOG, `vpn help`, the handoffs | §7 |

## 2. Findings that shape the design (code, 2026-12-23)

1. **Every hard-coded code is in a double-quoted `echo -e` or `echo -ne`**
   (checked with grep). Replacing the literal `\033[1;31m` with
   `${BOLD_RED}` in the same string keeps the bytes. The variable holds the
   same backslash sequence, and `echo -e` interprets it the same way.
2. **The codes in use:** `1;31`, `1;32`, `1;33`, `1;36` and `1;90` (bold),
   and `0m` (reset). `vpn-colors`' existing `RED` is `0;31`, so bold
   variables are needed for identical bytes.
3. **`vpn-colors` sets its variables when it is sourced,** from `NO_COLOR`.
   Every script sources it near its top. A child script inherits an
   exported `NO_COLOR` and sets empty variables itself.
4. **`src/vpn` sources `vpn-utils` at line 16 and `vpn-error-handler` (and
   with it `vpn-colors`) at line 39.** The flag must be handled between
   them, so that `NO_COLOR` is exported before the colours are set.
5. **Tests that constrain the change:**
   - `test_connection_feedback.sh` greps `announce_connection_status` for
     `echo -ne` and `\r`;
   - `test_exponential_backoff.sh` stubs `detect_accessibility_mode`;
   - `test_status_output.sh` extracts `show_status` and
     `show_status_accessible` with `sed` and sets `NO_COLOR`.
6. **Root paths:** the hooks and the watcher run `vpn-connector` and
   `vpn-manager` directly as root, not through `src/vpn`. `sudo` resets the
   environment.

## 3. Decisions

### D1 Stage 1: colour through `vpn-colors` (PRD R1)

- **`vpn-colors`** adds, in both branches of its `NO_COLOR` test:

  | Variable | Value (empty with `NO_COLOR`) |
  | --- | --- |
  | `BOLD_RED` | `'\033[1;31m'` |
  | `BOLD_GREEN` | `'\033[1;32m'` |
  | `BOLD_YELLOW` | `'\033[1;33m'` |
  | `BOLD_CYAN` | `'\033[1;36m'` |
  | `BOLD_GRAY` | `'\033[1;90m'` |

  They are exported with the others. `NC` stays `'\033[0m'`.
- **The conversion** is a scripted `sed`, run once, on the four files.
  Each literal code becomes its variable in braces. The diff is then read
  in full.
- **Each script that uses them must source `vpn-colors` before the first
  use:**
  - `vpn-connector` and `vpn-manager` already do (lines 124 and 56; uses
    above those lines are checked);
  - `vpn` through `vpn-error-handler`;
  - `vpn-utils` doesn't source it. Its one use (`clear_stale_vpn_state`)
    writes `${BOLD_YELLOW:-}` and `${NC:-}`, which are empty when no
    caller has set them.

### D2 Stage 1: characterisation, then the grep (PRD R1; success criteria 1–3)

TDD order:

1. **Before the conversion:** `tests/unit/test_color_output.sh` and a
   generator write the outputs below to `tests/fixtures/color/<name>.out`,
   with colour on. The test then passes against unchanged code.
   - `vpn help`;
   - `vpn list` (sandbox profiles);
   - the connector's visual progress (`announce_connection_status` for
     each stage, sourced);
   - `show_status`, through the harness `test_status_output.sh` uses,
     colour on;
   - a `vpn-error-handler` error;
   - `vpn-kill-switch status` with iptables stubbed;
   - `vpn-utils`' stale kill-switch line.
2. **The grep test, failing first:** no `\033[`, `\e[` or `\x1b` in `src/`
   outside `vpn-colors`. Comments are excluded.
3. **The conversion.** The fixtures must still match byte for byte, and
   with `NO_COLOR=1` none of those outputs has an ESC byte (checked with
   `od` on the raw bytes).

### D3 Stage 2: the flag (PRD R2)

In `src/vpn`, after `source vpn-utils` and before `source
vpn-error-handler`:

```bash
VPN_ACCESSIBLE_FLAG=""
unset VPN_ACCESSIBLE_RESOLVED
args=() after_dd=0
for arg in "$@"; do
    if ((after_dd == 0)) && [[ $arg == --accessible ]]; then
        VPN_ACCESSIBLE_FLAG=1
        continue
    fi
    [[ $arg == -- ]] && after_dd=1
    args+=("$arg")
done
set -- "${args[@]}"
vpn_accessible_resolve   # exports VPN_ACCESSIBLE_RESOLVED, and NO_COLOR=1 when on
```

- **Only the exact word `--accessible`.** Nothing after `--` is stripped.
  `--accessible=1` and `-a` stay arguments.
- **`unset VPN_ACCESSIBLE_RESOLVED` first:** a value left in the shell's
  environment never leaks in.
- **The `status` special case goes:** `vpn status --accessible` arrives as
  `status`, with the mode resolved.
- **`vpn --accessible` alone** reaches the default branch, which prints
  the usage.

### D4 Stage 2: one decision (PRD R3)

In `vpn-utils`:

- **`_vpn_accessible_value VAR`:** true for a variable set to anything but
  empty, `0`, `false` or `no` (in any case), false for those. It returns
  2 for an unset variable.
- **`vpn_accessible_resolve`** sets and exports `VPN_ACCESSIBLE_RESOLVED`
  (1 or 0). It checks, in order, and stops at the first that decides:
  1. `VPN_ACCESSIBLE_FLAG`: 1;
  2. `VPN_ACCESSIBLE_MODE`, `SCREEN_READER`, `SCREEN_READER_MODE`: the first
     variable that is set decides, either way. `=0` means off and stops
     detection;
  3. as root (`EUID` 0): 0, with no detection;
  4. detection (the connector's code, moved):
     - `gsettings ... screen-reader-enabled`, under `timeout 2`;
     - `pgrep -x orca`, then `pgrep -x fenrir`;
     - `${TERM:-} == linux` with `brltty` installed.
  5. otherwise 0.

  When the result is 1, it exports `NO_COLOR=1`.
- **`vpn_accessible_mode`** returns `VPN_ACCESSIBLE_RESOLVED` if it is
  set. Otherwise it calls `vpn_accessible_resolve`, without exporting
  `NO_COLOR` (that covers `vpn-connector` or `vpn-manager` run directly).
- **The callers:**
  - `vpn-connector`'s `detect_accessibility_mode` becomes a one-line
    wrapper around `vpn_accessible_mode` (finding 5);
  - `vpn-manager`'s `show_status` uses `vpn_accessible_mode` instead of
    its own two variables.
- **`NO_COLOR` alone no longer makes the connector accessible** (Q1). It
  keeps the symbols, and the spinner without colour.

### D5 Stage 2: marks (PRD R4)

`vpn-colors` sets, when it is sourced:

| Variable | Normal | `VPN_ACCESSIBLE_RESOLVED=1` |
| --- | --- | --- |
| `MARK_OK` | `✓` | `[SUCCESS]` |
| `MARK_FAIL` | `✗` | `[ERROR]` |
| `MARK_WARN` | `⚠` | `[WARNING]` |
| `MARK_WARN_EMOJI` | `⚠️` | `[WARNING]` |
| `MARK_INFO` | `ℹ` | `[INFO]` |
| `MARK_PROGRESS` | `⟳` | `[PROGRESS]` |

- **The symbols are replaced in the commands of success criterion 4:**
  `vpn-manager` (status, list, kill-switch messages), `vpn-doctor`,
  `vpn-kill-switch`, `vpn`, `vpn-validators`, and the connector's lines
  outside `announce_connection_status`.
- **Normally the bytes are the same,** checked by the Stage 1 fixtures,
  extended with a `vpn doctor --no-network` capture.
- **`announce_connection_status`** keeps its two branches: the accessible
  one already prints the bracketed lines, and the visual one is unchanged
  (finding 5).
- **No carriage return in accessible mode:** the only one is in that
  visual branch, which accessible mode never takes.

### D6 Stage 2: where it doesn't apply (PRD R5)

- **Hooks and the watcher** don't go through `src/vpn`, so there's no flag.
  As root, `vpn_accessible_resolve` never detects (D4 step 3), so they
  print as today unless a variable is set in their environment, which it
  isn't.
- **`sudo` children:** their environment is reset, and their output is
  unchanged (`tunnel-watch stop` prints one line).
- **Unchanged:** logs (`log_message`, `log_vpn_event` write no colour
  today), state files and exit statuses.

## 4. Security

- **No new privilege, files or input surface.** The flag is a word
  compared exactly. The variables are read only as on or off.
- **Detection** runs `gsettings` and `pgrep`, as the connector does today,
  now under `timeout 2`, and never as root. A user's `PATH` can't make root
  run them.
- **`NO_COLOR` and the marks** affect printing only.

## 5. Performance

- **Stage 1:** a variable expansion instead of a literal, no cost.
- **Stage 2:** at most one `gsettings` (now bounded to 2 s) and two
  `pgrep` per `vpn` run, only when no flag or variable decides. Today the
  connector runs them per progress line. Child scripts reuse
  `VPN_ACCESSIBLE_RESOLVED`.

## 6. Testing

**Stage 1** (`tests/unit/test_color_output.sh`, registered):

1. The fixtures (D2) are compared byte for byte, colour on.
2. With `NO_COLOR=1`, the same outputs have no ESC byte (`od -c` or a `$'\e'`
   test on the raw bytes).
3. The grep: no `\033[`, `\e[` or `\x1b` in `src/` outside `vpn-colors`.

**Stage 2** (`tests/unit/test_accessible_mode.sh`, registered):

4. **Stripping:**
   - `--accessible` first, middle and last is removed;
   - after `--` it is kept;
   - `--accessible=1` and `-a` are kept;
   - `vpn --accessible` alone gives the usage.

   Checked with the connector and manager stubbed to print their
   arguments.
5. **Routing:**
   - `vpn connect se --accessible` gives the connector `se`;
   - `vpn kill-switch --accessible on` gives the kill switch `enable`;
   - `vpn connect se --kill-switch --accessible` keeps the kill switch.
6. **Values:**
   - `VPN_ACCESSIBLE_MODE`, `SCREEN_READER` and `SCREEN_READER_MODE` each
     with `1` and `yes`: on;
   - with `0`, `false`, `FALSE`, `no` and empty: off;
   - `=0` stops detection: a `pgrep` shim that would say "orca runs" is
     never called;
   - as root (`unshare -r`): no detection.
7. **Detection:** with no flag or variable, a `pgrep` shim reporting
   `orca` turns it on, and `gsettings` is bounded.
8. **Leaks:** `VPN_ACCESSIBLE_RESOLVED=1` left in the environment is
   ignored by `src/vpn`.
9. **Output in accessible mode** (raw bytes): no ESC, no U+2500 to U+257F,
   no carriage return, none of `✓ ✗ ⟳ ⚠ ℹ` (with `⚠️`). Run on:
   - `vpn help`, `list`, `state`, `doctor --no-network`;
   - `kill-switch status` (stubbed iptables);
   - `status`, through the status harness;
   - the connector's progress (`announce_connection_status` sourced, with
     `VPN_ACCESSIBLE_RESOLVED=1`).
10. **Normal output:** the Stage 1 fixtures still match.
11. **Unchanged:** `test_status_output.sh`, `test_connection_feedback.sh`
    and `test_exponential_backoff.sh` pass without edits.

## 7. Delivery and docs

- **Stage 1 PR:**
  - CHANGELOG, Fixed: "`NO_COLOR` is honoured by every command";
  - its handoff.
- **Stage 2 PR:**
  - `vpn help`: a "Global options" block with `--accessible` and the
    variables;
  - README: the accessibility line rewritten (the flag, the variables,
    detection, what changes);
  - CHANGELOG, Added: the flag. Changed: "`NO_COLOR` alone no longer
    switches the connector to text-only progress";
  - its handoff.
- **No live test is needed:** none of this touches the network or root.
  One optional manual check: Orca reads `vpn --accessible connect se`.

## 8. Deviations from the PRD

None.

## 9. Requirement trace

| PRD | PDR | Tests (§6) |
| --- | --- | --- |
| R1 colour through vpn-colors | D1, D2 | 1–3 |
| R2 the flag | D3 | 4, 5 |
| R3 one decision | D4 | 6–8 |
| R4 accessible output | D5 | 9, 10 |
| R5 where it doesn't apply | D6 | 6 (root) |
| R6 help and docs | §7 | 9 (help) |
| Success criteria 1–3 | D2 | 1–3 |
| Success criteria 4–7 | D3–D5 | 4–11 |

## 10. Agent Review

Pending.

## 11. Approval

Pending Doctor Hubert's approval.
