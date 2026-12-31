# PDR: Leave Secure Core out of the automatic server choice

**Document Version**: 0.2 (revised after the six-agent review)
**Date**: 2026-12-31
**Status**: Approved 2026-12-31 by Doctor Hubert (v0.2)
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
| D3 The last connection | `vpn-connector` | `last_connection_kind`: secure, regular, unknown or none; a failed save leaves no old record |
| D4 Reconnect | `vpn`, `vpn-connector` | a check before the VPN is stopped; a `reconnect` command in the connector |
| D5 Secure Core failover | `vpn-connector` | `secure_core_connect` uses `connect_with_failover` |
| D6 Advice | `vpn-connector`, `vpn-speedtest` | steps after a Secure Core failure |
| D7 Words | `vpn`, `vpn-connector`, README, user guide, changelog | help and documentation |

## 2. Design

### D1. One filter (R1, R2, R9)

- `is_secure_core` ignores a leading `wg-`. Its name check moves to
  `secure_core_name`, which starts no process, so D3 can use it for a file
  that is gone.
- `split_secure_core` reads paths on stdin and prints the Secure Core ones or
  the regular ones, in the same order. Names are checked first. The files whose
  name doesn't tell are searched together:
  `printf '%s\0' ... | xargs -0 -r grep -sl -- '# Secure Core'`. So there is no
  limit on their number, an empty list never reads stdin, and an odd file name
  is never an option. Its matches count whatever its exit status is. An
  unreadable file counts as regular, as today.
- `detect_secure_core_raw` uses it too, instead of one `grep` for each file.
  Measured in the review: 4 ms instead of 177 ms for 44 profiles.
- `find_choosable_profiles [country]` is `find_profiles_by_country` through that
  filter. `connect_by_country`, `best_server_connect` and `connect_random` use
  it. The failover list comes from the same profiles, so it needs nothing more.
- `get_available_countries` and the counts of `vpn countries` leave Secure Core
  out as well, in one pass over the profiles.
- `find_profiles_by_country` stays as it is for `vpn list` and the picker (R7).

### D2. Nothing left (R3)

`nothing_to_choose [country]` says why there is nothing to choose, in place of
the messages in `connect_by_country`, `best_server_connect` and
`connect_random`. Only the profiles of the given country count, so a mistyped
country is never answered with Secure Core. First match:

1. Secure Core profiles that are not quarantined are left: the message of R3
2. Every profile is quarantined: the message of `connect_by_country`. `best` and
   `fast` say today that there are none
3. No profile for the country, or none at all: the messages of
   `connect_by_country`

It returns 1 and nothing is started.

### D3. The last connection (R5, R6)

`last_connection_kind` prints one word, from `last_profile` and
`last_profile.sha256` in the state directory. The connector writes both after
every successful connection.

| Record | Result |
|---|---|
| No `last_profile` at all | `none` |
| The record can't be read: a symlink, not a regular file, empty, too long, no access | `unknown` |
| The name shows Secure Core | `secure`, also when the file is gone |
| The file is missing, or its hash is missing or differs | `unknown` |
| The file has the comment | `secure` |
| Otherwise | `regular` |

The record is read as the user (`as_real_user`), one line of at most 4096
bytes, never through a symlink and without waiting on a FIFO. The path is only
compared and hashed: it is never connected from here, and never printed with
control characters.

**A failed save.** Today a failure in `save_reconnect_state` keeps the record of
the connection before. After a regular connection and then a Secure Core one,
`vpn reconnect` would leave Secure Core silently. So the old record is removed
before the new one is written, and a failure is said on the screen. The hash is
read from stdin: `sha256sum` puts a backslash before the hash of a file name
that has one, and the save fails.

This has one more effect: after a failed save the automatic recovery has no
profile to reconnect to. It used to reconnect to the wrong one.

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

- `reconnect_check` (command `reconnect-check`) decides with the same D3 result
  as the connect. After Secure Core there must be a Secure Core profile that is
  not quarantined, otherwise it fails with the message of D6. In every other
  case `find_choosable_profiles` must have one, otherwise D2 says why. It takes
  no connect lock and changes no state, except that a stale profile cache is
  rebuilt.
- `reconnect_connect` (command `reconnect`) with a country is
  `connect_by_country`. Without one, `secure` prints the message of the PRD and
  runs `secure_core_connect`. `unknown` says that the last connection can't be
  checked, then connects as `connect`. `regular` and `none` do as `connect`.
- Both are functions, so the tests can call them.
- After any failure of `reconnect` once the VPN was stopped, also a lock held by
  another connect, `vpn` prints the last line. It depends on
  `vpn-kill-switch is-enabled`: on, "Traffic is blocked by the kill switch";
  off, "Not connected: traffic is not protected"; can't tell, "Not connected.
  Check with: vpn status". The exit code stays the connector's.

