# PDR: error messages that say what to do next

**Document Version**: 0.2 (revised after the six-agent review; approved)
**Date**: 2026-12-24
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved 2026-12-24 by Doctor Hubert (v0.2)
**PRD**: `docs/implementation/PRD-ACTIONABLE-ERRORS-2026-12-24.md` (approved 2026-12-24, v0.2)
**Issue**: #191

The PRD's open questions were decided as recommended:

- **Q1:** no error codes and no `vpn help error`.
- **Q2:** the `COMPONENT:` line leaves the screen. The log keeps it.
- **Q3:** no "did you mean".
- **Q4:** two PRs.
- **Q5:** library messages add an indented `Fix: <command>` line.

---

## 1. Summary

| PR | Part | File | What changes |
| --- | --- | --- | --- |
| 1 | `vpn_error` | `src/vpn-error-handler` | no `COMPONENT:` line, no error ID, no wrong templates; helpers take the caller's message; every caller converted (D1) |
| 1 | Install incomplete | `src/vpn` | one `component_missing` function replaces 18 calls (D2) |
| 1 | Packages | `src/vpn-utils`, `vpn-error-handler`, `vpn-connector`, `vpn-doctor` | `package_for_program`: `ip` → `iproute2` and so on (D3) |
| 1 | Unknown command, wrong commands | `src/vpn`, `src/vpn-manager` | `vpn kill-all`, which doesn't exist, becomes `vpn kill` (D4) |
| 1 | Session files | `src/vpn-connector` | a next step for the three session-file failures (D5) |
| 1 | Tests | `tests/unit/test_error_handler.sh`, `tests/unit/test_error_messages.sh` (new) | the checks of D11, items 4, 10, 11, 12 |
| 2 | OpenVPN connect | `src/vpn-connector` | the last reason kept, sorted into four kinds, each with its step (D6) |
| 2 | Authentication | `src/vpn-connector` | which credentials Proton expects (D7) |
| 2 | WireGuard | `src/vpn-connector` | the rollback said, and the next step (D8) |
| 2 | Credentials, profiles, countries | `src/vpn-connector`, `vpn-validators`, `best-vpn-profile` | `Fix:` lines; the countries you can connect to (D9) |
| 2 | Kill switch, cleanup, OpenVPN start | `src/vpn-kill-switch`, `vpn-manager`, `vpn-connector` | the state left, and the step (D10) |
| 2 | Tests | `tests/unit/test_error_messages.sh`, `tests/unit/test_kill_switch.sh` | items 1–3, 5–9, 13 from fakes |
| both | Docs | README, DEVELOPER_GUIDE, CHANGELOG, MACHINE-VALIDATION, handoffs | §6 |

**Which label where.** One rule for the whole tool:

- **Scripts that use `vpn_error`** (`vpn`, `vpn-connector`, `vpn-manager`,
  `vpn-state`) label the step `NEXT STEPS:`. That includes their plain
  `echo` failures, such as the cleanup messages.
- **Everything else** (libraries and root code: `vpn-validators`,
  `vpn-utils`, `vpn-kill-switch`, `vpn-doctor`, `best-vpn-profile`, the
  hooks) adds an indented `Fix:` line.

**Additions beyond the PRD's catalogue** (small, in the PRD's spirit):

- `vpn-manager:592` and `:597` (D4);
- `vpn-doctor`'s component and package lines (D2, D3);
- the connector's dependency `DETAILS` naming programs, not packages (D3);
- `permission_error` and `config_error` removed (D1). The handler is
  sourced only by this repository's scripts, so nothing outside uses them.

## 2. Findings that shape the design (code, 2026-12-24)

1. **`vpn_error` has 10 direct callers in `src/` and six helpers.**
   - The direct calls: `vpn:454`; `vpn-connector:804`, `:1013`, `:1061`,
     `:1069`, `:1076`, `:1084`, `:1088`, `:1122`, `:1699`.
   - `file_not_found_error` is called 22 times: 19 in `vpn`, 3 in the
     connector.
   - `process_error` is called twice (`vpn-manager:592`, `:597`).
   - `dependency_error` is called from the connector (`:442`, `:1656`).
   - `network_error` is called once (`vpn-connector:425`).
   - `critical_process_error` is called once (`vpn:160`).
   - `permission_error` and `config_error` are called only by
     `test_error_handler.sh`.
   - No caller passes the 7th argument, the error ID.
