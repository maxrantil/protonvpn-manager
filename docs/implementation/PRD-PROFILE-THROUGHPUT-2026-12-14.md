# PRD: Measure tunnel throughput and quarantine slow profiles

**Document Version**: 0.2 (draft, revised after review)
**Date**: 2026-12-14
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-14 by Doctor Hubert (v0.2)
**Related Issue**: #297

---

## 1. Executive Summary

### Problem Statement

Profiles are ranked by latency only (`best-vpn-profile`: ICMP/TCP round-trip
time). Low latency doesn't mean usable bandwidth. Of the 45 profiles in
`~/.config/vpn/locations`, some are fast and others barely usable. The
motivating case uploads at about 2 MB/s (16 Mbit/s), far below the others.
Nothing records this, so `best`, failover and random selection keep picking
the slow ones.

### Proposed Solution (phase 1)

1. **`vpn speedtest [<profile>... | --all] [--upload]`**, opt-in and never
   automatic: for each profile it connects through the normal path, measures
   throughput with `curl` bound to the tunnel, records the result and moves on.
   At the end it restores your original state (connected to the same profile,
   or disconnected).
2. **A history** in `$XDG_STATE_HOME/vpn/throughput.tsv`.
3. **Quarantine through an exclude list** (`$XDG_STATE_HOME/vpn/quarantine`).
   Every automatic profile choice skips listed profiles, and profile files are
   never moved or changed.
4. **Proposals, confirmed by you**. `vpn speedtest` names the profiles that meet
   the rule. `vpn profiles quarantine|restore <name>` and
   `vpn profiles quarantined` act on them.

Automatic quarantine, throughput in `vpn status`, and throughput in `best`'s
ranking are phase 2. Each gets its own issue once there is data.

### Success Criteria

1. With samples from at least two days, `vpn speedtest` names the profiles that
   are clearly slower than the rest. After `vpn profiles quarantine`, no
   automatic choice (`best`, failover, country, random, Secure Core) picks them.
2. `vpn profiles restore` brings a profile back at once. The profile directory
   is byte-identical before and after any run.
3. Nothing measures implicitly or in the background. No measurement traffic
   ever leaves outside the tunnel.
4. Tests use fakes only.

## 2. Background

- Profile selection reads `get_cached_profiles` (`vpn-connector`):
  - `find_profiles_by_country` feeds `connect_random`, `connect_by_country` and
    `best_server_connect`;
  - `detect_secure_core_profiles`, `list_profiles` and
    `interactive_profile_selection` read it directly;
  - `best-vpn-profile` has its own `list_profiles` (for `best`, `test`, `rank`),
    and `vpn-doctor` calls it.
