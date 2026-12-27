# PRD: A pacman package for the AUR

**Document Version**: 0.3 (R3, R5, Q4 and criterion 7 amended with the PDR's X1 and X2,
approved by Doctor Hubert on 2026-12-27)
**Date**: 2026-12-27
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Approved in advance by Doctor Hubert on 2026-12-27, with the
recommended answers to the open questions (§7), which stay open to change
**Issue**: #167

---

## 1. Executive Summary

### Problem Statement

The only way to install the tool is to clone the repository and run
`./install.sh`. For someone on Arch or Artix that means:

- pacman doesn't know the files: no owner, no `pacman -Qkk`, no clean removal;
- updates are a `git pull` and a second `./install.sh`, and nothing says when
  one is due. An old installed copy looks like the current one. This happened
  on Doctor Hubert's machine on 2026-12-26;
- dependencies are checked by name only (`openvpn curl ip flock`), and the
  others are found missing at run time.

### Proposed Solution

A package, `protonvpn-manager`, built from a tagged release, for the AUR:

- pacman owns the program files, all under `/usr`, none in `/usr/local`;
- a new command, **`vpn setup`**, does what a package may not do: the steps
  that depend on the user or on the machine's network setup;
- `./install.sh` keeps working as today, for development and for other
  distributions.

Nothing is published to the AUR without Doctor Hubert's go-ahead at that time.

## 2. What is there today (from the source, 2026-12-27)

| What | Where `install.sh` puts it | In a package |
|---|---|---|
| 17 scripts (`vpn`, `vpn-manager`, ...) | `/usr/local/bin` | `/usr/lib/protonvpn-manager`, and `vpn` in `/usr/bin` |
| `vpn-dns-update`, `vpn-tunnel-watch` (run as root) | `/usr/local/lib/protonvpn-manager` | `/usr/lib/protonvpn-manager` |
| `41-vpn-server-route` (hook) | `/etc/NetworkManager/dispatcher.d`, if NetworkManager runs | `/usr/lib/NetworkManager/dispatcher.d` |
| `40-vpn-dns-repair` (hook) and the DNS drop-in | `/etc/NetworkManager`, after 7 checks of the machine | only through `vpn setup` |
| `50-vpn-reconnect`, `50-vpn-sleep` (opt-in hooks) | not installed; copied by hand | shipped, not active |
| `/etc/protonvpn-manager.conf` (which user the hooks serve) | written with your user name | only through `vpn setup` |
| `~/.config/vpn` and the credentials template | created | only through `vpn setup` |

**Paths in the code.** `/usr/local` is written into five scripts (`vpn`,
`vpn-manager`, `vpn-connector`, `vpn-doctor`, `vpn-tunnel-watch`) and all four
hooks. The root watcher and the hooks take no path from the environment, on
purpose: they run as root.

**The sketch in #167 is out of date.** It installs only `vpn`, to
`/usr/local/bin`, which packages must not use, with `sha256sums=('SKIP')`.

**Releases.** The only tag, `v1.0.0`, is from 2025-10-18, 217 commits ago. The
release workflow was repaired in #401 and has not run yet. Its archive leaves
out `etc/`, so `./install.sh` from a release would install no hooks and no
NetworkManager DNS setup. It also writes the version into the scripts:
`vpn --version` doesn't exist in a checkout.

**Commands in the documentation.** `docs/TROUBLESHOOTING-KILL-SWITCH.md` tells
people to run `sudo vpn-kill-switch disable`, and the README
`best-vpn-profile test`: commands beside `vpn`.

**The name** `protonvpn-manager` is free in the AUR (checked 2026-12-27).

## 3. User Stories

1. As an Arch or Artix user, I install the tool with my AUR helper and get
   every dependency with it.
2. As a new user, I run one command after installing, and it tells me what it
   set up, what it skipped and why, and what I still have to do.
3. As a user, I get updates with the rest of my system.
4. As a user of `install.sh`, I can move to the package without losing my
   profiles, credentials or settings, and without two versions side by side.
5. As a user who removes the package, I still have a working network.
6. As a developer, I keep using `./install.sh` from my checkout.

## 4. Requirements

### R1. The package

- Name `protonvpn-manager`, `arch=('any')`, `license=('MIT')`, built from a
  tagged release with a real checksum, never `SKIP`. The licence file is
  installed, and `.SRCINFO` is kept up to date.
