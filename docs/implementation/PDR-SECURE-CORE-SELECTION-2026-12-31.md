# PDR: Leave Secure Core out of the automatic server choice

**Document Version**: 0.1
**Date**: 2026-12-31
**Status**: Draft, waiting for review and Doctor Hubert's approval
**PRD**: `docs/implementation/PRD-SECURE-CORE-SELECTION-2026-12-31.md` (approved 2026-12-31, v0.2)
**Issue**: #476

The PRD's open questions were decided as recommended:

- **Q1:** `vpn reconnect` picks the Secure Core server with the fastest entry.
- **Q2:** the help text of `vpn reconnect` is corrected, not its behaviour.
- **Q3:** the other Secure Core servers are tried when the first doesn't answer.

---

## 1. Summary

One PR. No new file, setting, dependency or privileged call.

| Part | File | What changes |
|---|---|---|
| D1 One filter | `vpn-connector` | `skip_secure_core_profiles`, `find_choosable_profiles` |
| D2 Nothing left | `vpn-connector` | one function says why there is nothing to choose |
| D3 The last connection | `vpn-connector` | `last_connection_kind`: secure, regular, unknown or none |
| D4 Reconnect | `vpn`, `vpn-connector` | a check before the VPN is stopped; a `reconnect` command in the connector |
| D5 Secure Core failover | `vpn-connector` | `secure_core_connect` uses `connect_with_failover` |
| D6 Advice | `vpn-connector`, `vpn-speedtest` | steps after a Secure Core failure |
| D7 Words | `vpn`, README | help and documentation |

## 2. Design

### D1. One filter (R1, R2, R9)

- `is_secure_core` ignores a leading `wg-`. Its name check moves to
  `secure_core_name`, which starts no process, so D3 can use it for a file
  that is gone.
- `skip_secure_core_profiles` reads paths on stdin and prints the regular ones
  in the same order. Names are checked first. The files whose name doesn't tell
  are searched for `# Secure Core` by one `grep -l` together, not one each. An
  unreadable file counts as regular, as today.
- `find_choosable_profiles [country]` is `find_profiles_by_country` through that
  filter. `connect_by_country`, `best_server_connect`, `connect_random` and
  `get_available_countries` use it. The failover list comes from the same
  profiles, so it needs nothing more.
- `find_profiles_by_country` stays as it is for `vpn list` and the picker (R7).

### D2. Nothing left (R3)

`nothing_to_choose [country]` replaces three copies of the same messages in
`connect_by_country`, `best_server_connect` and `connect_random`. First match:

1. Secure Core profiles that are not quarantined are left: the message of R3
2. Every profile is quarantined: today's message
3. No profile for the country, or none at all: today's messages

It returns 1 and nothing is started.

### D3. The last connection (R5, R6)

`last_connection_kind` prints one word, from `last_profile` and
`last_profile.sha256` in the state directory. The connector writes both after
every successful connection.

| Record | Result |
|---|---|
| No `last_profile` | `none` |
| The name shows Secure Core | `secure`, also when the file is gone |
| The file is missing, or its hash differs | `unknown` |
| The file has the comment | `secure` |
| Otherwise | `regular` |

The record is read as the user (`as_real_user`), one line of at most 4096
bytes, never through a symlink. The path is only compared and hashed: it is
never connected from here, and never printed with control characters.

### D4. Reconnect (R4 to R6)

Today `vpn reconnect` stops the VPN, then runs `vpn-connector connect`. With
nothing to connect to, the user would lose a working VPN for an error message.
So `vpn` asks first:

```text
vpn reconnect [country]
  vpn-connector reconnect-check [country]   fails: say why, stop nothing, exit 1
  stop the watcher, stop the VPN, wait for tun0 to go     as today
  vpn-connector reconnect [country]
```

- `reconnect-check` tests that there is a profile to choose, with the same
  functions as the connect. It takes no lock and changes nothing.
- `reconnect` with a country is `connect_by_country`.
- `reconnect` without one depends on D3: `secure` prints the message of the PRD
  and runs `secure_core_connect`. `unknown` says that the last connection can't
  be checked, then connects as `connect`. `regular` and `none` do as `connect`.
- When Secure Core fails after the stop, the last line says whether traffic is
  unprotected or blocked, by `vpn-kill-switch is-enabled`.

This goes a little further than R4, which has the VPN stopped before any error.

### D5. Secure Core failover (Q3)

`secure_core_connect` asks `select_fastest_profile` for `FAILOVER_SERVERS`
servers and passes them to `connect_with_failover`, as `vpn best` does. If
latency can't be measured it takes one at random, as today. With one profile it
is tried three times, as today. Every candidate comes from
`detect_secure_core_profiles`, so a regular server can't get in.

### D6. Advice (R10)

- `openvpn_kind_step` already gets the profile. For a Secure Core one, its
  `timeout` and `other` steps name `vpn secure`.
- The WireGuard failure does the same.
- With every Secure Core profile quarantined, `vpn secure` says so and names
  `vpn profiles quarantined`.
- `vpn speedtest` that can't restore the connection names the profile it had:
  `vpn custom <path>`, not `vpn connect`.

### D7. Words (Q2)

- Help: `reconnect [country]   - Disconnect, then connect to the fastest server`
- README: the same, the rule for Secure Core, and `vpn secure`, which is missing
  from its command list.

## 3. Requirements and tests

Each test is written first and fails before its change. All use the existing
fakes, and connect nothing.

| Requirement | Test | File |
|---|---|---|
| R1 | `best`, `fast`, `connect`, with and without a country, never offer `se-au-01`, `se-secure-1` or a profile with the comment, although they are the fastest | `test_latency_selection.sh` |
| R1 | the failover list has regular servers only | `test_latency_selection.sh` |
| R2 | random choice, 50 times over a mixed set | `test_country_selection.sh` |
| R3 | only Secure Core; only Secure Core not quarantined: exit 1, no OpenVPN, `vpn secure` named | `test_error_messages.sh` |
| R4 | after Secure Core, `reconnect` offers Secure Core only; a failure ends in an error | `test_latency_selection.sh` |
| R4 | nothing to connect to: the VPN is not stopped | `test_error_messages.sh` |
| R5, R6 | every row of D3, and a symlink in the record's place | `test_country_selection.sh` |
| R7 | `vpn list` and its fixtures unchanged | the existing fixtures |
| R8 | the new messages with `--accessible` and `NO_COLOR` | `test_accessible_output.sh` |
| R9 | `wg-ch-se-1.conf` is Secure Core, `wg-SE-374.conf` is not | `test_country_selection.sh` |
| R10 | each step after a Secure Core failure | `test_error_messages.sh` |

Live, by Doctor Hubert: `vpn best`, then `vpn secure`, then `vpn reconnect`.

## 4. Speed

`vpn best` gets one more `grep` over the profiles, a few milliseconds of about
1300. `vpn reconnect` gets one more script start for the check, about 30 ms of
about 1900. Both are measured before and after. More than 3 % slower on
`vpn best` is a reason to change the design.

## 5. Security

- No new privileged call, and none with a path from the record.
- The record is the user's file. A changed one can only choose between two
  automatic choices, from the user's own profiles.
- A wrong `regular` would leave Secure Core silently. So the name decides
  first, and an uncheckable record is said aloud.

## 6. Rollback

Revert the PR. No stored data changes its form.
