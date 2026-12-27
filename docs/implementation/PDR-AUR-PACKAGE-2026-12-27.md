# PDR: A pacman package for the AUR

**Document Version**: 0.3 (redesigned after agent review, revised after the re-review)
**Date**: 2026-12-27
**Author**: Doctor Hubert (with Claude Code assistance)
**Status**: Awaiting Doctor Hubert's approval, with two deviations from the PRD (X1 and X2, §11)
**PRD**: `docs/implementation/PRD-AUR-PACKAGE-2026-12-27.md` (v0.2, approved 2026-12-27)
**Issue**: #167

---

## 1. Overview

Five pull requests. Nothing changes for `install.sh` users until they choose
the package.

| PR | What | Requirements | PRD criteria |
|---|---|---|---|
| 1 | One script builds the release archive, `etc/` included | R7 | |
| 2 | One file list and two layouts; a minimal package build in CI | R1, R6, R8 | 2, 4 |
| 3 | `vpn setup`, moved out of `install.sh`; a `vpn` form for every documented command | R1, R3 | 6 |
| 4 | Removing, updating, and clearing old copies | R4, R5 | 5 |
| 5 | The full `PKGBUILD`, dependencies, documentation | R1, R2, R8, R9 | 1, 3 |

After PR 5: a release candidate tag, the virtual machine checks (criteria 7
and 8), the live check (9), the tag, and the AUR. Doctor Hubert does the tags
and the AUR (PRD Q5, Q8).

## 2. Layouts (PR 2)

| | `local` (`install.sh`) | `package` |
|---|---|---|
| Scripts | `/usr/local/bin` | `/usr/lib/protonvpn-manager` |
| Root helpers | `/usr/local/lib/protonvpn-manager` | `/usr/lib/protonvpn-manager` |
| Command | `/usr/local/bin/vpn` | `/usr/bin/vpn`, a symlink to the script |
| `41-vpn-server-route` | `/etc/NetworkManager/dispatcher.d` | `/usr/lib/NetworkManager/dispatcher.d` |
| `40-vpn-dns-repair`, the DNS drop-in | `/etc/NetworkManager/...` | `/usr/share/protonvpn-manager/etc/...`, not active |
| `50-vpn-reconnect`, `50-vpn-sleep` | not installed | the same, not active |
| Licence | not installed | `/usr/share/licenses/protonvpn-manager` |

The package ships no other documents: they name `/usr/local`.

### D1. Paths

- The commands already find their siblings with `realpath` of their own path,
  so they work through the `/usr/bin/vpn` symlink.
- The root watcher, the hooks and five defaults in the commands hold fixed
  paths, and keep them. For the package, the build replaces them in every
  installed file, comments included. First the `/usr/local` entries leave each
  `PATH`; then both `/usr/local/lib/protonvpn-manager` and `/usr/local/bin`
  become `/usr/lib/protonvpn-manager`.
- The build fails when anything still names `/usr/local`. The one exception is
  the data file with the old copies (D6).
- Messages that say "run ./install.sh" come from one function in `vpn-utils`,
  which gives the advice that fits the layout.

*Rejected:* trying both places at run time. A root hook would have two places
to trust, and an old copy could win.

### D2. The file list

`packaging/files`, one line per file: type (file or link), source, mode, target
in `local`, target in `package`, and who installs it (always, or `vpn setup`).
`install.sh`, `uninstall.sh`, the package and the tests read it.

`install.sh` gives the same result as today, except that it stops when the
package is installed ("remove the package first"). `uninstall.sh` then leaves
the package's links and settings in `/etc` alone.

## 3. `vpn setup` (PR 3)

`vpn setup` exists today and prints three lines of advice. It becomes a real
command, in a new script `src/vpn-setup`, which takes over from `install.sh`:
NetworkManager's DNS setup and its undo, `/etc/protonvpn-manager.conf`, the
config folder and the credentials template. `install.sh` calls it from the
checkout, with the options and output it has today.

```text
vpn setup                           everything that is needed; asks nothing
vpn setup --no-nm-dns               without NetworkManager's DNS (and undo it)
vpn setup --enable reconnect|sleep  turn an opt-in hook on
vpn setup --disable reconnect|sleep and off
vpn setup --status                  what is set up, what is not, and why
vpn setup --remove-old              remove copies install.sh left (D6)
```

- One line per step: done, already done, or skipped and why. It ends with
  what is left for the user: credentials and profiles.