- The program files are owned by pacman and by root, and not writable by
  others. What `vpn setup` creates in `/etc` is the only exception; it is
  listed in the documentation and removed as R5 says.
- Nothing in `/usr/local` or in a home directory.
- Only `vpn` becomes a command. Everything the documentation or a message
  tells people to run has a `vpn` form, and they use it. That includes the
  ways out of a blocked network, which must work as root.
- Every feature works as with `install.sh`, the root helpers and hooks
  included. The opt-in hooks are shipped where nothing runs them.

### R2. Dependencies

- Required: what a normal connect, disconnect and kill switch needs, DNS
  included. The PDR derives the list from the code, not from the issue's
  sketch.
- Optional, each with a reason: WireGuard, NetworkManager, notifications.
- `vpn doctor` and the package agree on what is required.
- The documentation says which DNS setups are tested (openresolv, with or
  without NetworkManager) and which are not (systemd-resolved).

### R3. `vpn setup`

- Run as the user, using sudo where needed, like `install.sh`.
- Writes `/etc/protonvpn-manager.conf`, creates the config folder and the
  credentials template, and sets up NetworkManager's DNS with the same checks
  as `install.sh` today.
- Can leave the DNS part out, and undo it, as `--no-nm-dns` and
  `--uninstall-nm-dns` do. Messages name the command that fits how the tool
  was installed.
- Says for each step: done, already done, or skipped and why.
- Safe to run again. It never overwrites credentials, profiles or settings.
- Until it has run, `vpn doctor` says so, and so does a connect that would
  leak DNS because of it. When the user left the DNS part out on purpose, only
  `vpn doctor` says it (X2).

### R4. Moving from `install.sh`

- Old copies win over the package without a word: `/usr/local/bin` comes
  before `/usr/bin` in the usual `PATH`, and a hook in
  `/etc/NetworkManager/dispatcher.d` replaces one of the same name in
  `/usr/lib`. After installing the package, the user is told when old copies
  exist and which one command removes them.
- "Old copies" means all of them: commands, root helpers, and the hooks
  `install.sh` or the user put in `/etc`, the sleep hook included.
- That command removes only the tool's own known files, never user data. A
  hook the user changed is named, not removed.
- What was on stays on, in its new version: the opt-in hooks and
  NetworkManager's DNS setup. Where that isn't possible, the command says to
  run `vpn setup`.
- It refuses while the VPN is up.
- `vpn doctor` reports when both are installed.
- Own sudoers rules name the old watcher path; the documentation says what to
  change.

### R5. Removing and updating

- Removing the package while the VPN is up must not leave the network blocked
  by a kill switch, or `resolv.conf` on the VPN's DNS, with no tool left to
  undo it. The removal is refused while the VPN or the kill switch is on, with
  the command to run first (`vpn disconnect`) (X1). The removal itself runs as
  root and reads no user data.
- Removing it removes the tool's files in `/etc`, whichever way they got there
  (`vpn setup`, `install.sh` or by hand). A hook the user changed is named,
  not removed. User data in the home directory stays, and the user is told
  where it is.
- Updating reaches every hook that is in use, also one that was turned on by
  hand or by `vpn setup`: no old copy stays behind.
- Updating while the VPN is up keeps the connection and the kill switch. The
  running watcher and the session files of the old version keep working with
  the new one, or are safely replaced.

### R6. Security

- Install and removal scripts run as root. They never read or write a home
  directory and never run anything a user can change.
- The hooks and the root watcher still take no path from the environment.
- The trust checks stay (root-owned helpers, or refused).

### R7. Releases

- The release archive has everything `install.sh` and the package install,
  `etc/` included, and CI checks that.
- The tag, `vpn --version` and the package agree. A tag that is not a valid
  package version (`1.1.0-rc.1` has a hyphen) is never packaged for the AUR.
- The package is built from an archive attached to the release, so the
  checksum doesn't depend on GitHub's generated archives.
- Updating the package after a release is a documented, short list of steps.

### R8. Checks in CI

- CI builds the package in an Arch container from an archive made the same way
  as the release's, checks it with `namcap`, installs it, runs `vpn help` and
  `vpn doctor`, and removes it again.

