# PRD: error messages that say what to do next

**Document Version**: 0.1 (draft)
**Date**: 2026-12-24
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Draft, awaiting Doctor Hubert's review
**Issue**: #191

---

## 1. Executive Summary

### Problem Statement

Issue #191 asks for error codes, a `vpn help error <code>` command, and example
commands in NEXT STEPS. The source on 2026-12-24 shows where the gaps are:

- **Many errors don't say what to do next.**
  - A failed OpenVPN connect ends with `Failed to connect to OpenVPN
    <profile> after 3 attempts`. It shows OpenVPN's reason, but not what to
    try next (another server, `vpn best`, the logs).
  - A failed WireGuard connect ends with `Failed to connect to WireGuard
    <name>`, with no next step at all.
  - Authentication failure says "check credentials in <file>". It doesn't
    say that Proton wants the **OpenVPN/IKEv2 username and password** from
    the account page, not the account login. That is the most likely
    mistake.
  - The kill switch's `Error: Failed to apply IPv4 kill switch rules` doesn't
    say whether traffic is now blocked, open, or unchanged.
  - Process cleanup ends with `FAILED: Cannot cleanup processes <pids>`,
    with no next step.
- **Some next steps are generic, or wrong.**
  - `vpn` reports a missing component in 18 places with the same message:
    `[ERROR] FILE_ACCESS: Configuration file not found`, then `NEXT STEPS:
    Check installation and file permissions`. The missing file is a script,
    not a configuration file, and the fix is to run `install.sh` again.
  - An invalid country code prints a fixed list of 12 countries
    (`se, dk, no, …`), not the countries the user has profiles for.
- **The format adds noise.** Every `vpn_error` prints a `COMPONENT:
  VPN-CLI` line. It helps a developer, not the user, and the error log
  already records it.
- **Code that doesn't exist is advertised.** `vpn_error` takes an error ID
  and prints `run 'vpn help error <id>'`. No caller passes an ID, and
  there is no `vpn help error`.
- **The libraries vary** (`vpn-validators`, `vpn-utils`, `vpn-kill-switch`,
  `vpn-doctor`; about 50 plain stderr messages). Some name the fix (`Fix
  manually: chmod 600 <file>`). Most don't, for example
  `ERROR: Credentials file must be owned by current user`.

### Proposed Solution

One rule for every failure the user sees: **say what failed, why if the
tool knows, and the next step as a command to run or a single action.**

- Rewrite the failures in the catalogue (§4 R2) to follow the rule.
- `vpn_error` stops printing the `COMPONENT` line (it stays in the log) and
  the unused error-ID line.
- A test checks that every `vpn_error` call passes a next step.

