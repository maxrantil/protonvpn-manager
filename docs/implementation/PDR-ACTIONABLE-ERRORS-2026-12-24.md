# PDR: error messages that say what to do next

**Document Version**: 0.1 (draft)
**Date**: 2026-12-24
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Draft, awaiting agent review and Doctor Hubert's approval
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
| 1 | `vpn_error` | `src/vpn-error-handler` | no `COMPONENT:` line, no error ID, no wrong templates; helpers take the caller's message (D1) |
| 1 | Install incomplete | `src/vpn` | one `component_missing` function replaces 18 calls (D2) |
| 1 | Packages | `src/vpn-utils`, `vpn-connector`, `vpn-doctor` | `package_for_program`: `ip` → `iproute2` and so on (D3) |
| 1 | Unknown command, wrong commands | `src/vpn`, `src/vpn-manager` | `vpn kill-all`, which doesn't exist, becomes `vpn kill` (D4) |
| 1 | Session files | `src/vpn-connector` | a next step for the three session-file failures (D5) |
| 1 | Tests | `tests/unit/test_error_handler.sh`, `tests/unit/test_error_messages.sh` (new) | the static checks (D11), items 4, 10, 11, 12 |
| 2 | OpenVPN connect | `src/vpn-connector` | the last reason kept, sorted into three kinds, each with its step (D6) |
| 2 | Authentication | `src/vpn-connector` | which credentials Proton expects (D7) |
| 2 | WireGuard | `src/vpn-connector` | "nothing was changed" and the next step (D8) |
| 2 | Credentials, profiles, countries | `src/vpn-connector`, `vpn-validators`, `best-vpn-profile` | `Fix:` lines; the countries of the installed profiles (D9) |
| 2 | Kill switch, cleanup, OpenVPN start | `src/vpn-kill-switch`, `vpn-manager`, `vpn-connector` | the state left, and the step (D10) |
| 2 | Tests | `tests/unit/test_error_messages.sh` | items 1–3, 5–9, 13 from fakes |
| both | Docs | README, DEVELOPER_GUIDE, CHANGELOG, handoffs | §6 |

## 2. Findings that shape the design (code, 2026-12-24)

1. **`vpn_error` has 12 direct callers and six helpers.**
   - `process_error` is called twice (`vpn-manager:592`, `:597`).
   - `network_error` and `dependency_error` are each called from the
     connector.
   - `critical_process_error` is called once (`vpn:160`).
   - `permission_error` and `config_error` are called only by
     `test_error_handler.sh`.
   - No caller passes the 7th argument, the error ID.
2. **`file_not_found_error` is called 22 times:** 19 in `vpn` and 3 in the
   connector. Eighteen of the `vpn` calls are "component not executable",
   with the same suggestion. The template message of all 22 is
   "Configuration file not found".
3. **A wrong command in a next step:** `vpn-manager:597` tells the user to
   try `vpn kill-all`, and there is no such command. A static check (D11)
   would have caught it.
4. **OpenVPN's reason** (`openvpn_failure_reason`, `vpn-connector:1174`)
   gives up to three scrubbed log lines, and `openvpn_reason_headline`
   picks one. The headline is local to each attempt of the retry loop
   (`:1540`). The final message (`:1568`) has no reason, and the loop
   reaches it only after timeouts: authentication returns 1 at once.