### R9. Documentation

- README: installing from the AUR, `vpn setup`, moving from `install.sh`.
- `docs/MACHINE-VALIDATION.md`: a section for the live check.

## 5. Non-goals

- Packages for other distributions, or the official Artix repositories.
- A `-git` package.
- Automatic publishing to the AUR from CI.
- Turning auto-reconnect, the sleep hook or the kill switch on by default.
- New VPN features.

## 6. Success Criteria

1. CI builds the package from an archive made from the checkout, and `namcap`
   reports no error on the `PKGBUILD` or the package (accepted warnings are
   listed).
2. The file list has nothing in `/usr/local`, `/etc` or a home directory, and
   nothing writable by anyone but root. No installed file names `/usr/local`,
   except where it looks for old copies.
3. In a clean Arch container: install, `vpn help`, `vpn doctor`, remove. The
   doctor's findings are exactly the expected ones (no profiles, no
   credentials, `vpn setup` not run). No file of the package is left.
4. `./install.sh` puts the same files in the same places as before, and all
   test scripts pass. Path tests cover the package layout.
5. With old copies in `/usr/local` and old hooks in `/etc`, the user is told,
   and one command removes them. The home directory is unchanged, byte for
   byte, and a changed hook is still there.
6. `vpn setup` twice: the second run changes nothing. Its undo puts
   `/etc/NetworkManager` back as it was.
7. In a virtual machine: removal is refused while the VPN or the kill switch
   is on. After `vpn disconnect` it succeeds, and the network and DNS are the
   system's own (X1).
8. In a virtual machine: update from one package version to the next while
   connected. The connection and the kill switch stay, and the watcher still
   recovers from a dead peer. (7 and 8 are run by hand; the PDR says whether
   against a local test server or a real account.)
9. On Doctor Hubert's machine: move to the package, connect with OpenVPN and
   WireGuard, suspend and resume, all as with `install.sh`.

## 7. Open Questions

Doctor Hubert approved the PRD in advance on 2026-12-27; each question takes
the recommended answer unless they say otherwise.

| # | Question | Recommended | Why |
|---|---|---|---|
| Q1 | Set up the network in the package's install script, or with `vpn setup`? | **`vpn setup`** | The steps need to know the user and the machine. A package that changes DNS by itself surprises people |
| Q2 | Require `openresolv`, or make it optional? | **Require `resolvconf`, from any package that provides it** | Without one the VPN's DNS isn't applied and DNS can leak. `openresolv` is the tested one; naming it alone would push out `systemd-resolvconf`, which some Arch users need |
| Q3 | Which commands go in `/usr/bin`? | **Only `vpn`** | The others are parts of it, with names that could clash. `vpn` forms are added where one is missing (R1) |
| Q4 | Removing the package while connected? | **Refuse, and name the command to run first** (X1; before: disconnect for the user) | `vpn disconnect` restores DNS, Tailscale and the kill switch properly, as the user; a root script during removal can't do that safely |
| Q5 | Version of the first packaged release? | **1.1.0** | Much is new, and `install.sh` users keep everything. Doctor Hubert makes the tag |
| Q6 | A `-git` package too? | **No, later if someone asks** | Twice the upkeep |
| Q7 | Keep the `PKGBUILD` in this repository? | **Yes, in `packaging/aur/`** | CI can test it; the AUR gets a copy |
| Q8 | Who submits to the AUR? | **Doctor Hubert** | It needs an AUR account, and the maintainer's name and email become public. A pseudonym and a separate address are possible |
| Q9 | The sleep hook on Arch with systemd? | **Shipped for elogind only, and the documentation says so** | It has only been tested on Artix; systemd support can follow when someone can test it |

## 8. Risks

| Risk | Answer |
|---|---|
| A hook or root helper keeps a `/usr/local` path and fails silently (the hooks' logs are easy to miss) | A test that no installed file names `/usr/local` in the package layout; the live check of criterion 8 |
| Two layouts drift apart | One file list for both, and path tests for the package layout |
| Two copies installed | R4: told at install and in `vpn doctor`, and one command to fix it |
| The first tag shows new problems in the release workflow | A release candidate tag first (`v1.1.0-rc.1`) |
| Upkeep: an outdated AUR package gets flagged | A short release checklist (R7) |
