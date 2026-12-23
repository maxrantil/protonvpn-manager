# PDR: `vpn state`, see and clean what the tool keeps on disk

**Document Version**: 0.3 (revised after the six-agent review and the re-review; approved)
**Date**: 2026-12-23
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-23 by Doctor Hubert (v0.3), with deviations X1–X4
**PRD**: `docs/implementation/PRD-VPN-STATE-2026-12-23.md` (approved 2026-12-23, v0.2)
**Issue**: #186

The PRD's open questions were decided as recommended:

- **Q1:** unknown files are listed, never removed.
- **Q2:** the logs go in `clean --all`.
- **Q3:** there is no `vpn state fix`.
- **Q4:** `vpn doctor` gets one line.
- **Q5:** the older-version files go in `clean --all`.

---

## 1. Summary

A sourced library, `src/vpn-state`, holds three things:

- **the catalogue:** every name the tool keeps, with its group and what may
  remove it;
- **the scan:** one pass over the places, recording size, age, mode,
  owner, type, device and problems;
- **the removal:** a second check of each entry, then a relative unlink
  from inside its place, as you.

`vpn state` dispatches to it. `vpn doctor` sources it for one check line.

| Part | File | What changes |
| --- | --- | --- |
| Library | `src/vpn-state` (new, `# ABOUTME` headers) | public: `state_main`, `state_scan`, `state_list`, `state_locations`, `state_clean`, `state_problem_count`, `state_classify`; helpers prefixed `_state_` |
| CLI | `src/vpn` | `state` case (`state_main "${@:2}"; exit $?`), help line |
| Doctor | `src/vpn-doctor` | `state_files` check, sourced behind `[[ -f ]]` (D7) |
| History check | `src/vpn-throughput` | `throughput_count_invalid` (new): one `awk` pass, same rule as `throughput_valid_line` (D4) |
| Install | `install.sh`, `uninstall.sh` | `vpn-state` in both component lists |
| Tests | `tests/unit/test_vpn_state.sh` (new), registered in `tests/unit_tests.sh` | §6 |
| Docs | §7 | README, CHANGELOG, MACHINE-VALIDATION §15, help, the handoff |

## 2. Findings that shape the design (code, 2026-12-23)

1. **Temp-file names.** Interrupted writes leave `<name>.XXXXXX` (six
   characters) or `<name>.XXXXXXXXXX` (ten), from `mktemp`:
   - six: the rotation in `append_user_line`, the external IP cache, the
     throughput history;
   - ten: `write_user_file` (`last_profile`, `kill_switch.state`,
     `tailscale-dns-paused`) and the profile cache.

   `mktemp` makes them mode 600 and yours. Names like `last_profile.sha256`
   and `quarantine.backup` have the same shape, so the rule needs more than
   the shape (D2).
2. **Speedtest leftovers** in `R`:
   - `measure.XXXXXX`: files;
   - `speedtest.XXXXXX`: directories, holding copies of `last_profile` and
     `last_profile.sha256`.

   A running speedtest holds `R/vpn_speedtest.lock` with `flock`.
   **`speedtest_running` in `vpn-recovery` probes that same lock: while it
   is held, the hooks and the watcher don't reconnect.**
3. **The temp registry.** temp-file-manager keeps `R/temp-registry-<pid>`
   and `.lock`, removed by its EXIT trap, and left behind after a crash or
   KILL. It also makes `temp-registry-<pid>.XXXXXX` temp files.
4. **Paths as the scripts resolve them:**
   - `K` is `${VPN_CONFIG_DIR:-$HOME/.config/vpn}` (`src/vpn`, `vpn-doctor`,
     `vpn-utils`), with no `XDG_CONFIG_HOME`.
   - `R`:
     - `vpn_lock_dir` and temp-file-manager use
       `${XDG_RUNTIME_DIR:-/run/user/$UID}/vpn`;
     - `vpn-speedtest` uses `$XDG_RUNTIME_DIR/vpn` and refuses to run
       without it, so its files are only ever in the first path;
     - `vpn_lock_dir` falls back to `/tmp/vpn.XXXXXXXXXX`, which is outside
       scope (PRD §5).
5. **Locks** (`*.cache.lock`, `throughput.tsv.lock`, `quarantine.lock`, the
   `R` locks) are flock files, never removed (PRD §2). `reconnect.lock` in
   `S` is an older version's file, not a lock of today's code.
