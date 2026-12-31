# PRD: Leave Secure Core out of the automatic server choice

**Document Version**: 0.1
**Date**: 2026-12-31
**Status**: Draft, waiting for Doctor Hubert's approval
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
| The same with a country, such as `vpn best se` | No: a Secure Core profile has no country (#191) |
| The random choice, when latency can't be measured or `SERVER_SELECTION=random` | As the command it stands in for |
| The next servers tried when the first fails | As the command they belong to |
| `vpn secure` | Only Secure Core |
| `vpn custom <path>`, choosing from the list | Whatever the user names |
| Auto-reconnect and dead-peer recovery | The last profile, whichever it was |

So the change is about the first row and what follows from it.

The help and the README say that `vpn reconnect` goes to the current server. It
does not: it runs `vpn connect`, which takes the fastest.

## 3. Requirements

Agreed by Doctor Hubert on 2026-12-31:

- **R1.** A command that chooses a server by itself never chooses a Secure Core
  one, unless the user asked for Secure Core. This holds for `vpn best`,
  `vpn fast` and `vpn connect`, and for the servers tried after a failure.
- **R2.** The random choice follows R1 too.
- **R3.** When only Secure Core profiles are left to choose from, the command
  stops, connects nothing, says why, and names `vpn secure`.
- **R4.** `vpn reconnect` without a country, after a Secure Core connection,
  stays on Secure Core. If that fails it stops and says so. It never falls back
  to a regular server.

They need these too:

- **R5.** "After a Secure Core connection" means that the last successful
  connection was one, by `vpn secure` or `vpn custom`, also when it is already
  disconnected. `vpn reconnect <country>` is a request for that country, so it
  uses a regular server.
- **R6.** If the last connection can't be told, `vpn reconnect` works as
  `vpn connect`, as today.
- **R7.** `vpn list`, `vpn latency test`, `vpn custom`, the quarantine and the
  automatic recovery stay as they are.
- **R8.** The new messages work in accessible output and with `NO_COLOR`.

### Messages

Wording to be settled in the PDR:

```text
Only Secure Core profiles are available, and they are not chosen automatically.
NEXT STEPS: connect with vpn secure, or add regular profiles
```

```text
The last connection was Secure Core: staying on Secure Core.
For a regular server: vpn connect
```

## 4. Not in scope

- Measuring the second leg. That needs a connection through each server
- A setting to bring the old choice back. `vpn secure` and `vpn custom` cover it
- What counts as a Secure Core profile (#469)

## 5. Success criteria

1. With the 44 profiles of 2026-12-31, `vpn best` ranks 42 and never the two
   Secure Core ones, also in the failover and the random choice.
2. With only Secure Core profiles, `vpn best`, `vpn fast` and `vpn connect`
   exit with an error, start no OpenVPN, and name `vpn secure`.
3. After `vpn secure`, `vpn reconnect` ends on Secure Core or on an error, never
   on a regular server.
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

## 8. Approval

- [ ] Doctor Hubert: requirements R1 to R8
- [ ] Doctor Hubert: Q1 and Q2

A PDR follows after approval.
