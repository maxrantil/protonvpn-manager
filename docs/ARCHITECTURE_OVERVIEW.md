# Simple VPN Manager - Architecture Overview

**Version:** the `master` branch (see CHANGELOG.md for changes)
**Architecture Status:** Simplified Unix-style Tool

## Table of Contents

1. [System Architecture](#system-architecture)
2. [Component Overview](#component-overview)
3. [Data Flow](#data-flow)
4. [File Organization](#file-organization)
5. [Dependencies](#dependencies)

## System Architecture

### Design Philosophy

This VPN manager follows the **Unix philosophy**: "Do one thing and do it right."

```text
┌─────────────────────────────────────────────────────────────────┐
│                    SIMPLE VPN ARCHITECTURE                     │
├─────────────────────────────────────────────────────────────────┤
│                                                                 │
│  User Interface                                                 │
│  ┌─────────────────┐                                            │
│  │      vpn        │  Main CLI interface                        │
│  │                 │  • Command parsing                         │
│  │  • connect      │  • User interaction                        │
│  │  • disconnect   │  • Help system                             │
│  │  • status       │  • Error messages                          │
│  │  • best         │                                            │
│  └─────────────────┘                                            │
│           │                                                     │
│           ▼                                                     │
│  ┌─────────────────────────────────────────────────────────────┤
│  │                   CORE COMPONENTS                           │
│  ├─────────────────────────────────────────────────────────────┤
│  │                                                             │
│  │  ┌─────────────────┐  ┌─────────────────┐  ┌──────────────┐ │
│  │  │  vpn-manager    │  │ vpn-connector   │  │best-vpn-     │ │
│  │  │                 │  │                 │  │profile       │ │
│  │  │ • Process mgmt  │  │ • Server select │  │              │ │
│  │  │ • Connection    │  │ • Country logic │  │ • Speed test │ │
│  │  │ • Cleanup       │  │ • Profile mgmt  │  │ • Ranking    │ │
│  │  │ • Safety        │  │ • OpenVPN       │  │ • Caching    │ │
│  │  └─────────────────┘  └─────────────────┘  └──────────────┘ │
│  │                                                             │
│  │  ┌─────────────────┐  ┌─────────────────┐  ┌──────────────┐ │
│  │  │vpn-error-       │  │vpn-kill-switch  │  │NM hooks      │ │
│  │  │handler          │  │                 │  │(40, 41, 50)  │ │
│  │  │                 │  │ • Firewall      │  │              │ │
│  │  │ • Error         │  │ • DNS guard     │  │ • DNS repair │ │
│  │  │   recovery      │  │ • IPv6 guard    │  │ • Route fix  │ │
│  │  │ • User feedback │  │ • Server allow  │  │ • Reconnect  │ │
│  │  └─────────────────┘  └─────────────────┘  └──────────────┘ │
│  └─────────────────────────────────────────────────────────────┘
│           │                                                     │
│           ▼                                                     │
│  ┌─────────────────────────────────────────────────────────────┤
│  │                    SYSTEM LAYER                             │
│  ├─────────────────────────────────────────────────────────────┤
│  │                                                             │
│  │  ┌─────────────────┐  ┌─────────────────┐  ┌──────────────┐ │
│  │  │   OpenVPN       │  │  File System    │  │  Network     │ │
│  │  │                 │  │                 │  │              │ │
│  │  │ • VPN process   │  │ • Config files  │  │ • Routes     │ │
│  │  │ • Protocols     │  │ • Log files     │  │ • DNS        │ │
│  │  │ • Certificates  │  │ • PID files     │  │ • External   │ │
│  │  │                 │  │ • Cache         │  │   IP check   │ │
│  │  └─────────────────┘  └─────────────────┘  └──────────────┘ │
│  └─────────────────────────────────────────────────────────────┘
│                                                                 │
└─────────────────────────────────────────────────────────────────┘
```

### Architecture Principles

1. **Simplicity First**: Each component has a single, clear purpose
2. **Minimal Dependencies**: Only essential external dependencies (OpenVPN, bash, curl)
3. **Process Safety**: Never run multiple VPN processes simultaneously
4. **Performance Focus**: Fast connections matter more than features
5. **Error Recovery**: Graceful handling of failures with user feedback

## Component Overview

### Core Components

#### 1. Main Interface (`vpn`)

**Purpose**: Primary user interface and command router

**Responsibilities**:

- Parse user commands (connect, disconnect, status, best, etc.)
- Route commands to appropriate components
- Display help and usage information
- Provide consistent user experience

**Key Functions**:

```bash
vpn connect [country]     # Connect to VPN server
vpn disconnect           # Disconnect from VPN
vpn status              # Show connection status
vpn best                # Connect to best performing server
vpn list                # List available servers
```

#### 2. VPN Manager (`vpn-manager`)

**Purpose**: Core VPN process and connection management

**Responsibilities**:

- OpenVPN process lifecycle (start/stop/monitor)
- Connection state tracking
- Process safety (prevent multiple instances)
- Resource cleanup
- Status reporting

**Key Features**:

- Zero-tolerance for multiple VPN processes
- Comprehensive cleanup on disconnect
- External IP detection
- Process health monitoring

#### 3. VPN Connector (`vpn-connector`)

**Purpose**: Server selection and connection logic

**Responsibilities**:

- Server discovery and filtering
- Country-based server selection
- Connection parameter optimization
- Retry logic with fallbacks
- Performance-based selection

**Key Features**:

- Intelligent server ranking
- Country code mapping (se, dk, nl, etc.)
- Multiple connection attempts
- Profile validation

#### 4. Best Profile Engine (`best-vpn-profile`)

**Purpose**: Performance testing and server optimization

**Responsibilities**:

- Test server latency and speed
- Rank servers by performance
- Cache performance results
- Provide optimal server recommendations

**Key Features**:

- Sub-2-second performance testing
- Result caching for speed
- Ping and download speed tests
- Performance scoring algorithm

#### 5. Error Handler (`vpn-error-handler`)

**Purpose**: Centralized error handling and recovery

**Responsibilities**:

- Error message standardization
- Recovery procedure coordination
- User feedback management
- Logging and debugging support

**Key Features**:

- Consistent error messages
- Recovery suggestions
- Debug information collection
- Graceful degradation

#### 6. Supporting components

| Component | Role |
|---|---|
| `vpn-kill-switch` | iptables kill switch, DNS guard and IPv6 guard; allows only the profile's servers |
| `vpn-utils` | Shared helpers for the CLI, the kill switch and the root hooks (validation, routes, config reader) |
| `vpn-recovery` | Root-only recovery code: the profile checks and the reconnect that `50-vpn-reconnect` and `vpn-tunnel-watch` run, sourced after a root-ownership check (#376) |
| `vpn-tunnel-watch` | Dead-peer recovery (root, in `/usr/local/lib/protonvpn-manager/`): follows each OpenVPN session, and a WireGuard one too (#387; nothing starts it for WireGuard until the follow-up PR), and reconnects one that stops passing traffic (#379, #381) |
| `vpn-validators` | Input validation before anything runs with privileges |
| `vpn-dns-update` | OpenVPN up/down helper: the VPN's DNS through resolvconf (root-owned) |
| `vpn-doctor` | `vpn doctor`: health checks |
| `vpn-quarantine` | Profiles set aside are skipped by every automatic selection |
| `vpn-speedtest`, `vpn-throughput` | `vpn speedtest`: throughput through the tunnel, history, quarantine proposals |
| `temp-file-manager` | Registry of temporary files for coordinated cleanup |
| `vpn-colors` | Colours and title boxes, honouring `NO_COLOR` |

**Root hooks** (installed under `/etc/NetworkManager/dispatcher.d/`):

| Hook | Role |
|---|---|
| `40-vpn-dns-repair` | Rebuilds resolv.conf when NetworkManager rewrites it while the VPN is up (#295) |
| `41-vpn-server-route` | Restores the VPN server's host route after a resume or a network change (#294) |
| `50-vpn-reconnect` | Opt-in auto-reconnect, with the kill switch kept on (installed by hand) |

## Data Flow

### Basic Connection Flow

```text
User Command → vpn → vpn-connector → vpn-manager → OpenVPN
     ↓              ↓         ↓             ↓          ↓
  Command        Route    Server        Process    VPN
  parsing      to logic  selection     management  connection
     ↓              ↓         ↓             ↓          ↓
Error handling ← Error ← Connection ← Status ← Connection
via vpn-error-   handling   results    monitoring   status
handler
```

### Performance Testing Flow

```text
User "best" → best-vpn-profile → Multiple server tests → Ranking
command                              ↓                      ↓
   ↓                            Ping + Speed tests    Performance
Result ← vpn-connector ← Optimal server selection ← scoring + cache
```

### Dead-Peer Recovery Flow

```text
vpn-connector (OpenVPN up) → sudo -n vpn-tunnel-watch start → one watcher per machine
     every 15 s: tun0/wgproton0 counters → probe through the tunnel when nothing comes back
     WireGuard: keepalives only = idle; dead also needs a handshake older than 150 s
     90 s dead → vpn-recovery: cleanup + reconnect (kill switch kept if on)
     state → /run/protonvpn-manager-watch/state → vpn status, vpn doctor
vpn connect/disconnect/cleanup/... → vpn-tunnel-watch stop (before anything else)
```

### Error Recovery Flow

```text
Error occurs → vpn-error-handler → Diagnosis → Recovery action
     ↓               ↓                ↓            ↓
User feedback ← Error message ← Error analysis ← Cleanup/retry
```

## File Organization

### Source Code Structure

```text
src/
├── vpn                  # Main CLI interface
├── vpn-manager          # Process management, status, cleanup
├── vpn-connector        # Connection logic, profile selection
├── best-vpn-profile     # Latency ranking
├── vpn-kill-switch      # Kill switch, DNS and IPv6 guards
├── vpn-utils            # Shared helpers (also used by the root hooks)
├── vpn-recovery         # Recovery code for the root hooks (reconnect)
├── vpn-tunnel-watch     # Dead-peer watcher (root)
├── vpn-validators       # Input validation
├── vpn-error-handler    # Error reporting and the error log
├── vpn-dns-update       # OpenVPN DNS helper (root)
├── vpn-doctor           # Health checks
├── vpn-quarantine       # Profile quarantine
├── vpn-speedtest        # Throughput measurement
├── vpn-throughput       # Throughput history and proposals
├── vpn-setup            # vpn setup; install.sh loads it for the same steps
├── temp-file-manager    # Temporary file registry
└── vpn-colors           # Colours and titles

etc/NetworkManager/dispatcher.d/
├── 40-vpn-dns-repair
├── 41-vpn-server-route
└── 50-vpn-reconnect     # opt-in, installed by hand

packaging/
├── files                # Every installed file: source, mode, both targets
├── file-list.sh         # Reads the list; refuses what it doesn't know
├── build-tree.sh        # The package's files, with their paths changed
├── package-steps        # For pacman: refuses a removal in use, cleans up /etc
├── known-files.sha256   # Every version of the hooks and DNS settings
├── known-headers        # The commands' header lines, for old copies
├── dependencies         # The programs used, and their packages
├── protonvpn-manager-remove.hook  # pacman's hook that can stop a removal
└── aur/                 # PKGBUILD, .SRCINFO, scriptlet; not published yet
```

### Layouts

| | `install.sh` | Package |
|---|---|---|
| Scripts | `/usr/local/bin` | `/usr/lib/protonvpn-manager` |
| Root helpers | `/usr/local/lib/protonvpn-manager` | `/usr/lib/protonvpn-manager` |
| Command | `/usr/local/bin/vpn` | `/usr/bin/vpn`, a link to the script |
| `41-vpn-server-route` | `/etc/NetworkManager/dispatcher.d` | `/usr/lib/NetworkManager/dispatcher.d` |
| DNS setup, `40-vpn-dns-repair` | `/etc/NetworkManager` | `/usr/share/protonvpn-manager/etc`, not active |
| `50-vpn-reconnect`, `50-vpn-sleep` | by hand | the same, not active |

The root hooks and the watcher have fixed paths and never look in two places:
the package's build changes the paths in its copies. `install.sh` refuses to
run beside the package.

`package-steps` is the package's root script. The scriptlet calls it around an
install, an update and a removal, and never fails pacman. The pacman hook runs
`check-removal` and stops the removal when that fails. The check changes
nothing. It looks for this tool's OpenVPN, `wgproton0`, the chains of the kill
switch and the leak guards, the VPN's DNS entry, and a connect or reconnect at
work. Any of them, or a check that fails, stops the removal; in a chroot it
checks nothing. `pre-remove` takes the tool's links and known copies
out of `/etc`, `post-upgrade` turns known copies into links, and neither
touches a hook it doesn't recognise. `pre-remove` also deletes
`/etc/protonvpn-manager.conf`. A running watcher is left alone in an
update.

### Runtime Files

```text
$XDG_STATE_HOME/vpn/              # default ~/.local/state/vpn/
├── vpn_manager.log               # VPN manager logs
├── vpn_connect.log               # Connection logs
├── vpn_performance.cache         # Performance cache
└── vpn_profiles.cache            # Validated profile list

$XDG_CACHE_HOME/vpn/              # default ~/.cache/vpn/
└── external_ip.cache             # Last detected external IP, and the route it was looked up over

$XDG_RUNTIME_DIR/vpn/             # default /run/user/$UID/vpn/
├── vpn_connect.lock              # Connection lock
└── vpn_manager.lock              # Process lock

/run/protonvpn-manager-session/   # root-owned; VPN_SESSION_DIR overrides
├── profile.ovpn, credentials     # Copies OpenVPN reads while connected
├── openvpn.log                   # OpenVPN log, readable by your group
└── openvpn.log.1                 # The previous session's log (last 1 MB)

/var/run/openvpn.pid              # OpenVPN process ID; VPN_PID_FILE overrides

/run/protonvpn-manager-watch/     # root-owned, readable: the dead-peer watcher
├── pid                           # its process ID (vpn's commands stop it)
└── state                         # its state, for vpn status and vpn doctor
```

No runtime file lives at a fixed name in `/tmp` (shared, so a symlink target).

### Configuration Files

```text
locations/                        # OpenVPN config files
├── se-45.protonvpn.udp.ovpn      # Sweden server configs
├── dk-49.protonvpn.udp.ovpn      # Denmark server configs
└── ...                           # Other country configs

vpn-credentials.txt                # VPN credentials (user-provided)
```

## Dependencies

### Required System Dependencies

`packaging/dependencies` lists every program and its package. A test compares
it with the code, the `PKGBUILD` and the package names in messages.

- **openvpn**: Core VPN functionality
- **bash 4.0+**: Shell execution environment
- **curl**: External IP detection and speed testing
- **iproute2, iptables**: Interfaces, routes, the kill switch and the guards
- **iputils** (`ping`): Server latency testing
- **openresolv**: The VPN's DNS (`systemd-resolvconf` also provides it,
  untested)
- **sudo**: Privilege escalation for VPN operations
- **util-linux** (`flock`, `runuser`), **procps-ng** (`pgrep`), **coreutils**,
  **diffutils**, **findutils**, **gawk**, **grep**, **sed**

### Optional System Dependencies

- **wireguard-tools**: WireGuard profiles
- **networkmanager**: Recovery after a resume, and its DNS handling
- **libnotify**: Desktop notifications

### No Complex Dependencies

- ❌ No Python, Node.js, or other runtime environments
- ❌ No databases or complex storage systems
- ❌ No web servers or HTTP frameworks
- ❌ No monitoring or alerting systems
- ❌ No configuration management tools

## Performance Characteristics

### Performance Targets (Simple System)

- **VPN Connection**: < 2.0 seconds
- **Server Testing**: < 5.0 seconds for best server selection
- **Status Check**: < 0.1 seconds
- **Memory Usage**: < 10MB total for all components
- **Startup Time**: < 0.5 seconds

### Optimization Strategies

1. **Caching**: Performance results cached to avoid repeated testing
2. **Concurrent Testing**: Multiple servers tested in parallel
3. **Early Exit**: Fast failure detection to avoid timeouts
4. **Minimal I/O**: Reduced file operations and network calls

---

**Architecture Status**: Simplified Unix-style Tool
**Total Components**: 6 core components
**Total Lines of Code**: ~2,800 lines
**Philosophy**: Do one thing (VPN management) and do it right