2. **18 of the 19 `file_not_found_error` calls in `vpn`** are a missing or
   non-executable component, with the same suggestion, "Check installation
   and file permissions". That includes `vpn-state` (`:331`) and
   `vpn-kill-switch` (`:387`). The 19th (`:266`) is the profiles
   directory. The template message of all 22 calls is "Configuration file
   not found".
3. **A wrong command in a next step:** `vpn-manager:597` says to try
   `vpn kill-all`, which isn't a `vpn` command. `vpn kill` calls
   `vpn-manager kill-all` (`vpn:270`). `vpn-manager`'s own usage text
   (`:1386`, `:1391`) names its internal `kill-all` correctly, and stays.
4. **OpenVPN's reason:**
   - `openvpn_failure_reason` (`vpn-connector:1174`) keeps up to three
     scrubbed log lines.
   - It keeps only lines matching
     `error|unreachable|refused|timed? ?out|fail|cannot|fatal|exiting|restarting|resolve`,
     and drops lines matching a denylist (`username|password|…`).
   - `openvpn_reason_headline` picks one.
   - The headline is local to each attempt (`:1536`). The final message
     (`:1568`) has none, and the loop reaches it only after timeouts:
     authentication returns 1 at once.
5. **`wg_setup` rolls back every failure** after its key-file check:
   - every later step goes through `_wg_fail` or `_wg_refuse_setup`
     (`vpn-wireguard:342`–`:469`), each with its reason;
   - the key-file refusal (`:336`) comes before any change.

   Only the connector's last line (`:1717`) lacks a step.
6. **The kill switch** loads each family with one `iptables-restore
   --noflush` (`vpn-kill-switch:574`, `:582`).
   - **IPv4 fails:** no new rules are applied. A kill switch that was
     already on keeps its old rules.
   - **IPv6 fails:** IPv4 is already loaded and blocks. Nothing rolls back
     and `save_state` isn't reached.
   - **`is_enabled`** (`:926`) reads the live jumps.
   - **`disable_kill_switch`** (`:615`) removes the live chains and jumps
     of both families without the state file.
7. **Countries:**
   - **Listings and selection leave out WireGuard on purpose.**
     `get_cached_profiles` (`vpn-connector:319`) drops every `.conf`
     (PRD-WIREGUARD FR8). WireGuard profiles are chosen by path.
   - **`find_profiles_by_country`** (`:765`) takes the first two-letter
     token after an optional `wg-`, skips Secure Core
     (`^(ch|is|se)-[a-z]{2}-[0-9]+`), and applies `quarantine_filter`
     (`:783`).
   - **`get_available_countries`** (`:842`) uses three other regexes, no
     Secure Core skip and no quarantine filter. It forks three times per
     profile.
   - **The invalid-code message** prints a fixed list of 12 (`:805`).
8. **`vpn-doctor:189`** suggests `sudo pacman -S ip` for a missing `ip`.
   The package is `iproute2`.
9. **The suggested credentials command** (`vpn-connector:988`) is
   `echo -e 'username\npassword' > <file>`. It puts the password in the
   shell history and creates the file with the umask's mode.
10. **Source order:** `vpn` loads `vpn-utils` before the handler (`:16`,
    `:63`); the connector loads the handler first (`:125`–`:126`).
11. **Tests that assert on text or signatures that change:**
    - `test_error_handler.sh`:
      - `:83` (component shown);
      - `:95` ("Configuration file not found");
      - `:138`–`:215`: the old helper signatures and templates
        (`permission_error`, `config_error`, `process_error`,
        `dependency_error`, `critical_process_error`);
      - `:220` (`ERR-001`);
      - `:233` and other `vpn_error` calls without a step;
    - `e2e_tests.sh:183` ("Invalid country code", from
      `best-vpn-profile:237`);
    - `integration_tests.sh:55` ("Unknown command");
    - `test_hardening.sh:598` ("OpenVPN could not be started" in the log).

## 3. Decisions, PR 1

### D1 `vpn_error` (PRD R1)

**Output:**

```text
[ERROR] <CATEGORY>: <message>
DETAILS: <context>
NEXT STEPS: <next step>
```