This goes a little further than R4, which has the VPN stopped before any error.

### D5. Secure Core failover (Q3)

`secure_core_connect` asks `select_fastest_profile` for `FAILOVER_SERVERS`
servers and passes them to `connect_with_failover`, as `vpn best` does. If
latency can't be measured it takes that many in random order, not only one. With one profile it
is tried three times, as today. Every candidate comes from
`detect_secure_core_profiles`, so a regular server can't get in.

### D6. Advice (R10)

- `openvpn_kind_step` already gets the profile. For a Secure Core one, its
  `timeout` and `other` steps name `vpn secure`.
- The WireGuard failure does the same.
- With every Secure Core profile quarantined, `vpn secure` says so and names
  `vpn profiles quarantined`.
- `vpn speedtest` that can't restore the connection names the profile it had:
  `vpn custom <path>`, not `vpn connect`. Where it doesn't know the profile, it
  names `vpn reconnect`.

### D7. Words (Q2)

- Help: `reconnect [country]   - Disconnect, then connect to the fastest server`,
  and in the README and the user guide also that it stays on Secure Core.
- README: the rule for Secure Core, and `vpn secure`, which is missing from its
  command list.
- `docs/USER_GUIDE.md`: "current server" and "random server" are wrong today.
- `docs/TROUBLESHOOTING-KILL-SWITCH.md`: after Secure Core, `vpn secure`.
- The usage of `vpn-connector`, and `CHANGELOG.md`.

## 3. Requirements and tests

Each test is written first and fails before its change. All use the existing
fakes, and connect nothing.

| Requirement | Test | File |
|---|---|---|
| R1 | `best`, `fast`, `connect`, with and without a country, never offer `se-au-01`, `se-secure-1` or a profile with the comment, although they are the fastest | `test_latency_selection.sh` |
| R1 | the failover list has regular servers only | `test_latency_selection.sh` |
| R2 | random choice, 50 times, one regular and five Secure Core profiles | `test_country_selection.sh` |
| R3 | only Secure Core; the regular ones quarantined; a country without profiles is not answered with Secure Core | `test_error_messages.sh` |
| R4 | after Secure Core, `reconnect` offers Secure Core only, also with the profile deleted; all quarantined ends in an error | `test_latency_selection.sh` |
| R4 | the check comes first; when it fails, the watcher and the VPN are not stopped; the country is passed on; the last line for each kill switch state | `test_tunnel_watch.sh` |
| R5, R6 | every row of D3; a failed save leaves no record; a file name with a backslash is saved | `test_country_selection.sh` |
| R7 | `vpn list` and the picker unchanged | the existing fixtures |
| R8 | the new messages with `--accessible` and `NO_COLOR` | `test_accessible_output.sh` |
| R9 | `wg-ch-se-1.conf` is Secure Core, also when gone; `wg-SE-374.conf` is not | `test_country_selection.sh` |
| R10 | the OpenVPN and WireGuard steps, and `vpn secure` with all quarantined | `test_error_messages.sh` |
| R10 | the advice of `vpn speedtest` | `test_speedtest.sh` |
| Q3 | the next Secure Core server is tried, never a regular one, also without measured latency; a single one is tried three times | `test_latency_selection.sh` |
| D1 | an empty list, a name that starts with a dash, an unreadable file | `test_country_selection.sh` |

These existing tests hold today's behaviour and change with it:

- `test_number_settings.sh` and `test_accessible_output.sh` use `ch-se-*` as
  regular profiles in their stubs. They get regular names
- `test_tunnel_watch.sh` requires the watcher's stop as the first call of
  `vpn reconnect`. It becomes the first call after the check
- `test_color_output.sh` and `test_accessible_mode.sh` take functions out by
  name and need `secure_core_name` too
- `test_quarantine.sh` lists who may read the profile cache directly
- `tests/fixtures/color/help.out` has the old help text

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
- After every failed reconnect the user is told whether traffic is protected.

## 6. Agent review of version 0.1

| Agent | Score | Now in this version |
|---|---|---|
| architecture-designer | 4 | what the check decides on, three kill switch states, `vpn countries` |
| security-validator | 3 | no stale record, unreadable is not "none", the last line after any failure, safe `grep` |
| performance-optimizer | 4 | one shared search for `vpn secure` too, no limit on the number of profiles |
| test-automation-qa | 3 | the tests that change, the missing ones, a random test that can't pass by luck |
| code-quality-analyzer | 3 | one wording in D2, Q3 without measured latency, the second advice in `vpn speedtest` |
| documentation-knowledge-manager | 4 | the user guide, the changelog and the usage texts |

## 7. Rollback

Revert the PR. No stored data changes its form.
