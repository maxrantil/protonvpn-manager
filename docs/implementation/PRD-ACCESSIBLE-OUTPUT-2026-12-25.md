# PRD: Accessible output — labelled lines, units, prompts, progress

**Document Version**: 0.2 (revised after agent review; approved)
**Date**: 2026-12-25
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-25 by Doctor Hubert (v0.2), with the recommended answers to Q1–Q7
**Issue**: #403 (follow-up to #174, PDR-ACCESSIBLE-FLAG-2026-12-23 §10)

---

## 1. Executive Summary

### Problem Statement

`--accessible` (#174) removed colour, symbols and the carriage-return
progress line. The accessibility review of that work listed five things
that still read poorly with a screen reader. Findings from the code
(2026-12-25):

**Tables put the labels on one line and the values on others.** A screen
reader reads a row as a list of bare values, so the user has to remember
which column is which:

```text
Profile                          Samples Days  Down Mbit    Up Mbit
se-45.protonvpn.udp                    1    1       29.6          -
```

| Command | Where | Columns |
| --- | --- | --- |
| `vpn state` (`list`) | `vpn-state` `state_list` | path, size, age, note |
| `vpn state clean` (its plan) | `vpn-state` `state_clean` | path, size, note |
| `vpn speedtest --report` | `vpn-speedtest` `show_report` | profile, samples, days, down, up |
| `best-vpn-profile test` | `best-vpn-profile` | RTT, profile |
| `vpn-connector list detailed` | `vpn-connector` `list_profiles` | number, name, server IP, country, `[SECURE CORE]`, quarantined |
| `vpn-connector interactive` | `vpn-connector` | number, name, `[SECURE CORE]`, quarantined |
| `vpn-connector countries` | `vpn-connector` | code, `(N profiles)` |

`vpn list` itself (in `src/vpn`) already prints one name per line; only
its `[quarantined]` tag is affected (R2). The three connector commands and
`best-vpn-profile test` are reached only by running those scripts
directly; `install.sh` installs them.

**Units are short forms.** A screen reader says "two point two K" and
"four hundred forty-six d":

| Output | Short forms |
| --- | --- |
| `vpn state`, `state clean` | sizes `20B`, `2.2K`, `1.0M`, `1.0G`; ages `30s`, `14m`, `40h`, `446d` |
| `vpn speedtest` live lines | `down 29.6 Mbit/s, up ... Mbit/s` |
| `vpn speedtest --report` | the `Down Mbit` and `Up Mbit` columns; `-` for not measured; the note's `10 MB` |
| `best-vpn-profile test` | `RTT (ms)` |

**Prompts use `[y/N]`,** which a screen reader reads as "left bracket y
slash N right bracket":

| Prompt | Accepts as yes | Without a terminal |
| --- | --- | --- |
| `vpn state clean --all`: `Remove these N items? [y/N]` | `y`, `yes`, any case | stops: `Nothing removed: no terminal to ask on (use --yes)` |
| `vpn speedtest --all`: `Continue? [y/N]` | `y`, `Y` only | stops, saying only `Not started.` |
| `vpn-connector interactive`: `Select profile number (1-N) or 'q' to quit:` | a number, `q` | reads end of input as `Invalid selection:` with an empty value |

None of them hangs without a terminal, but two don't say why they stopped
or what to type instead.

**Long waits are silent in accessible mode.** Visual mode prints a dot per
second while OpenVPN connects; accessible mode prints a line only when the
stage changes, so the user can hear nothing for up to 35 seconds and can't
tell a slow server from a hang:

| Wait | Typical | Worst |
| --- | --- | --- |
| Connecting (`monitor_connection_establishment_with_backoff`) | 3–10 s | `CONNECT_TIMEOUT` (35 s) per attempt, 3 attempts |
| `Checking latency to N servers...` (`best-vpn-profile` probes, 16 in parallel) | 1–5 s | about 20 s offline or blocked |
| `vpn speedtest`, one profile: connect (output to `/dev/null`), transfer, disconnect | 25 s | 35 s connect + 10 s per transfer |
| `vpn speedtest`, reconnecting to the original profile at the end | 5–10 s | 60 s (its `timeout`) |

**Detection can't be turned off for one run.** A running screen reader
turns accessible output on; to turn it off you set
`VPN_ACCESSIBLE_MODE=0`. There is no `--no-accessible` to match
`--accessible`, for a sighted person at a shared machine, or to paste
normal output into a bug report.

### Proposed Solution

In accessible mode only (normal output stays byte for byte the same,
apart from R4's two every-mode fixes):

1. **Labelled lines:** each record on one line, its name first, every
   value with its label: `se-45.protonvpn.udp: 1 sample on 1 day,
   download 29.6 megabits per second, upload not measured`.
2. **Units in words:** `2.2 kilobytes`, `changed 6 days ago`,
   `23 milliseconds`.
3. **Prompts in words:** `Remove these 3 items? Type yes or no, then
   Enter. Default is no: `.
4. **Progress during waits:** a `[PROGRESS]` line every 10 seconds of
   waiting.

And, in any mode:

5. **`--no-accessible`:** a global flag that turns accessible output off
   for one run.
6. **Prompts without a terminal** stop at once and say what to use
   instead; `vpn speedtest --all` accepts `yes`.

## 2. User Stories

1. **As a screen-reader user,** I want `vpn state` to tell me
   "state/vpn_connect.log: 1.4 kilobytes, changed 14 minutes ago", so I
   don't have to count columns.
2. **As a screen-reader user,** I want to hear that `vpn connect` is still
   working when the server is slow, so I don't press Ctrl-C on a
   connection that was about to come up.
3. **As a screen-reader user,** I want a prompt to tell me in words what
   to type.
4. **As a sighted user on a machine where Orca runs,** I want
   `vpn status --no-accessible` to show the normal output once, without
   changing my environment.
5. **As a script author,** I want a prompt without a terminal to stop with
   a message that names the option to use, never to wait.

## 3. Requirements

### R1. `--no-accessible`

- **A global flag,** stripped from the arguments exactly like
  `--accessible`: exact match, wherever it is, nothing after `--`.
- **It turns accessible output off for that run.** It beats the three
  variables (Q1) and skips screen-reader detection: no `pgrep`, no
  `gsettings`, no detection notice.
- **Both flags given:** the last one before `--` wins.
- **As root:** the decision of root's own `vpn` is handed down to its root
  children, as for `--accessible` today. So `sudo vpn --no-accessible ...`
  is off in those children, whatever `VPN_ACCESSIBLE_MODE` they inherit.
  Hooks and the watcher stay non-accessible, as #174 R5 decided.
- **The detection notice** (stderr, printed only when detection turned
  accessible output on) names the flag: `[INFO] Accessible output is on
  (screen reader detected); --no-accessible or VPN_ACCESSIBLE_MODE=0 turns
  it off`.
- **`vpn help`** lists it under Global options.

### R2. Labelled lines

In accessible mode, each output in §1's first table prints one record per
line:

- the record's name first, then a colon;
- then its values, each with its label, separated by commas;
- a missing value said in words (`upload not measured`, `server address
  unknown`) instead of `-` or `N/A`;
- the tags `[SECURE CORE]` and `[quarantined]` become `, Secure Core` and
  `, quarantined` (also in `vpn list`).

Headings (`Settings`, `Logs`) stay on their own lines; column-header lines
go. The order of values is the order of today's columns.

Examples (the PDR fixes the exact strings, including `vpn state`'s total
and problem lines):

| Command | Line |
| --- | --- |
| `vpn state`, a directory | `config directory: /home/m/.config/vpn` |
| `vpn state`, a file | `config/locations: 2.2 kilobytes, changed 6 days ago, 49 entries` |
| `vpn state clean`, its plan | `state/reconnect.log: 4.2 kilobytes` |
| `vpn speedtest --report` | `se-45.protonvpn.udp: 1 sample on 1 day, download 29.6 megabits per second, upload not measured` |
| `best-vpn-profile test` | `se-45.protonvpn.udp: round trip 23 milliseconds` |
| `vpn-connector list detailed` | `2. ch-se-01: server 1.2.3.5, entry country CH, exit country SE, Secure Core` |
| `vpn-connector interactive` | `1. se-45, Secure Core` |
| `vpn-connector countries` | `SE: 12 profiles` |
| `vpn list` | `se-45.protonvpn.udp, quarantined` |

**Never changed, in any mode:** machine-readable output. That is
`vpn state locations` (TSV), `best-vpn-profile rank`, `best`, `fresh` and
`cache`, `vpn doctor --json`, the throughput and latency files, and logs.

### R3. Units in words

In accessible mode, every unit in R2's outputs and in `vpn speedtest`'s
live lines and notes:

| Short | Words |
| --- | --- |
| `B` | `bytes` (`1 byte`) |
| `K`, `M`, `G` | `kilobytes`, `megabytes`, `gigabytes` (still 1024-based, Q4) |
| `30s`, `14m`, `40h`, `446d` | `30 seconds`, `14 minutes`, `40 hours`, `446 days`, with `changed ... ago` for an age; singular for 1 |
| `Mbit/s`, `Mbit` | `megabits per second` |
| `MB` | `megabytes` |
| `ms` | `milliseconds` |

Numbers stay digits (a screen reader says them well); only units change.

### R4. Prompts

**In accessible mode** the question and the instruction are separate
sentences, with the prompt left on the cursor line:

- `[y/N]`: `<question>? Type yes or no, then Enter. Default is no: `;
- the connector's selection: `Type a profile number from 1 to N, or q to
  quit, then Enter: `;
- `n`, `no` or Enter is answered with a line saying nothing was done, as
  today (`Nothing removed`, `Not started.`, `Selection cancelled`).

**In every mode** (listed under Fixed in the CHANGELOG; the only changes
to normal output):

- `vpn speedtest --all` accepts `y` and `yes` in any case, like
  `vpn state clean --all`;
- a prompt checks for a terminal before reading, and without one stops at
  once with exit status 1 and a message naming the way round it:
  - `vpn speedtest --all`: `Not started: no terminal to ask on (use
    --yes)`;
  - `vpn-connector interactive`: `No terminal to ask on: connect with
    vpn connect <country> or vpn custom <profile>`;
  - `vpn state clean --all`: unchanged (it does this already).

### R5. Progress during long waits

In accessible mode, during each wait in §1's waits table, a line every
10 seconds of wall-clock time (Q3) while it lasts; nothing extra when it
ends sooner:

| Wait | Line |
| --- | --- |
| Connecting | `[PROGRESS] Still connecting to se-45: 10 of 35 seconds, attempt 1 of 3` |
| Latency check | `[PROGRESS] Still checking latency: 10 seconds so far` |
| Speedtest, one profile | `[PROGRESS] Still testing se-45: 10 seconds so far` |
| Speedtest, reconnecting | `[PROGRESS] Still reconnecting to se-45: 10 of 60 seconds` |

- Same stream as the lines around it (stdout), whether or not it is a
  terminal (the lines are plain text).
- Visual mode unchanged.
- The waits must not get slower; the latency check runs its probes as
  today.

### R6. Docs

- `vpn help`: `--no-accessible` under Global options.
- README accessibility section: the flag, labelled lines, the progress
  lines.
- CHANGELOG: Added (`--no-accessible`, labelled lines and units, progress
  lines, prompt wording) and Fixed (R4's every-mode fixes).

## 4. Non-goals

- Changing normal output, beyond R4's every-mode fixes.
- The `[INFO]`, `[PROGRESS]`, `[SUCCESS]`, `[ERROR]` and `[WARNING]`
  tags: #174 chose them (Q7).
- `vpn status` (its own accessible report since #147); `vpn help`'s
  two-column layout (each line is `command - description`); `vpn logs`
  (log lines as written).
- `sudo`'s own password prompt (when stopping the watcher): sudo's text,
  asked only on a terminal.
- The connector's 2-second pauses between reconnect attempts.
- Machine-readable output (R2's list); root's hooks and the watcher.
- Translations; a user setting for the progress interval.
- Escape codes when output isn't a terminal and `NO_COLOR` is unset: a
  separate issue.

## 5. Success Criteria

1. **`--no-accessible`:**
   - with Orca "running" (the stubbed `pgrep`) or with
     `VPN_ACCESSIBLE_MODE=1`, `vpn --no-accessible status` gives the
     normal output, `pgrep` isn't called and no notice is printed;
   - `--accessible --no-accessible` is off, `--no-accessible --accessible`
     is on, and either flag after `--` is passed on untouched;
   - as root (in `unshare -r`, as `test_accessible_mode.sh` does), it is
     handed down to a root child that inherits `VPN_ACCESSIBLE_MODE=1`.
2. **Labelled lines:** for each command in R2, on a fixed fixture with no
   spaces in names, the accessible output matches an expected file, and
   no line has two spaces after its first non-space character.
3. **Units:** in those outputs, no number followed by a short unit
   (`[0-9](B|K|M|G|s|m|h|d|ms|MB)\b`), no `Mbit`, and no `-`, `N/A`, `[`
   or `/` as a value or tag (paths excepted).
4. **Normal output unchanged:** the same commands without accessible mode
   match today's output byte for byte (characterisation files written
   first).
5. **Prompts:**
   - with stdin from `/dev/null`, each of the three exits 1 within
     `timeout 5` with R4's message;
   - in accessible mode no prompt has `[`, `]` or `/`;
   - `yes`, `YES` and `y` start `vpn speedtest --all` (measurement
     stubbed).
6. **Progress:** with the interval shortened by an undocumented test
   variable (the PDR names it) and a stubbed slow handshake (the existing
   connector harness):
   - accessible mode prints one `[PROGRESS] Still connecting` line per
     interval;
   - visual mode prints none;
   - a wait shorter than the interval prints none.
7. **Existing tests:** `test_accessible_mode.sh`, `test_vpn_state.sh`,
   `test_speedtest.sh`, `test_latency_selection.sh`,
   `test_connection_feedback.sh` and `test_exponential_backoff.sh` pass
   unchanged.
8. **By ear:** on the machine, Orca or `espeak` reads `vpn state`,
   `vpn speedtest --report` and a slow connect in accessible mode, and
   each line makes sense heard alone (a MACHINE-VALIDATION section).

## 6. Open Questions

- **Q1. Does `--no-accessible` beat the variables too, or only
  detection?** Recommended: both. It is the explicit choice for this run.
  If it turned off only detection, it would do nothing for anyone with
  `VPN_ACCESSIBLE_MODE=1` in their shell profile.
- **Q2. Prompt wording in every mode, or accessible only?** Recommended:
  accessible only, as #174 kept normal output unchanged. The every-mode
  part is limited to R4's fixes.
- **Q3. Progress interval.** Recommended: 10 seconds, fixed for users.
  5 seconds talks over the stage lines in a normal 5–10 second connect;
  15 seconds leaves a 35-second timeout with two lines.
- **Q4. `kilobytes` or `kibibytes`?** Recommended: `kilobytes` for the
  1024-based sizes `vpn state` shows today. A screen reader says it
  naturally, and the numbers don't change.
- **Q5. Delivery.** Recommended: three PRs under #403:
  1. `--no-accessible` and the prompts (R1, R4): small, decision code;
  2. labelled lines and units (R2, R3): the most lines, mostly
     `vpn-state`;
  3. progress during waits (R5): it changes the connect loop, the latency
     check and the speedtest, so it gets its own review.
- **Q6. The connector-only commands** (`vpn-connector list detailed`,
  `interactive`, `countries`, `best-vpn-profile test`): `vpn` doesn't
  reach them. Recommended: include them; the issue names
  `best-vpn-profile`, and `install.sh` installs them.
- **Q7. Keep the bracketed tags (`[PROGRESS]`, `[INFO]`, ...)?** The
  accessibility review says a screen reader reads the brackets aloud, and
  suggests plain words ("Still connecting ..."). Recommended: keep them
  here. #174 chose them, and the stage lines around the new progress lines
  use them. Changing every tag would be a separate issue, if the Orca check
  (criterion 8) shows they get in the way.
