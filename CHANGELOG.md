# Changelog

All notable changes to `windows-network-ops` are documented in this file.
Every release explains **why** changes were made, not just what changed.

## [1.0.0] - 2026-12-02

### Why This Release Exists
This skill had been running as a **local-only** directory under
`~/.gemini/config/skills/windows-network-ops` - it was never a repository, never
had a README, a license, a changelog or CI, and therefore could not be installed
by anyone else, could not be reviewed, and could not be found by the `skills.sh`
directory. Everything in it was built from repeated real Windows 11 network
failures (TUN-mode ICMP hijack masquerading as "the router is bad", a single
stream CDN cap masquerading as "the broadband is slow", a 2.4 GHz band
masquerading as "the Wi-Fi is weak"), and that hard-won knowledge was locked
inside one machine.

This release publishes it as a normal, installable Skill repo and fixes the
three defects that only surfaced when the skill was taken out of its author's
machine.

### Added
- **Public repository** `github.com/yuwen773/windows-network-ops` with the
  canonical `npx skills add yuwen773/windows-network-ops` install path, a
  `.claude-plugin/marketplace.json` manifest (so it is installable as a Claude
  Code plugin too), and a MIT `LICENSE`.
- **`README.md` / `README.en.md`**: the house-style entry page - one-line hook,
  "what problem this solves", install, trigger phrases, workflow and deliverable
  table, a differentiators table against generic network tools, the safety
  boundary, the file map, and how to verify it.
- **`CHANGELOG.md` / `.gitignore` / `tests/test-prompts.json`**: the release and
  regression scaffolding the sibling `windows-storage-ops` repo already had.
- **`.github/workflows/ci.yml`**: a Windows CI job that checks the born-ready
  file set, validates `SKILL.md` frontmatter, and runs the full PowerShell 5.1
  self-verification suite (AST parse, privacy scan, zero-argument Dry-Run
  smoke tests).
- **`tests/validate_frontmatter.py`**: a dependency-free frontmatter gate. The
  skill-creator validator only exists on the maintainer's machine, so a
  published repo must be able to check its own contract.
- **`demo/` + `assets/demo.gif`**: a redacted replay of a real audit session,
  rendered from a captured transcript so anyone can re-record it.
- **`scripts/build_skill.py` + a `package` CI job**: validates the skill
  payload and builds a distributable `windows-network-ops.skill` archive
  (SKILL.md + references/ + scripts/, repository furniture excluded). The
  package is attached to the release asset list for offline or intranet
  installs, and CI rebuilds it on every push so it can never drift from the
  source tree.

### Fixed
- **UTF-8 false failure in the verification gate**
  (`scripts/verify-skill.ps1`): `quick_validate.py` was invoked without a
  forced UTF-8 mode, so on a zh-CN Windows box Python decoded this UTF-8
  `SKILL.md` with the GBK code page and aborted with `UnicodeDecodeError` -
  the gate reported a broken skill on a perfectly healthy one. The validator is
  now launched with `-X utf8` and `PYTHONUTF8=1`, and it is looked up in both
  the `.agents` and `.claude` skill-creator roots instead of only the former.
- **Maintainer-private strings were published with the skill**
  (`scripts/verify-skill.ps1`): the privacy gate itself hardcoded the
  maintainer's real SSID, a gateway MAC fragment and a `C:\Users\<name>` path -
  so the file that was supposed to *prevent* leaks was carrying them into every
  clone. The gate now bans only publicly unsafe literals (private user paths,
  API keys, hardcoded MAC addresses) and reads machine-specific strings from an
  optional gitignored `.privacy-denylist.local`, which is how the sibling
  `windows-storage-ops` repo already solved the same problem.
- **The gate silently depended on the author's own machine**
  (`scripts/verify-skill.ps1`): the `-Action Switch -Name campus` Dry-Run
  check exited non-zero whenever a profile named `campus` did not exist, which
  is the case on every machine except the author's. The gate now seeds the
  profile fixture from the current state and retries once, so it verifies the
  script instead of verifying the environment.

### Security
- No credential, proxy-client secret, UUID or encrypted database content is
  read, printed or modified by any script; `HKCU` proxy cleanup runs before
  UAC elevation, never inside the elevated child process.
- Every mutation is Dry-Run by default, gated behind `-Execute -ConfirmedByUser`,
  logged, and accompanied by a generated `undo_<timestamp>.ps1` rollback script.

[1.0.0]: https://github.com/yuwen773/windows-network-ops/releases/tag/v1.0.0
