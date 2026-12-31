# Simple VPN Manager

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Tests](https://github.com/maxrantil/protonvpn-manager/workflows/Run%20Tests/badge.svg)](https://github.com/maxrantil/protonvpn-manager/actions)
[![Shell](https://img.shields.io/badge/Shell-Bash-green.svg)](https://www.gnu.org/software/bash/)
[![Platform](https://img.shields.io/badge/Platform-Artix%20Linux-blue.svg)](https://artixlinux.org/)

A focused, lightweight VPN management tool for Artix Linux, and other Arch-based systems without systemd. **Does one thing and does it right.**

On Arch Linux with systemd it may work, but it isn't tested there. Proton's own app is probably the better choice.

## Philosophy

This project follows the Unix philosophy: **"Do one thing and do it right."** It connects you to VPN servers quickly, reliably, and safely. Nothing more, nothing less.

## What It Does

- **Intelligent Server Selection**: Automatically finds the best performing VPN server
- **Safe Process Management**: Prevents multiple OpenVPN processes, handles cleanup properly
- **Performance Testing**: Tests server latency and speed for optimal connections
- **Clear Status Information**: Shows connection state, external IP, and performance metrics
- **Dead-peer recovery**: a VPN server that stops answering is reconnected, and `vpn status` says when traffic is not protected ([details](#when-the-vpn-server-stops-answering-dead-peer-recovery))
- **Accessibility Support**: plain text for screen readers with any command (`--accessible`, `VPN_ACCESSIBLE_MODE=1`, or a running screen reader; see [Screen reader use](#screen-reader-use)), and `NO_COLOR` honoured by every command. Colour contrast depends on your terminal theme; no formal WCAG audit has been done.
- **Configuration Management**: Validates and fixes OpenVPN configuration files
- **Simple Logging**: Color-coded event logging for debugging and monitoring (October 2025)

## Quick Start

```bash
# Connect to best server automatically
./src/vpn best

# Connect to specific country (e.g., Sweden)
./src/vpn connect se

# Check current status
./src/vpn status

# Disconnect
./src/vpn disconnect

# Show all available commands
./src/vpn help
```

## Installation

### As a Package

The package isn't on the AUR yet (#167). Until it is, build it on Artix Linux
from the published release, as your own user (needs `git` and `base-devel`):

```bash
git clone https://github.com/maxrantil/protonvpn-manager.git
cd protonvpn-manager/packaging/aur
makepkg -si         # builds the package and installs it with pacman
vpn setup           # DNS and the settings, as your own user
```

Used `install.sh` before? See
[Moving from install.sh to the package](#moving-from-installsh-to-the-package)
first.

Then download the OpenVPN profiles from account.protonvpn.com (Downloads →
OpenVPN configuration files → Linux) and unpack them:

```bash
unzip ~/Downloads/<file>.zip -d ~/.config/vpn/locations/
```

Put your OpenVPN / IKEv2 username on line 1 and password on line 2 of
`~/.config/vpn/vpn-credentials.txt`. `vpn doctor` says what is still missing.

- **Updating:** run `git pull` and `makepkg -si` in `packaging/aur` again. A
  running VPN stays up. `vpn` uses the new version at once; the watcher for
  lost connections from the next connect.
- **Optional hooks:** `vpn setup --enable reconnect` brings a lost VPN back
  (NetworkManager); `vpn setup --enable sleep` disconnects before a suspend
  (elogind). To reconnect, both need `vpn config auto-reconnect on` and the
  kill switch.
- **Optional packages:** `wireguard-tools` for WireGuard profiles,
  `networkmanager` for recovery after a resume, `libnotify` for notifications.
- **DNS:** tested with `openresolv`, with and without NetworkManager. Not
  tested with systemd-resolved (`systemd-resolvconf`).
- **Removing:** `sudo pacman -R protonvpn-manager` refuses while the VPN is in
  use (connected or reconnecting, or the kill switch, a guard or its DNS still
  on) or when it can't check that. It says what to run first. Your files in
  your home directory stay.

The rest of this section installs from a checkout.

### Prerequisites

- **Operating System**: Artix Linux, or another Arch-based system without systemd
- **OpenVPN**: Install with `sudo pacman -S openvpn`
- **ProtonVPN Account**: Free or paid account at [protonvpn.com](https://protonvpn.com)
- **Basic Tools**: curl, grep, awk (usually pre-installed)

### Step-by-Step Installation

#### 1. Clone the Repository

```bash
git clone https://github.com/maxrantil/protonvpn-manager.git
cd protonvpn-manager
```

#### 2. Download ProtonVPN Configuration Files

##### Option A: Download via ProtonVPN Website (Recommended)

1. Log in to your ProtonVPN account at <https://account.protonvpn.com>
2. Go to **Downloads** → **OpenVPN configuration files**
3. Select platform: **Linux**
4. Select protocol: **UDP** (faster) or **TCP** (more reliable)
5. Download configuration files for your desired servers
   - **For all servers**: Download "All Configurations" ZIP file
   - **For specific countries**: Download individual country files
6. Extract configuration files to the repository:

   ```bash
   # Example: Extract all configs
   unzip ~/Downloads/protonvpn-configs.zip -d locations/

   # Or copy individual files
   cp ~/Downloads/*.ovpn locations/
   ```

##### Option B: Download via Command Line

```bash
# Create locations directory
mkdir -p locations

# Download example (replace with your actual ProtonVPN URLs)
# Note: ProtonVPN requires login, so manual download is usually easier
curl -o locations/se-01.protonvpn.com.udp.ovpn \
  https://account.protonvpn.com/downloads/...
```

#### 3. Set Up Credentials

Create a credentials file with your ProtonVPN OpenVPN username and password:

> ⚠️ **CRITICAL: OpenVPN credentials are DIFFERENT from your ProtonVPN account password!** ⚠️
>
> **Do NOT use your regular ProtonVPN login credentials.** You need special OpenVPN credentials.
>
> **How to find your OpenVPN credentials:**
>
> 1. Log into <https://account.protonvpn.com>
> 2. Go to **Account** → **OpenVPN / IKEv2 username**
> 3. Your OpenVPN username looks like: `username+pm`
> 4. Click "Show" or "Copy" to get your OpenVPN password

```bash
# Create config directory
mkdir -p ~/.config/vpn

# Create credentials file
# NOTE: Use your OpenVPN/IKEv2 credentials, NOT your ProtonVPN account password
cat > ~/.config/vpn/vpn-credentials.txt << 'EOF'
your-openvpn-username
your-openvpn-password
EOF

# Secure the file (IMPORTANT!)
chmod 600 ~/.config/vpn/vpn-credentials.txt
```

**Finding Your OpenVPN Credentials:**

1. Log in to ProtonVPN account at <https://account.protonvpn.com>
2. Go to **Account** → **OpenVPN / IKEv2 username**
3. Your OpenVPN username will be displayed (usually looks like: `username+pm`)
4. Your OpenVPN password is different from your account password
   - Click "Copy" or "Show" to get your OpenVPN password

#### 4. Verify Installation

```bash
# Check if OpenVPN configs are present
ls -la locations/*.ovpn | head -5

# Should show files like:
# se-01.protonvpn.com.udp.ovpn
# us-ny-01.protonvpn.com.udp.ovpn
# etc.

# Verify credentials file
stat -c "%a" ~/.config/vpn/vpn-credentials.txt

# Should output: 600 (owner read/write only)
```

#### 5. Test Connection

```bash
# Try connecting to any server
./src/vpn connect

# Or connect to specific country (e.g., Sweden)
./src/vpn connect se

# Check connection status
./src/vpn status

# You should see:
# Status: Connected
# Server: se-01.protonvpn.com
# External IP: [ProtonVPN IP address]
```

#### 6. Optional: Install System-Wide

For convenience, you can install scripts to `/usr/local/bin`:

```bash
# Run the install script as your normal user (it calls sudo itself and
# refuses to run as root)
./install.sh

# Now you can use 'vpn' from anywhere
vpn connect
vpn status
```

With NetworkManager and openresolv, `install.sh` also sets NetworkManager up
to keep the VPN's DNS while connected (see [DNS](#dns-no-leaks)). To leave
NetworkManager alone:

```bash
./install.sh --no-nm-dns         # install everything else; undo the NetworkManager DNS setup
./install.sh --uninstall-nm-dns  # only undo the NetworkManager DNS setup
```

`vpn setup --status` shows what is set up, and why something is not. `vpn setup`
makes the config folder and the credentials template if they are missing, and
names what is left for you. For the system's part (NetworkManager, the hooks)
it prints the command to run in the source directory; only a copy installed as
a package does that part itself, with these options:

```bash
vpn setup                      # set everything up; can be run again
vpn setup --no-nm-dns          # the same without the NetworkManager DNS setup (and undo it)
vpn setup --enable reconnect   # turn an opt-in hook on: reconnect or sleep
vpn setup --disable reconnect  # and off again
```

#### Moving from install.sh to the package

Once the [package](#as-a-package) is installed next to a copy from
`install.sh`, plain `vpn` still runs that copy. With the VPN off, remove it
with the package's command:

```bash
/usr/bin/vpn setup --remove-old
hash -r
```

It removes the commands in `/usr/local` and turns the hooks and the DNS
settings into links to the package's, so what was on stays on. Commands are
recognised by their name and header, so your own changes to them go too. A hook
or DNS setting you changed is named and kept. `/usr/bin/vpn doctor` warns while
there is an old copy.

**Your own scripts:** look for `/usr/local/bin/vpn-` and
`/usr/local/bin/best-vpn-profile` in your scripts, menus, cron jobs and status
bar before you remove the old copy. Those files are gone afterwards, and a
script that asks whether the kill switch is on can take the error for "off" and
leave it off. Use the `vpn` command instead (`vpn kill-switch`, `vpn latency`;
`vpn help` lists them all). Add your shell's files and boot scripts to the
search if you have any:

```bash
grep -rn '/usr/local/bin/\(vpn\|best-vpn\)' ~/.config ~/.local/bin
crontab -l | grep /usr/local/bin
vpn kill-switch is-enabled    # exit code 0 = on, 1 = off, 2 = can't tell
```

### Directory Structure After Installation

```text
protonvpn-manager/
├── locations/               # ProtonVPN OpenVPN configs (you create this)
│   ├── se-01.protonvpn.com.udp.ovpn
│   ├── us-ny-01.protonvpn.com.udp.ovpn
│   └── ... (more .ovpn files)
├── src/                     # VPN management scripts
│   ├── vpn                  # Main CLI interface
│   ├── vpn-manager          # Process management
│   ├── vpn-connector        # Connection logic
│   └── ... (other scripts)
├── tests/                   # Test suite
└── ~/.config/vpn/           # User configuration (you create this)
    └── vpn-credentials.txt      # Your ProtonVPN credentials (600 permissions)
```

### Configuration Tips

**Multiple Credential Files:**
If you want to use different accounts, you can specify credentials:

```bash
# Use default credentials
./src/vpn connect

# Use specific credentials file
CREDENTIALS_FILE=~/.config/vpn/work-vpn-credentials.txt ./src/vpn connect
```

**Custom Config Directory:**

```bash
# Use different config directory
LOCATIONS_DIR=/path/to/custom/configs ./src/vpn connect
```

**Testing Without Installing:**

```bash
# Run directly from repository
cd /path/to/protonvpn-manager
./src/vpn connect se
```

### First Time Setup Complete

You're ready to use ProtonVPN Manager. Try these commands:

```bash
# Find and connect to best server
./src/vpn best

# Check status
./src/vpn status

# Disconnect
./src/vpn disconnect

# View all commands
./src/vpn help
```

## Core Components

- **`src/vpn`** - Main CLI interface
- **`src/vpn-connector`** - Profile selection and connection (OpenVPN)
- **`src/vpn-manager`** - Status, disconnect and cleanup
- **`src/vpn-kill-switch`** - iptables leak protection
- **`src/best-vpn-profile`** - Server latency evaluator (fastest server)
- **`src/vpn-doctor`** - System diagnostics
- **`src/vpn-validators`** - Input, path and profile validation
- **`src/vpn-error-handler`**, **`src/vpn-utils`**, **`src/vpn-colors`**, **`src/temp-file-manager`** - Shared libraries
- **`etc/`** - Optional elogind sleep hook and NetworkManager dispatcher hook
  (`50-vpn-reconnect`), installed by hand; the NetworkManager DNS drop-in
  (`conf.d/protonvpn-manager-dns.conf`) and the `40-vpn-dns-repair` and
  `41-vpn-server-route` dispatcher hooks, installed by `install.sh`
- **`src/vpn-tunnel-watch`** - The dead-peer watcher (root), installed by
  `install.sh` to `/usr/local/lib/protonvpn-manager/`; **`src/vpn-recovery`**
  is the reconnect code it shares with `50-vpn-reconnect`

**WireGuard** (#223): connect a Proton WireGuard profile by its path:

```bash
vpn custom ~/.config/vpn/locations/wg-SE-67.conf
```

- It needs `wireguard-tools` (`wg`) and the kernel's `wireguard` module, not
  `wg-quick`. The tool sets up `wgproton0` itself, adds no policy rules
  (Tailscale's stay first), and sends DNS through the same helper as OpenVPN.
- A WireGuard profile is chosen explicitly: `vpn connect <country>`, `vpn list`,
  latency ranking and the speedtest use OpenVPN profiles only.
- The profile is checked first. It needs one `[Peer]` with an IPv4 `Endpoint`
  (no host name) and a `DNS` line; script hooks (`PostUp` and the like),
  `Table`, `FwMark` and unknown keys are refused. IPv4 only goes through the
  tunnel; IPv6 stays blocked.
- The private key never appears on a command line or in a log: a root-only
  copy is handed to `wg setconf` and deleted at once. Keep the profiles
  themselves private (`chmod 600`).
- `vpn status`, `vpn doctor`, `vpn disconnect`, `vpn cleanup`, the kill switch
  and the sleep and network hooks all handle the WireGuard session. No
  handshake within 10 s means a rollback, with the likely causes (an expired
  or revoked key, a wrong server, blocked UDP).

## Available Commands

### Connection Management

```bash
./src/vpn connect [country]    # Connect to the fastest server (optional country code)
./src/vpn disconnect          # Disconnect from VPN
./src/vpn reconnect [country]  # Disconnect, then connect to the fastest server
./src/vpn status             # Show connection status
./src/vpn status --accessible  # Plain text for screen readers (works with any command)
./src/vpn custom <path>      # Connect one profile: .ovpn, or a WireGuard .conf
```

### Server Selection

```bash
./src/vpn best [country]     # Re-measure latency, connect to the fastest server
./src/vpn fast [country]     # Fastest server, reusing latency results up to 2h old
./src/vpn secure             # Secure Core: the fastest entry server
./src/vpn list               # List available servers
./src/vpn profiles quarantine se-66.protonvpn.udp   # set a slow server aside
./src/vpn profiles quarantined                      # what is set aside
./src/vpn profiles restore se-66.protonvpn.udp      # (or --all) bring it back
./src/vpn speedtest se-66.protonvpn.udp dk-1        # measure throughput (or --all, --upload)
./src/vpn speedtest --report                        # medians, and profiles proposed for quarantine
./src/vpn test               # Test current connection performance
vpn latency test [country]   # Show measured latency per server
```

**Secure Core (#476).** Commands that choose a server by themselves (`connect`,
`best`, `fast`, and the servers they try after a failure) never choose a Secure
Core one. The latency check only reaches its entry server, so it would look much
faster than it is. When only Secure Core profiles are left, they stop and say so.
Use `vpn secure`, or `vpn custom <path>`. (`best-vpn-profile`, for scripts, only
measures: it still ranks Secure Core profiles with the others.)

`vpn reconnect` after a Secure Core connection takes the fastest Secure Core
server, or stops when there is none. It takes a regular server when you name a
country (`vpn reconnect <cc>`), and when the last connection can't be checked,
which it says. With nothing to connect to, it leaves the running VPN up. To go
back to a regular server: `vpn disconnect`, then `vpn connect`.

**Quarantine (#297).** A quarantined profile is skipped by every automatic
choice: `connect`, `connect <country>`, `best`, `fast`, `secure`, random picks
failover and `vpn reconnect`. `vpn list` marks it `[quarantined]`. An
explicit `vpn custom <path>`, and the auto-reconnect hooks (which reuse the
last profile), still use it, with a note. The profile files are never moved
or changed; the list lives in `~/.local/state/vpn/quarantine`.

**Speedtest (#297).** `vpn speedtest` measures each named profile's download
(and with `--upload`, upload) speed through the tunnel. It's opt-in and never
runs by itself.

- **How it measures**: it connects to each profile in turn, so the network
  drops between them. The transfer is pinned to the tunnel, and nothing is
  measured outside it.
- **Afterwards**: your original connection, or disconnected state, is restored,
  as is the profile auto-reconnect would reuse, also after Ctrl-C. That
  includes a WireGuard connection. Auto-reconnect pauses while it runs.
- **Kill switch**: the run turns it off, like `vpn disconnect`, and says so at
  the end. Turn it on again with `vpn kill-switch on`. Between two profiles
  your traffic goes outside the VPN.
- **History**: results go to `~/.local/state/vpn/throughput.tsv`.
- **Proposals**: `vpn speedtest --report` names the profiles that measured far
  slower than the rest (below 30% of the median, on at least 2 days), with the
  `vpn profiles quarantine` command to set each aside. Nothing is quarantined
  without you.
- **Where it measures**: Cloudflare's speed endpoints by default
  (`SPEEDTEST_DOWN_URL`, `SPEEDTEST_UP_URL`, https only). Cloudflare sees the
  VPN exit address, not your home address.

**How the fastest server is chosen:** each candidate profile's server
(`remote` in `.ovpn`) is pinged in parallel
and the lowest average round-trip time wins. If no server answers ping
(ICMP filtered), the TCP handshake time is used instead and a note is shown.
TCP timings are never mixed with ping results, because a captive portal or
transparent proxy can answer TCP on the server's behalf. Results are cached in
`~/.local/state/vpn/vpn_performance.cache`: `connect` reuses them for 15
minutes, `fast` for 2 hours, and `best` always re-measures.

If nothing can be measured (offline, or the kill switch blocking probes),
`connect` falls back to a random server for the country. Settings in
`~/.config/vpn/config`:

```bash
SERVER_SELECTION=random      # restore random selection for `vpn connect`
LATENCY_CACHE_MAX_AGE=900    # seconds `vpn connect` reuses measurements
FAILOVER_SERVERS=3           # servers to try, fastest first, if one doesn't answer
CONNECT_TIMEOUT=35           # seconds to wait for one server (5-300)
```

While connecting, the OpenVPN log is checked 10 times per second, so
`vpn connect` returns as soon as the tunnel is up. If the fastest server
doesn't complete the handshake within `CONNECT_TIMEOUT`, the next fastest is
tried (one attempt each). Bad credentials stop immediately instead.

### System Management

```bash
./src/vpn cleanup            # Clean up processes and routes
./src/vpn kill               # Force kill VPN processes
./src/vpn health             # Check system health
./src/vpn logs [lines]       # View recent log entries (default: 50)
./src/vpn state              # The files the tool keeps, and their problems
```

### Screen reader use

`--accessible` works with every `vpn` command, anywhere on the line. Every
exact `--accessible` or `--no-accessible` word is taken as a flag, except
after `--`:

```bash
vpn --accessible connect se
vpn connect se --accessible
vpn status --accessible
```

`--no-accessible` does the opposite: normal output for that run, even with
a screen reader running or `VPN_ACCESSIBLE_MODE=1` set. If both are given,
the last one wins.

What changes:

- **Plain text:** no colour, no box drawing, no title underlines.
- **Words, not symbols:** `[SUCCESS]`, `[ERROR]`, `[WARNING]`, `[INFO]`,
  `[PROGRESS]`, `[NONE]`.
- **Lists, not tables:** `vpn state`, `vpn state clean`, `vpn speedtest
  --report`, `vpn latency test` and the profile lists print one line
  per item, the name first, each value with its label.
- **Units in words:** `2.2 kilobytes, changed 6 days ago` instead of `2.2K`
  and `6d`.
- **Progress:** one line per stage, never a line that rewrites itself. In a
  long wait (an OpenVPN connect, the latency check, a speedtest and its
  reconnect) a line about every 10 seconds says it is still working.
- **Questions:** in words (`Type yes or no, then Enter. Default is no:`)
  instead of `[y/N]`.

**Turning it on for good:** set `VPN_ACCESSIBLE_MODE=1` in your shell.
`SCREEN_READER=1` and `SCREEN_READER_MODE=1` are accepted too. If any of
them is on, it is on.

**Turning it off:** `0`, `false` or `no` turns it off. That also wins over
detection. For one run, use `--no-accessible`.

**Detection:** with none of these set, a running Orca or Fenrir, GNOME's
screen-reader setting, or a braille console turns it on. The output then
says so in one line, with how to turn it off.

**Root:** the sleep and network hooks and `sudo` commands ignore these
variables and detection, so their output stays as before.
`sudo vpn --accessible ...` and `sudo vpn --no-accessible ...` still work.

`NO_COLOR` on its own only removes colour; the symbols stay.

### Files the tool keeps

`vpn state` lists everything the tool keeps on disk, grouped:

- **Directories:** `~/.config/vpn`, `~/.local/state/vpn`, `~/.cache/vpn` and
  `/run/user/$UID/vpn`, plus root's `/run/protonvpn-manager*` (listed only).
- **Groups:** settings, connection state, history, logs, caches, locks,
  leftovers of interrupted writes, older versions' files, and unknown files.
- **Per file:** its size and age, and any problem with its fix (`chmod 600
  <file>`, `vpn connect` to write `last_profile` again, and so on).

```bash
vpn state                         # list (exit status 1 when there's a problem)
vpn state locations               # the directories, label<TAB>path
vpn state clean --dry-run         # what clean would remove
vpn state clean                   # the caches and leftovers
vpn state clean --all             # also the logs and older versions' files (asks first; --yes to skip)
```

- **Never removed:** settings, credentials, profiles, connection state
  (`last_profile`, the kill switch state, the Tailscale DNS record),
  history (quarantine, speedtest results), locks, files the tool doesn't
  know (your backups), and root's files.
- **Never as root:** it refuses to run with `sudo`.
- **`vpn cleanup` is different:** it stops VPN processes and routes, and
  removes `~/.cache/vpn/*.cache`.

## Recent Enhancements

**October 2025 - Code Quality Improvements:**

- Extracted shared utilities to eliminate duplication (~40 lines saved)
- Centralized color management with NO_COLOR support (accessibility)
- Unified logging functions across all components
- Added comprehensive unit tests for utilities

**October 2025 - Basic Logging System:**

- Added simple event logging to help with debugging
- View logs with: `./src/vpn logs [lines]`
- Color-coded output (green=INFO, yellow=WARN, red=ERROR)
- Automatic log rotation (keeps last 1000 lines)
- Logs stored at: `~/.local/state/vpn/vpn_manager.log` (connections: `vpn_connect.log`)

## What Was Removed

In September 2025, this project was simplified from a complex enterprise system (13,124 lines) to this focused tool (~2,900 lines). The following enterprise features were removed:

- API servers and WebSocket endpoints
- Enterprise security frameworks and audit logging
- WCAG accessibility compliance systems
- Complex configuration management (TOML parsing, inheritance)
- Health monitoring dashboards and alerting
- Background services and automated timers
- Database encryption and backup systems
- Notification management frameworks

**These features were archived** in git history (see commits before October 2025) if needed for reference.

## Development

This project prioritizes simplicity and reliability over feature abundance.

### Core Principles

1. **Simplicity First**: Prefer simple solutions over complex ones
2. **Performance Over Features**: Fast, reliable connections matter most
3. **No Feature Creep**: Resist adding "nice to have" features
4. **Maintainability**: Keep code readable and debuggable

### Testing

This project follows strict Test-Driven Development (TDD) principles. **All features require comprehensive tests before merging** - this is non-negotiable. The test suite provides 5 categories of tests covering ~42,000 lines of validation code, ensuring every component works correctly in isolation and integration.

**Core Testing Principle**: Write the failing test first (RED), implement minimal code to pass (GREEN), then refactor while keeping tests green. No production code without a failing test first.

#### Test Categories

The test suite is organized into 5 distinct categories:

**1. Unit Tests** (`-u, --unit-only`)

- **Purpose**: Test individual functions in isolation
- **Scope**: Single functions, utilities, parsers, validators
- **Examples**: Country code validation, profile discovery, error handling logic
- **Run time**: ~10-20 seconds
- **When to use**: Developing new functions or fixing bugs in specific components

**2. Integration Tests** (`-i, --integration-only`)

- **Purpose**: Test component interactions and workflows
- **Scope**: Multiple components working together (e.g., connector + manager)
- **Examples**: Profile cache integration, connection workflows, cleanup coordination
- **Run time**: ~30-60 seconds
- **When to use**: Changes affecting multiple components or workflow logic

**3. End-to-End Tests** (`-e, --e2e-only`)

- **Purpose**: Test complete user workflows from CLI to connection
- **Scope**: Full command execution paths (connect, disconnect, status, best)
- **Examples**: `./src/vpn connect se` full workflow, status reporting accuracy
- **Run time**: ~60-90 seconds
- **When to use**: Changes to CLI interface, command handlers, or user-facing features

**4. Realistic Connection Tests** (`-r, --realistic-only`)

- **Purpose**: Test actual VPN connection scenarios (requires real configs)
- **Scope**: Real OpenVPN processes, network state changes, credential handling
- **Examples**: Connection with real ProtonVPN servers, DNS leak prevention
- **Run time**: ~2-5 minutes (network dependent)
- **When to use**: Validating connection logic changes or troubleshooting real-world issues
- **Note**: Requires valid ProtonVPN credentials and config files

**5. Process Safety Tests** (`-s, --safety-only`)

- **Purpose**: Test process management, race conditions, and safety mechanisms
- **Scope**: Lock handling, concurrent access, cleanup safety, TOCTOU prevention
- **Examples**: Multiple connection attempts, flock mechanisms, cleanup during active connections
- **Run time**: ~45-90 seconds
- **When to use**: Changes to process management, lock mechanisms, or cleanup logic

#### Quick Start

Run all tests (most common):

```bash
cd tests
./run_tests.sh
```

Run specific test category:

```bash
# Only unit tests (fastest feedback)
./run_tests.sh -u

# Only integration tests
./run_tests.sh -i

# Only end-to-end tests
./run_tests.sh -e
```

Verbose output for debugging:

```bash
# See all test output
./run_tests.sh -v

# Verbose + stop on first failure
./run_tests.sh -v -f
```

**Expected Output**: All tests passing shows green checkmark with summary:

```text
========================================
        COMPREHENSIVE TEST REPORT
========================================
Test Execution Date: 2025-11-20
...
Overall Statistics:
  Total Tests: 342
  Passed: 342
  Failed: 0
  Success Rate: 100%

🎉 ALL TESTS PASSED! 🎉
```

#### Prerequisites

**Required Tools** (usually pre-installed on Arch/Artix):

```bash
# Core utilities
bash grep awk find wc sort

# Verification
which bash grep awk find
```

**For Realistic Connection Tests** (optional):

- Valid ProtonVPN account and credentials
- OpenVPN installed: `sudo pacman -S openvpn`
- ProtonVPN config files in `locations/` directory
- Credentials file at `~/.config/vpn/vpn-credentials.txt`

**Live exit-code tests** (`tests/test_exit_codes.sh`, optional): these connect
with your real profiles and credentials and stop the VPN between cases, so
they are skipped unless you set `VPN_LIVE_TESTS=1`, and refuse to run while a
VPN is connected:

```bash
vpn disconnect && VPN_LIVE_TESTS=1 ./tests/test_exit_codes.sh
```

**Disk Space**: ~50MB for test artifacts and logs

**Permissions**: Tests create temporary files in `/tmp/` (no sudo required for most tests)

#### Test Runner Options

Full usage reference:

```bash
./run_tests.sh [OPTIONS]
```

**Test Selection Flags:**

```bash
-u, --unit-only           Run only unit tests (~10-20s)
-i, --integration-only    Run only integration tests (~30-60s)
-e, --e2e-only            Run only end-to-end tests (~60-90s)
-r, --realistic-only      Run only realistic connection tests (~2-5min, requires configs)
-s, --safety-only         Run only process safety tests (~45-90s)
```

**Execution Control Flags:**

```bash
-v, --verbose             Show detailed test output (useful for debugging)
-f, --fail-fast           Stop execution on first test failure
-h, --help                Display usage information
```

**Common Combinations:**

```bash
# Fast feedback loop during development
./run_tests.sh -u -v -f

# Full validation before PR
./run_tests.sh

# Debug integration issues
./run_tests.sh -i -v

# Validate connection logic with real servers
./run_tests.sh -r
```

**Default Behavior** (no flags):

- Runs all 5 test categories sequentially
- Continues through failures (reports all issues)
- Minimal output (only summaries and failures)
- Total run time: ~5-10 minutes

#### Understanding Test Output

**Test Execution Format:**

```text
[INFO] [2025-11-20 14:32:15] Starting test: Country Code Validation
[PASS] [2025-11-20 14:32:15] Country Code Validation: se is valid
[FAIL] [2025-11-20 14:32:16] DNS Resolution: Expected: 'protonvpn.com', Got: 'timeout'
```

**Log Levels:**

- `[INFO]` - Test starting or informational message
- `[PASS]` - Individual assertion passed
- `[FAIL]` - Assertion failed (shows expected vs actual)
- `[WARN]` - Non-fatal issue or skipped test
- `[SKIP]` - Test intentionally skipped

**Final Report Sections:**

1. **Test Suite Results**: Which categories ran
2. **Overall Statistics**: Total/passed/failed counts + success rate
3. **Failed Tests**: Detailed list (only if failures occurred)
4. **Final Status**: 🎉 (all passed) or ❌ (some failed)

**Exit Codes:**

- `0` - All tests passed
- `1` - One or more tests failed

**Example Success Report:**

```text
Overall Statistics:
  Total Tests: 342
  Passed: 342
  Failed: 0
  Success Rate: 100%

🎉 ALL TESTS PASSED! 🎉
```

**Example Failure Report:**

```text
Overall Statistics:
  Total Tests: 342
  Passed: 338
  Failed: 4
  Success Rate: 98%

❌ SOME TESTS FAILED ❌

Failed Tests:
  ✗ DNS Resolution: timeout issue
  ✗ Profile Cache: stale data
  ✗ Connection Safety: race condition
  ✗ Status Reporting: incorrect IP
```

#### Test-Driven Development Workflow

**TDD is MANDATORY** - no exceptions. Follow this workflow for all changes:

##### 1. RED - Write Failing Test First

```bash
# Example: Adding a new 'reconnect' feature

# Step 1: Create test file
tests/unit/test_reconnect.sh

# Step 2: Write test that EXPECTS the feature
test_reconnect_to_current_server() {
    start_test "Reconnect to Current Server"

    # This will FAIL because reconnect() doesn't exist yet
    result=$(reconnect_vpn)
    assert_equals "Connected" "$result" "Should reconnect to same server"
}

# Step 3: Run test - it MUST FAIL
cd tests
./run_tests.sh -u -v
# Expected: [FAIL] reconnect_vpn: command not found
```

##### 2. GREEN - Minimal Code to Pass

```bash
# Step 4: Implement ONLY enough code to pass the test
# src/vpn-manager

reconnect_vpn() {
    # Minimal implementation - just make test pass
    echo "Connected"
}

# Step 5: Run test again - should PASS
./run_tests.sh -u
# Expected: [PASS] Reconnect to Current Server
```

##### 3. REFACTOR - Improve While Tests Pass

```bash
# Step 6: Refactor to real implementation
reconnect_vpn() {
    local current_server
    current_server=$(get_current_server)
    disconnect_vpn
    connect_to_server "$current_server"
    echo "Connected"
}

# Step 7: Run ALL tests - ensure no regressions
./run_tests.sh
# Expected: All tests still pass
```

**Required Test Types** (for every feature):

- ✅ **Unit Tests**: Individual function behavior
- ✅ **Integration Tests**: Component interactions
- ✅ **End-to-End Tests**: Complete user workflows

**Before Creating PR:**

```bash
# Run full test suite
./run_tests.sh

# Must show 100% success rate
# No skipping tests to make PR "pass"
```

**CI/CD Enforcement**: GitHub Actions automatically runs all tests on every PR. **PRs with failing tests cannot merge.**

#### Coverage and Metrics

**Test Coverage Statistics** (as of November 2025):

| Component | Test Files | Test Lines | Coverage |
|-----------|-----------|-----------|----------|
| Unit Tests | 15+ | ~8,500 | Core functions |
| Integration Tests | 20+ | ~15,000 | Component workflows |
| End-to-End Tests | 25+ | ~12,000 | User workflows |
| Safety Tests | 10+ | ~4,500 | Process management |
| Realistic Tests | 5+ | ~2,200 | Real connections |
| **Total** | **90+** | **~42,000** | **All layers** |

**Coverage Tracking:**

```bash
# View test file count
find tests -name "*.sh" -type f | wc -l

# View total test lines
wc -l tests/**/*.sh | tail -1

# View test categories
ls tests/unit/           # Unit tests
ls tests/integration/    # Integration tests
ls tests/               # E2E and other tests
```

**Quality Metrics:**

**Assertion Coverage**: Every function has assertions for:

- ✅ Happy path (expected success cases)
- ✅ Error conditions (invalid input, failures)
- ✅ Edge cases (empty input, boundaries, special characters)
- ✅ Race conditions (concurrent access, timing)

**Regression Prevention**: Tests added for every bug fix:

- Bug discovered → Test written to reproduce
- Fix implemented → Test passes
- Test remains → Prevents regression

**Test Suite Health:**

- Success rate target: **100%** (enforced by CI)
- Run time target: **<10 minutes** for full suite
- No flaky tests tolerated (deterministic results required)

#### CI/CD Integration

**Automatic Test Execution**: Every PR automatically runs the full test suite via GitHub Actions.

**Workflow Location**: `.github/workflows/run-tests.yml`

**What Gets Tested:**

```yaml
# Triggered on every PR to master
- Pull request opened
- New commits pushed to PR
- PR marked ready for review
```

**CI Environment:**

- **OS**: Ubuntu Latest (GitHub Actions runner)
- **Dependencies**: OpenVPN, coreutils, curl, bc, libnotify-bin, wireguard-tools
- **Test Command**: `cd tests && ./run_tests.sh` (all categories)

**Viewing CI Results:**

1. Navigate to your PR on GitHub
2. Scroll to "Checks" section at bottom
3. Click "Run Tests" workflow
4. View detailed test output and results

**PR Merge Requirements:**

- ✅ All tests must pass (100% success rate)
- ✅ No test failures allowed
- ✅ CI must complete successfully

**Local Testing Before Push:**

```bash
# Run same tests CI will run
cd tests
./run_tests.sh

# If all pass locally, CI should pass
# If any fail locally, fix before pushing
```

**Badge Status**: The Tests badge at the top of this README shows current test status:

- ✅ Green "passing" = All tests pass
- ❌ Red "failing" = Some tests failed

#### Troubleshooting Tests

**Common Test Failures and Solutions:**

##### 1. "Command not found" Errors

```bash
# Symptom
[FAIL] test_connection: vpn-connector: command not found

# Cause: Missing source scripts or incorrect paths
# Solution: Ensure you're in project root or tests run from tests/
cd /path/to/protonvpn-manager/tests
./run_tests.sh
```

##### 2. Permission Denied on Test Files

```bash
# Symptom
bash: ./run_tests.sh: Permission denied

# Solution: Make test files executable
chmod +x tests/run_tests.sh tests/**/*.sh
```

##### 3. Realistic Tests Failing (No Credentials)

```bash
# Symptom
[FAIL] Realistic Connection Tests: credentials file not found

# Solution: Skip realistic tests if no credentials available
./run_tests.sh -u -i -e -s  # All except realistic

# Or set up credentials (see Installation section)
mkdir -p ~/.config/vpn
echo -e "username\npassword" > ~/.config/vpn/vpn-credentials.txt
chmod 600 ~/.config/vpn/vpn-credentials.txt
```

##### 4. Tests Pass Locally but Fail in CI

```bash
# Cause: Environment differences (Ubuntu CI vs Arch local)
# Solution: Check GitHub Actions logs for specific errors

# Common differences:
# - Path to commands (/usr/bin vs /usr/local/bin)
# - Missing dependencies in CI
# - File permission differences
```

##### 5. Stale Test State

```bash
# Symptom: Random failures, inconsistent results

# Solution: Clean test artifacts
rm -rf ~/.local/state/vpn/*.cache ~/.cache/vpn/*.cache

# Re-run tests
./run_tests.sh
```

##### 6. Verbose Debugging

```bash
# Get detailed output for specific failure
./run_tests.sh -u -v | grep -A 10 "FAIL"

# Or run individual test file
bash tests/unit/test_specific.sh
```

**Getting Help:**

- Review test output for specific error messages
- Check `tests/test_framework.sh` for assertion functions
- Consult existing tests for examples
- Open issue with test output if problem persists

## Branch Structure

- **`master`**: Main development branch (simplified version, ~2,900 lines)

The enterprise version (13K+ lines) was removed in October 2025. All development now happens on `master`.

## Contributing

Contributions are welcome! This project values simplicity and quality over quantity.

### Before Contributing

New features must be:

1. **Essential** for core VPN functionality (not "nice to have")
2. **Simple** to implement and maintain
3. **Tested** with comprehensive test coverage
4. **Documented** with clear usage examples

### How to Contribute

1. **Fork** the repository
2. **Create** a feature branch (`git checkout -b feat/your-feature`)
3. **Write tests** for your changes (test-driven development required)
4. **Implement** your feature/fix
5. **Test** thoroughly (all tests must pass)
6. **Commit** your changes with clear, descriptive messages
7. **Push** to your fork
8. **Submit** a pull request

### Reporting Issues

Found a bug or have a suggestion?

- Check existing [issues](https://github.com/maxrantil/protonvpn-manager/issues) first
- Create a new issue with clear description and reproduction steps
- For security vulnerabilities, see [SECURITY.md](SECURITY.md)

## Validating on your machine

After installing or updating, work through
[docs/MACHINE-VALIDATION.md](docs/MACHINE-VALIDATION.md). It's a step-by-step
checklist for connect speed, the fastest-server choice, DNS, the kill
switch, failover and cleanup, with what to collect if something fails.

## Security

Security is a top priority. Please review [SECURITY.md](SECURITY.md) for:

- Reporting vulnerabilities responsibly
- Understanding the security model
- Known security practices
- User security best practices

**Never open a public issue for security vulnerabilities** - report them privately to <rantil@pm.me>.

### Profile safety checks

OpenVPN runs as root, so profiles are checked before use. Directives that
would run commands, load plugins, include other files, write files or open a
management socket as root (`up`, `down`, `route-up`, `plugin`, `config`,
`log`, `writepid`, `management`, ...) are rejected, and OpenVPN is started
with `--script-security 1`. Stock ProtonVPN profiles
use none of these (their DNS script lines ship commented out).

If you deliberately use such a profile (for example an uncommented
`up /etc/openvpn/update-resolv-conf` for DNS), opt in explicitly:

```bash
echo 'ALLOW_PROFILE_SCRIPTS=true' >> ~/.config/vpn/config
```

### DNS (no leaks)

ProtonVPN pushes its own DNS servers when the tunnel comes up. A root-owned
helper (`/usr/local/lib/protonvpn-manager/vpn-dns-update`, installed by
`install.sh`) registers them with `resolvconf` while connected, exclusively
with openresolv, and restores your normal DNS on disconnect. Install
openresolv if you don't have it: `sudo pacman -S openresolv`.

The connector only passes the helper to OpenVPN if it is owned by root and
not writable by anyone else. If it's missing, or `resolvconf` isn't
installed, `vpn connect` warns that DNS may leak.

While connected, a DNS guard rejects DNS (port 53) that would leave outside
the tunnel, with or without the kill switch (see [DNS guard](#dns-guard)).
With the kill switch on, DNS to your router is also blocked while the tunnel
is down. Settings in `~/.config/vpn/config`:

```bash
DNS_MODE=none                    # don't manage DNS (and silence the warning)
BLOCK_DNS_LEAKS=false            # no DNS guard while connected (DNS can leak)
KILL_SWITCH_ALLOW_LAN_DNS=true   # allow DNS to the router with the kill switch on, while the tunnel is down (leaks)
TAILSCALE_DNS=keep               # keep Tailscale's DNS while connected (leaks DNS)
```

With the guard on, `KILL_SWITCH_ALLOW_LAN_DNS=true` only matters while the
tunnel is down (during a reconnect); `vpn connect` prints a note when both are
set. For DNS to the router while connected, set `BLOCK_DNS_LEAKS=false`.

**NetworkManager.** NetworkManager rewrites `/etc/resolv.conf` on its own
(wifi roaming, DHCP renewals, `nmcli general reload`), which used to replace
the VPN's DNS while connected (#295). `install.sh` therefore adds a drop-in,
`/etc/NetworkManager/conf.d/protonvpn-manager-dns.conf`
(`rc-manager=resolvconf`). NetworkManager then hands its DNS to openresolv,
where the VPN's entry wins while connected. It also installs the
`40-vpn-dns-repair` dispatcher hook, which rebuilds resolv.conf from
openresolv (`resolvconf -u`) when NetworkManager changes DNS while the VPN is
up. The hook logs to syslog under the tag `vpn-dns-repair` and, because some
systems (a plain runit install) have no syslog daemon, also to
`/run/protonvpn-manager/dns-repair.log` (root-only, the last 200 lines:
`sudo cat` it). Both are skipped,
with a message, unless NetworkManager runs with openresolv and no
systemd-resolved, neither `/etc/resolv.conf` nor NetworkManager's `conf.d`
or `dispatcher.d` is a symlink, and no NetworkManager config already sets
`rc-manager=` or `dns=none`. Undo them with `./install.sh --uninstall-nm-dns`.

**Checking it.** `vpn status` and `vpn doctor` (the `dns` check) show the
guard's state (`DNS guard: on`, `off`, `on (...)` when it's incomplete or
not first in OUTPUT, or `unknown` when the firewall can't be read without a
password) and warn when:

- resolv.conf isn't on the VPN's DNS:
  `DNS is not using the VPN (resolv.conf: 192.168.1.1). Fix: sudo resolvconf -u`
- the guard is off or incomplete while connected
- a guard is left over with no VPN running:
  `DNS is blocked by a leftover DNS guard. Fix: vpn cleanup`

**After a crash.** If OpenVPN dies without cleaning up (kill -9, a crash),
its DNS entry, the guards and the kill switch can stay
behind. `vpn cleanup` removes them and gives DNS back to the system. When the
kill switch is off, the `40-vpn-dns-repair` hook also removes a leftover DNS
guard by itself on the next DNS change from NetworkManager (with no VPN
running and no VPN DNS entry left). With the kill switch on, it stays until
`vpn cleanup` or `vpn connect`: DNS fails closed.

If Tailscale manages your DNS (`tailscale set --accept-dns=true`, the
default), its resolver would answer instead of the VPN's. So Tailscale DNS is
paused while connected and restored on disconnect; MagicDNS names don't
resolve in between. `TAILSCALE_DNS=keep` turns this off: DNS then bypasses the
VPN, and with the kill switch on no names resolve at all (it blocks DNS
outside the tunnel).

### IPv6 (no leaks)

ProtonVPN's OpenVPN tunnels carry only IPv4. Without a guard, IPv6 traffic
would leave over your normal connection with your ISP's address. While
connected, outgoing IPv6 outside the tunnel is therefore blocked (independent
of the kill switch) and released on disconnect. Loopback, link-local,
Tailscale and libvirt traffic stays allowed. To turn the guard off, in
`~/.config/vpn/config`:

```bash
BLOCK_IPV6=false                 # don't block IPv6 while connected (leaks IPv6)
```

### DNS guard

While connected, the `VPN_DNS_GUARD` chain (IPv4 and IPv6) rejects DNS on
UDP and TCP port 53 unless it goes through the tunnel (`tun+`), loopback or
`tailscale0`. It sits first in OUTPUT, before the kill switch and the IPv6
guard, so even a resolv.conf that some other program rewrote can't send
lookups to your router or ISP: they fail at once instead of leaking. It only
rejects; everything else goes on to the kill switch unchanged. It is on with
or without the kill switch, removed on disconnect and `vpn cleanup`, and
turned off with `BLOCK_DNS_LEAKS=false`.

What it changes while connected:

- **LAN-only names** (your router's local domain, `printer.lan`, a NAS name
  your router serves) stop resolving: the router's DNS is outside the tunnel.
- **Tailscale short names** (`myhost` instead of `myhost.tailnet.ts.net`) and
  MagicDNS don't resolve while Tailscale DNS is paused (see above). Tailscale
  IP addresses keep working.
- **Profiles with a hostname `remote`** can't look the server up again while
  the guard is on. Stock ProtonVPN profiles use IP addresses.
- DNS over TLS/HTTPS (port 853/443) and DNS from VMs or containers (forwarded
  traffic) are not covered.
- After a kernel upgrade without a reboot, REJECT may be unavailable; the
  guard then drops instead and prints a note, so such lookups time out rather
  than failing at once.

By hand: `vpn kill-switch dns-guard status` (prints `on`, `off`, `on (...)`
or `unknown`), `vpn kill-switch dns-guard off`. `vpn kill-switch emergency`
removes it too; `vpn kill-switch off` leaves it on.

### Root-owned session files

OpenVPN runs as root, so it never reads your profile, credentials or log
directly from your home directory. The connector reads the profile and
credentials once, validates that exact text, and writes root-owned copies to
`/run/protonvpn-manager-session/`. OpenVPN uses those copies and logs there;
your group can read the log. This prevents swapping a file between the check
and its use. The copies are removed on disconnect and cleanup.

### Sleep / network hooks

The optional elogind sleep hook and NetworkManager dispatcher hook
(`50-vpn-reconnect`) run as root and are installed by hand (see
[docs/MACHINE-VALIDATION.md](docs/MACHINE-VALIDATION.md) §9). They act for the
user named in `/etc/protonvpn-manager.conf` (`VPN_USER=...`, written by
`install.sh`), or for the only non-root user logged in; with several users
logged in and no config they do nothing. All file access in that user's home
is done as that user.

With auto-reconnect on, `50-vpn-reconnect` reconnects only when recovery won't
happen by itself (#308). A dead tunnel is also recovered without it, by the
dead-peer watcher (see
[When the VPN server stops answering](#when-the-vpn-server-stops-answering-dead-peer-recovery)):

- **A tunnel that is up but passes nothing** (two pings to the VPN gateway
  through it go unanswered) is reconnected.
- **A tunnel that `41-vpn-server-route` has just rescued** is left alone for
  `AUTO_RECONNECT_GRACE` seconds (default 90, 0-600, 0 turns it off). That's
  one grace per incident, tied to the running OpenVPN.
- **A tunnel `41` is still restoring**: `50` waits at most a second for it and
  then does nothing.

A probe that can't tell (no gateway found) never causes a reconnect.

The `40-vpn-dns-repair` dispatcher hook is different: `install.sh` installs
it (with the NetworkManager drop-in, see [DNS](#dns-no-leaks)), and it has no
user context at all. It reads no user files or config, only sources
`/usr/local/bin/vpn-utils`, and acts only on `dns-change` events: it rebuilds
resolv.conf while this tool's VPN is up, and removes a leftover DNS guard
when no VPN runs and the kill switch is off. It is rate-limited to 3 runs in
10 seconds and logs to syslog (tag `vpn-dns-repair`) and to
`/run/protonvpn-manager/dns-repair.log`.

**After a resume the VPN recovers by itself.** Suspend takes the wifi down,
which drops the route to the VPN server. OpenVPN keeps its tunnel and its
routes but never re-adds that one route, so without help nothing gets
through, VPN or plain internet (#294). The `41-vpn-server-route` dispatcher
hook puts the route back through the new gateway when the link comes back
(`up`, `dhcp4-change`, `connectivity-change`), and OpenVPN reconnects within
its normal retry, typically within a minute (the live check is in
[docs/MACHINE-VALIDATION.md](docs/MACHINE-VALIDATION.md) §11). This works with
the kill switch and auto-reconnect off. Until then all other traffic stays in
the dead tunnel, so nothing leaves unprotected. The hook acts only while the
tunnel still holds its routes; if they are gone it logs that and leaves the
fix to `vpn reconnect`. It also fixes the route after a move to another
network.

`install.sh` installs it whenever NetworkManager runs, with or without
`--no-nm-dns` (`--uninstall-nm-dns` leaves it; `uninstall.sh` removes it).
Like `40`, it has no user context: it acts only while this tool's OpenVPN
runs and its session files are root's alone, never while `50-vpn-reconnect`
is reconnecting, and at most 3 times in 30 seconds. It logs to syslog (tag
`vpn-server-route`) and to `/run/protonvpn-manager/server-route.log` (root-only:
`sudo cat` it; the last
200 lines). If the VPN still doesn't come back, `vpn reconnect` does it by
hand. To remove the hook without uninstalling:
`sudo rm /etc/NetworkManager/dispatcher.d/41-vpn-server-route` (NetworkManager
needs no restart).

### When the VPN server stops answering (dead-peer recovery)

If the VPN server stops answering, your internet can freeze while the VPN
still looks connected (#373). Dead-peer recovery notices and reconnects: a
small root watcher, `vpn-tunnel-watch`, follows every OpenVPN and WireGuard
session (#390). It is on by default and needs no kill switch and no
`AUTO_RECONNECT`.

- **Detection:** every 15 s it looks at the tunnel's packet counters. When
  packets go out and nothing comes back it pings the VPN gateway through the
  tunnel. After 90 s of failed probes (OpenVPN's own restart gets its 60 s
  first), the tunnel counts as dead. A WireGuard tunnel also needs its last
  handshake to be older than 150 s (a live one renews it every 2 minutes);
  WireGuard's keepalives alone (nothing coming back) count as idle, not as
  a failure.
- **After a suspend (WireGuard):** the watcher probes the tunnel at once.
  Two failed probes 15 s apart, each with a handshake older than 180 s
  (WireGuard itself refuses keys that old) and the router answering a ping,
  count as dead straight away (#392). So a tunnel that died while the
  laptop slept is reconnected, or falls back, within about a minute of the
  wifi working again. With the kill switch on, which drops that ping, the
  router answering ARP counts instead (#395). If the router doesn't answer
  pings and the kill switch is off, the 90 s rule applies.
- **When the network itself is gone** (#395): while recovering, the watcher
  checks the uplink every pass. While the router can't be reached (no
  default route, no answer to ARP) it doesn't try at all, except once every
  5 minutes in case it's wrong, and failures the missing network caused
  don't make it wait longer. As soon as the network works again it tries at
  once, instead of waiting out the 1, 2 or 5 minutes.
- **Recovery:** it reconnects to the same profile, as auto-reconnect does,
  retrying after 1, 2 and 5 minutes, then every 5 minutes. Right after
  `41-vpn-server-route` restored the server route it waits 30 s first,
  giving OpenVPN a chance to recover by itself (41 doesn't run for
  WireGuard, so a WireGuard reconnect starts at once). A WireGuard profile
  has one server: while that server stays dead, so does every reconnect.
- **Kill switch off:** your traffic is **NOT protected** until a reconnect
  succeeds. The reconnect takes the dead tunnel's routes down at once, so
  traffic bypasses the VPN through the wifi or wired link. `vpn status` says
  so in red, the status bar (dwmblocks) redraws, and you get a desktop
  notification when a session bus is available.
- **Kill switch on:** traffic stays blocked until the VPN is back.

`vpn status` shows the watcher's state. When the tunnel passes no traffic, this
is the status line, in place of `CONNECTED`:

- `Dead-peer recovery: watching`
- `NOT PASSING TRAFFIC (since 14:02)`
- `RECONNECTING (attempt 2; the kill switch blocks traffic until the VPN is back)`
- `RECONNECTING, traffic NOT protected: the kill switch doesn't block all traffic (attempt 2)`,
  when it was turned off meanwhile
- `NOT CONNECTED, traffic NOT protected: it bypasses the VPN through wlan0 (reconnecting, attempt 2, next try at 14:05)`
- `Dead-peer recovery: off (...)`

With an OpenVPN or WireGuard session and no watcher it says `Dead-peer
recovery is not running`, and `vpn doctor` warns. A fresh connect starts it again (`vpn reconnect` for OpenVPN; for WireGuard `vpn disconnect`, then `vpn custom <profile>`). The
watcher logs to `~/.local/state/vpn/reconnect.log` (lines starting
`Dead-peer watch:`).

```bash
vpn config dead-peer-recovery status   # on (default) or off, and whether it runs
vpn config dead-peer-recovery off      # stops before its next reconnect attempt
vpn config dead-peer-recovery on       # from the next connect
```

The live check (both kill switch cases and an idle run, for OpenVPN and
WireGuard, with the results) is in
[docs/MACHINE-VALIDATION.md](docs/MACHINE-VALIDATION.md) §14.

`vpn-connector` starts the watcher after an OpenVPN or WireGuard connect,
with the same `sudo` the connect used (`sudo -n`, no new prompt), and every `vpn` command that connects or
disconnects stops it first. If your sudo is limited to named commands, allow
the watcher too, for example in `/etc/sudoers.d/protonvpn-manager`:

```text
youruser ALL=(root) NOPASSWD: /usr/local/lib/protonvpn-manager/vpn-tunnel-watch start, /usr/local/lib/protonvpn-manager/vpn-tunnel-watch stop
```

With the package the path is `/usr/lib/protonvpn-manager/vpn-tunnel-watch`.
`vpn doctor` warns when your rule names another path than the installed one.

**Upgrading with `50-vpn-reconnect` installed:** since #376 the hook loads
`/usr/local/bin/vpn-recovery`. Run `./install.sh`, then reinstall the hook by
hand. An older hook keeps working on its own.

```bash
sudo install -o root -g root -m 755 etc/NetworkManager/dispatcher.d/50-vpn-reconnect /etc/NetworkManager/dispatcher.d/
```

**Settings** (`vpn config`, stored in `~/.config/vpn/config`):

```bash
vpn config                              # show every setting
vpn config dead-peer-recovery on|off|status
vpn config auto-reconnect on|off|status # 50-vpn-reconnect (needs the kill switch)
```

## Troubleshooting

Every error from `vpn` ends with `NEXT STEPS:`, the command or action that
fixes it. A part
of the tool missing says how to reinstall; a missing program names the
package (`sudo pacman -S iproute2`). The rule and its catalogue:
[PRD](docs/implementation/PRD-ACTIONABLE-ERRORS-2026-12-24.md),
[PDR](docs/implementation/PDR-ACTIONABLE-ERRORS-2026-12-24.md) (#191).

### When something fails

- **A connect fails** after every attempt: the message keeps OpenVPN's
  reason (`Reason: …`) and says what to try by its kind:
  - the server didn't answer: another server, `vpn best`, or another
    country, `vpn connect <cc>` (after Secure Core: `vpn secure`);
  - the network: check the connection, then `vpn doctor`;
  - the certificate or the profile was refused: download the profile again
    from account.protonvpn.com/downloads (not over a network you don't
    trust);
  - anything else: `vpn best` (after Secure Core: `vpn secure`), and the
    details with `vpn logs`.
- **Authentication failed**: Proton wants the **OpenVPN / IKEv2** username
  and password from account.protonvpn.com (Account → OpenVPN / IKEv2
  username), not your Proton login. Put the username on line 1 and the
  password on line 2 of `~/.config/vpn/vpn-credentials.txt` (mode 600).
- **No profiles**: download OpenVPN profiles from
  account.protonvpn.com/downloads into `~/.config/vpn/locations`. A country
  with none lists the countries you have profiles for
  (from a checkout, `./src/vpn-connector countries` does too).

### Connection Issues

**No VPN and no internet right after a resume from suspend:** run
`vpn reconnect`. The `41-vpn-server-route` hook normally prevents this; see
[Scenario 6](docs/TROUBLESHOOTING-KILL-SWITCH.md#scenario-6-no-vpn-and-no-internet-after-a-resume).

#### VPN Won't Connect

```bash
# Check if OpenVPN is installed
which openvpn

# Check if profile files exist
ls -la locations/

# Try connecting with verbose output
./src/vpn connect se 2>&1 | tee connection-debug.log

# Check if another VPN process is running
./src/vpn status
```

**Common causes**:

- Missing OpenVPN configuration files in `locations/` directory
- Incorrect credentials in credentials file
- Another VPN process already running
- Network connectivity issues

**Solution**: Run `./src/vpn cleanup` to reset VPN state, then try again.

#### Connection Drops Frequently

```bash
# Check connection stability
./src/vpn health

# Test current server performance
./src/vpn test

# Try different server
./src/vpn best
```

**Common causes**:

- Server overloaded or maintenance
- Network instability
- DNS resolution issues

**Solution**: Switch to a different server using `./src/vpn best`.

#### "No Servers Found" Error

```bash
# Verify configuration files
ls -la locations/*.ovpn

# Check file permissions
chmod 644 locations/*.ovpn

# Re-download configs from ProtonVPN
```

**Common causes**:

- Empty `locations/` directory
- Incorrect file extensions (`.ovpn`; WireGuard `.conf` profiles are not listed, connect one with `vpn custom <path>`)
- File permission issues

**Solution**: Download OpenVPN configs from ProtonVPN and place in `locations/` directory.

### Credential Issues

#### "Authentication Failed" Error

```bash
# Check credentials file exists
ls -la ~/.config/vpn/vpn-credentials.txt

# Verify credentials format (should be 2 lines: username, then password)
cat ~/.config/vpn/vpn-credentials.txt

# Check file permissions (should be 600)
stat -c "%a" ~/.config/vpn/vpn-credentials.txt
```

**Common causes**:

- Wrong username or password
- Credentials file has wrong format
- ProtonVPN account issue

**Solution**:

1. Log in to ProtonVPN web interface to verify credentials
2. Update `~/.config/vpn/vpn-credentials.txt` with correct credentials
3. Ensure file has exactly 2 lines (username on line 1, password on line 2)
4. Set correct permissions: `chmod 600 ~/.config/vpn/vpn-credentials.txt`

#### "Credentials File Not Found"

```bash
# Create credentials directory
mkdir -p ~/.config/vpn

# Create credentials file
cat > ~/.config/vpn/vpn-credentials.txt << EOF
your-protonvpn-username
your-protonvpn-password
EOF

# Secure permissions
chmod 600 ~/.config/vpn/vpn-credentials.txt
```

### Permission Issues

#### "Permission Denied" When Connecting

```bash
# VPN operations require sudo privileges
# You'll be prompted for password when connecting

# Verify sudo is configured
sudo -v

# Check if openvpn is accessible
which openvpn
```

**Common causes**:

- User not in sudoers
- OpenVPN not installed

**Solution**: Ensure your user has sudo privileges and OpenVPN is installed (`sudo pacman -S openvpn`).

#### "Lock File Permission Denied"

```bash
# Clean up lock files
./src/vpn cleanup

# If that fails, manually remove stale locks
rm -f "${XDG_RUNTIME_DIR:-/run/user/$UID}/vpn/"*.lock 2>/dev/null
```

### DNS and Network Issues

#### DNS Not Resolving After Disconnect

```bash
# Emergency network reset
./src/vpn cleanup

# Restart NetworkManager (if using)
sudo systemctl restart NetworkManager

# Verify DNS resolution
dig google.com
```

**Common causes**:

- DNS settings not restored after disconnect
- A DNS guard left behind after OpenVPN died (kill -9, crash):
  `vpn status` says `DNS is blocked by a leftover DNS guard`
- NetworkManager not restarted

**Solution**: Run `./src/vpn cleanup` which safely resets network
configuration: it also removes a leftover DNS entry, DNS guard, IPv6 guard and
kill switch when no VPN is running.

#### DNS Leaves the VPN While Connected

`vpn status` warns `DNS is not using the VPN (resolv.conf: ...)`. Something
(usually NetworkManager) rewrote `/etc/resolv.conf`. The DNS guard still
rejects those lookups, so names may fail rather than leak.

```bash
sudo resolvconf -u                           # rebuild resolv.conf with the VPN's DNS
ls /etc/NetworkManager/conf.d/protonvpn-manager-dns.conf   # installed by install.sh?
sudo cat /run/protonvpn-manager/dns-repair.log   # what the repair hook did
```

If the drop-in is missing, re-run `./install.sh` and read why it skipped the
NetworkManager DNS setup.

#### IP Not Changing (DNS Leak)

```bash
# Check external IP before connecting
curl -s https://ifconfig.me

# Connect to VPN
./src/vpn connect

# Check external IP after connecting
./src/vpn status

# Verify DNS leak
dig +short myip.opendns.com @resolver1.opendns.com
```

**Common causes**:

- DNS leak in OpenVPN configuration
- Split tunneling enabled

**Solution**: Ensure your OpenVPN configs include proper DNS settings.

### Performance Issues

#### Slow Connection Speeds

```bash
# Test current server performance
./src/vpn test

# Find best performing server
./src/vpn best

# Check if server is overloaded
./src/vpn health
```

**Common causes**:

- Server overloaded
- Geographic distance
- Network congestion

**Solution**: Use `./src/vpn best` to find optimal server.

#### Connection Takes Too Long

```bash
# Use fast connect (cached results)
./src/vpn fast se

# Clear cache and re-test
rm -f ~/.local/state/vpn/*.cache ~/.cache/vpn/*.cache
./src/vpn best
```

### Log Analysis

#### View Recent Activity

```bash
# View last 50 log entries
./src/vpn logs

# View last 100 log entries
./src/vpn logs 100

# Search logs for errors
./src/vpn logs 500 | grep -i error

# View full log file
less ~/.local/state/vpn/vpn_manager.log
```

#### Enable Verbose Logging

```bash
# Set environment variable for verbose output
export VPN_DEBUG=1
./src/vpn connect se 2>&1 | tee debug.log
```

### Still Having Issues?

1. **Check the logs**: `./src/vpn logs 100`
2. **Run health check**: `./src/vpn health`
3. **Clean state**: `./src/vpn cleanup`
4. **Test manually**: Run OpenVPN directly to isolate issues
5. **Open an issue**: [GitHub Issues](https://github.com/maxrantil/protonvpn-manager/issues) with:
   - Steps to reproduce
   - Log output
   - System information (`uname -a`, `openvpn --version`)

---

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

Copyright (c) 2025 Max Rantil
