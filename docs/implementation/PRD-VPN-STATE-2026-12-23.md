# PRD: `vpn state`, see and clean what the tool keeps on disk

**Document Version**: 0.2 (revised after agent review; approved)
**Date**: 2026-12-23
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-23 by Doctor Hubert (v0.2), with the recommended answers to all five open questions
**Issue**: #186

---

## 1. Executive Summary

### Problem Statement

The tool keeps its files in five places:

- `~/.config/vpn`: settings, credentials and profiles;
- `~/.local/state/vpn`: logs, reconnect state, history, and **the profile
  and latency caches**;
- `~/.cache/vpn`: the external IP cache only;
- `/run/user/$UID/vpn`: the user's locks and speedtest work files;
- `/run/protonvpn-manager*`: root's runtime files (session, hooks, watcher).

Nothing shows what is there or which files still matter. Older versions
also left files behind that nothing reads any more. On Doctor Hubert's
machine, besides the current files:

- **In the state directory:** `openvpn.log`, `reconnect.attempts` and
  `reconnect.lock`. Since #300 and #376 these live in `/run/protonvpn-manager`.
- **In the cache directory:** `credentials/`, `sessions/`, `locks/`,
  `migration-backup/`, `totp-used-codes`, `rate-limit-state` and
  `rate-limit.log`.
  - These come from the older "enterprise" version, and nothing in `src/`
    reads them.
  - `credentials/` and `sessions/` may hold old credentials. `vpn state`
    names them and never reads them.
- **A temp file of an interrupted write:** `vpn_profiles.cache.XXXXXXXXXX`.

Clearing a cache today means knowing its path. `vpn cleanup` removes only
`~/.cache/vpn/*.cache`, and it stops VPN processes first. That never
reaches the two caches the tool actually uses, which are in the state
directory.

### Proposed Solution

A `vpn state` command with four subcommands:

- **`list`**: every file the tool knows, grouped by what it is, with size,
  age and problems;
- **`locations`**: the directories;
- **`clean`**: removes the caches and the leftovers of interrupted writes;
- **`clean --all`**: also removes the logs and a **fixed list** of files of
  older versions.

What it may remove is an allowlist of known names. Anything it doesn't know
is listed as "unknown" and never removed. It never removes settings,
credentials, profiles, connection state, history or locks.

## 2. What the tool keeps (from the source, 2026-12-23)

`S` = `~/.local/state/vpn`, `C` = `~/.cache/vpn`, `K` = `~/.config/vpn`,
`R` = `/run/user/$UID/vpn`.