- `COMPONENT:` is no longer printed. `log_error` keeps it.
- The `ERROR ID` line and the 7th parameter are removed.
- `DETAILS:` stays optional.

**The next step is required (6th argument).**

- `vpn_error` no longer falls back to `ERROR_ACTIONS`. Helpers pass their
  defaults themselves, as `network_error` does today.
- **A call without one** still prints the error (message and details), and
  then `NEXT STEPS: none given (a bug: please report it)`. It returns as
  its severity says. The user always sees the real error. The D11 checks
  catch the call before it ships.
- A missing message keeps today's `[INTERNAL ERROR]` line.

**Templates:**

- `ERROR_TEMPLATES` loses `FILE_NOT_FOUND` and `PROCESS_FAILED`, and
  `ERROR_ACTIONS` loses `PROCESS_FAILED`.
- A D11 check fails on any key nothing reads.

**Helpers:** every argument is read with `${n:-}`, so `set -u` can't abort
before the error prints.

| Helper | Signature | Message |
| --- | --- | --- |
| `file_not_found_error` | `component what path next_step` | `<what> not found`, `DETAILS: <path>` |
| `process_error` | `component message details next_step` | the caller's message |
| `network_error` | unchanged | unchanged |
| `dependency_error` | `component program...` | `Required programs missing`; the step from D3 |
| `critical_process_error` | unchanged | see D10 |
| `permission_error`, `config_error` | removed | no caller in `src/` |

**Every caller is converted in PR 1:**

- the 22 `file_not_found_error` calls;
- the 2 `process_error` calls;
- the 2 `dependency_error` calls.

A call in the old form would still run and print the wrong parts, so the
D11 arity check covers every helper call.

**Unchanged:**

- the severities and the categories;
- the return codes (1, 2, 0);
- colours through `vpn-colors`;
- the log line.

### D2 Install incomplete (catalogue 4; PRD success criterion 4)

`src/vpn` gets one function, defined after the handler is sourced
(`:63`). The 18 component calls of finding 2 use it:

```bash
# A component of the tool is missing or not executable: the install is
# incomplete. Args: $1 = path. Exits 1.
component_missing() {
    file_not_found_error "$COMP_VPN_MAIN" "A component of vpn" "$1" \
        "The installation is incomplete. Reinstall: from the source directory, ./install.sh; from a package, reinstall the package. Then: vpn doctor"
    exit 1
}
```

- `vpn:266`, the profiles directory, isn't a component and goes through
  D9.
- `vpn-doctor`'s component checks (`:697`, `:706`) add the indented line
  `Fix: reinstall (./install.sh from the source directory)`.

### D3 Program → package (catalogue 10)

**`package_for_program`** goes in `vpn-utils`:

- It is a pure function. It prints the package name and always returns 0.
- It is a `case` statement with a `*)` default.
- Callers assign its output: `pkg=$(package_for_program ip)`. They never
  use it in an `&&` list.

| Program | Package |
| --- | --- |
| `openvpn` | `openvpn` |
| `ip` | `iproute2` |
| `flock` | `util-linux` |
| `wg` | `wireguard-tools` |
| `resolvconf` | `openresolv` |
| `iptables`, `ip6tables` | `iptables` |
| anything else (`curl`, `bc`) | the program's name |

**`dependency_error component program...`:**

- It prints `DETAILS: Missing: <programs>` and `NEXT STEPS: sudo pacman -S
  <packages>`, each package once.
- It calls `package_for_program` when `declare -F` finds it, and otherwise
  uses the program's name. The handler doesn't depend on `vpn-utils`'
  load order (finding 10).

**The callers:**

- the connector's check (`:437`–`:442`) collects program names (`ip`, not
  `iproute2`);
- `:1656` passes `wg`;
- `:1013` (OpenVPN not at its trusted path) builds its step from
  `package_for_program openvpn`;
- `vpn-doctor:189` uses the same mapping in its `Install with:` line.

### D4 Unknown command and wrong commands (catalogue 11)

- The unknown command's text stays (`integration_tests.sh:55`). Its step
  becomes `Run 'vpn help' for the list of commands`.
- `vpn-manager:597`: `vpn kill`, not `vpn kill-all`.
- `vpn-manager:592`: its step, "Check if process still exists or requires
  elevated permissions", becomes `Check it: ps -p <pid>; then: vpn kill`.