5. **`wg_setup` already rolls back every failure.** Every step after the
   key-file check goes through `_wg_fail` or `_wg_refuse_setup`
   (`vpn-wireguard:342`–`:469`), each prints its reason ("no handshake
   within 10s (the key may be expired…)"), and a failed `WG_ON_ROLLBACK`
   keeps the kill switch on. Only the connector's last line lacks a step.
6. **The kill switch** loads each family with one `iptables-restore
   --noflush` (`vpn-kill-switch:574`, `:582`).
   - **IPv4 fails:** nothing has changed.
   - **IPv6 fails:** IPv4 is already loaded and blocks. Nothing rolls back
     and `save_state` isn't reached.
   - **`is_enabled`** (`:926`) reads the live jumps, so `status` says
     enabled.
   - **`disable_kill_switch`** (`:615`) removes the live chains and jumps
     of both families without the state file. `vpn kill-switch off`
     clears the half-loaded state.
7. **Country codes are parsed two ways.**
   - `find_profiles_by_country` (`vpn-connector:765`) takes the first
     two-letter token after an optional `wg-`, and skips Secure Core.
   - `get_available_countries` (`:842`) uses three regexes. It misses
     `wg-SE-374.conf`.
   - The invalid-code message prints a fixed list of 12 (`:805`).
8. **`vpn-doctor:189`** suggests `sudo pacman -S ip` for a missing `ip`.
   The package is `iproute2`.
9. **The suggested credentials command** (`vpn-connector:988`) is
   `echo -e 'username\npassword' > <file>`. It puts the password in the
   shell history and creates the file with the umask's mode.
10. **Tests that assert on text that changes:**
    - `test_error_handler.sh:83` (component shown);
    - `:95` ("Configuration file not found");
    - `:220` (`ERR-001`);
    - `e2e_tests.sh:183` ("Invalid country code", from
      `best-vpn-profile:237`);
    - `integration_tests.sh:55` ("Unknown command");
    - `test_hardening.sh:598` ("OpenVPN could not be started" in the log).

## 3. Decisions, PR 1

### D1 `vpn_error` (PRD R1)

- **Output:**

  ```text
  [ERROR] <CATEGORY>: <message>
  DETAILS: <context>
  NEXT STEPS: <next step>
  ```

  - `COMPONENT:` is no longer printed. `log_error` keeps it.
  - The `ERROR ID` line and the 7th parameter are removed.
  - `DETAILS:` stays optional. `NEXT STEPS:` falls back to
    `ERROR_ACTIONS[category]` as today.
- **Templates:**
  - `ERROR_TEMPLATES` loses `FILE_NOT_FOUND` and `PROCESS_FAILED`, and
    `ERROR_ACTIONS` loses `PROCESS_FAILED`.
  - Nothing else reads the arrays (`grep` in `src/` and `tests/`).
- **Helpers:**

  | Helper | Signature | Message |
  | --- | --- | --- |
  | `file_not_found_error` | `component what path next_step` | `<what> not found`, `DETAILS: <path>` |
  | `process_error` | `component message details next_step` | the caller's message |
  | `network_error` | unchanged | unchanged |
  | `dependency_error` | `component programs` | `Required programs missing`; the step is built by D3 |
  | `permission_error`, `config_error` | removed | no caller in `src/` |
  | `critical_process_error` | unchanged, with a real count | see D10 |

  - Every argument is required.
  - A call with a missing next step prints `[INTERNAL ERROR]` and returns
    1, as a missing message does today. The static check (D11) catches it
    before it ships.
- **Unchanged:**
  - the severities, the categories;
  - the return codes (1, 2, 0);
  - colours through `vpn-colors`;
  - the log line.

### D2 Install incomplete (catalogue 4)

- `src/vpn` gets one function, called by the 18 component checks and the
  `state` check (`:331`):

  ```bash
  # A component of the tool is missing or not executable: the install is
  # incomplete. Args: $1 = path. Exits 1.
  component_missing() {
      file_not_found_error "$COMP_VPN_MAIN" "A component of vpn" "$1" \
          "The installation is incomplete. Run ./install.sh again from the protonvpn-manager source directory, then: vpn doctor"
      exit 1
  }
  ```

- `vpn:266` (the profiles directory) is not a component, and goes through
  D9.
- `vpn-doctor`'s component checks (`:697`, `:706`) add
  the indented line `Fix: run ./install.sh again from the source directory`.

### D3 Program → package (catalogue 10)

- **`vpn-utils`** gets `package_for_program`, a `case` statement:

  | Program | Package |
  | --- | --- |
  | `openvpn` | `openvpn` |
  | `ip` | `iproute2` |
  | `flock` | `util-linux` |
  | `wg` | `wireguard-tools` |
  | `resolvconf` | `openresolv` |
  | `iptables`, `ip6tables` | `iptables` |
  | `curl`, `bc` | the same name |
  | anything else | the program's name |

- **The callers:**
  - the connector's dependency check (`:437`, `:1656`, `:1013`);
  - `vpn-doctor:189`.
- **They print:** `NEXT STEPS: sudo pacman -S <packages>`, each package
  once.
- **The connector's check** keeps the program names in `DETAILS: Missing:
  ip, flock`. Today it pushes package names into the list, so DETAILS
  shows `iproute2` for a missing `ip`.

### D4 Unknown command and wrong commands (catalogue 11)

- The unknown command's text stays (`integration_tests.sh:55` keeps
  passing). Its step becomes `Run 'vpn help' for the list of commands`.
- `vpn-manager:597` says `vpn kill`, not `vpn kill-all`.
- `vpn-manager:592`: its step, "Check if process still exists or requires
  elevated permissions", becomes "Check it: ps -p <pid>; then: vpn kill".

### D5 Session files (catalogue 12)

- The three failures (`vpn-connector:1076`, `:1084`, `:1088`) get the same
  step: `sudo could not write in <dir>. Check that sudo works for you
  (sudo -v), then: vpn doctor`.
- `vpn doctor` checks the sudoers rule already, so it is the second step.

## 4. Decisions, PR 2

### D6 OpenVPN connect (catalogue 1)

**The reason is kept.**

- `connect_openvpn_profile` keeps `last_reason`, the last non-empty
  headline from the loop.
- The final message prints it as `Reason: <headline>`, under the
  `Failed to connect…` line.
- The return value stays 2.

**`openvpn_reason_kind`** sorts the reason lines (all three, not only the
headline) into one of three kinds, by fixed strings:

| Kind | OpenVPN strings (`grep -E`, case-sensitive) | Next step |
| --- | --- | --- |
| `profile` | `VERIFY ERROR`, `certificate verify failed`, `Cannot load`, `Options error`, `Unrecognized option` | `The profile was refused. Download it again from account.protonvpn.com/downloads and replace <file>.` |
| `network` | `RESOLVE: Cannot resolve host`, `Network is unreachable`, `No route to host` | `This computer couldn't reach the server. Check the network connection, then: vpn doctor` |
| `server` (anything else, `TLS key negotiation failed` included) | none | `The server didn't answer. Try another: vpn best (or vpn connect <cc> for another country). Details: vpn logs` |

- **`TLS key negotiation failed`** means no answer within 60 s, so it is
  `server`, not `profile`. A test pins it.
- **The strings** are from OpenVPN 2.6. An unknown line falls to `server`,
  and that step is never wrong advice: another server, then the logs.

### D7 Authentication (catalogue 2)

`check_authentication_failure` (`vpn-connector:1247`) prints, through
`announce_connection_status failed`, then two lines:

```text
✗ Authentication failed: Proton refused the username or password in <file>
  It needs the OpenVPN / IKEv2 username and password from account.protonvpn.com
  (Account page), not your Proton login. Line 1: username. Line 2: password.
```

- No other change. Return 1, the notification and the cleanup stay.
- The screen shows `[ERROR] VPN connection failed: …` in accessible mode,
  as today.

### D8 WireGuard (catalogue 3)

- `vpn-connector:1717` keeps its line, and adds:

  ```text
    Nothing was changed: the setup was rolled back (reason above).
    Next: vpn best for another server. If the reason is "no handshake",
    the key may be expired: download a new WireGuard configuration from
    account.protonvpn.com/downloads.
  ```

- `wg_setup`'s own reason lines stay as they are (finding 5).
- `"$WG_IFACE already exists (run: vpn cleanup)"` already names its step.

### D9 Credentials, profiles, countries (catalogue 5–7)

**Credentials file:**

- The create step is a command that keeps the password out of the shell
  history and creates the file with mode 600:

  ```text
  Create it: install -m 600 /dev/null <file>, then put the username on
  line 1 and the password on line 2 with an editor.
  ```

- **`vpn-validators`** adds an indented `Fix:` line to each failure:

  | Line | Failure | Fix |
  | --- | --- | --- |
  | 224, 260 | not found | as above |
  | 230, 266 | symlink | `replace the link with the file itself: cp --remove-destination "$(readlink -f <file>)" <file>` |
  | 238, 274 | wrong owner | `sudo chown "$USER": <file>` |
  | 246 | wrong mode | `chmod 600 <file>` |
  | 297 | chmod failed | `Fix manually:` becomes `Fix:` |

- The connector's `Cannot read credentials` (`:1069`) gets the step
  `ls -l <file>` (owner and mode), then `chmod 600 <file>`.

**Profiles:**

- **`vpn-validators`:**
  - not found (`:20`) → `Fix: vpn list`;
  - outside the directory (`:45`) → `Fix: put the profile in
    <LOCATIONS_DIR>`;
  - wrong extension (`:53`) → `Fix: profiles are .ovpn (OpenVPN) or .conf
    (WireGuard)`;
  - wrong owner (`:68`) → `Fix: sudo chown "$USER": <file>`.
- **The connector:**
  - `Cannot read profile` (`:1061`) gets `ls -l <file>`;
  - profile not found (`:921`) gets `vpn list`.

**No profiles** (`vpn:266`, `vpn-connector:567`, `:583`, `:678`, `:1883`):

- the step names the directory and where to get profiles: `Download
  OpenVPN or WireGuard profiles from account.protonvpn.com/downloads into
  <LOCATIONS_DIR>`;
- `vpn:266` and `:567` move to `file_not_found_error "…" "The profiles
  directory" <dir> <that step>`.

**Countries:**

- **One parser:** `profile_country <file name>` (in `vpn-connector`) is
  the code from `find_profiles_by_country`: the first two-letter token
  after `wg-`, or empty for Secure Core.
  - Both `find_profiles_by_country` and `get_available_countries` use it.
  - So the list and the lookup can't disagree, and `wg-SE-374.conf` counts
    as `se`.
- **Invalid code** (`:805`) and **no profiles for a country** (`:1762`,
  `:1848`, `:581`): `Countries you have profiles for: se, nl, ch.` from
  `get_available_countries`. Or, when there are none, the no-profiles step.
  - The note "Only alphanumeric 2-character codes are allowed" stays for
    the invalid code.
- **`best-vpn-profile:237`** keeps `Invalid country code: <code>`
  (`e2e_tests.sh:183`). It adds the indented line `Fix: a two-letter code, such as se;
  vpn list shows yours`. It is a separate script and doesn't load the
  connector.

### D10 Kill switch, cleanup, OpenVPN start (catalogue 8, 9, 13)

**Kill switch** (`vpn-kill-switch`, plain stderr: root code):

- **IPv4 failed** (`:575`):

  ```text
  Error: Failed to apply IPv4 kill switch rules. Nothing was changed.
    Fix: vpn doctor (iptables, and the kernel modules after an upgrade: reboot)
  ```

- **IPv6 failed** (`:585`):

  ```text
  Error: Failed to apply IPv6 kill switch rules. IPv4 traffic outside the VPN is
  blocked; IPv6 traffic is not.
    Fix: vpn kill-switch off to remove the IPv4 rules, or connect again
  ```

- **No behaviour change.** It doesn't roll back or write the state file
  (PRD §5: text only).
  - `status` reports enabled, from the live rules, and that is true for
    IPv4.
  - `vpn kill-switch off` removes both, as finding 6 shows.

**Cleanup:**

- `vpn-manager:861` and `:908`: `Recommendation:` becomes `NEXT STEPS:`,
  with `vpn kill`, then, if processes remain, `vpn emergency-reset (it also
  restarts NetworkManager)`, and a reboot last.
  - The PIDs stay.
  - "`vpn cleanup` with force mode" goes: there is no such mode.
- `:926` and `:1033` add the same step.
- **`critical_process_error`** (`vpn:160`): its count is `unknown` today.
  It takes the count from `vpn-manager health`'s output, or drops the
  parenthesis when there is none. Its step stays `vpn cleanup`, then
  `vpn kill`.

**OpenVPN start** (`vpn-connector:1122`):

- The message stays (`test_hardening.sh:598`).
- `DETAILS:` gets the last two lines of `openvpn_failure_reason`.
- The step is by D6's kind: `profile` → download again; otherwise
  `vpn doctor` (sudo, the OpenVPN binary).

## 5. Tests

**New file `tests/unit/test_error_messages.sh`**, registered with the
suite (#273). It runs unprivileged, in a temp home, with no network and no
live VPN. Each test is written red first: it fails on today's text.

### D11 Static checks (PR 1)

1. **Every `vpn_error` call** in `src/` has a non-empty 6th argument.
   - The test joins `\`-continued lines, splits the arguments with
     `eval`-free parsing (a small `awk` that honours quotes), and counts.
   - A call that may stay without a step carries
     `# no next step: <why>` on the line above. Today none needs one.
2. **Every helper call** (`file_not_found_error`, `process_error`,
   `dependency_error`, `network_error`) has its required arguments.
3. **Commands in next steps:**
   - Every `vpn <word>` in `src/` text inside a `NEXT STEPS`, `Fix:` or
     suggestion argument names a command.
   - The commands are the first words of `vpn help`'s indented lines, with
     `NO_COLOR=1`.
   - A positive control: a planted `vpn kill-all` fails the check.
4. **No `COMPONENT:` and no `vpn help error`** in what `vpn_error` prints.

### Behaviour (PR 1 and PR 2)

One test per catalogue item. Each triggers the failure from fakes and
checks:

- the message;
- the next step;
- the exit status (unchanged).

| Item | How it is triggered |
| --- | --- |
| 1 | `openvpn_failure_reason` on fake `openvpn.log` files: one per kind, plus `TLS key negotiation failed` → `server`, plus an unknown line → `server`; the loop's final message with a stubbed monitor returning 2 |
| 2 | a fake log with `AUTH_FAILED`, `vpn-manager` stubbed |
| 3 | `wg_setup` stubbed to fail; the connector's lines |
| 4 | `vpn` from a temp copy of `src/` with `vpn-manager` removed |
| 5, 6 | the validators on temp files: missing, symlink, mode 644; the owner check with a stubbed `stat` |
| 7 | a temp profiles directory with `se-1.ovpn`, `wg-NL-2.conf`, `ch-se-1.ovpn`: `vpn connect xx` lists `nl, se` (not `ch`); `profile_country` on each name |
| 8 | `run_iptables_restore` and `run_ip6tables_restore` stubbed to fail in turn, in `test_kill_switch.sh`'s sandbox |
| 9 | `vpn-manager`'s cleanup with a stubbed `pgrep` that keeps reporting a PID |
| 10 | the connector's check with a `PATH` without `ip`; `package_for_program` for each row |
| 11 | `vpn frobnicate` |
| 12, 13 | `prepare_session_dir` and the OpenVPN start stubbed to fail |

**Accessible:** items 1, 2, 4, 7 and 11 run again with `--accessible` and
with `NO_COLOR=1`. The output has no ESC byte and no `✓ ✗ ⚠ ⟳`, and
every line has text.

**Updated tests** (finding 10):

- `test_error_handler.sh:83` checks the component in the log, not on the
  screen;
- `:95` checks the caller's message;
- `:220` (`ERR-001`) is removed;
- the template tests follow D1's helpers.

**The full suite** runs before each PR is ready (#273's sandbox for
unknown scripts).

## 6. Docs

- **README:** "When something fails". It covers a failed connect
  (`vpn best`, `vpn logs`), authentication (the OpenVPN / IKEv2
  credentials) and missing profiles (where to get them). PR 2.
- **DEVELOPER_GUIDE, Error Handler:** the PRD's §2 rule, the `Fix:` line
  for libraries, and the static checks. PR 1.
- **CHANGELOG:** Changed, in each PR.
- **MACHINE-VALIDATION:** a new section for PRD success criterion 6, after
  PR 2.
  - The wrong-password check uses a copy of the credentials file with the
    password changed. The real file stays untouched: `VPN_CONFIG_DIR`
    points at a temp copy.
  - Nothing is connected for it beyond one failed authentication.

## 7. Risks

- **Wording tests break on later rewording.** The tests check the step's
  key command (`vpn best`, `chmod 600`), not whole sentences.
- **The OpenVPN strings vary by version.** An unknown line falls to
  `server`, whose step is always safe (D6).
- **`profile_country` changes what `vpn-connector countries` lists.** WireGuard
  profiles now count. The PR shows it before and after on Doctor Hubert's
  profiles.
- **Root code and the error log:** no change. The kill switch and the
  validators stay plain stderr (#179).
