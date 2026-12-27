# Simple VPN Manager - Developer Guide

**Version:** the `master` branch (see CHANGELOG.md for changes)
**Development Status:** Simple Bash Development - Unix Philosophy

## Table of Contents

1. [Development Overview](#development-overview)
2. [Development Environment](#development-environment)
3. [Code Standards](#code-standards)
4. [Component Development](#component-development)
5. [Testing](#testing)
6. [Git Workflow](#git-workflow)
7. [Contributing](#contributing)
8. [Troubleshooting](#troubleshooting)

## Development Overview

### Project Philosophy

This project follows the **Unix philosophy**: "Do one thing and do it right."

**Core Principles:**

- **Simplicity First**: Prefer simple solutions over clever ones
- **Minimal Dependencies**: Only essential external tools (OpenVPN, bash, curl)
- **Process Safety**: Bulletproof VPN process management
- **Performance Focus**: Fast connections matter more than features
- **No Feature Creep**: Resist adding "nice to have" features

### What This Project IS

- Simple VPN connection management
- Intelligent server selection
- Performance testing and optimization
- Clean process management
- Basic error handling

### What This Project IS NOT

- ❌ Enterprise monitoring system
- ❌ API server or web interface
- ❌ Complex configuration management
- ❌ Background service framework
- ❌ Security compliance framework
- ❌ Notification system

### Technology Stack

**Core Technologies:**

- **Shell Scripting**: Bash 4.0+ (primary language)
- **VPN**: OpenVPN (only supported VPN protocol)
- **Network**: curl for HTTP requests and speed testing
- **System**: Standard Unix tools (ping, ps, pkill, etc.)

**What We DON'T Use:**

- ❌ Python, Node.js, or other runtime environments
- ❌ Databases (SQLite, PostgreSQL, etc.)
- ❌ Web frameworks or HTTP servers
- ❌ Complex configuration formats (TOML, YAML)
- ❌ Service management frameworks
- ❌ Monitoring or alerting systems

## Development Environment

### Prerequisites

**Essential Tools:**

```bash
# Artix/Arch Linux
sudo pacman -S bash openvpn curl bc

# Development tools
sudo pacman -S git shellcheck

# Optional for enhanced development
sudo pacman -S iproute2 ping
```

**Development Setup:**

```bash
# Clone the repository
git clone https://github.com/maxrantil/protonvpn-manager.git
cd protonvpn-manager

# Verify your setup
./src/vpn help
```

### Code Editor Setup

**Recommended Settings:**

- Use 4-space indentation for bash scripts
- Enable shellcheck integration
- Set line length to 88 characters (matches project standard)

**VS Code Extensions:**

- Bash IDE
- ShellCheck
- Bash Debug

**Vim/Neovim:**

```vim
" .vimrc settings for bash development
set expandtab
set tabstop=4
set shiftwidth=4
set textwidth=88
```

## Code Standards

### Files That Are Installed

`packaging/files` lists every file that is installed: its mode, where
`install.sh` puts it, and where the package puts it. `install.sh`,
`uninstall.sh`, the package and the tests read it. `packaging/file-list.sh`
reads the list and refuses a line it doesn't understand.

- **A new script** needs a line there, and the record below written anew. When
  the tool can't work without it, add it to `post_install_check` in
  `vpn-doctor` too.
- **A new hook** also needs its own code in `install.sh`, which installs hooks
  only where NetworkManager runs. A test compares that with the list.
- **System settings** (NetworkManager DNS, `/etc/protonvpn-manager.conf`, the
  config folder) are functions in `src/vpn-setup`. `install.sh` loads them;
  `vpn setup` runs them from the package.
- **Paths:** write the ones of `install.sh` (`/usr/local/...`) in the code.
  `packaging/build-tree.sh` changes them for the package, and fails when
  anything still names `/usr/local`.
- **Advice to reinstall** comes from `reinstall_advice` in `vpn-utils`, which
  fits both ways of installing.
- **`tests/fixtures/install-record.txt`** holds what both installers do: files,
  modes, output and `sudo` calls. After a change that is meant to alter that,
  run `UPDATE_RECORD=1 tests/unit/test_install_record.sh` and review the
  difference in git like code.
- **After changing a hook or the DNS settings in `etc/`, or the ABOUTME line of
  a command,** run `scripts/update-known-files.sh`. It adds the version to
  `packaging/known-files.sha256` or `known-headers`, by which the package
  recognises old copies. A test and CI fail when one is missing.
- **`packaging/package-steps`** is what pacman runs as root, through the
  scriptlet in `packaging/aur` and the pacman hook. It looks up no user, reads no home
  directory, and gives every command a time limit.
- **A program from another package** needs a line in `packaging/dependencies`,
  its package in the `PKGBUILD` (`depends`, or `optdepends` with what it is
  for) and, when the package has another name, a case in `package_for_program`
  (`src/vpn-utils`). Then write `.SRCINFO` anew:
  `cd packaging/aur && makepkg --printsrcinfo > .SRCINFO`. A test compares
  them.
- **`scripts/test-package.sh`** builds the package on Arch or Artix, and
  installs nothing. CI runs it too, and then
  `scripts/test-package-install.sh`, which installs, updates and removes it
  with the real pacman. That one is for a throwaway container only.

### Files That Go into a Release

`scripts/build-archive.sh` makes the release archive from the current commit.
It holds `src/`, `etc/`, `packaging/`, the installers and a few documents. When
the program needs a file from another place, add it to the list at the top of
that script; `tests/unit/test_release_archive.sh` installs from the archive and
shows what is missing. See [RELEASE_PROCESS.md](RELEASE_PROCESS.md).

### Bash Scripting Standards

**File Headers:**
Every script must start with:

```bash
#!/bin/bash
# ABOUTME: Brief description of what this script does
# ABOUTME: Additional context if needed
```

**Function Headers** (#187): every function that is more than a one-line
helper has a comment directly above it that says what it does (not how),
then `Args:` for its parameters and `Returns:` when the exit status means
more than success. Keep it true: change it when the function changes.
Self-explanatory one-liners (`usage`, `err`, `is_port`) need none.

```bash
# Is <path> a regular file that really lies inside LOCATIONS_DIR (also
# when it is a symlink)? Args: $1 = path. Returns: 0 inside, 1 not
inside_locations() {
```

**Function Structure:**

```bash
# Function with clear name and purpose
function_name() {
    local param1="$1"
    local param2="$2"

    # Input validation
    [[ -z "$param1" ]] && { echo "Error: param1 required"; return 1; }

    # Function logic
    echo "Result: $param1"
}
```

**Error Handling:**

```bash
# Always check command success
if ! command_that_might_fail; then
    echo "Error: Command failed"
    return 1
fi

# Use && and || for simple cases
command_success && echo "Success" || { echo "Failed"; return 1; }
```

**Variable Naming:**

```bash
# Use descriptive names
vpn_status="connected"
server_name="se-45.protonvpn.udp"
connection_time="14:30:15"

# Use UPPER_CASE for constants
VPN_DIR="$(dirname "$(realpath "$0")")"
DEFAULT_TIMEOUT=30
```

### Code Organization

**Component Structure:**
Each component should have:

1. Clear purpose and responsibility
2. Minimal dependencies on other components
3. Error handling and logging
4. Input validation
5. Help/usage information

**File Naming:**

- Use descriptive names: `vpn-manager`, `vpn-connector`
- No file extensions for executable scripts
- Use hyphens, not underscores: `best-vpn-profile`

### Documentation Standards

**Inline Comments:**

```bash
# Explain WHY, not WHAT
# Check if VPN is already running to prevent conflicts
if pgrep -f "openvpn.*protonvpn" > /dev/null; then
    echo "VPN already running"
    return 1
fi
```

**Function Documentation:**

```bash
# Connect to a VPN server with retry logic
# Arguments:
#   $1 - server name (required)
#   $2 - max attempts (optional, default: 3)
# Returns:
#   0 - success
#   1 - connection failed
connect_to_server() {
    # Function implementation
}
```

## Component Development

### Core Components (6 total)

#### 1. Main Interface (`vpn`)

**Purpose**: Command routing and user interaction
**Size**: ~331 lines
**Key Functions**: Command parsing, help display, component coordination

#### 2. VPN Manager (`vpn-manager`)

**Purpose**: Process lifecycle management
**Size**: ~875 lines
**Key Functions**: Start/stop OpenVPN, status checking, cleanup

#### 3. VPN Connector (`vpn-connector`)

**Purpose**: Server selection and connection logic
**Size**: ~968 lines
**Key Functions**: Server discovery, country filtering, connection attempts

#### 4. Best Profile Engine (`best-vpn-profile`)

**Purpose**: Performance testing
**Size**: ~104 lines
**Key Functions**: Latency testing, speed testing, server ranking

#### 5. Error Handler (`vpn-error-handler`)

**Purpose**: Centralized error handling
**Key Functions**: `vpn_error` and its helpers (`file_not_found_error`,
`process_error`, `dependency_error`, `network_error`,
`critical_process_error`): a severity marker, the message, the next step,
and one line in `~/.local/state/vpn/vpn_errors.log`

**Every error says what to do next** (#191, PRD and PDR
`ACTIONABLE-ERRORS-2026-12-24`). The rule: a message names what failed, why
when it is known, and the command or action that fixes it. "Check X" alone
isn't a step; a step that names a `vpn` command names one that exists.

```text
[ERROR] <CATEGORY>: <message>
DETAILS: <context>
NEXT STEPS: <next step>
```

- **`vpn_error severity component category message context next_step`**:
  the 6th argument is required. A call without one still prints the error,
  then `NEXT STEPS: none given (a bug: please report it)`. There is no
  default per category. The component goes to the log only.
- **Helpers** (every argument read with a default, so `set -u` can't abort
  before the error prints):
  - `file_not_found_error component what path next_step` prints
    `<what> not found`;
  - `process_error component message details next_step`;
  - `dependency_error component program...` takes program names (`ip`, not
    `iproute2`) and prints `sudo pacman -S <packages>`, through
    `package_for_program` (`vpn-utils`) when it is loaded;
  - `network_error component details [next_step]`.
- **A missing component of the tool** in `vpn` goes through
  `component_missing <path>`: one message, how to reinstall.

**Which label where:**

- scripts that use `vpn_error` (`vpn`, `vpn-connector`, `vpn-manager`,
  `vpn-state`) label the step `NEXT STEPS:`, also in their plain `echo`
  failures;
- everything else (libraries and root code) adds an indented `Fix:` line.

**Checked by `tests/unit/test_error_messages.sh`**: every `vpn_error` call
has a step (at run time, and a static lint; a call that may stay without one
carries `# no next step: <why>` on the line above); every helper call has its
arguments; every `vpn <command>` in a step is one `vpn help` lists; nothing
prints `COMPONENT:`; root code calls no handler function; every key of
`ERROR_TEMPLATES` and `ERROR_ACTIONS` is read somewhere.

**Which style where** (#179):

- **User-facing commands** (`vpn`, `vpn-connector`, `vpn-manager`) report a
  failure the user must act on with `vpn_error` or a helper, so it is also in
  the error log.
- **Libraries and root code** (`vpn-utils`, `vpn-validators`, the
  NetworkManager hooks, root paths of `vpn-kill-switch`) print plain
  messages to stderr. They must not depend on the error handler: the hooks
  never load it, and root must not write into the user's error log.
- **Failures before logging works** (setting up the log files themselves)
  stay plain `ERROR:` lines on stderr.

### Adding New Functionality

**Before Adding Features:**

1. Ask: "Does this align with Unix philosophy?"
2. Ask: "Is this essential for VPN management?"
3. Ask: "Can this be done in an existing component?"
4. Consider: "Will this add significant complexity?"

**If Feature is Essential:**

1. Create minimal implementation
2. Add to existing component if possible
3. Create new component only if absolutely necessary
4. Keep component under 1000 lines

**Code Addition Guidelines:**

```bash
# Add new function to existing component
new_feature() {
    local input="$1"

    # Input validation
    [[ -z "$input" ]] && { echo "Error: input required"; return 1; }

    # Minimal implementation
    echo "Feature result: $input"
}
```

## Testing

### Manual Testing

**Basic Testing Workflow:**

```bash
# Test all core functions
./src/vpn help
./src/vpn status
./src/vpn list

# Test connection cycle
./src/vpn connect se
./src/vpn status
./src/vpn disconnect

# Test performance features
./src/vpn best
./src/vpn test
```

**Component Testing:**

```bash
# Test individual components
./src/vpn-manager status
./src/vpn-connector list_servers
./src/best-vpn-profile test se-45
```

### Error Testing

**Test Error Conditions:**

```bash
# Test missing dependencies
mv /usr/bin/openvpn /usr/bin/openvpn.backup
./src/vpn connect se  # Should gracefully fail

# Test missing config files
mv locations locations.backup
./src/vpn connect se  # Should report no configs

# Test permission issues
chmod 000 credentials.txt
./src/vpn connect se  # Should report permission error
```

### Performance Testing

**Basic Performance Tests:**

```bash
# Time connection speed
time ./src/vpn connect se

# Time status checks
time ./src/vpn status

# Time server testing
time ./src/vpn best
```

### No Complex Testing Framework

This project intentionally avoids:

- ❌ Unit testing frameworks
- ❌ Integration testing suites
- ❌ Automated test pipelines
- ❌ Code coverage tools
- ❌ Performance benchmarking suites

Testing is manual and focused on real-world usage patterns.

## Git Workflow

### Branch Strategy

**Main Branches:**

- `master`: the only long-lived branch. Never commit to it directly: every
  change goes through a feature branch and a pull request, merged after CI
  passes.

**Feature Development:**

```bash
# Create a feature branch from master
git checkout master
git pull origin master
git checkout -b fix/server-selection-bug

# Make changes
# Test changes
# Commit changes

# Push and create PR
git push origin fix/server-selection-bug
```

### Commit Guidelines

**Commit Message Format:**

```text
type: brief description

- Detailed explanation if needed
- Keep lines under 72 characters
- Use present tense
```

**Commit Types:**

- `fix:` Bug fixes
- `feat:` New features (rare, must align with philosophy)
- `docs:` Documentation updates
- `refactor:` Code improvements without behavior changes
- `chore:` Maintenance tasks

**Example Commits:**

```text
fix: prevent multiple OpenVPN processes from starting

- Add process check before starting new connection
- Improve error message when VPN already running
- Add cleanup on unexpected exit

feat: add country-specific server filtering

- Support connecting to specific countries (se, dk, nl)
- Maintain existing random server selection as default
- Keep implementation simple and focused
```

### Pull Request Guidelines

**Before Creating PR:**

1. Test all changed functionality manually
2. Verify no new dependencies introduced
3. Check that code follows project philosophy
4. Update documentation if needed

**PR Description Template:**

```markdown
## Changes
Brief description of what was changed and why.

## Testing
- [ ] Manual testing completed
- [ ] No new dependencies added
- [ ] Follows Unix philosophy
- [ ] Documentation updated (if needed)

## Type of Change
- [ ] Bug fix
- [ ] New feature (essential only)
- [ ] Documentation update
- [ ] Code cleanup/refactor
```

## Contributing

### Getting Started

1. **Read the Philosophy**: Understand Unix philosophy and project goals
2. **Use the Tool**: Use the VPN manager daily to understand its purpose
3. **Study the Code**: Read through all 6 components to understand architecture
4. **Start Small**: Begin with bug fixes or small improvements

### Contribution Guidelines

**Good Contributions:**

- Bug fixes that improve reliability
- Performance improvements that reduce connection time
- Error handling improvements
- Documentation clarifications
- Code simplification and cleanup

**Bad Contributions:**

- Adding APIs or web interfaces
- Complex configuration systems
- Background services or daemons
- Monitoring or alerting features
- Database integration
- Notification systems

### Code Review Process

**Self-Review Checklist:**

- [ ] Code follows Unix philosophy
- [ ] No unnecessary complexity added
- [ ] No new dependencies introduced
- [ ] Error handling is appropriate
- [ ] Code is readable and well-commented
- [ ] Manual testing completed

## Troubleshooting

### Development Issues

#### "Script won't run"

**Check:**

```bash
# File permissions
ls -la src/vpn
chmod +x src/vpn

# Shebang line
head -1 src/vpn

# Bash availability
which bash
```

#### "Command not found" errors

**Check:**

```bash
# Required commands
which openvpn curl ping

# Install missing dependencies
sudo pacman -S openvpn curl
```

#### "Shellcheck warnings"

**Common Issues:**

```bash
# Quote variables
echo "$variable"  # Good
echo $variable    # Bad

# Check command success
if command; then  # Good
command && echo   # Usually okay
command; echo     # Bad (doesn't check success)
```

### Performance Issues

#### "Slow connection times"

**Debug:**

```bash
# Test individual components
time ./src/best-vpn-profile test se-45
time ./src/vpn-connector connect se-45

# Check network connectivity
ping google.com
ping se-45.protonvpn.com
```

#### "Performance testing takes too long"

**Optimize:**

```bash
# Reduce number of test servers
# Keep only configs for preferred countries in locations/

# Clear performance cache
rm ~/.local/state/vpn/vpn_performance.cache
```

### Development Environment Issues

#### "Git conflicts with master branch"

Rebase your feature branch on the current master (`git fetch && git rebase
origin/master`), then push with `--force-with-lease`.

**Avoid:**

- Don't develop on the master branch
- Keep branches separate and focused

#### "Code doesn't match project style"

**Fix:**

- Use 4-space indentation
- Keep lines under 88 characters
- Use descriptive variable names
- Add appropriate comments

---

**Simple VPN Manager** - Simple code for simple needs.
**Development Principle**: Do one thing and do it right.
**Code Quality**: Readable, maintainable, focused.
**Philosophy**: Unix tools for Unix people.