**Error codes and `vpn help error` (#191's proposal) are not included.**
The fix is in the message itself, so a screen reader reads it without a
second command, and there is no code list to keep in step with the
messages. That is open question Q1.

## 2. The rule

Every failure the user sees has these parts, in this order:

1. **What failed**, as one specific line: the file, profile, interface or
   command it concerns. "Configuration file not found" for a missing script
   breaks this rule.
2. **Why**, when the tool knows: OpenVPN's reason, the file's permissions,
   the missing package. Leave it out when it isn't known; never guess.
3. **The next step**:
   - a command to copy, such as `chmod 600 ~/.config/vpn/vpn-credentials.txt`,
     `vpn best` or `sudo pacman -S openvpn`; or a single action, such as
     "download the profile again from account.protonvpn.com";
   - with real paths and names, not placeholders;
   - only commands that exist (a test checks every `vpn <command>` in them).
4. **What state the system is in**, when a failure leaves something
   changed: "traffic is blocked until you run `vpn kill-switch off`", or
   "nothing was changed".

How it looks keeps the existing styles (#179, #174):

- **User-facing commands** (`vpn`, `vpn-connector`, `vpn-manager`,
  `vpn-state`) use `vpn_error`, so the failure is also logged. Its labelled
  lines stay: `[ERROR] …`, `DETAILS: …`, `NEXT STEPS: …`.
- **Libraries and root code** keep plain stderr (the #179 rule). They add
  one indented line to the message: `Fix: <command>`.
- With `--accessible` or `NO_COLOR` the text is the same, with no colour and
  no symbols (#174). Each line can be read on its own.

## 3. User Stories

1. **As a user whose connect failed,** I want to be told what to try next,
   so I don't have to read the logs or the source.
2. **As a user with wrong credentials,** I want to be told which
   credentials Proton expects and where to get them.
3. **As a user with a broken install,** I want to be told to run the
   installer again, not to check a "configuration file".
4. **As a screen reader user,** I want the fix in the error itself, read in
   the same pass, without a second command or colour.
5. **As a user whose kill switch failed,** I want to know whether my
   traffic is blocked, open, or unchanged.

## 4. Requirements

### R1. `vpn_error` and its helpers

- The `COMPONENT:` line is no longer printed. The log entry keeps the
  component.
- The error-ID parameter and the `vpn help error` line are removed. The
  callers don't change: none passes an ID.
- The generic templates that are wrong for their callers go:
  - `FILE_NOT_FOUND` = "Configuration file not found";
  - `PROCESS_FAILED` and its next step "restart VPN service" (there is no
    service).
  - Each helper (`file_not_found_error`, `process_error`, …) takes the
    specific message from its caller.
- A call without a next step fails a static test (R5). A failure with no
  useful next step is the exception and says so in a comment where it is
  raised.

### R2. The catalogue

The failures below are rewritten under the rule. The wording is settled in
the PDR. Each one gets a test that triggers it and checks its next step.

| # | Failure | Where | Next step (outline) |
|---|---|---|---|
| 1 | OpenVPN connect fails after every attempt | vpn-connector | by OpenVPN's reason: timeout or no answer → another server (`vpn best`, `vpn connect <cc>`); TLS or certificate error → download the profile again; anything else → `vpn logs` |
| 2 | Authentication failed | vpn-connector | the OpenVPN/IKEv2 username and password from account.protonvpn.com (Account → OpenVPN / IKEv2), not the account login; the file to put them in |
| 3 | WireGuard connect fails | vpn-connector, vpn-wireguard | why (no handshake, setup failed), that the setup was rolled back, and → another server or `vpn logs` |
| 4 | A component is missing or not executable | vpn (18 places) | one function: "the installation is incomplete (<file> is missing)" → run `./install.sh` again, then `vpn doctor` |
| 5 | Credentials file: missing, symlink, wrong owner or permissions | vpn-connector, vpn-validators | the exact command: create it (two lines, `chmod 600`), `chown`, `chmod 600` |
| 6 | Profile: missing, outside the profiles directory, wrong extension, wrong owner | vpn-connector, vpn-validators | `vpn list`; where profiles go; the command for the owner |
| 7 | No profiles, or no profiles for a country | vpn, vpn-connector | where to put them and where to download them; for a country, the countries the user **has** profiles for, from the profiles directory, not a fixed list |
| 8 | The kill switch fails to apply its rules | vpn-kill-switch | the state the failure leaves (blocked, open, or rolled back), and → `vpn kill-switch status`, then `vpn kill-switch off` if traffic is stuck |
| 9 | Process cleanup fails | vpn-manager | the PIDs, and → `vpn emergency-reset` |
| 10 | A required program is missing | vpn-connector, vpn-doctor | `sudo pacman -S <package>`, with the package name (not only the program's name) |
| 11 | Unknown command | vpn | `vpn help`; and, when one is close, the command meant (`vpn conect` → "did you mean `vpn connect`?") |
| 12 | Session files can't be prepared (`/run/protonvpn-manager-session`) | vpn-connector | whether `sudo` asked and failed, and → `vpn doctor` |

The catalogue is fixed in the PDR from a full list of every failure
message in `src/`. A message not in the catalogue keeps its text, unless it
breaks the rule plainly, for example by naming the wrong file.

### R3. Exit status

- Unchanged. Every failure keeps its exit status (`vpn-connector` returns 2
  when every attempt timed out, and so on). Scripts that test the status
  keep working.

### R4. Docs

- README: a short "When something fails" section with the catalogue's three
  most common cases (failed connect, authentication, missing profiles).
- DEVELOPER_GUIDE (Error Handler): the rule of §2, under the #179 rule.
- CHANGELOG: Changed.

### R5. Tests

- **Static:** every `vpn_error` and helper call in `src/` passes a next
  step, or has the exception comment of R1.
- **Static:** every `vpn <command>` named in a next step is a command that
  `vpn help` lists.
- **Unit and integration:** each catalogue failure (R2), triggered in a
  sandbox (fake OpenVPN log, temp home, stubbed `sudo`), prints its next
  step. No live VPN: the failures are triggered from fakes.
- **Accessible:** with `--accessible` and with `NO_COLOR`, the catalogue's
  output has no escape codes and no symbols, and each line carries its own
  label.
- The existing tests of the wording (e2e "Invalid country code", the
  #179 error-log test) are updated, not removed.

## 5. Non-goals

- **Error codes and `vpn help error`** (Q1).
- **Translation** of the messages.
- **The log format.** `vpn_errors.log` keeps its fields, the component
  included.
- **Notifications** (`notify_event`) keep their text.
- **New checks.** Only the text of existing failures changes. A failure
  that isn't detected today stays undetected.
- **Moving libraries onto `vpn_error`.** The #179 rule stays: libraries and
  root code print plain stderr.
- **Warnings** (`[WARNING]`) are outside the catalogue unless they ask the
  user to act.

## 6. Success Criteria

1. Every failure in the catalogue prints a next step, checked by its test.
2. The static tests of R5 pass on `src/`.
3. No `COMPONENT:` or `vpn help error` text on the user's screen.
4. `vpn` has one "installation incomplete" function in place of the 18
   copies.
5. The full suite passes. The exit status of every changed failure is
   unchanged.
6. **On Doctor Hubert's machine** (a manual check, recorded in
   MACHINE-VALIDATION):
   - a connect with a wrong password (a copy of the credentials file,
     put back afterwards) shows the authentication next step;
   - `vpn connect xx` lists the countries of the installed profiles;
   - `vpn --accessible connect xx` reads cleanly. Doctor Hubert decides
     whether to try it in a screen reader (#191 asks for one); the suite's
     check is that the text has no escape codes or symbols.

## 7. Open Questions

- **Q1. Error codes and `vpn help error`, as #191 proposes?**
  Recommended: no.
  - The next step is in the message, so nothing needs looking up.
  - A code list has to be kept in step with the messages. Nothing would
    test that the help text still matches the message it explains.
  - If codes are wanted later, the catalogue (R2) is the list to number.
- **Q2. Drop the `COMPONENT:` line from the screen?** Recommended: yes.
  The log keeps it, and the user can't act on it.
- **Q3. "Did you mean" for an unknown command (R2 #11)?**
  Recommended: yes, as an exact match only: a known command one letter
  off, or an alias's prefix. No fuzzy matching library.
- **Q4. One PR, or two?** Recommended: two.
  - PR 1: `vpn_error` (R1), the static tests, and catalogue items 4, 10,
    11 and 12 (the CLI and the dependencies).
  - PR 2: the connect, credentials, profile, kill-switch and cleanup items
    (1–3, 5–9), which need the fake OpenVPN logs and the most testing.
- **Q5. Library messages: an indented `Fix: <command>`, or `NEXT STEPS:` as
  `vpn_error` prints?** Recommended: `Fix:`.
  - `NEXT STEPS:` would make library output look like a `vpn_error`
    report, which it isn't: it isn't logged.
  - `Fix manually:` in `vpn-validators` becomes `Fix:`.
