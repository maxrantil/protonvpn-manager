# PRD: Leave Secure Core out of the automatic server choice

**Document Version**: 0.2 (revised after agent review)
**Date**: 2026-12-31
**Status**: Approved 2026-12-31 by Doctor Hubert (v0.2), with the recommended answers to Q1 to Q3
**Related Issue**: #476 (related: #469, #297, #191)

---

## 1. Problem

`vpn best` picked `se-au-01`, a Secure Core server, on 2026-12-31. It enters
in Sweden and, by its name, exits in Australia.

| | Measured |
|---|---|
| Latency check, to the entry | 26 to 36 ms |
| Ping through the tunnel | about 400 ms |
| A web page | about 3.5 s |

`vpn doctor` warned that its connectivity test failed. The latency check can
only reach the entry server. The second leg is never measured, so a nearby
entry beats every regular server.

The opposite mistake is about privacy: `vpn reconnect` after `vpn secure`
chooses a server afresh. It can move the user from Secure Core to a regular
server without saying so.

## 2. What happens today

| Command | Secure Core in the choice? |
|---|---|
| `vpn best`, `vpn fast`, `vpn connect`, `vpn reconnect` | Yes |
| The same with a country, such as `vpn best se` | No for names like `se-au-01`, which have no country (#191). Yes for a profile marked in another way, such as `se-secure-1` |
| The random choice, when latency can't be measured or `SERVER_SELECTION=random` | As the command it stands in for |
| The next servers tried when the first fails | As the command they belong to |
| `vpn secure` | Only Secure Core |
| `vpn custom <path>`, choosing from the list | Whatever the user names |
| Auto-reconnect and dead-peer recovery | The last profile, whichever it was |

So the change is mostly about the first row and what follows from it.

The help and the README say that `vpn reconnect` goes to the current server. It
does not: it runs `vpn connect`, which takes the fastest.

## 3. Requirements

Agreed by Doctor Hubert on 2026-12-31:

- **R1.** A command that chooses a server by itself never chooses a Secure Core
  one, unless the user asked for Secure Core. This holds for `vpn best`,
  `vpn fast` and `vpn connect`, with and without a country, and for the
  servers tried after a failure.
- **R2.** The random choice follows R1 too.
- **R3.** When only Secure Core profiles are left to choose from, also because
  the regular ones are quarantined, the command stops,
  connects nothing, says why, and names `vpn secure`.
- **R4.** `vpn reconnect` without a country, after a Secure Core connection,
  stays on Secure Core. If that fails it stops and says so. It never falls back
  to a regular server. `vpn reconnect` stops the VPN and turns the kill switch
  off first, as today, so the error also says that traffic is not protected.

They need these too:

- **R5.** "After a Secure Core connection" means that the profile of the last
  successful connection is a Secure Core one, however it was connected, and also
  when it is already disconnected. `vpn reconnect <country>` is a request for
  that country, so it uses a regular server.
- **R6.** A name that shows Secure Core counts even when the file is gone. If
  the name doesn't show it and the file is missing or changed, `vpn reconnect`
  says that the last connection can't be checked, then works as `vpn connect`.
  With no earlier connection it works as `vpn connect`, as today.
- **R7.** `vpn list`, `vpn latency test`, `vpn custom`, the quarantine and the
  automatic recovery stay as they are.
- **R8.** The new messages work in accessible output and with `NO_COLOR`.
- **R9.** WireGuard profiles named like `wg-ch-se-1.conf` count as Secure Core
  for R4. Today the `wg-` hides it. `vpn reconnect` then uses an OpenVPN Secure
  Core profile, because WireGuard is only ever connected by name.
- **R10.** Advice never leads out of Secure Core unnoticed. After a failed Secure
  Core connection the next step names `vpn secure`, not `vpn best`. When all
  Secure Core profiles are quarantined the message says so. Today it says there
  are none and to download some.

### Messages

Wording to be settled in the PDR:

```text
Only Secure Core profiles are available, and they are not chosen automatically.
NEXT STEPS: connect with vpn secure, or add regular profiles
```

```text
The last connection was Secure Core: staying on Secure Core.
For a regular server: vpn disconnect, then vpn connect
```

## 4. Not in scope

- Measuring the second leg. That needs a connection through each server
- A setting to bring the old choice back. `vpn secure` and `vpn custom` cover it
- What counts as a Secure Core profile (#469), except for the `wg-` of R9

## 5. Success criteria

1. With the 44 profiles of 2026-12-31, `vpn best` ranks 42 and never the two
   Secure Core ones, also in the failover and the random choice.
2. With only Secure Core profiles, `vpn best`, `vpn fast` and `vpn connect`
   exit with an error, start no OpenVPN, and name `vpn secure`.
3. After `vpn secure`, `vpn reconnect` ends on Secure Core or on an error, never
   on a regular server. This holds with the profile deleted, and with all Secure
   Core profiles quarantined.
4. `vpn best` is not measurably slower: the gain of #475 stays.

## 6. Risks

| Risk | Answer |
|---|---|
| A regular profile counted as Secure Core disappears from the choice: any name with "secure" or "core" in it counts | The number of servers checked is shown; `vpn custom` still connects it |
| The check reads each file whose name doesn't tell, which costs time | Criterion 4; read all files in one go |
| Someone relies on `vpn best` choosing Secure Core | A release note |

## 7. Open questions

- **Q1. Which Secure Core server after `vpn reconnect`?**
  Recommended: choose as `vpn secure` does, the fastest entry. The other way is
  the same server again, which keeps the exit country. `vpn reconnect` does not
  keep the server today either.
- **Q2. The help text of `vpn reconnect`.**
  Recommended: correct the words in the help and the README to what it does.
  Going back to the same server would be a change of its own.
- **Q3. When the chosen Secure Core server doesn't answer, try the next one?**
  `vpn secure` tries one only. `vpn best` tries up to three.
  Recommended: try the other Secure Core servers too, in both `vpn secure` and
  `vpn reconnect`. An error leaves the user without a VPN, and another Secure
  Core server keeps what they asked for.

## 8. Review

general-purpose-agent on version 0.1: 3/5. Its nine points were checked against
the code and are in this version: the country commands, WireGuard names, what
"last connection" means, a deleted profile, the unprotected state after an
error, quarantine, and advice that leads out of Secure Core.

## 9. Approval

- [x] Doctor Hubert: requirements R1 to R10
- [x] Doctor Hubert: Q1 to Q3

A PDR follows after approval.