| Group | Path | Files | Removed by |
|---|---|---|---|
| **Settings** | K | `config`, `vpn-credentials.txt`, `locations/` | never |
| **Connection state** | S | `last_profile`, `last_profile.sha256` (read by the hooks and the watcher, as you) | never |
| | S | `kill_switch.state` | never |
| | S | `tailscale-dns-paused` (without it, Tailscale DNS isn't given back) | never |
| **History** | S | `quarantine`, `throughput.tsv` (your decisions and measurements) | never (`vpn profiles restore --all` empties the quarantine) |
| **Logs** | S | `vpn_connect.log`, `vpn_manager.log`, `vpn_errors.log`, `reconnect.log`, `sleep-hook.log` | `clean --all` |
| **Caches** | S | `vpn_profiles.cache`, `vpn_performance.cache` | `clean` |
| | C | `external_ip.cache` | `clean` |
| **Locks** | S | `vpn_profiles.cache.lock`, `vpn_performance.cache.lock`, `throughput.tsv.lock`, `quarantine.lock` | never |
| | R | `vpn_manager.lock`, `vpn_connect.lock`, `vpn_speedtest.lock` | never |
| **Leftovers** | S, C | `<known file>.XXXXXX` and `.XXXXXXXXXX` temp files of an interrupted write, older than 10 minutes | `clean` |
| | R | `measure.*` and `speedtest.*` of an interrupted speedtest, while no speedtest holds its lock | `clean` |
| **Older versions** | S | `openvpn.log`, `reconnect.attempts`, `reconnect.lock` | `clean --all` |
| | C | `credentials/`, `sessions/`, `locks/`, `migration-backup/`, `totp-used-codes`, `rate-limit-state`, `rate-limit.log` | `clean --all` |
| **Unknown** | S, C, K, R | anything not named above (e.g. `vpn-credentials.txt.backup`, `locations.bak-*` that you made) | never |
| **System (root)** | `/run/protonvpn-manager`, `-session`, `-watch` | the session (holds secrets), the hooks' locks, logs and counters, the watcher's pid and state | never; shown read-only |

About the system row:

- **Shown:** whether each directory exists, and the watcher's state, which
  is readable as you.
- **Never shown or read:** the session's `profile.ovpn`, `credentials` and
  `wg.conf`.

The locks are flock files. Removing one while a command waits on it would
let two commands run at once, so they are never removed. An empty lock
file costs nothing.

## 3. User Stories

1. **As a user,** I want to see everything the tool keeps, with sizes, so I
   know what is on my disk and where.
2. **As a user,** I want to clear the caches when something looks stale,
   without disconnecting.
3. **As a user,** I want to remove what older versions left behind, which
   may include credentials, without reading the source.
4. **As a user,** I want to know about a file with the wrong permissions,
   owner or content, before it causes a failure.
5. **As a user,** I want a clean that can't break auto-reconnect, the kill
   switch, Tailscale DNS, or a file of mine the tool doesn't know.

## 4. Requirements

### R1. `vpn state` and `vpn state list`

- Shows the groups of §2 in that order. Each file shows its size and age;
  a directory shows its total size and file count. Empty groups aren't
  shown, except Settings.
- Marks a **problem** in a file the tool uses (Settings, Connection state,
  History, Logs, Caches):
  - **permissions:** a file that isn't 600, or a directory that isn't 700;
  - **owner:** not yours. Not reported for a file younger than 1 minute: a
    root hook may be between creating it and giving it to you;
  - **type:** a symlink, or anything but a regular file;
  - **content:**
    - `last_profile` names a profile that no longer exists, so
      auto-reconnect would fail;
    - `last_profile.sha256` doesn't match the profile;
    - the profile cache has no `# CACHE_DIR=` or `# CACHE_MTIME=` header;
    - a `quarantine` or `throughput.tsv` line doesn't parse. The checks
      reuse the parsers in `vpn-quarantine` and `vpn-throughput`.
- Each problem names its fix (`chmod 600 <file>`, `vpn connect` again, and
  so on), but `list` doesn't apply it.
- Files of older versions and unknown files are listed as **information**,
  not as problems.
- Ends with one summary line: the total size, the problems, and what
  `clean` and `clean --all` would free.
- Reads only and changes nothing.
- Exit status 1 only for a problem in a file the tool uses; otherwise 0.

### R2. `vpn state locations`

- One line per directory: the label, a tab, then the path. The fixed
  labels are `config`, `state`, `cache`, `runtime`, `system-run`,
  `system-session` and `system-watch`.
- The XDG directories are resolved as the scripts resolve them. The system
  paths are fixed.

### R3. `vpn state clean`

- Removes the caches and the leftovers of §2. Nothing else.
- Prints each file removed and the size freed.
- Works while connected:
  - **Caches** are rebuilt on demand. Each is written to a temp file and
    renamed into place, so a reader sees either the old file or the new
    one.
  - **A temp file** younger than 10 minutes may belong to a running writer,
    so it stays.
  - **Speedtest work files** stay while a speedtest holds its lock.
- No prompt: nothing it removes is needed.

### R4. `vpn state clean --all`

- `clean`, plus the logs and the fixed list of older-version files.
- Shows the list, then asks once for confirmation. `--yes` skips the
  prompt. Without a terminal and without `--yes`, it refuses.
- **Never removes:**
  - Settings, Connection state, History, locks and unknown files;
  - anything in `~/.config/vpn`;
  - anything in root's `/run` directories, including the live OpenVPN log
    in `/run/protonvpn-manager-session`.
- An older-version directory is removed only if:
  - it is yours and not a symlink;
  - nothing inside it is a symlink to outside;
  - and it is removed file by file, staying on one filesystem.

### R5. Safety (all subcommands)

- **The allowlist is in code.** Only the names and patterns of §2 are
  removable. The "never" groups are a second check: those names are
  refused even if the allowlist is wrong.
- **No symlinks:** never through a symlink, and never in a directory that
  is one. Each path is checked under its own directory, and removed with
  `rm -f --` or `rmdir`, never `rm -rf`.
- **Never as root:** with `EUID` 0 it refuses. The files are yours, and
  root removing by name in your directories is what #372 closed. Tests run
  unprivileged, with the `XDG_*` directories pointed elsewhere.
- **`--dry-run`:** shows what `clean` or `clean --all` would remove, and
  changes nothing.

### R6. Help and docs

- `vpn help` lists `state`. `vpn state help` lists the subcommands.
- README: a short section. CHANGELOG: Added.

## 5. Non-goals

- Editing settings (that's `vpn config`) or the quarantine (that's
  `vpn profiles`).
- Repairing problems. `list` names the fix (Q3, decided: no `vpn state fix`).
- Log rotation or size limits.
- **Files outside the five places:**
  - the `/tmp` fallbacks: the temp registry, and the lock directory when
    `XDG_RUNTIME_DIR` is unset;
  - `best-vpn-profile`'s work directories;
  - the live gate's `/run/protonvpn-manager-dead-peer-gate.*` files.
- Root's files: listed, never changed.

## 6. Success Criteria

**Unit tests** (in a temp home, unprivileged):

1. Every name in §2 is classified into its group, and an unknown file is
   classified as "unknown".
2. `clean --all --yes` leaves alone:
   - the four connection-state files;
   - `config`, the credentials and the profiles;
   - History;
   - every lock;
   - an unknown file;
   - a stray file in `~/.config/vpn`.
3. Refused or skipped:
   - a symlinked file;
   - a symlinked older-version directory (`locks` → elsewhere);
   - root;
   - a temp file younger than 10 minutes;
   - speedtest files while a real `flock` holds the speedtest lock;
   - `clean --all` without `--yes` and without a terminal.
4. `--dry-run` changes nothing (a before and after snapshot of the tree).
5. Exit status: 1 for a cache that isn't 600, and 0 for an older-version
   file that isn't 600.

**On Doctor Hubert's machine** (a manual check, recorded in
MACHINE-VALIDATION):