### D5 Session files (catalogue 12)

- The three failures (`vpn-connector:1076`, `:1084`, `:1088`) get the same
  step: `sudo could not write in <dir>. Check that sudo works for you:
  sudo -v; then: vpn doctor`.
- `vpn doctor` checks the sudoers rule already, so it is the second step.

## 4. Decisions, PR 2

### D6 OpenVPN connect (catalogue 1)

**The reason is kept.**

- `connect_openvpn_profile` declares `local last_reason="" last_lines=""`
  before the loop.
- In the loop: `if [[ -n $reason ]]; then last_reason=$reason;
  last_lines=$reason_lines; fi`. An `if`, not an `&&` list, so an empty
  reason can't trip `set -e`.
- After the loop, the final message prints `Reason: <last_reason>` under
  the `Failed to connect…` line.
- The return value stays 2.

**`openvpn_reason_kind`** runs once, after the loop, on `last_lines` (all
three lines, not only the headline). Nothing is added to the wait loop's
ticks. It sorts them by fixed strings (`grep -E`, case-sensitive), in this
order:

| Kind | OpenVPN strings | Next step |
| --- | --- | --- |
| `profile` | `VERIFY ERROR`, `certificate verify failed`, `Options error` | `The server or the profile was refused. Download the profile again from account.protonvpn.com/downloads and replace <file>. On a network you don't trust (a captive portal, hotel Wi-Fi), the error can come from the network: don't download over it.` |
| `network` | `RESOLVE: Cannot resolve host`, `Network is unreachable`, `No route to host` | `This computer couldn't reach the server. Check the network connection, then: vpn doctor` |
| `timeout` | `TLS key negotiation failed`, `Connection timed out`, `Inactivity timeout` | `The server didn't answer. Try another: vpn best, or vpn connect <cc> for another country. Details: vpn logs` |
| `other` | anything else | `Try another server: vpn best. Details: vpn logs` |

- **`TLS key negotiation failed`** means no answer within 60 s: `timeout`,
  not `profile`. A test pins it.
- **`Cannot load`** isn't matched. It also covers an unreadable file, so
  "download again" could be wrong. It falls to `other`, whose step is safe.
- **`openvpn_failure_reason`'s keep filter** adds `no route`, so `No route
  to host` reaches the kind. Every test line is one that survives the
  filter.
- **The strings are from OpenVPN 2.6.** An unknown line falls to `other`.

**Nothing raw reaches the error log.**

- `openvpn_failure_reason`'s denylist adds
  `AUTH_FAILED|auth-user-pass|PUSH|peer-info`.
- The `vpn_error` calls (D10) log only the headline, through that same
  function, never a new read of the log.

### D7 Authentication (catalogue 2)

`check_authentication_failure` (`vpn-connector:1247`) prints, through
`announce_connection_status failed`, then two more lines:

```text
✗ Authentication failed: Proton refused the username or password in <file>
  It needs the OpenVPN / IKEv2 username and password from account.protonvpn.com
  (Account → OpenVPN / IKEv2 username), not your Proton login.
  Line 1: username. Line 2: password.
```

- No other change. The return value 1, the notification and the cleanup
  stay.
- In accessible mode the first line is `[ERROR] VPN connection failed: …`,
  as today.
- The Proton labels are checked against the account page before PR 2 is
  ready.

### D8 WireGuard (catalogue 3)

`vpn-connector:1717` keeps its line, and adds:

```text
  The setup was rolled back (reason above): no interface, route or DNS
  change is left behind.
  NEXT STEPS: vpn best for another server. If the reason is "no handshake",
  the key may be expired: download a new WireGuard configuration from
  account.protonvpn.com/downloads.