- **D3. In the package layout, active files in `/etc` are symlinks** into
  `/usr/share/protonvpn-manager/etc`, so an update reaches them. PR 3 first
  checks, live, that NetworkManager (`dispatcher.d`, `conf.d`) and elogind
  (`system-sleep`) follow them. Where one doesn't, that file is a copy, and
  D5's step refreshes it.
- With the `local` layout, an installed `vpn setup` does the user's part. For
  the DNS setup it names `./install.sh`, and for `--enable` it prints the
  command to run from the checkout: the source files are there.
- `/etc/protonvpn-manager.conf` is changed line by line, not rewritten. A
  `VPN_USER` naming another user stays; setup says so.
- DNS left out on purpose is kept as `NM_DNS=off` in that file, until
  `vpn setup` is run without `--no-nm-dns`. `vpn doctor` then says "off by
  choice", and a connect says nothing (X2). Without that line, doctor says that
  `vpn setup` has not been run, and so does a connect while NetworkManager
  runs (seen from `/run/NetworkManager`, without starting a program).

### `vpn` forms

| Documented today | New form |
|---|---|
| `sudo vpn-kill-switch disable`, `enable`, `emergency` | `sudo vpn kill-switch off`, `on`, `emergency` (exist; now tested as root) |
| `vpn-kill-switch refresh`, `dns-guard`, `ipv6-guard` | `vpn kill-switch refresh`, `dns-guard`, `ipv6-guard` (new: `vpn` doesn't pass them on today) |
| `best-vpn-profile test`, `clear` | `vpn latency test [country]`, `vpn latency clear` |

A test looks for the old forms in the documentation and in messages. Commands
run from a checkout (`./src/...`) are left as they are.

## 4. Removing, updating, old copies (PR 4)

### D4. Removing the package

**It is refused while the VPN or the kill switch is on.** The package has a
pacman hook that runs before a removal and can stop it:

```text
protonvpn-manager is in use: the VPN is connected and the kill switch is on.
Run "vpn disconnect", then remove the package again.
If that doesn't help: vpn cleanup
```

- The check only reads: the `openvpn` process of this tool, `wgproton0`, the
  kill switch and guard chains in iptables and ip6tables, and a leftover
  `*.protonvpn` entry in `resolvconf` (after a crash).
- It also refuses during a reconnect, when none of these may be there for a
  moment: the reconnect lock is held, or the watcher is recovering.
- It names every reason and the command for each. When a check itself fails or
  takes too long, the removal is refused and says why. For example, iptables
  can't be read after a kernel update until a reboot.
- In a chroot (another root directory than process 1) it checks nothing: it
  would see the host's network.
- Why not take the VPN down here: that means a root script without a user,
  which would have to restore the user's DNS and Tailscale from files in their
  home directory. `vpn disconnect` already does all of it, as the user.

Then `pre_remove`, with nothing running:

1. stops an idle watcher;
2. removes the tool's files in `/etc`: `protonvpn-manager.conf`, links into the
   package, and copies that match a known version (D6). Others are named and
   kept;
3. when the DNS drop-in was among them, gives DNS back to NetworkManager with
   the sequence `install.sh --uninstall-nm-dns` uses today;
4. says where the user's data is, and, when Tailscale is installed, how to turn
   its DNS on if a crash left it off: `sudo tailscale set --accept-dns=true`.

Every outside command is limited to 10 seconds, stopping the watcher to 15, the
whole to 60; the check and `post_upgrade` have the same limits. A step that
fails is named, and the next one still runs. It never looks up a user and
never reads a home directory.

### D5. Updating

- A running watcher is **not** restarted: it keeps the code it has loaded and
  its open file, and the next connect starts the new one. So the tunnel and
  the kill switch are not touched. A reconnect that starts in the middle of
  the update may fail, because the files it calls are being replaced; the
  watcher tries again.
- It does start the new `vpn-manager` and `vpn-connector`. What it calls, and
  the session files in `/run`, stay compatible within a major version. A test
  runs the new code with files recorded from before the package.
- `post_upgrade` turns known copies of the hooks and the DNS drop-in, made by
  hand, into links or the new version, and reloads NetworkManager only when the drop-in changed.

### D6. Old copies

- **Where:** the `local` layout's paths, `fix-ovpn-configs` (an older
  installer's), and the opt-in hooks where the documentation put them:
  `/etc/NetworkManager/dispatcher.d/50-vpn-reconnect` and `50-vpn-sleep` in
  `system-sleep` under both `/etc/elogind` and `/usr/lib/elogind`. Files that
  pacman owns are never old copies.
- **Told by:** `post_install`, and `vpn doctor` as a warning.
- **The command is given as `/usr/bin/vpn setup --remove-old`**, with the full
  path: plain `vpn` would still run the old copy.
- **Refused** while the VPN or the kill switch is on.
- The old watcher is stopped first, with its own `stop`: the new one doesn't
  recognise it.
- **Commands and helpers** are removed when name and header match what this
  tool had. **Hooks and the DNS drop-in** are compared with
  `packaging/known-files.sha256`: every version in the git history, and as
  packaged, the current one included. CI fails when the list is out of date. Anything else is named and kept, with a note when it
  overrides the package's hook.
- What was on is turned on again (D3): the DNS setup and the opt-in hooks.
  Where that fails, it says to run `vpn setup`.
- It ends with: open a new terminal, or run `hash -r`.

## 5. The package (PR 5)

`packaging/aur/PKGBUILD`, `.SRCINFO`, `protonvpn-manager.install` and the
pacman hook.

- **Source:** the archive attached to the GitHub release, with its sha256.
- **`package()`** installs `packaging/files` in the package layout.
- **Scriptlet:** `post_install`, `post_upgrade`, `pre_remove`, each one call to
  a script in the package.

| | Packages |
|---|---|
| Required | `bash`, `coreutils`, `curl`, `diffutils`, `findutils`, `gawk`, `grep`, `iproute2`, `iptables`, `iputils`, `openvpn`, `procps-ng`, `resolvconf` (virtual), `sed`, `sudo`, `util-linux` |
| Optional | `wireguard-tools` (WireGuard profiles), `networkmanager` (recovery after a resume, DNS handling), `libnotify` (notifications) |

- The doctor's one use of `host` becomes `getent`, so `bind` isn't needed.
  `bc` isn't either.
- A table of program and package is checked against the programs used in
  `src/` and `etc/`, the `PKGBUILD`, `vpn doctor` and `install.sh`.
- The container shows whether `openresolv` and `systemd-resolvconf` both
  provide `resolvconf`. If not, the dependency becomes `openresolv`.
- README: tested with openresolv, with and without NetworkManager; not tested
  with systemd-resolved; the sleep hook is for elogind.

## 6. Releases (PR 1)

- `scripts/build-archive.sh <version> <outdir>` makes the archive: `src/`,
  `etc/`, `packaging/`, both installers, the licence and the documents. It
  injects the version into a copy, never into the checkout. `release.yml` and
  CI both use it.
- Two runs give the same bytes: sorted names, the tag's time, owner 0,
  `gzip -n`. The generated changelog is a separate release file.
- A test installs from the unpacked archive with fake system commands, and
  expects the hooks and the DNS drop-in.
- Tag, `vpn --version` and `pkgver` are compared in CI. A tag with a hyphen is
  a prerelease and is refused for the package.
- The release workflow's outside actions are pinned by commit.
- `docs/RELEASE_PROCESS.md` gets the steps for the package. Before the
  checksum is set, the archive is built again from the tag and compared. A
  published file is never replaced.

## 7. Security

| Threat | Answer |
|---|---|
| A root hook runs a file a user can change | Fixed paths, ownership and mode checks as today; no path from the environment or a settings file |
| A wrong path after the replacement | The build fails on any leftover; the container job runs the hooks from the package |
| Package scripts as root meet user data | They run after the VPN is down, look up no user, and read no home directory; a test gives them a home full of traps |
| A link in `/etc` pointing elsewhere | Setup links only to root-owned files in the package; removal takes only links into the package |
| `--remove-old` deletes something foreign | Fixed names, and a known header or checksum; never a file pacman owns |
| A changed release file | sha256 in the `PKGBUILD`, and the rebuild from the tag |
| An own sudoers rule for the old watcher path | README; `vpn doctor` gets a check that the rule fits the installed path (today it has none) |

## 8. Tests

Each PR starts with its failing tests; new scripts are registered in
`tests/unit_tests.sh`.

- **PR 1:** archive content, same bytes twice, installing from it.
- **PR 2, first commit:** a record of what today's `install.sh` and
  `uninstall.sh` do (path, mode, owner, content), made with fake `sudo`,
  NetworkManager and openresolv. After the change the record is the same.
  Then: both layouts, leftover paths, wrong modes or targets, the package tree
  run through the `vpn` link, hooks included, and `install.sh` stopping when
  the package is installed. Existing tests that read the installers' text
  (`test_tunnel_watch.sh`, `test_vpn_state.sh`, `test_install_nm_dns.sh`) read
  `packaging/files` instead, with the same guarantees.
- **PR 3:** the cases of `test_install_nm_dns.sh` move to `vpn-setup` with the
  same assertions; what loads the code changes, because it reads functions out
  of `install.sh` today. New: second run changes nothing, undo restores
  `/etc/NetworkManager`, another `VPN_USER`, each doctor and connect message.
- **PR 4:** the removal check with each reason alone and together, when a check
  fails, in a chroot, and with another program's OpenVPN and WireGuard
  (allowed); each removal step failing and hanging, with a fake `timeout`;
  `--remove-old` with known, changed, foreign and pacman-owned files, refused
  while on, and turning hooks and DNS on again; `post_install` and doctor
  naming old copies; `post_upgrade` with known and changed hooks, and a running
  watcher left alone; the old session files; home directory unchanged.
- **Container (CI):** builds as a normal user; fails on any `E:` line from
  `namcap`; installs, runs `vpn help` and `vpn doctor` (exactly the expected
  findings), updates to a second build, and removes. The file system before and
  after is compared. With one reason to refuse in place, `pacman -R` must fail
  and leave every file. In PR 2 only build and file list.
- **Virtual machine, by hand** (criteria 7 and 8): a new one, with a clean
  Artix and a local OpenVPN server, so no account is needed. Removal is
  refused while connected, then works, and the network and DNS are the
  system's own. After an update while connected, the server is stopped until
  the watcher notices, then started: the VPN comes back.
- **Live** (criterion 9): a new section in `docs/MACHINE-VALIDATION.md`.

New unit tests add at most 30 seconds.

## 9. Performance

- A connect gains a few file tests, no new processes. The hooks gain nothing.
- `vpn doctor` gains three checks: setup, old copies and the sudoers rule.
- The container job runs beside the test suite, limited to 10 minutes. The job
  that checks the hook checksums needs the full git history.

## 10. Documentation, order and undoing

| PR | Documents |
|---|---|
| 1 | `RELEASE_PROCESS.md`, `DEVELOPER_GUIDE.md` |
| 2 | `DEVELOPER_GUIDE.md`, `ARCHITECTURE_OVERVIEW.md` |
| 3 | README, `TROUBLESHOOTING-KILL-SWITCH.md`, `MACHINE-VALIDATION.md`: setup and the `vpn` forms |
| 4 | README: moving over, sudoers; `ARCHITECTURE_OVERVIEW.md` |
| 5 | README: installing from the AUR; `MACHINE-VALIDATION.md`: the live check; `ARCHITECTURE_OVERVIEW.md`: dependencies |

Every PR has its `CHANGELOG.md` entry. Each can be reverted by itself. PR 2
carries the most risk for current users; its record is the gate. PR 1 fixes a
bug that exists today and has to be in before any tag. #422 comes before PR 4:
the refusal sends people to `vpn disconnect`, which must then work without a
session record.

## 11. Decisions for Doctor Hubert

| # | Question | Recommended | Why |
|---|---|---|---|
| **X1** | **Deviation from the PRD (R5, Q4, criterion 7):** refuse to remove the package while the VPN or kill switch is on, instead of disconnecting for the user? | **Yes** | `vpn disconnect` restores DNS, Tailscale and the kill switch properly, as the user. A root script during removal can't do that safely. The cost: one more command, and a removal together with other packages stops as a whole |
| **X2** | **Deviation from the PRD (R3):** no DNS warning at each connect when you turned the DNS setup off yourself? | **Yes, `vpn doctor` still says it** | A warning you asked for yourself, at every connect, teaches people to skip warnings |
| D-a | Replace the fixed paths when the package is built (D1)? | **Yes** | Root keeps one fixed, trusted place |
| D-b | Active hooks as links into the package (D3)? | **Yes** | An update reaches them |
| D-c | New commands `vpn latency test` and `clear`? | **Yes** | `best-vpn-profile` is no longer a command in the package |
| D-d | Leave a running watcher alone during an update (D5)? | **Yes** | Nothing touches a live connection; the new one starts at the next connect |
| D-e | A new virtual machine for criteria 7 and 8? | **Yes** | Your existing machines are not touched |

When X1 is approved, the PRD is amended: R5 and Q4, and criterion 7 becomes
"removal is refused while the VPN or the kill switch is on; after
`vpn disconnect` it succeeds, and the network and DNS are the system's own".
The same goes for R3 and X2.

## 12. Reviews

| Reviewer | v0.1 | v0.2 |
|---|---|---|
| architecture-designer | 3 | 4 |
| security-validator | 2.5 | 4 |
| performance-optimizer | 3.5 | 4 |
| test-automation-qa | 2.5 | 4 |
| code-quality-analyzer | 3 | 4 |
| documentation-knowledge-manager | 3.8 | 4.4 |

The findings on v0.2 are worked into this version.
