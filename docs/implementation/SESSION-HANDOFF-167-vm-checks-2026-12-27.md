# Session Handoff: Issue #167, the release candidate and the machine checks

**Date**: 2026-12-27
**Issue**: #167 - AUR package (still open)
**Tag**: `v1.1.0-rc.1` on `bd51da8`, a public pre-release on GitHub

## Completed Work

**The release candidate.** The release workflow's first real run passed: tests,
build, check, publish. The published archive has the same checksum as one built
here from the same commit with `scripts/build-archive.sh`. Nothing is on the
AUR.

**The virtual machine checks** (PDR §8, PRD criteria 7 and 8): both passed.

| Check | Result |
|---|---|
| Removal with the VPN on | Refused, with three reasons; no file changed |
| Removal with the VPN and kill switch on | Refused, with four reasons; no file changed, the VPN stays up |
| Removal during a reconnect | Refused ("The VPN is reconnecting") |
| Update 0.0.0-1 to 0.0.0-2 while connected | Same OpenVPN and watcher processes, same firewall, routes and DNS; 40 of 40 pings answered |
| Server stopped after the update | Seen after about 2 minutes; the kill switch kept blocking |
| Server started again | Connected again 8 seconds later, kill switch still on |
| Traffic outside the tunnel, captured on the router | None, other than to and from the VPN server (DHCP was not captured) |
| `vpn disconnect`, then removal | Works; DNS, firewall and NetworkManager's folders as before, profiles untouched, internet works |

## How It Was Done

- Two new QEMU machines from one clean Artix (runit) installation: a router
  with the OpenVPN server, DHCP and DNS, and the client behind it. The client
  reached the internet only through the router. This computer's network and
  firewall were not touched.
- The packages came from `scripts/test-package.sh` on `bd51da8`, the tagged
  commit, not from the published archive.
- The image's SHA-256 matched Artix's list. Its signature could not be checked:
  the signer's key is not in this computer's keyring.
- Not covered: a real Proton server, WireGuard, suspend. Criterion 9 does those.

## Findings

- **#438**: `vpn doctor` stopped after 2 of 10 checks when run from a folder
  the user can't read. Fixed on `fix/issue-438-doctor-unreadable-folder`.
- After `vpn disconnect` the default route's metric was 20100 instead of 100.
  That is NetworkManager's: it does the same without the package when its own
  connectivity check is blocked, and goes back after the next check.
- The removal printed `resolvconf: signature mismatch: /etc/resolv.conf`. The
  file was right, before and after. Harmless, but it looks like an error.
- `vpn status` during a reconnect said "attempt 0" first, and advised turning
  on the DNS guard while the kill switch blocked everything. No issue yet.
- The candidate's release notes list the changes since `v1.0.0` (229 commits),
  about 400 lines, features removed since included. Worth a look before
  `v1.1.0`.
- The first restart of the test server crashed: it had been stopped with
  `kill -9` and left its interface behind. The tool kept trying meanwhile, and
  the second start worked.

## Next Session Priorities

1. MACHINE-VALIDATION §18 on Doctor Hubert's machine (criterion 9).
2. The `# Maintainer:` line, then the tag `v1.1.0` and the AUR: ask first.

## Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then continue Doctor Hubert's queue
in SESSION_HANDOVER.md, from the first item not done.