```

- **`wg_setup`'s own reason lines stay** (finding 5).
- **PR 2 checks the rollback claim:**
  - `test_wireguard_setup.sh` has, or gains, a test per `_wg_fail` step;
  - each stubs that step to fail and checks that nothing is left.
- **`"$WG_IFACE already exists (run: vpn cleanup)"`** already names its
  step.

### D9 Credentials, profiles, countries (catalogue 5–7)

**Credentials file.** In each step, `<file>` is printed quoted, and the
owner is `id -un` when the message is printed.

**Not found:**

```text
Create it (private from the start): umask 077; install -D -m 600 /dev/null "<file>"
Then put the username on line 1 and the password on line 2 with an editor,
in that same shell, so its backup files are private too.
```

This step is used only for a missing file, because `install` empties a
file that exists.

**`vpn-validators`** adds an indented `Fix:` line to each failure:

| Line | Failure | Fix |
| --- | --- | --- |
| 224, 260 | not found | the create step above |
| 230, 266 | symlink | `check where it points: ls -l "<file>". If that is your credentials file: (umask 077 && cp --remove-destination -- "$(readlink -f -- "<file>")" "<file>")` |
| 238, 274 | not yours | `a file someone else owns may not be yours to trust: check its content, remove it, then create it again (above)` |
| 246 | wrong mode | `chmod 600 "<file>"` |
| 297 | chmod failed | `Fix manually:` becomes `Fix:` |

**The connector:**

- `Cannot read credentials` (`:1069`) gets the step `ls -l "<file>"`
  (owner and mode), then `chmod 600 "<file>"`.
- The suggestion at `:988` (finding 9) becomes the create step.

**Profiles:**

- **`vpn-validators`:**
  - not found (`:20`) → `Fix: vpn list`;
  - outside the directory (`:45`) → `Fix: put the profile in
    <LOCATIONS_DIR>`;
  - wrong extension (`:53`) → `Fix: profiles are .ovpn (OpenVPN) or .conf
    (WireGuard)`;
  - not yours (`:68`) → the same text as for the credentials.
- **The connector:**
  - `Cannot read profile` (`:1061`) gets `ls -l "<file>"`;
  - profile not found (`:921`) gets `vpn list`.

**No profiles** (`vpn:266`, `vpn-connector:567`, `:583`, `:678`, `:1883`):

- the step names the directory and where to get profiles: `Download
  OpenVPN profiles from account.protonvpn.com/downloads into
  <LOCATIONS_DIR>`;
- `vpn:266` and `:567` become `file_not_found_error … "The profiles
  directory" <dir> <that step>`.

**Countries:**

- **One parser.** `profile_country <path>` (in `vpn-connector`) sets
  `REPLY` and forks nothing:
  - `${path##*/}`, `${name,,}`, the `wg-` prefix stripped;
  - the Secure Core skip (empty `REPLY`);
  - the first two-letter token from `read -ra`.

  `find_profiles_by_country` and `get_available_countries` both call it
  in their loops, never through `$(…)`.
- **`get_available_countries`** reads `get_cached_profiles`, through
  `quarantine_filter` when it is defined, as `find_profiles_by_country`
  does.
  - So it lists exactly the countries `vpn connect <cc>` can use: OpenVPN
    only, no Secure Core, nothing quarantined.
  - WireGuard stays out on purpose (finding 7).
- **Invalid code** (`:805`) and **no profiles for a country** (`:1762`,
  `:1848`, `:581`):
  - print `Countries you can connect to: se, nl, ch.`, from
    `countries=$(get_available_countries || true)`, so a failure there
    can't end the message under `pipefail`;
  - when there are none, print the no-profiles step;
  - the invalid code keeps its note "Only alphanumeric 2-character codes
    are allowed".
- **`best-vpn-profile:237`** keeps `Invalid country code: <code>`
  (`e2e_tests.sh:183`). It adds the indented line `Fix: a two-letter code,
  such as se; vpn list shows yours`. It is a separate script and doesn't
  load the connector.

### D10 Kill switch, cleanup, OpenVPN start (catalogue 8, 9, 13)