- The latency cache is `$XDG_STATE_HOME/vpn/vpn_performance.cache`.
- Connecting and disconnecting go through the kill switch, the DNS guard and the
  Tailscale pause (#295), and the connector traps INT, TERM and EXIT.
- `curl` is already a dependency.

## 3. Requirements

### Functional

- **FR1, the run**:
  - Before the first measurement, `vpn speedtest` records the original state
    (the profile **path** if connected), takes the connect lock (no
    `vpn connect` or second speedtest meanwhile), and prints that the network
    drops between profiles.
  - **The original state is restored** from the speedtest's own EXIT, INT and
    TERM trap, separate from the connector's. Restoring ignores quarantine. A
    failed restore is reported, never silent, and recorded as
    `restore=failed`.
  - `--all` states the expected time (45 profiles: about 15-30 minutes) and asks
    for confirmation unless `--yes` is given.
- **FR2, each measurement**:
  - It connects with the normal connector path and reads the tunnel device from
    the connector, not a hardcoded `tun0`.
  - Right before `curl` it checks that the device is up and that the route to
    the target goes through it. Otherwise it records nothing for that profile.
  - `curl` runs with `--interface <tunnel>`, `--proto =https`, `--max-redirs 0`,
    no cookies, a fixed User-Agent and `--max-time SPEEDTEST_SECONDS`
    (default 10).
  - **Download**: `SPEEDTEST_DOWN_URL`, default
    `https://speed.cloudflare.com/__down?bytes=25000000`.
  - **Upload** (with `--upload`): a 10 MB body of random bytes, generated in
    memory and posted to `SPEEDTEST_UP_URL` (default
    `https://speed.cloudflare.com/__up`).
  - Speeds are converted to **Mbit/s** (`%{speed_download}` and
    `%{speed_upload}` are bytes/s, ×8/10⁶). A transfer that moved less than 1 MB
    counts as failed, not as slow.
  - The URLs must be `https://`, and anything else is refused.
- **FR3, history**: `throughput.tsv` holds one line per measurement:
  `epoch<TAB>profile<TAB>down_mbps<TAB>up_mbps<TAB>rtt_ms`, where an empty field
  means not measured (no upload, or RTT blocked). It is written atomically
  (temp file and rename), never through a symlink, mode 600, keeps its last
  5000 lines, and is validated line by line when read.
- **FR4, the proposal rule**: the comparison is relative, not absolute, so a slow
  home line doesn't condemn everything. Each profile's figure is the median of
  its last `SPEEDTEST_SAMPLES` (3) measurements within 30 days. A profile is
  proposed when its median download, or its median upload where measured, is
  below `SLOW_FRACTION` (default 0.3) of the median of all measured profiles,
  and at least 2 of those samples fall on 2 different local days.
  - Optional absolute floors, `MIN_DOWNLOAD_MBPS` and `MIN_UPLOAD_MBPS` (off by
    default), add to the rule.
  - When more than half of the measured profiles qualify, nothing is proposed.
    The run says the line itself looks slow.
- **FR5, the quarantine list and where it applies**:
  - `quarantine` holds one profile basename per line, without the extension.
    It is written atomically, mode 600, never through a symlink.
  - **One filter function** removes listed profiles from what
    `find_profiles_by_country`, `detect_secure_core_profiles` and
    `best-vpn-profile`'s `list_profiles` return.
  - `vpn list`, the interactive pick and `best-vpn-profile test` show them with
    `[quarantined]`.
  - An explicit `vpn connect <profile>` or `custom` still works, with a note.
  - `connect <cc>` with every profile of that country quarantined says so and
    suggests `vpn profiles restore`.
- **FR6, commands**:
  - `vpn profiles quarantined` lists the entries; an unknown name is shown with
    a warning.
  - `vpn profiles quarantine <name>...` and `vpn profiles restore <name>...|--all`.
  - `vpn speedtest --report` shows the medians and proposals from history,
    without measuring.

### Non-functional

- **NF1**: no timer or hook ever measures.
- **NF2**: measurement traffic only goes through the tunnel (FR2: `curl` bound
  to it, the route checked before each transfer). A tunnel that drops mid-run
  ends that profile's measurement.
- **NF3**: auto-reconnect (`50-vpn-reconnect`) does not act during a run. The
  run holds the connect lock, and the PDR makes sure the hook respects it.
- **NF4, privacy**: Cloudflare sees each exit IP and when it was tested, but
  not the home IP. It's opt-in, documented, and the uploads are random bytes.

### Out of Scope (phase 2, separate issues)

- `QUARANTINE=auto`.
- Throughput in `vpn status` and in `best`'s ranking.
- WireGuard profiles (#223).

## 4. Decisions on the issue's open questions (proposed)

| Question | Proposal | Why |
| --- | --- | --- |
| Target | Cloudflare's speed endpoints, configurable, `https` only | `curl` only, near most exits, no account |
| Upload too? | Yes, opt-in (`--upload`) | The motivating case is upload, but it doubles the time |
| Move files or exclude list? | Exclude list, by basename | Profiles stay intact, a re-download keeps the list, restore is instant |
| Automatic or confirmed? | Confirmed (phase 1); automatic is phase 2 | One bad evening shouldn't drop a server |
| Threshold | Relative to all profiles (30% of their median), absolute floors optional | 16 Mbit/s is slow next to the others, but would pass an absolute floor; a slow home line must not condemn everything |

## 5. Risks

- **R1**: Cloudflare may rate-limit or change the endpoints. The URLs are
  configurable, and a failed transfer is never counted as slow.
- **R2**: the run changes the network each time: kill switch, DNS guard and the
  Tailscale DNS pause (#295). They are restored as on any disconnect; the
  warning and the `--all` confirmation say so. With an active SSH session or a
  transfer, the user should not run it.
- **R3**: the selection filter must cover every path (FR5). A test greps every
  consumer of `get_cached_profiles` and `best-vpn-profile`'s list.

## 6. Testing

- **Unit**:
  - **History**: the format, validation, trimming, atomic writes and symlink
    refusal.
  - **The proposal rule**: samples, days, the relative threshold, the
    more-than-half guard, optional floors, upload missing.
  - **The list**: its commands and the basename and extension handling.
- **Selection**: every automatic path skips quarantined profiles, with a test
  over all consumers. An explicit profile still connects, with the note.
- **Integration**:
  - **Fakes**: `vpn speedtest` with a fake connector and a fake `curl` (speeds
    and failures from the test, including a failure mid-run).
  - **Restore**: after a normal end, after INT and TERM (real signals, in a
    sandbox), and with a failed restore reported.
  - **Untouched files**: the profile directory is byte-identical afterwards.
- **Live** (MACHINE-VALIDATION): runs of a few profiles on two days, a
  proposal, then quarantine and restore.

## 7. Agent Review (2026-12-14)

general-purpose-agent: 3.5/5 on v0.1. All findings applied in v0.2:

- **Blockers fixed**:
  - every selection path is listed, with one filter function;
  - the restore trap, failures and quarantine-blind restore are specified;
  - `curl` is bound to the tunnel and the route rechecked before each
    transfer.
- **Should-fix applied**:
  - the relative threshold, the more-than-half guard and distinct days;
  - units in Mbit/s (the issue's "2 MB/s" is 16 Mbit/s);
  - privacy stated, `https` only, no redirects;
  - the upload body and the minimum transfer size;
  - the connect lock and auto-reconnect during a run;
  - atomic, symlink-safe files;
  - phase-2 items split out, the time estimate corrected.

At the PDR: the core agents.

## 8. Approval

- [x] Doctor Hubert approves the PRD (2026-12-14), including the section 4 decisions
