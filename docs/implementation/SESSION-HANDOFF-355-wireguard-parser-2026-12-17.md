# Session Handoff: #355, WireGuard PR 1 (parser and session record)

**Date**: 2026-12-17 (previous: SESSION-HANDOFF-223-ignore-wg-configs-2026-12-16.md)
**Issue**: #355 (PR 1 of #223; plan in PDR-WIREGUARD-2026-12-16 §7, approved 2026-12-17)
**PR**: opened this session
**Branch**: `feat/issue-355-wireguard-parser`

## ✅ Completed Work

- **`src/vpn-wireguard`**: `wg_profile_parse`, the allowlist parser (PDR D2). It accepts all five current Proton configs; IPv6 parts of DNS and Address are dropped with a note.
  - **Refused:**
    - script hooks (any case), Table, FwMark, SaveConfig, unknown settings;
    - two `[Interface]` or `[Peer]` sections, a duplicate key, a key outside any section;
    - a hostname, private, CGNAT, reserved or loopback endpoint;
    - a port outside 1-65535;
    - leading-zero octets (octal to some readers);
    - malformed keys;
    - a split tunnel;
    - a missing IPv4 DNS or /32 Address;
    - symlinks, and files over 64 KiB.
  - **Key safety:** the key goes only to fd 3, for `wg setconf`; never to stdout, messages or xtrace.
- **`session_record_text`** (`vpn-utils`) validates every record value. `is_port` moved there from the kill switch.
- **`vpn.state` for OpenVPN**:
  - written `pending` at daemon start, and rewritten `up` with the interface from OpenVPN's own log;
  - dropped on a failed start or attempt, and removed by `cleanup_files`;
  - read nowhere yet.
- Installed and uninstalled. A new test makes every script in `src/` be on both lists.
- **Tests**: `test_wireguard.sh` 55 (new, registered), `test_hardening` 94, `test_install_nm_dns` 140, and the full suite.

## 🎯 Current Project State

**Tests**: ✅
**Branch**: the PR is open; merge after every check is green.

### Agent Validation Status

- code-quality-analyzer (with security focus): 3/5 first. Leading-zero IPs and a key echo in one error path, among others, were fixed with tests; re-scored 4/5, and its three remaining minor points were fixed too (no values echoed in messages, reserved endpoint ranges, a warning when the record update fails). Two points are deferred into the PDR: a stale `up` record must be confirmed live (PR 2), and DNS must route through the tunnel (PR 3).

## 🚀 Next Session Priorities

1. PR 2 (#356): the session record readers, with OpenVPN behaviour byte-identical (golden test).
2. Then PR 3 (#357): setup, teardown and rollback, with the namespace lab.

## 📝 Startup Prompt for Next Session

Read CLAUDE.md to understand our workflow, then start WireGuard PR 2 (#356): the readers of vpn.state (PDR-WIREGUARD D1, D5, D8), OpenVPN only, behaviour unchanged.
**Immediate priority**: #356 (1 day).
**Context**: PR 1 (#355) merged: the parser and the session record writer.
**Reference docs**: docs/implementation/PDR-WIREGUARD-2026-12-16.md (D1 and the §3 table)
**Ready state**: master is clean; the WireGuard configs are in the repo's ignored `locations/` (mode 600).
**Expected scope**: PR 2 merged.

## 📚 Key Reference Documents

- PDR-WIREGUARD-2026-12-16.md; src/vpn-wireguard