**Kill switch** (`vpn-kill-switch`, plain stderr: root code, #179):

- **IPv4 failed** (`:575`):

  ```text
  Error: Failed to apply IPv4 kill switch rules. No new rules were applied.
    Fix: vpn doctor (iptables; after a kernel upgrade, a reboot)
  ```

- **IPv6 failed** (`:585`):

  ```text
  Error: Failed to apply IPv6 kill switch rules. IPv4 traffic outside the VPN is
  blocked; IPv6 traffic is not.
    Fix: connect again to retry (vpn connect). vpn kill-switch off removes the
    IPv4 rules too, and leaves all traffic unprotected.
  ```

- **No behaviour change.** It doesn't roll back or write the state file
  (PRD §5: text only).
  - `status` reports enabled, from the live rules, which is true for IPv4.
  - `vpn kill-switch off` removes both families (finding 6).

**Cleanup** (`vpn-manager`, `NEXT STEPS:` per the label rule):

- `:861` and `:908`: `Recommendation:` becomes `NEXT STEPS:`. The step:
  - `vpn kill`;
  - then, if processes remain, `vpn emergency-reset (it also restarts
    NetworkManager)`;
  - a reboot last.
- The PIDs stay. "`vpn cleanup` with force mode" goes: there is no such
  mode.
- `:926` and `:1033` add the same step.
- **`critical_process_error`** (`vpn:160`): its count is `unknown` today.
  It takes the count from `vpn-manager health`'s output, or drops the
  parenthesis when there is none. Its step stays `vpn cleanup`, then
  `vpn kill`.

**OpenVPN start** (`vpn-connector:1122`):

- The message stays (`test_hardening.sh:598`).
- `DETAILS:` gets `openvpn_reason_headline` of `openvpn_failure_reason`:
  one scrubbed line.
- The step is by D6's kind: `profile` → download again; otherwise
  `vpn doctor` (sudo, the OpenVPN binary).

## 5. Tests

**New file `tests/unit/test_error_messages.sh`.**

- It is registered in `focused_suites` in `tests/unit_tests.sh`, after
  `unit/test_error_handler.sh`. `test_no_test_script_is_run_by_nothing`
  then passes.
- It runs unprivileged, in a temp home, with no network and no live VPN.
- `kill`, `sudo` and `pgrep` are stubs wherever a test reaches them.
- Each test is written red first: it fails on today's text. The red run,
  with each failure's exit status, is kept in the handoff as the baseline
  for "exit status unchanged".

### D11 Checks of the code (PR 1)

1. **Every `vpn_error` call has a next step, at run time.**
   - The behaviour tests run with a wrapper that records each call's
     argument count and its 6th argument.
   - A call with fewer than 6, or an empty 6th, fails.
2. **A static lint of the same,** as a cheap second check:
   - `\bvpn_error\b` at command position only, not `vpn_errors.log`;
   - continued lines (`\`) are joined;
   - an `awk` that honours quotes counts the words and keeps `""` as one.
   - Helper bodies are skipped. Their arguments are variables, checked by
     item 3.
   - A call that may stay without a step carries the comment
     `# no next step: <why>` on the line above. The PRD's "a comment where
     it is raised" means that line. Today none needs one.
3. **Every helper call has its arguments.** At its call sites, each of
   `file_not_found_error`, `process_error`, `dependency_error` and
   `network_error` gets the count of D1.
4. **Commands in next steps:**
   - **The scan:** every `\bvpn ([a-z-]+)` in `src/` text in `NEXT STEPS`,
     a suggestion argument, or a `Fix:` line;
   - **The commands:** the first word of each line indented by exactly two
     spaces in `vpn help` (`NO_COLOR=1`). Only the sections before
     "Global options" count, so the Examples and the wrapped option lines
     are left out;
   - **An ignore list** for prose ("vpn reconnect for OpenVPN" in
     `vpn-utils`), kept short and commented;
   - **A positive control:** a planted `vpn kill-all` fails the check.
5. **Nothing on screen** says `COMPONENT:` or `vpn help error`.
6. **Root code stays off the user's log (#179):** `vpn-validators`,
   `vpn-kill-switch`, `vpn-utils` and the hooks contain no `vpn_error` or
   helper call.
7. **One install-incomplete function** (PRD success criterion 4):
   - `src/vpn` has no `"Check installation and file permissions"`;
   - `component_missing` is defined once.
8. **`ERROR_ACTIONS` and `ERROR_TEMPLATES`:** every key is read somewhere
   in `src/`.

### Behaviour (PR 1 and PR 2)

One test per catalogue item. Each triggers the failure from fakes and
checks:

- the message;
- the step's key command (`vpn best`, `chmod 600`), not whole sentences;
- the exit status against the baseline.

| Item | How it is triggered |
| --- | --- |
| 1 | `openvpn_failure_reason` and `openvpn_reason_kind` on fake `openvpn.log` files, with lines that pass the keep filter: one per kind, `TLS key negotiation failed` → `timeout`, `Cannot load` → `other`, and lines with `AUTH_FAILED`, `PUSH`, `peer-info`, `auth-user-pass` and a fake secret that must not appear. Also the loop's final message, with a stubbed monitor returning 2 |
| 2 | a fake log with `AUTH_FAILED`, `vpn-manager` stubbed |
| 3 | `wg_setup` stubbed to fail; the connector's lines. The rollback per step is in `test_wireguard_setup.sh` (D8) |
| 4 | `vpn` from a temp copy of `src/` with `vpn-manager` removed (`vpn` resolves its siblings from its own directory) |
| 5, 6 | the validators on temp files: missing, symlink, mode 644; the owner check with a stubbed `stat` |
| 7 | a temp profiles directory with `se-1.ovpn`, `nl-2.ovpn`, `wg-DE-3.conf`, `ch-se-1.ovpn`, and `nl-2` quarantined: `vpn connect xx` lists `se` only (no WireGuard, no Secure Core, no quarantined); `profile_country` on each name |
| 8 | in `test_kill_switch.sh`, whose sandbox it needs: `run_iptables_restore`, then `run_ip6tables_restore`, stubbed to fail |
| 9 | `vpn-manager`'s cleanup with a `pgrep` stub that keeps reporting a PID, and `kill` and `sudo` stubbed |
| 10 | the connector's check with a `PATH` without `ip`; `package_for_program` for each row; `dependency_error` without `vpn-utils` loaded |
| 11 | `vpn frobnicate` |
| 12, 13 | `prepare_session_dir` and the OpenVPN start stubbed to fail |

**`vpn_error` itself:**

- a call without a step prints the message and the "none given" line, and
  returns as its severity says;
- a call with a step prints no `COMPONENT:` line;
- the component is in the log.

**Accessible:** every item runs again with `NO_COLOR=1`, and the
`vpn_error` and connector items (1, 2, 4, 7, 10–13) with `--accessible`.
The output has no ESC byte and no `✓ ✗ ⚠ ⟳`, and every line has text. The
library items print plain text and are checked with `NO_COLOR` alone.

**Updated tests** (finding 11):

- `test_error_handler.sh:83` checks the component in the log, not on the
  screen;
- `:95` and `:138`–`:215` use D1's signatures and check the caller's
  message;
- `:220` (`ERR-001`) is removed;
- `:233` and the other step-less calls pass a step, or check the "none
  given" line.

**The full suite** runs before each PR is ready (#273's sandbox for
unknown scripts).

## 6. Docs

- **README:**
  - "When something fails" covers a failed connect (`vpn best`,
    `vpn logs`), authentication (the OpenVPN / IKEv2 credentials) and
    missing profiles (where to get them). PR 2.
  - Links to this PRD and PDR.
- **DEVELOPER_GUIDE, Error Handler:** PR 1. It describes:
  - the PRD's §2 rule;
  - the label rule of §1 (`NEXT STEPS:` or `Fix:`);
  - the required 6th argument;
  - the D11 checks.
- **CHANGELOG, Changed, in each PR:**
  - PR 1: the install-incomplete message, the packages, the error format;
  - PR 2: the rest.
- **MACHINE-VALIDATION §16,** after PR 2: PRD success criterion 6.
  - The wrong-password check uses `VPN_CONFIG_DIR` pointed at a temp copy
    with the password changed. The real file stays untouched.
  - Nothing is connected for it beyond one failed authentication.
- **A session handoff per PR** (`SESSION-HANDOFF-191-…`), which CI needs.

## 7. Risks

- **Wording tests break on later rewording.** The tests check the step's
  key command, not whole sentences.
- **The OpenVPN strings vary by version.** An unknown line falls to
  `other`, whose step is always safe (D6).
- **`get_available_countries` changes what it lists:**
  - Secure Core and quarantined profiles leave the list;
  - the new parser may read some names differently.

  The PR shows `vpn-connector countries` before and after on Doctor
  Hubert's profiles.
- **Root code and the error log:** no change. The kill switch and the
  validators stay plain stderr (#179), and D11 check 6 keeps it so.
- **The Proton account page's labels** (D7) may differ from the text, so
  they are checked before PR 2 is ready.
