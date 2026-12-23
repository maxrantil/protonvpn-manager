# PRD: `--accessible` on every command

**Document Version**: 0.2 (revised after agent review; approved)
**Date**: 2026-12-23
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-23 by Doctor Hubert (v0.2), with the recommended answers to Q1–Q5
**Issue**: #174

---

## 1. Executive Summary

### Problem Statement

Screen-reader users get plain output from one command only.

**`--accessible` works only as `vpn status --accessible`.** `src/vpn`
checks `$2` of `status` and sets `VPN_ACCESSIBLE_MODE=1` for that call.
Elsewhere the flag is just another argument:

- `vpn connect se --accessible` takes `--accessible` as the country (the
  argument loop in `src/vpn` keeps the last word that isn't an option);
- `vpn kill-switch on --accessible` passes it on to `enable`.

**The variables don't agree:**

| Script | Reads |
| --- | --- |
| `vpn-connector` | `VPN_ACCESSIBLE_MODE` or `SCREEN_READER_MODE` |
| `vpn-manager` | `VPN_ACCESSIBLE_MODE` or `SCREEN_READER` |
| README | documents `SCREEN_READER=1` |

So the documented variable doesn't change `vpn connect`'s output.

**Most colour ignores `NO_COLOR`.** These scripts print colour codes
directly, not through `vpn-colors`:

| Script | Codes (opening and reset) |
| --- | --- |
| `vpn-connector` | 148 |
| `vpn-manager` | 96 |
| `vpn` | 14 |
| `vpn-utils` | 2 |

They are all bold: yellow 49, red 41, green 25, cyan 14, grey 1, plus
130 resets. With `NO_COLOR` set, or for a screen reader, they still
print, so the reader reads escape codes.

**Symbols carry meaning:** `✓`, `✗`, `⟳`, `⚠` (also as the emoji `⚠️`) and
`ℹ`, about 65 times:

| Script | Symbols |
| --- | --- |
| `vpn-manager` | 31 |
| `vpn-doctor` | 18 |
| `vpn-connector` | 10 |
| `vpn-kill-switch` | 3 |
| `vpn` | 2 |
| `vpn-validators` | 1 |

`vpn connect`'s progress line rewrites itself with a carriage return,
which a screen reader reads as fragments.

**Two styles of plain text exist:**

- `vpn status --accessible` prints `Status: Connected`-style lines;
- the connector's accessible progress prints `[INFO]`, `[PROGRESS]`,
  `[SUCCESS]` and `[ERROR]` prefixes.

**Screen readers are detected only in the connector:** Orca and Fenrir
processes, GNOME's setting, and a braille console.

### Proposed Solution, in two stages (two PRs)

**Stage 1, `NO_COLOR` everywhere.** Every colour code in `src/` goes
through `vpn-colors`. That needs bold variables: `vpn-colors`' `$RED` is
plain, and the hard-coded codes are bold. The normal output stays byte
for byte the same, and `NO_COLOR` then removes all colour.

This comes first: the flag sets `NO_COLOR`, which today doesn't reach the
hard-coded codes.

**Stage 2, the flag:**

1. **`--accessible` is a global flag.** It is removed from the arguments
   wherever it is, before any command sees them, and turns on accessible
   mode for that run.
2. **One decision,** in `vpn-utils`:
   - the flag;
   - any of `VPN_ACCESSIBLE_MODE`, `SCREEN_READER` or `SCREEN_READER_MODE`;
   - a running screen reader (today's detection, moved there).
3. **Accessible mode means plain text:**
   - no colour (it sets `NO_COLOR`), no box drawing;
   - no carriage-return progress;
   - the connector's bracketed words instead of symbols: `[SUCCESS]`,
     `[ERROR]`, `[WARNING]`, `[INFO]`, `[PROGRESS]`.

## 2. User Stories

1. **As a screen-reader user,** I want `vpn connect --accessible` (or
   `SCREEN_READER=1`, set once) to give me plain lines I can follow, such
   as `[PROGRESS] ...`, then `[SUCCESS] ...`.
2. **As a screen-reader user,** I want the flag to work wherever I put it.
3. **As a user with `NO_COLOR` set,** I want no colour codes in any
   output.
4. **As a user whose screen reader is running,** I want plain output
   without asking for it.

## 3. Requirements

### Stage 1

#### R1. Colour through `vpn-colors`

- `vpn-colors` gets bold variables matching the codes in use:
  `BOLD_RED`, `BOLD_GREEN`, `BOLD_YELLOW`, `BOLD_CYAN`, `BOLD_GRAY`. All
  are empty with `NO_COLOR`.
- Every colour code in `src/` outside `vpn-colors` is replaced by them.
  That covers `\033[`, `\e[` and `\x1b`.
- **Output without `NO_COLOR` is byte for byte the same.** Characterisation
  tests are written first:
  - `vpn status` (box);
  - `vpn list`;
  - `vpn help`;
  - the connector's progress lines;
  - an error from `vpn-error-handler`;
  - the kill switch's status.
- A unit test greps `src/` for escape codes outside `vpn-colors`. It also
  checks `--help`-style heredocs.

### Stage 2

#### R2. The global flag

- **Stripping:** `src/vpn` removes every argument that is exactly
  `--accessible` before `case "${1:-}"`, rebuilds `"$@"` with `set --`,
  and exports `VPN_ACCESSIBLE_MODE=1`.
- **Exact match only:** `--accessible=1` and `-a` aren't accepted, and
  nothing after a `--` argument is stripped.
- **`vpn --accessible` alone** gives the same output as `vpn`.
- **The old special case goes:** `vpn status --accessible` works through
  the global flag.
- **Everything after `$1`** (`speedtest`, `doctor`, `state`,
  `kill-switch`, `profiles`, `connect`) never sees the flag.

#### R3. One decision

- **`vpn_accessible_mode`** in `vpn-utils`, cheap checks first:
  1. the flag;
  2. any of the three variables;
  3. then, only if none of those is set, the screen-reader detection.
- **What counts as set:**
  - a variable set to anything but `0`, `false`, `no` or empty is on;
  - `0`, `false` and `no` mean off and skip detection, so they also
    switch detection off.
- **Computed once per `vpn` run,** into an internal
  `VPN_ACCESSIBLE_RESOLVED`. It is reset at the start of `src/vpn`, so a
  value left in the parent shell's environment never leaks in.
- **Detection checks `$TERM` safely** under `set -u` (hooks and cron have
  none).
- **The name stays:** `detect_accessibility_mode` is kept as a wrapper, so
  the connector's tests that stub it keep working.
  `announce_connection_status` keeps its `[INFO]`, `[PROGRESS]`,
  `[SUCCESS]` and `[ERROR]` lines.

#### R4. What accessible mode changes

- `NO_COLOR=1` is exported, so there is no colour (with Stage 1 that is
  everywhere).
- Symbols become the bracketed words, through one helper in `vpn-colors`
  that prints the symbol normally and the word in accessible mode:

  | Symbol | Word |
  | --- | --- |
  | `✓` | `[SUCCESS]` |
  | `✗` | `[ERROR]` |
  | `⚠`, `⚠️` | `[WARNING]` |
  | `ℹ` | `[INFO]` |
  | `⟳` | `[PROGRESS]` |

  The helper is used in the commands of success criterion 1.
- No carriage-return rewriting: one line per stage.
- `vpn status`' accessible report keeps its `Status: ...` lines.

#### R5. Where it doesn't apply

- **Root's hooks** (sleep, network) and the dead-peer watcher: no flag,
  no detection; output as today. Their output goes to logs.
- **Commands run through `sudo`** (it resets the environment): their few
  messages, such as `tunnel-watch stop`, stay as today.
- **Never changed:** log files, state files, the watcher's state, exit
  statuses.

#### R6. Help and docs

- `vpn help` lists `--accessible` as a global option, with the variables.
- README: the accessibility line corrected.
- CHANGELOG:
  - Stage 1 under Fixed ("`NO_COLOR` is honoured by every command");
  - Stage 2 under Added and Changed. `NO_COLOR` alone no longer switches
    the connector to the bracketed words (Q1).

## 4. Non-goals

- A WCAG audit, or screen-reader testing beyond Orca reading a terminal.
- Translations.
- Changing the normal (visual) output, beyond Stage 1's identical bytes.
- `vpn doctor --json`, the hooks' output, `vpn-tunnel-watch`'s output, log
  and state contents.
- Making the progress line's `\r` depend on a terminal (`[[ -t 1 ]]`): a
  later issue.

## 5. Success Criteria

**Stage 1:**

1. No escape code outside `vpn-colors` (the grep test, covering `\033[`,
   `\e[` and `\x1b`).
2. The characterisation tests (R1) are the same before and after.
3. With `NO_COLOR=1`, those outputs have no escape code (checked on raw
   bytes).

**Stage 2:**

4. With the flag before and after the command, and with each variable,
   none of these outputs has an escape code, a box-drawing character
   (U+2500 to U+257F), a carriage return, or one of the five symbols
   (`⚠️` included). Checked on raw bytes (`od`), in the test sandbox:
   - `vpn status`, `list`, `kill-switch status`, `doctor` and `state`;
   - the connector's progress (`announce_connection_status`, sourced).
5. Routing:
   - `vpn connect se --accessible` gives the connector `se` (connector
     stubbed, as the existing tests do);
   - `vpn kill-switch --accessible on` gives `on`;
   - `vpn --accessible` alone gives the usage.
6. Values: `SCREEN_READER=0`, `false` and empty are off; `1` and `yes` are
   on; the flag together with `--kill-switch` works.
7. **Existing tests:** `test_status_output.sh`,
   `test_connection_feedback.sh` and `test_exponential_backoff.sh` keep
   passing unchanged.

## 6. Open Questions

- **Q1. Does `NO_COLOR` alone also mean words instead of symbols?**
  Recommended: no.
  - `NO_COLOR` is about colour (no-color.org).
  - Today the connector treats it as accessible, so that changes: with
    `NO_COLOR` alone you keep the symbols and the progress line, without
    colour.
  - This goes in the CHANGELOG.
- **Q2. Keep the screen-reader detection?** Recommended: yes, moved to
  `vpn-utils`, run only when no flag or variable decides (it costs
  `gsettings` and `pgrep` forks), never in hooks.
- **Q3. Which variable is documented?** Recommended:
  - `VPN_ACCESSIBLE_MODE=1` as the main one;
  - `SCREEN_READER=1` and `SCREEN_READER_MODE=1` accepted and listed;
  - `0`, `false` and `no` mean off.
- **Q4. Words instead of symbols in the normal output too?** Recommended:
  no.
- **Q5. Stage 1 and Stage 2 as two PRs under #174, or Stage 1 as its own
  issue?** Recommended: two PRs under #174, Stage 1 first. Stage 1 is the
  part that changes most lines, and it makes the flag useful.