6. `vpn state` lists:
   - the §1 files as "older versions";
   - the backups in `~/.config/vpn` as "unknown".
7. Run `clean --all --yes`, then `vpn state`. Afterwards, these still work:
   - a connect;
   - a disconnect, with Tailscale DNS given back;
   - an auto-reconnect.
8. `vpn state` takes under 1 s. The `last_profile` hash is the only read of
   a profile.

## 7. Open Questions

- **Q1. Unknown files:** only listed, or removable? Recommended: only
  listed.
  - The tool can't tell a backup of yours from junk.
  - Your `vpn-credentials.txt.backup` and `locations.bak-*` show why.
- **Q2. Logs in `clean --all`?** Recommended: yes.
  - They are recreated at the next command.
  - The hooks' logs in `/run` and the live OpenVPN log aren't touched.
- **Q3. `list` repairs problems (`vpn state fix`)?** Recommended: no, not
  in this issue. A repair touches credentials and root's leftovers, which
  is a separate decision.
- **Q4. Does `vpn doctor` include the problems?** Recommended: yes, one
  line ("state files: N problems, see vpn state").
  - The check is shared code, in a new `src/vpn-state` that both use.
  - Older versions and unknown files don't count as problems.
- **Q5. The older-version list in `clean --all`, or behind its own flag?**
  Recommended: in `clean --all`.
  - The list is fixed and names each file.
  - The confirmation shows them before anything is removed.