6. **Writers create what they need.** Every log is created by
   `append_user_line` (#372), and every cache is rebuilt by its reader, so a
   plain unlink is enough.
7. **No root.** Run unprivileged, a removal can only reach files you could
   remove anyway, whatever is swapped in a race. The tool refuses root
   (PRD R5). `src/vpn` sets `HOME` from `detect_real_user` under sudo, so the
   refusal must come before any path is used.
8. **Validators.**
   - `quarantine_valid_name` is cheap on a short list.
   - `throughput_valid_line` costs 1.3 ms a line here: 6.7 s for the
     5000-line maximum (`THROUGHPUT_MAX_LINES`), measured 2026-12-23. The
     bulk check needs one `awk` pass (D4).
9. **`src/vpn` and `vpn-doctor` run `set -euo pipefail`.** The library
   runs inside them.

## 3. Decisions

### D1 Library, dependencies and paths (PRD R1–R6, Q4)

`src/vpn-state` defines functions and runs nothing.

**Dependencies.** At source time it sources its own dependencies from its
own directory (resolved from `BASH_SOURCE[0]`, not the caller's `VPN_DIR`),
behind `[[ -f ]]`:

- `vpn-quarantine` and `vpn-throughput`, so the CLI and the doctor don't
  duplicate the list;
- `vpn-colors`, when present.

The content checks use the files those libraries name
(`$QUARANTINE_FILE`, `$THROUGHPUT_FILE`). A test checks that they equal
`S/quarantine` and `S/throughput.tsv`.

**Errexit-safe.** No function relies on errexit:

- predicates are called only in `if`, `&&` or `||`;
- counters use `n=$((n + 1))`;
- external commands that may fail end in `|| true`, or are checked; so do
  `read -r -d ''` (1 at the end of input) and `exec {fd}>>`;
- a subshell's status is taken with `if ! ( ... ); then`;
- every function returns an explicit status, and `state_main` returns
  rather than exits.

A test sources the library under `set -euo pipefail` and runs `list`,
`clean` and `state_problem_count` on a tree full of problems.

**Paths:**

| Key | Path |
| --- | --- |
| `K` | `${VPN_CONFIG_DIR:-$HOME/.config/vpn}` |
| `S` | `${XDG_STATE_HOME:-$HOME/.local/state}/vpn` |
| `C` | `${XDG_CACHE_HOME:-$HOME/.cache}/vpn` |
| `R` | `${XDG_RUNTIME_DIR:-/run/user/$UID}/vpn` (`$UID`: the real uid, which is also the effective one, as root is refused) |
| system | `/run/protonvpn-manager`, `/run/protonvpn-manager-session`, `/run/protonvpn-manager-watch` |

`VPN_STATE_SYSTEM_ROOT` replaces the `/run` prefix in the system paths
(e.g. `$ROOT/protonvpn-manager-watch`). It is read only when
`VPN_STATE_TEST=1`, and the system places are listed, never changed.

**A place is cleanable** only if it:

- is a directory, not a symlink;
- is yours;
- has mode 700;
- has the basename `vpn`.

Otherwise it is listed with the problem, and `clean` skips it entirely,
naming the fix (`chmod 700 <path>`, for example). A missing place is shown
as "not created yet".

### D2 The catalogue (PRD §2, R5)

One table, in `src/vpn-state`, with one row per entry:

`key|name|group|remover`

- **Groups:** `settings`, `connection`, `history`, `logs`, `caches`,
  `locks`, `leftovers`, `old`, `unknown`, `system`. In the output they are
  shown as PRD §2's names ("Older versions" for `old`), in that order, with
  System last.
- **Removers:** `never`, `clean`, `all`.

The table is parsed once into associative arrays (`declare -gA`, keyed
`key/name`). It holds every name in PRD §2:

- **`K`:** `config`, `vpn-credentials.txt`, `credentials.txt` (the
  legacy name), `locations`. All `never`.
- **`S`, never:**
  - connection: `last_profile`, `last_profile.sha256`,
    `kill_switch.state`, `tailscale-dns-paused`;
  - history: `quarantine`, `throughput.tsv`;
  - locks: `vpn_profiles.cache.lock`, `vpn_performance.cache.lock`,
    `throughput.tsv.lock`, `quarantine.lock`.
- **`S`, removable:**
  - logs (`all`): `vpn_connect.log`, `vpn_manager.log`, `vpn_errors.log`,
    `reconnect.log`, `sleep-hook.log`;
  - caches (`clean`): `vpn_profiles.cache`, `vpn_performance.cache`;
  - old (`all`): `openvpn.log`, `reconnect.attempts`, `reconnect.lock`.
- **`C`:**
  - caches (`clean`): `external_ip.cache`;
  - old (`all`): `credentials`, `sessions`, `locks`, `migration-backup`,
    `totp-used-codes`, `rate-limit-state`, `rate-limit.log`.
- **`R`, locks:** `vpn_manager.lock`, `vpn_connect.lock`,
  `vpn_speedtest.lock`. All `never`.

**Protected rows.** Settings, connection, history and lock rows have the
remover `never`. A built-in guard in `_state_remove` refuses those groups
whatever the remover column says, so a wrong edit to one row can't make
such a file removable. A test injects such an edit and proves the guard
holds.

**`state_classify KEY NAME`** sets the globals `STATE_GROUP` and
`STATE_REMOVER`, without a subshell, in this order:

1. **A name that isn't `^[A-Za-z0-9._-]{1,200}$`** (spaces, newlines,
   control characters, a leading dash): `unknown`, `never`. It is printed
   only escaped (`printf %q`).
2. **An exact name in the table.**
3. **Temp leftovers in `S` and `C`:** the name matches
   `^(.+)\.([A-Za-z0-9]{6}|[A-Za-z0-9]{10})$`, and:
   - the base (`BASH_REMATCH[1]`) is an exact name in the same place;
   - the suffix has an uppercase letter, a lowercase letter and a digit,
     as random `mktemp` suffixes usually do. Names like `bak123` or
     `backup` fail this. A real leftover without all three (about 43% of
     six-character ones, 20% of ten-character ones) simply stays, which
     is harmless;
   - the file is a regular file, mode 600, yours, and older than 600 s.

   Then: `leftovers`, `clean`. A younger file that fits is "being written",
   `never`. `quarantine.backup` and `last_profile.sha256` fail the suffix
   rule, and `last_profile.sha256` is an exact name anyway.
4. **Runtime leftovers in `R`:**
   - **`measure.XXXXXX` files** (a regular file, yours) and
     **`speedtest.XXXXXX` directories** (yours, holding only regular
     files), older than 600 s: `leftovers`, `clean`, removed under the
     speedtest lock (D5).
     - A `speedtest.*` directory is listed with the note "holds the
       last_profile copy of an interrupted speedtest".
     - A `measure.*` directory or a `speedtest.*` file is `unknown`.
   - **`temp-registry-<pid>` and `temp-registry-<pid>.lock`,** where the
     pid matches `^[0-9]{1,10}$` and `/proc/<pid>` doesn't exist:
     `leftovers`, `clean`.
     - In another pid namespace a live registry can look dead. That costs
       only a missed cleanup, never a removal of anything but the
       registry.
     - The registry's contents (a list of paths) are never read.
     - `temp-registry-<pid>.XXXXXX` is `unknown`.
5. **Otherwise:** `unknown`, `never`.

Every remover in `K` and the system places is `never`.

### D3 The scan (PRD R1; §5)

`state_scan` fills the arrays and prints nothing.

1. **Refuse root first** (`state_main` does this before anything, D5).
2. **Time:** read the clock once, `printf -v now '%(%s)T' -1`
   (`STATE_NOW` overrides it for tests). Ages are computed from it.
3. **Per place:**
   - The entries come from a glob with `nullglob` and `dotglob`. An empty
     place gets no `stat` call.
   - One `stat --printf '%n\0%s\0%Y\0%a\0%u\0%d\0%F\0' -- <entries>`
     call, read with `read -r -d ''` in the glob's order. Each record's `%n`
     is compared byte for byte with its glob entry (a comparison, not a
     parse), so any byte in a name is safe.
   - An entry that vanished between the glob and `stat` gets no record. If
     the count or any name doesn't match, or `stat` fails, the place is
     scanned once more. If it still doesn't match, the place is listed as
     "changing" and `clean` skips it.
   - Symlinks aren't followed (no `-L`), so `%F` says "symbolic link".
4. **Old directories:** one `find -P <dir> -xdev -printf '%s\0'` pass for
   both size and count (summed in bash). These are metadata only, never
   contents.
5. **System places:**
   - whether each directory exists;
   - the first line of `/run/protonvpn-manager-watch/state`, which `vpn
     status` already reads;
   - nothing else is opened.
6. **Records:** one `_state_add` helper appends a record to every array at
   once: `ST_KEY`, `ST_NAME`, `ST_SIZE`, `ST_MTIME`, `ST_MODE`, `ST_UID`,
   `ST_DEV`, `ST_TYPE`, `ST_GROUP`, `ST_REMOVER`, `ST_PROBLEM`, `ST_FIX`,
   `ST_NOTE`. A test checks that they have equal lengths.
7. **Resets:** `state_scan` resets the arrays and the summary counters.
   Classification at removal writes to its own locals, never to the
   arrays.

### D4 Problems (PRD R1)

Checked only in the groups `settings`, `connection`, `history`, `logs` and
`caches`, and on the places themselves. Locks, leftovers, old, unknown and
system entries are never problems.

**The type check comes first.** Content is read only from a regular file
that isn't a symlink.

| Check | Rule | Fix named |
| --- | --- | --- |
| type | a symlink, or not a regular file (`locations` and the places: not a directory) | `rm <path>` (a file the tool writes again) |
| mode | a file isn't 600; `K`, `S`, `C`, `R` or `locations` isn't 700 | `chmod 600 <path>` / `chmod 700 <path>` |
| owner | the uid isn't yours, and the mtime is over 60 s ago | `sudo chown $USER: <path>` |
| `last_profile` | its first line has a `..` component, or names no regular, non-symlink file whose `realpath -e` is under `realpath -e K/locations` | `vpn connect` (writes it again) |
| `last_profile.sha256` | not 64 hex, or not the profile's hash | `vpn connect` |
| profile cache | no `# CACHE_DIR=` or `# CACHE_MTIME=` in its first 10 lines | `vpn state clean` |
| `quarantine` | a non-empty line that `quarantine_valid_name` refuses, after the reader's own handling (CR stripped, lowercased, a last line without newline) | `vpn profiles restore <name>`, or edit line N |
| `throughput.tsv` | `throughput_count_invalid` > 0 | edit or remove the lines named |

- **Hashing:** only when the profile is at most 1 MiB, under
  `timeout 5 sha256sum`. That is one read of one profile.
- **Paths in a fix** are printed with `%q`, so they can be pasted.
- **Content is never echoed:** a problem names line numbers (the first 5)
  and a count.
- **`throughput_count_invalid FILE`** lives in `vpn-throughput`, the
  format's owner. It is one `LC_ALL=C awk` pass that prints the count and
  the first 5 line numbers.
  - It uses the same rule as `throughput_valid_line`: 5 tab-separated
    fields, epoch, name, speeds and RTT. Blank lines are skipped, and the
    CR is stripped, as `throughput_lines` does.
  - A parity test runs both on a corpus of valid and invalid lines and
    requires the same verdicts.
- **`locations/`** gets the mode check only. `vpn doctor` already checks
  the profiles in it. It is listed with its entry count.
- **`state_problem_count`** scans quietly, prints the count, and returns 0.

### D5 Removal (PRD R3, R4, R5)

`state_main` checks `EUID` 0 first, before any path, scan or output. As
root it prints "vpn state runs as you, not as root (no sudo)" to stderr,
returns 1, writes nothing to a log and shows no banner.

`state_clean [--all] [--yes] [--dry-run]`:

1. **Plan:** scan (D3). The plan is every entry whose remover is `clean`,
   plus `all` with `--all`, in places that are cleanable (D1). `--yes` is
   accepted without `--all`, where it changes nothing.
2. **Show the plan:** each item's path (escaped) and size; a directory
   also shows its file count. Old directories carry the note "older
   version, cannot be undone", and `migration-backup` is marked "a backup".
   - `--dry-run`: stop here and return 0.
   - Plain `clean` never prompts.
   - With `--all` and without `--yes`: prompt "Remove these N items?
     [y/N]" on the terminal. Anything but `y` or `yes` removes nothing and
     returns 0. Without a terminal (stdin isn't a tty), return 1 with "use
     --yes".
3. **Speedtest leftovers come first, and only if the plan has any:**
   - check that `R` is cleanable and `R/vpn_speedtest.lock` is a regular
     file (or absent);
   - in a subshell, so the fd dies with it on every path (a failure, a
     signal): open it with `exec {fd}>>` and take `flock -n`. If that
     fails, skip the speedtest leftovers and say "a speedtest is running";
   - remove those entries, and the subshell ends. The hooks' probe
     (finding 2) can see the lock only for the milliseconds this takes.
4. **Every entry is removed from inside its place,** in a subshell. The
   place is entered with `cd -P -- <place>`, which must satisfy
   `[[ $PWD -ef <place> ]]`, be yours, and have mode 700. Each entry is then
   checked again and removed by its relative name `./<name>`:
   - one `stat --printf` of the entry: the type, uid and device must
     equal the scanned ones, and for a leftover the mode (600) and age
     (over 600 s) must still hold;
   - it is classified again into locals: the same group and remover;
   - the protected-group guard (D2) passes;
   - **a file:** `rm -f -- ./<name>`;
   - **a directory:** refused if its device differs from the place's, or
     if `mountpoint -q` says it is a mount. Otherwise
     `find -P ./<name> -xdev -depth -delete`. With `-P`, `find` never
     follows a symlink (the start point included), so a symlink swapped in
     is unlinked and its target left alone. Symlinks inside are unlinked,
     not followed.
5. **Echo:** each removed item is printed as it goes.
6. **Failures:** each failure (a re-check that differs, `rm`, or a `find`
   that can't empty a directory a writer refills) is reported and counted.
   The rest go on.
7. **Report:** "Removed N items (size freed)" and the skipped ones. Return
   0, or 1 if anything failed.

`_state_before_stat` and `_state_before_remove` are empty functions called
at those two points. They exist only so the tests can change the tree
there, and the library says so beside them.

### D6 Output and exit status (PRD R1, R2)

- **`list`** (and `vpn state`): a heading per group in PRD §2 order (an
  empty group isn't shown, except Settings), then one line per entry: the name (escaped), the size (B, K, M, G, one
  decimal) and the age (s, m, h, d).
  - A problem adds `! <problem>: <fix>` on the next line.
  - Leftovers, old and unknown entries add a short note: "older version,
    removed by clean --all", "not the tool's: never removed", or "being
    written".
  - The summary: the total size, the problems, and what `clean` and
    `clean --all` would free.
  - Colours come from `vpn-colors`. Every mark is text too, so the output
    reads the same without colour.
- **`locations`:** `label<TAB>path`, one line each, in the order `config`,
  `state`, `cache`, `runtime`, `system-run`, `system-session`,
  `system-watch`. No colour, no heading, and no scan.
- **`help`:** the usage. `vpn help` lists `state`.

| Command | Exit status |
| --- | --- |
| `list` | 0 when no problem, 1 when a problem |
| `locations`, `help` | 0 |
| `clean` | 0 done (or declined, or a dry run), 1 when a removal failed or `--all` has no terminal and no `--yes` |
| as root | 1 |
| an unknown subcommand or option | 2, with the usage on stderr |

`src/vpn` runs `state_main "${@:2}"; exit $?` in its `state)` branch.

### D7 Doctor (PRD Q4)

`vpn-doctor` sources `vpn-state` from its own directory behind `[[ -f ]]`,
as it does `vpn-wireguard`. The `state_files` check reports:

| Case | Result |
| --- | --- |
| no problem | PASS, "no problems in the tool's files" |
| problems | WARN, "state files: N problems, see vpn state" (PRD Q4) |
| as root | INFO, "skipped (root)" |
| the library missing (an older install) | INFO, "skipped (vpn-state not installed)" |

A WARN counts as the doctor's other warnings do: it never fails the
doctor.

## 4. Security

- **Unprivileged only.** Root is refused before any path is used (D5).
- **One table, plus a guard.** Unknown and unsafe names are never
  removed. Settings, connection state, history and locks are refused by
  their group, even after a wrong table edit (D2).
- **Your own backups survive.** The leftover rule needs a known base, a
  `mktemp`-like suffix, and a file that is mode 600, yours and old
  (`quarantine.backup` stays).
- **Places are checked:** each is a directory, not a symlink, yours,
  mode 700 and named `vpn`. Removal happens from inside the place by
  relative name, after `cd -P` and a `-ef` check (D5).
- **Races** can reach only your own files, and every entry is checked
  again just before its removal.
- **Directories:** no `rm -rf`, no mount points, `find -P -xdev`.
- **Nothing is read through a symlink or FIFO:** the type check comes
  first. `last_profile` must name a regular file under `K/locations`, at
  most 1 MiB, hashed under a timeout.
- **Content is never echoed:** line numbers only.
- **Secrets aren't read:**
  - the old `credentials/`, `sessions/` and `migration-backup/` are only
    sized and counted;
  - the temp registry's contents are never read;
  - in `/run`, only the watcher's state line is read.
- **Auto-reconnect isn't paused:** the speedtest lock is held only while
  speedtest leftovers are removed (D5 step 3).

## 5. Performance

Target: under 1 s (PRD success criterion 8).

- **Fixed cost:** one `stat` per non-empty place, one `find` per old
  directory, one `sha256sum`, one `awk` over the history, and the
  quarantine (a short list) in bash.
- **Per entry:** builtins only. That means associative-array lookups, the
  clock read once, and `/proc` tested with `[[ -d ]]`. No subshell or fork
  per file.
- **Worst realistic input:**
  - a 5000-line `throughput.tsv`;
  - a 300-line quarantine;
  - 200 unknown files and 200 leftovers;
  - the old directories.

  The `awk` pass replaces the 6.7 s bash loop (finding 8).

## 6. Testing

`tests/unit/test_vpn_state.sh`:

- **Registration:** in `tests/unit_tests.sh` beside `test_quarantine.sh`.
- **Sandbox:**
  - a temp `HOME`, with `XDG_STATE_HOME`, `XDG_CACHE_HOME`,
    `XDG_RUNTIME_DIR` and `VPN_CONFIG_DIR` pointed into it;
  - `VPN_STATE_TEST=1` with `VPN_STATE_SYSTEM_ROOT`;
  - it fails at once if `HOME` isn't under its work directory;
  - never root, except inside `unshare -r`, and never the real
    directories or the network.
- **Clock:** ages come from `STATE_NOW` and `touch -d @<epoch>`, at 300 s
  and 700 s (never the 600 s boundary).
- **Style:** ShellCheck 0.12 `-S warning` and shfmt clean.

**Tests:**

1. **Classification:**
   - every catalogue name lands in its group;
   - `last_profile.sha256`, `quarantine.backup` and
     `kill_switch.state.bak123` (no uppercase) stay `never`;
   - `foo.AbC123` (unknown base) is `unknown`, and 5-, 7-, 9- and
     11-character suffixes are `unknown`;
   - `kill_switch.state.AbC123XyZ0` at 700 s, mode 600, is a leftover; at
     300 s it is "being written"; at mode 644 it is unknown;
   - names with a space, a newline, `*`, `[` and a leading dash are
     `unknown`, never removed, and don't disturb other rows;
   - a live registry pid (a real `sleep`, killed in a trap) is kept; a
     dead pid (from a finished subshell) is a leftover, with its `.lock`;
   - `temp-registry-<pid>.AbC123` is `unknown`;
   - a `measure.*` directory and a `speedtest.*` file are `unknown`.
2. **Table and guard:**
   - the table is well formed: 4 fields, known groups and removers, no
     duplicate key and name;
   - protected groups are `never`;
   - an injected row `S|last_profile|connection|all` is still refused by
     `_state_remove`;
   - `reconnect.lock` in `S` is `old`, and `quarantine.lock` is a lock;
   - every file name the writers in `src/` use in `S`, `C` and `R` is in
     the table (a grep over `src/` against the table).
3. **`clean --all --yes`:**
   - keeps:
     - the connection state, settings and history;
     - every lock;
     - unknown files in `S` and `C`;
     - a stray file in `K`;
     - a leftover at 300 s;
   - removes:
     - the caches and logs;
     - the old files and directories (one holding a symlink to outside:
       its target is untouched);
     - leftovers at 700 s;
     - a dead registry;
   - plain `clean` removes only the caches and leftovers.
4. **Refusals:**
   - root (`unshare -r`, skipped without user namespaces), before any
     scan: the tree is unchanged and nothing is printed to stdout;
   - `--all` without `--yes` and without a terminal (stdin from
     `/dev/null`): returns 1 and removes nothing;
   - `n` and an empty answer through `script -qc` (skipped without
     `script`) remove nothing, and `y` proceeds;
   - an unknown option or subcommand returns 2;
   - `--yes --dry-run` removes nothing.
5. **Places:**
   - a symlinked `S` is listed with its problem and skipped by `clean`;
   - an `S` at mode 755 is skipped;
   - `XDG_RUNTIME_DIR` unset gives `/run/user/$UID/vpn` (a string check).
6. **The removal-time re-check,** through `_state_before_remove`: an empty
   function that the test redefines to change the tree between the plan
   and the removals:
   - a planned cache swapped for a symlink: refused and counted (the type
     differs); the symlink and its target are both untouched;
   - a planned old directory swapped for a symlink to a directory: refused;
   - a planned file swapped for a directory: refused;
   - `S` swapped for a symlink: the whole place is refused;
   - through `_state_before_stat`, an entry deleted between the glob and
     `stat`: the place is scanned again, and no record is misaligned;
   - the failures give return 1, and the other entries are still removed.
7. **Speedtest lock:**
   - a holder (a background `flock`, ready-file handshake, killed and
     waited in a trap) holds the lock: the speedtest leftovers stay with
     the message, the rest is removed, and the return is 0;
   - without a holder, they go, and a `flock -n` probe right after the
     clean succeeds (the lock was released);
   - with no speedtest leftover in the plan, the lock file isn't even
     opened (its mtime is unchanged);
   - a holder and a `speedtest.*` directory older than 600 s (a long
     speedtest): nothing removed.
8. **`--dry-run`:** `find -printf '%p %y %m %s %T@\n' | sort` of the tree
   is the same before and after, with and without `--all`. The same holds
   for `list`.
9. **Problems and exit status:**
   - a cache at 644: `list` returns 1 and names `chmod 600`;
   - an old file at 644: `list` returns 0;
   - `S` at 755: names `chmod 700`;
   - a symlinked cache: a type problem;
   - `last_profile` naming a missing profile, a FIFO, a path outside
     `locations`, or a profile over 1 MiB;
   - a hash that isn't 64 hex, or that doesn't match;
   - bad quarantine lines (named by number, the text not shown), while CRLF
     and uppercase lines aren't problems;
   - bad throughput lines;
   - a profile cache without its header;
   - the owner check: `ST_UID` injected through `_state_add` in a unit
     test of `_state_problems` (another uid isn't available unprivileged);
   - `state_problem_count` equals the problems `list` shows.
10. **`throughput_count_invalid` parity** with `throughput_valid_line` on a
    corpus of 40 valid and invalid lines, including a non-ASCII byte and a
    lone CR.
    - The library is also sourced from another working directory and still
      finds its dependencies.
11. **Paths:**
    - `locations` with the `XDG_*` variables and `VPN_CONFIG_DIR` set and
      unset;
    - `QUARANTINE_FILE` and `THROUGHPUT_FILE` equal `S/quarantine` and
      `S/throughput.tsv`.
12. **Errexit:** under `set -euo pipefail`, `list`, `clean --all --yes` and
    `state_problem_count` on a tree full of problems return their statuses
    without aborting.
13. **Arrays:** after a scan, every `ST_*` array has the same length.
14. **Doctor:** PASS, WARN with 2 problems, "skipped (root)" (`unshare
    -r`), and "skipped (vpn-state not installed)".
15. **CLI and install:**
    - `src/vpn state` equals `src/vpn state list` in the sandbox;
    - `vpn help` lists `state`;
    - `install.sh` and `uninstall.sh` both list `vpn-state`.
16. **Speed:**
    - **Process count:** with a `PATH` shim that logs each `stat`, `find`,
      `sha256sum` and `awk`, `list` on the worst input (§5) makes at most
      4 + old directories + 2 calls, and `sha256sum` is called once.
    - **Time:** a loose wall-clock bound of 3 s on the same input.

**Manual** (MACHINE-VALIDATION §15, PRD success criteria 6–8):

1. `vpn state`: the §1 files show as "older versions", and the backups in
   `~/.config/vpn` as "unknown";
2. `time vpn state`: under 1 s;
3. `vpn state clean --all --dry-run`;
4. `vpn state clean --all`, answering `y`;
5. a connect, then a disconnect with Tailscale DNS back, then an
   auto-reconnect;
6. a check that `-xdev` stops at a mount: only if a test mount is at hand.

## 7. Delivery and docs

One PR: the library, the CLI, the doctor check, `throughput_count_invalid`,
both install lists, the tests and the docs.

- **README:** a new section, "Files the tool keeps", after the commands
  section. It covers:
  - `vpn state`, `clean`, `clean --all` and `--dry-run`, with a short
    example;
  - the groups, and what is never removed;
  - how it differs from `vpn cleanup` (processes and routes, plus
    `~/.cache/vpn/*.cache`).

  The commands table gets a `state` line.
- **CHANGELOG:** under `### Added` in Unreleased (created if absent): "`vpn
  state`: list, locate and clean the files the tool keeps; `vpn doctor`
  reports their problems (#186)".
- **Help:** `vpn help` (a Management line), and `vpn state help`.
- **MACHINE-VALIDATION:** `## 15. vpn state (#186)`, with the manual steps
  of §6.
- **Handoff:** `docs/implementation/SESSION-HANDOFF-186-vpn-state-2026-12-23.md`,
  added with `git add -f`.

## 8. Deviations from the PRD

- **X1.** The temp registry's `temp-registry-<pid>` files in `R` join the
  leftovers, once their pid has gone. The PRD didn't name them.
- **X2.** `speedtest.XXXXXX` are directories. They are removed with the
  directory rule (D5) under the speedtest lock, after the same 600 s age
  as temp files.
- **X3.** PRD R5 says files are removed with `rm -f --` or `rmdir`. An old
  directory is removed with `find -P ./<dir> -xdev -depth -delete`, which
  deletes file by file (`rmdir` can't empty a directory), never follows a
  symlink, and never enters a mount. Symlinks inside are unlinked.
- **X4.** PRD §2 says leftovers are temp files "older than 10 minutes".
  They must also have a `mktemp`-like suffix (uppercase, lowercase and a
  digit), mode 600 and your ownership. A backup of yours named
  `quarantine.backup` or `kill_switch.state.bak123` is never taken for one.

## 9. Requirement trace (PRD §4 and §6)

| PRD | PDR | Tests (§6) |
| --- | --- | --- |
| R1 list, problems, exit status | D3, D4, D6 | 1, 9, 13 |
| R2 locations | D1, D6 | 11 |
| R3 clean | D2, D5 | 3, 7 |
| R4 clean --all, confirmation | D2, D5 | 3, 4 |
| R5 safety | D1, D2, D5, §4 | 2, 4, 5, 6, 8 |
| R6 help, docs | D6, §7 | 15 |
| Q4 doctor | D7 | 14 |
| Success criteria 1–5 | | 1–9 |
| Success criteria 6–8 | §6 Manual | 16 (speed) |

## 10. Agent Review (2026-12-23, v0.1)

| Agent | Score | Must-fix applied in v0.2 |
| --- | --- | --- |
| architecture-designer | 3.5 | `K` without `XDG_CONFIG_HOME`; `R`'s three resolutions; the doctor's guarded source; `uninstall.sh`; the library sources its own dependencies; errexit-safe |
| security-validator | 3.5 | the leftover suffix, mode and owner rule (X4); the speedtest lock held only for its leftovers; content read only from regular files, line numbers only; mount points refused |
| performance-optimizer | 3.5 | the history check in one `awk` pass (6.7 s measured); `stat --printf` with NUL separators; builtins per entry; the worst input in the tests |
| test-automation-qa | 3.5 | the removal-time re-check through `_state_before_remove`; the root refusal and the doctor's skips; the D4 checks; classification edge cases; the CLI sandbox and install lists |
| code-quality-analyzer | 3.8 | the errexit contract; classification into globals, the arrays through `_state_add`; the `stat` parse; the validator boundary; the flock fd on one exit path |
| documentation-knowledge-manager | 4.0 | the status and Q1–Q5; group names and order; X3; the docs plan in §7 |

Most should-fix items are applied too: places validated, removal from
inside the place, the registry rules, `%q` in fixes, the speedtest note, the
exit-status table, the confirmation tests and the process-count speed
test.

Not applied:

- **Removing by directory descriptor:** bash has no `unlinkat`. `cd -P`
  plus the `-ef` check is the equivalent, and races reach only your own
  files.

Re-review of v0.2:

| Agent | Score | Applied in v0.3 |
| --- | --- | --- |
| security-validator | 4.5 | the `realpath -e` check for `last_profile`; the lock in a subshell; `chmod 700` named for a skipped place; a test for an old `speedtest.*` directory under the lock |
| code-quality-analyzer | 4.3 | `%n` compared per record, a rescan, a "changing" place; test 6 made consistent; `BASH_SOURCE`; `LC_ALL=C`; the guarded calls; the test hooks noted |
| documentation-knowledge-manager | 4.5 | test 6; the doctor line as in PRD Q4; empty groups; each removal printed |

## 11. Implementation notes (2026-12-23)

- **Process budget:** a stat per place plus one for the profile's size:
  5, not the "4 + old directories + 2" of §6 item 16. `realpath` resolves
  the profile and the locations directory in one call. The test counts
  `stat`, `find`, `sha256sum` and `awk`.
- **No bounded regex repeats:** bash compiles the regex at every match, and
  `{0,199}` made classification 1.1 ms a name. Names are checked with an
  unbounded class plus a length test, and suffixes with string operations.
  On the worst input (§5), `list` went from 1.36 s to 0.6 s.
- **`locations/`:** it needs no access for others (750 is fine), as `vpn
  doctor`'s permission check says. 700 would have made list and the
  doctor disagree.
- **`state_problem_count --no-config`:** the doctor leaves out the config
  directory and its files, which its own file-permissions check reports.
  A config directory at 755 is then one warning, not two.
- **The doctor's tests** expect 7 checks, and their sandbox now sets
  `XDG_CACHE_HOME` and `XDG_RUNTIME_DIR`.
- **On Doctor Hubert's machine:**
  - `vpn state` takes 0.2 s;
  - all ten older-version entries are found, and the two backups show as
    unknown;
  - it found one real problem: `reconnect.log` at 644, left by an older
    version.

**Review of the code (2026-12-23):**

| Agent | Score | Applied |
| --- | --- | --- |
| code-quality-analyzer | 4.0 | must-fix: an empty `speedtest.*` leftover failed at removal, because the glob options were restored after the scan (`_state_only_files` sets its own). Also: `cnt` no longer both scalar and array; a relative `last_profile` is refused; the lock is opened under `umask 077`; the cache header read takes a last line without newline |
| security-validator | 4.0 | must-fix: only older versions' rows are removed as directories (a "log" that is a directory is never removed); a directory on another device than its place, or a mount point (read from `/proc/self/mountinfo`, no `mountpoint(1)` needed), is refused. Also: content reads capped at 1 MiB and 4096-byte lines; root refused in `state_clean` and `_state_remove_place` too; places must be absolute paths; the lock's open and busy failures say different things; pids without a leading zero |
| test-automation-qa | 3.5 | must-fix: three tests couldn't fail (the lock check now uses a `flock` shim; the `last_profile` tests match the hash and assert their text; the table test takes its names from `src/` and `etc/`). Also: the holder `exec`s its `sleep`; the prompt tests assert the prompt; the unusual names are checked one by one and survive `clean --all`; a dead registry and empty or dotfile-only speedtest leftovers through `clean`; the hooks disarm themselves |

Four mutants (the speedtest branch always taken, the outside-locations and
1 MiB checks off, directories removable in any group) each now fail one
test.

Not applied:

- **`LC_ALL=C` around the character classes:** bash ≥ 5 uses ASCII ranges
  in globs (`globasciiranges`), and glibc ≥ 2.28 uses code-point ranges in
  regexes.
- **A FIFO swapped in between the type check and a content read:** the
  read would block, but only your own `vpn state`, on a file you swapped
  yourself.

## 12. Approval

Approved 2026-12-23 by Doctor Hubert (v0.3), with deviations X1–X4.
