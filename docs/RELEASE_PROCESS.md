# Release Process Documentation

## Overview

The ProtonVPN Manager project uses an automated release workflow that creates GitHub releases with properly versioned artifacts, checksums, and hand-written release notes. A list of all commits is attached as a file.

## Table of Contents

1. [Release Types](#release-types)
2. [Prerequisites](#prerequisites)
3. [Creating a Release](#creating-a-release)
4. [Release Workflow](#release-workflow)
5. [Testing Before Release](#testing-before-release)
6. [Artifact Structure](#artifact-structure)
7. [GPG Signing](#gpg-signing)
8. [Troubleshooting](#troubleshooting)
9. [The AUR Package](#the-aur-package)

---

## Release Types

The project supports the following release types:

### Stable Releases

- **Format**: `vX.Y.Z` (e.g., `v1.2.3`)
- **Use case**: Production-ready releases
- **Branch**: Should be created from `master`
- **Example**: `v1.0.0`, `v1.2.3`, `v2.0.0`

### Pre-releases

- **Alpha**: `vX.Y.Z-alpha.N` (e.g., `v1.2.3-alpha.1`)
  - Early development, unstable, for testing only
  - May have incomplete features or known bugs

- **Beta**: `vX.Y.Z-beta.N` (e.g., `v1.2.3-beta.1`)
  - Feature complete, stabilizing
  - May have minor bugs

- **Release Candidate**: `vX.Y.Z-rc.N` (e.g., `v1.2.3-rc.1`)
  - Final testing before stable release
  - No new features, bug fixes only

---

## Prerequisites

### Required Tools

- **git**: Version control
- **git-chglog**: Changelog generation (optional, installed automatically in CI)

  ```bash
  # Not in the checkout: the archive has a README and a LICENSE too
  cd "$(mktemp -d)"
  wget https://github.com/git-chglog/git-chglog/releases/download/v0.15.4/git-chglog_0.15.4_linux_amd64.tar.gz
  tar -xzf git-chglog_0.15.4_linux_amd64.tar.gz git-chglog
  sudo mv git-chglog /usr/local/bin/
  ```

### Repository State

- Clean working directory (no uncommitted changes)
- All tests passing
- On correct branch (typically `master` for stable releases)
- Synced with remote

### Commit Message Format

All commits must follow conventional commit format:

```text
type(scope): description

Examples:
feat: add new connection mode
fix: resolve timeout issue
docs: update installation guide
perf: optimize profile cache
```

**Valid types**: `feat`, `fix`, `docs`, `style`, `refactor`, `test`, `chore`, `perf`, `ci`, `build`, `revert`

---

## Creating a Release

### First: the Release Notes and the Changelog

In a pull request before the tag:

1. Write `docs/releases/vX.Y.Z.md`: what a user gains, and what to know before
   updating, in about 30 lines. A pre-release uses the same file. The workflow
   adds the installation steps, the checksum and a link to `CHANGELOG.md`.
2. In `CHANGELOG.md`, put `## [X.Y.Z] - YYYY-MM-DD` under `## [Unreleased]`,
   with the day of the tag (not needed for a pre-release).

`./scripts/release-notes.sh X.Y.Z` prints the notes, or says what is missing.
`create-release.sh` and the workflow stop without them.

### Method 1: Using Helper Script (Recommended)

The `create-release.sh` script automates the entire process with validation:

```bash
# Stable release
./scripts/create-release.sh 1.2.3

# Pre-release
./scripts/create-release.sh 1.2.3 alpha   # Creates v1.2.3-alpha.1
./scripts/create-release.sh 1.2.3 beta    # Creates v1.2.3-beta.1
./scripts/create-release.sh 1.2.3 rc      # Creates v1.2.3-rc.1
```

The script will:

1. Validate version format
2. Check repository state
3. Run full test suite
4. Test release workflow
5. Create annotated git tag
6. Show push instructions

**After script completes:**

```bash
# Review the tag
git show v1.2.3

# Push to trigger release
git push origin v1.2.3
```

### Method 2: Manual Process

If you prefer manual control:

```bash
# 1. Ensure clean state
git status

# 2. Run tests
./tests/run_tests.sh

# 3. Test release workflow
./scripts/test-release-workflow.sh 1.2.3

# 4. Create annotated tag
git tag -a v1.2.3 -m "Release v1.2.3

Summary of changes:
- Feature X
- Bug fix Y
- Performance improvement Z
"

# 5. Push tag
git push origin v1.2.3
```

---

## Release Workflow

### Automatic Process

Once you push a version tag, GitHub Actions automatically:

1. **Validates Tag**
   - Extracts version information; a tag that is not `vX.Y.Z` or
     `vX.Y.Z-prerelease` stops here, and so does one whose commit is not on
     `master` or that has no release notes
   - A hyphen makes it a pre-release

2. **Runs Tests**
   - Full test suite execution
   - All tests must pass

3. **Builds Artifacts**
   - `scripts/build-archive.sh` makes the archive and its SHA256 checksum,
     with the version written into a copy of the files
   - Signs with GPG (if configured)

4. **Generates Changelog**
   - Parses conventional commits
   - Groups by type (features, fixes, etc.)
   - Generates markdown, attached to the release as a file; it is not in the
     release notes

5. **Validates Release**
   - Verifies checksum
   - Tests artifact structure
   - Validates installation

6. **Creates GitHub Release**
   - Uploads artifacts
   - Adds the release notes from `docs/releases/`
   - Marks as pre-release if applicable
   - Fails when the release exists already

### Workflow Jobs

The release workflow consists of several jobs:

```text
validate-tag → run-tests → build-release → validate-release → publish-release
```

Each job must succeed for the next one to start: nothing is published before
the archive has been checked. Only the last job may write to the repository.

---

## Testing Before Release

### Test Release Workflow

Always test the release workflow before creating a real release:

```bash
./scripts/test-release-workflow.sh

# Or test with specific version
./scripts/test-release-workflow.sh 1.99.99-test.1
```

This tests:

- ✓ Version injection into scripts
- ✓ Changelog generation
- ✓ Artifact creation and structure
- ✓ Checksum generation and verification
- ✓ The archive, built with the same script as the release
- ✓ Installation script syntax
- ✓ GitHub Actions workflow syntax
- ✓ Tag format validation

### Expected Output

```text
=========================================
Release Workflow Test
=========================================

[TEST] Version injection script exists and is executable
✓ PASS Version injection script exists and is executable

[TEST] Version injected into src/vpn banner
✓ PASS Version injected into src/vpn banner

...

=========================================
Test Results Summary
=========================================

Tests Passed: 25
Tests Failed: 0

✓ All tests passed!
```

---

## Artifact Structure

### Release Archive Contents

Each release creates a `protonvpn-manager-X.Y.Z.tar.gz` with:

```text
protonvpn-manager-X.Y.Z/
├── src/            # All programs, with the version written in
├── etc/            # NetworkManager hooks and DNS drop-in, the sleep hook
├── packaging/      # The list of installed files; what the package is built with
├── install.sh
├── uninstall.sh
├── README.md
├── LICENSE
├── SECURITY.md
├── CHANGELOG.md    # The project's changelog
└── docs/           # User guide, kill switch help, checks on a real machine, contributing
```

### Artifact Files

Each release includes:

1. **protonvpn-manager-X.Y.Z.tar.gz** - Main archive
2. **protonvpn-manager-X.Y.Z.tar.gz.sha256** - SHA256 checksum
3. **protonvpn-manager-X.Y.Z.tar.gz.asc** - GPG signature (if configured)
4. **protonvpn-manager-X.Y.Z-CHANGELOG.md** - The changes since the last
   release, from the commit messages

### Building the Archive Yourself

```bash
./scripts/build-archive.sh 1.2.3 /tmp/release
```

It takes the files from the current commit, not from the checkout, and warns
when there are changes that are not committed. It never changes the checkout,
and never replaces an archive that is already there.

Two builds of the same commit give the same archive. To check a published
one, build it again from its tag and compare. Compare the unpacked data:
another version of gzip may compress it differently.

```bash
git worktree add /tmp/v1.2.3 v1.2.3
/tmp/v1.2.3/scripts/build-archive.sh 1.2.3 /tmp/rebuilt
cmp <(zcat /tmp/rebuilt/protonvpn-manager-1.2.3.tar.gz) \
    <(zcat protonvpn-manager-1.2.3.tar.gz) && echo same
```

Do this before the archive's checksum goes into a package.

### Version Injection

The release workflow automatically injects the version into:

- `src/vpn`: Banner, VERSION constant, --version flag
- `src/vpn-manager`: VERSION constant
- `src/vpn-connector`: VERSION constant
- `install.sh`: Version comment

Users can check version:

```bash
vpn --version
# Output: VPN Manager v1.2.3
#         Artix/Arch Linux Edition
```

---

## GPG Signing

### Setup (Optional)

GPG signing is optional but recommended for security.

#### Generate GPG Key (if needed)

```bash
gpg --full-generate-key
# Choose: RSA and RSA, 4096 bits, no expiration
# Use: your-email@example.com
```

#### Export Private Key

```bash
# Export private key
gpg --export-secret-keys -a your-email@example.com > private-key.asc

# Get key ID
gpg --list-secret-keys --keyid-format LONG
```

#### Configure GitHub Secrets

Add to repository secrets (Settings → Secrets → Actions):

1. **GPG_PRIVATE_KEY**: Content of `private-key.asc`
2. **GPG_PASSPHRASE**: Passphrase for the key

### Verification

Users can verify signed releases:

```bash
# Import public key
gpg --keyserver keyserver.ubuntu.com --recv-keys YOUR_KEY_ID

# Verify signature
gpg --verify protonvpn-manager-1.2.3.tar.gz.asc protonvpn-manager-1.2.3.tar.gz
```

---

## Troubleshooting

### Common Issues

#### Tag Already Exists

```text
Error: Tag v1.2.3 already exists
```

**Solution**: Use a different version or delete the tag:

```bash
git tag -d v1.2.3
git push origin :refs/tags/v1.2.3
```

#### Tests Failing

```text
✗ Tests failed
```

**Solution**: Fix test failures before releasing:

```bash
./tests/run_tests.sh
# Fix any failing tests
```

#### Workflow Validation Failed

```text
✗ Release workflow test failed
```

**Solution**: Run detailed test to see what failed:

```bash
./scripts/test-release-workflow.sh 1.2.3
# Fix reported issues
```

#### Uncommitted Changes

```text
Error: Working directory has uncommitted changes
```

**Solution**: Commit or stash changes:

```bash
git status
git add -p
git commit -m "chore: prepare for release"
```

#### Branch Not Synced

```text
Error: Local branch is behind remote
```

**Solution**: Pull latest changes:

```bash
git pull origin master
```

### Workflow Debugging

If the GitHub Actions workflow fails:

1. **Check Actions Tab**
   - Go to: <https://github.com/maxrantil/protonvpn-manager/actions>
   - Click on failed workflow
   - Review logs for each job

2. **Common Workflow Failures**

   - **Test failures**: Fix tests and re-push tag
   - **Artifact creation**: Check file permissions, paths
   - **Changelog generation**: Ensure git-chglog installed in workflow
   - **GPG signing**: Verify secrets are configured correctly

3. **Re-running Failed Release**

   A published archive is never replaced: packages and users may already have
   its checksum. If the release is on GitHub, fix the problem and make the
   next version (1.2.4). Only when the workflow failed before it created the
   release:

   ```bash
   # Delete tag locally and remotely
   git tag -d v1.2.3
   git push origin :refs/tags/v1.2.3

   # Fix issues, then recreate
   ./scripts/create-release.sh 1.2.3
   git push origin v1.2.3
   ```

### Getting Help

If you encounter issues:

1. Check workflow logs in GitHub Actions
2. Run local test suite: `./scripts/test-release-workflow.sh`
3. Review this documentation
4. Check [CONTRIBUTING.md](/path/to/protonvpn-manager/CONTRIBUTING.md)
5. Open an issue with `[release]` prefix

---

## Best Practices

### Before Every Release

- [ ] All tests passing locally
- [ ] Clean working directory
- [ ] Updated documentation if needed
- [ ] Release notes written, and the date in `CHANGELOG.md` is right
- [ ] Reviewed recent commits
- [ ] Tested release workflow script
- [ ] Verified conventional commit format

### Version Numbering

Follow semantic versioning:

- **MAJOR**: Breaking changes (v1.0.0 → v2.0.0)
- **MINOR**: New features, backward compatible (v1.0.0 → v1.1.0)
- **PATCH**: Bug fixes, backward compatible (v1.0.0 → v1.0.1)

### Changelog Quality

Ensure commits follow conventional format:

- Use clear, descriptive commit messages
- Include issue references (#123)
- Group related changes
- Explain breaking changes in commit body

### Pre-release Testing

For major releases:

1. Create alpha → test → fix
2. Create beta → broader testing → fix
3. Create rc → final validation
4. Create stable release

---

## Examples

### Example 1: Stable Release

```bash
# Prepare
git checkout master
git pull origin master
./tests/run_tests.sh

# Create release
./scripts/create-release.sh 1.2.3

# Push
git push origin v1.2.3
```

### Example 2: Pre-release Series

```bash
# Alpha testing
./scripts/create-release.sh 1.3.0 alpha    # v1.3.0-alpha.1
git push origin v1.3.0-alpha.1

# After fixes
./scripts/create-release.sh 1.3.0 alpha    # v1.3.0-alpha.2
git push origin v1.3.0-alpha.2

# Beta testing
./scripts/create-release.sh 1.3.0 beta     # v1.3.0-beta.1
git push origin v1.3.0-beta.1

# Release candidate
./scripts/create-release.sh 1.3.0 rc       # v1.3.0-rc.1
git push origin v1.3.0-rc.1

# Stable release
./scripts/create-release.sh 1.3.0          # v1.3.0
git push origin v1.3.0
```

### Example 3: Hotfix Release

```bash
# Create hotfix branch
git checkout master
git checkout -b hotfix/1.2.4

# Make fixes
git commit -m "fix: critical bug in connection handler"

# Merge to master
git checkout master
git merge hotfix/1.2.4

# Release
./scripts/create-release.sh 1.2.4
git push origin master
git push origin v1.2.4
```

---

## The AUR Package

Nothing is on the AUR yet (#167). After a stable release (`vX.Y.Z`, never a
prerelease), on Arch or Artix (it needs `makepkg`), with the release's archive
downloaded from GitHub:

```bash
git switch master && git pull --tags
git switch -c chore/aur-1.2.3
./scripts/update-pkgbuild.sh 1.2.3 ~/Downloads/protonvpn-manager-1.2.3.tar.gz
git diff packaging/aur
```

The script builds the archive again from the tag and refuses one with other
content. It takes the tag's own `packaging/aur`, sets the version and the
checksum, and writes `.SRCINFO`. Commit that through a pull request, then:

```bash
git -c init.defaultBranch=master clone ssh://aur@aur.archlinux.org/protonvpn-manager.git /tmp/aur
command cp -f packaging/aur/{PKGBUILD,.SRCINFO,protonvpn-manager.install} /tmp/aur/
cd /tmp/aur && makepkg -s &&    # builds it from the published archive
    git add PKGBUILD .SRCINFO protonvpn-manager.install &&
    git commit -m "Update to 1.2.3" && git push
```

A fix of the `PKGBUILD` or the `.install` file alone keeps the version: raise
`pkgrel` by hand, write `.SRCINFO` anew, then commit and push as above.

The AUR shows the name and address of the `PKGBUILD`'s `# Maintainer:` line to
everyone. Change it before tagging: the script takes the tag's `PKGBUILD` and
overwrites the one in your checkout.

---

## Automation Summary

The release workflow automates:

✅ Version injection into source files
✅ The list of all commits, as a file
✅ Artifact creation with proper structure
✅ Checksum generation (SHA256)
✅ Optional GPG signing
✅ GitHub release creation
✅ Release notes formatting
✅ Artifact validation
✅ Pre-release detection and marking

Manual steps required:

⚠️ Writing the release notes and the changelog heading
⚠️ Creating the version tag
⚠️ Pushing tag to trigger workflow
⚠️ Reviewing the published release
⚠️ Publishing release (if draft)
⚠️ Updating the AUR package

---

## References

- [Semantic Versioning](https://semver.org/)
- [Conventional Commits](https://www.conventionalcommits.org/)
- [Keep a Changelog](https://keepachangelog.com/)
- [git-chglog Documentation](https://github.com/git-chglog/git-chglog)
- [GitHub Actions - Releases](https://docs.github.com/en/actions/guides/about-packaging-with-github-actions)
