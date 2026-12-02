<sub>🌐 <a href="README.md">中文</a> · <b>English</b></sub>

<div align="center">

# Windows Network Ops | windows-network-ops

> *"My internet is slow" is a conclusion, not a cause. The real culprit is usually hiding in four proxy planes: TUN hijacked your ICMP, your DNS resolver takes the scenic route, the speedtest hit a single-stream CDN cap — or you are simply on 2.4 GHz.*

[![Agent Skills](https://img.shields.io/badge/Agent%20Skills-windows--network--ops-blueviolet)](SKILL.md)
[![skills.sh](https://skills.sh/b/yuwen773/windows-network-ops)](https://skills.sh/yuwen773/windows-network-ops)
[![Windows CI](https://github.com/yuwen773/windows-network-ops/actions/workflows/ci.yml/badge.svg)](https://github.com/yuwen773/windows-network-ops/actions/workflows/ci.yml)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%7C%2011-blue)](SKILL.md)
[![Runtime](https://img.shields.io/badge/Runtime-Antigravity%20%7C%20Claude%20Code%20%7C%20Codex%20%7C%20Cursor-10b981)](SKILL.md)
[![Zero API](https://img.shields.io/badge/API%20Key-Zero%20Required-brightgreen)](SKILL.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**An end-to-end Windows 10/11 network diagnosis skill: a strictly serial read-only audit (all 4 proxy planes, Wi-Fi channel analysis, TUN split-routing, latency/loss/jitter, a 6-resolver DNS benchmark and a serial speedtest), an offline TUN-OFF baseline to tell a real bottleneck from a hijacked measurement, then logged, authorization-gated, fully reversible PowerShell tuning and multi-environment profile switching.**

[Real case](#real-case-redacted) · [Quick start](#quick-start) · [Triggers](#triggers) · [Differences](#how-it-differs-from-generic-network-tools) · [Safety](#safety-boundaries) · [Verification](#verification-and-testing)

</div>

---

<img src="assets/demo.gif" alt="windows-network-ops live demo" width="100%" />
<sub>Redacted replay of a real read-only audit (4 proxy planes → Wi-Fi BSS IE scan → Fake-IP split-routing detection → serial latency/loss/jitter → DNS benchmark → TUN hijack flags). Re-renderable from <a href="demo/captured_session.json">demo/captured_session.json</a> with <a href="demo/render_demo_gif.py">demo/render_demo_gif.py</a>.</sub>

---

## What problem it solves

On Windows, the symptom you see and the real cause are usually three layers apart:

- **"200 ms latency and packet loss"** — the gateway is actually 2.76 ms; a TUN virtual adapter is hijacking ICMP, so you measured the proxy tunnel, not the broadband;
- **"pages load slowly"** — DNS resolution is going the scenic route at 43.89 ms while a public resolver answers in 0.98 ms;
- **"my broadband is 10 Mbps"** — the speedtest server caps single streams and answers `http=000`; treating that as a bandwidth ceiling is self-deception;
- **"my Wi-Fi signal is bad"** — the client is on 2.4 GHz, channel 6, 20 MHz wide, while the same AP offers 5 GHz at 160 MHz right next to it.

**Windows Network Ops** turns that whole chain of reasoning into a repeatable loop: **strictly serial read-only audit → TUN-hijack detection → offline baseline comparison → dry-run / authorize / log / roll back → a mandatory 9-metric before-vs-after table.** Zero API keys, native PowerShell 5.1, and every adapter is discovered at runtime.

---

## Real case (redacted)

One full 5-stage audit on a Windows 11 workstation running a TUN-based split-routing client (full transcript: [examples/real-audit-case.md](examples/real-audit-case.md)):

| Measurement | Reading | Verdict |
|---|---:|---|
| Gateway latency (30 pkts) | Avg **2.76 ms**, jitter 0.29 ms | physical link is healthy |
| Public ping to 1.1.1.1 (30 pkts) | Avg **228.85 ms**, loss 10%, jitter 20.88 ms | **hijacked** — `tracert` reaches it in a single hop |
| Default DNS resolver | Avg **43.89 ms** | Fake-IP resolver inside `198.18.0.0/15` |
| Public resolvers (AliDNS / DNSPod) | Avg **0.98 / 0.89 ms** | ~43 ms saved on every lookup |
| Wi-Fi | 2.4 GHz **Ch6 / 20 MHz / -66 dBm** ‖ 5 GHz **Ch44 / 160 MHz / -48 dBm** | an 11x bandwidth gap and an 18 dB signal gap |
| Speedtest | `http=000` on all 4 streams | **INVALID**, not "0 Mbps" |

The audit **refuted three wrong conclusions**: the broadband is not slow, the router is not broken, and the Wi-Fi is not weak.

---

## Quick start

```bash
# One-line install via the skills CLI
npx skills add yuwen773/windows-network-ops

# Or clone it into your agent's skills directory
# Claude Code: ~/.claude/skills/windows-network-ops
# Antigravity: ~/.gemini/config/skills/windows-network-ops
git clone https://github.com/yuwen773/windows-network-ops ~/.claude/skills/windows-network-ops

# Or grab the .skill package attached to the release (offline / intranet)
# unzip windows-network-ops.skill into your skills directory
```

Then say this to your agent:

```text
Run a full read-only network audit with the Windows Network Ops skill. Change nothing, and show me latency, loss, jitter, DNS and the Wi-Fi channel. When you are done, give me options to choose from.
```

---

## Triggers

- "Check why this machine's network is slow"
- "Latency is high and I'm dropping packets — is it my ISP?"
- "My Wi-Fi signal is terrible, am I on 2.4 GHz?"
- "Is my DNS resolution taking a detour?"
- "Are these latency numbers even valid with my proxy client running?"
- "Save this network as a profile so I can switch when I get to the lab"
- "Mesh roaming is too aggressive — check the channel and 802.11k/v/r"

---

## How it differs from generic network tools

| Dimension | Generic network tools / skills | Windows Network Ops |
|---|---|---|
| Measurement discipline | Runs ping, DNS and speedtest concurrently | **Strictly serial**, with a 1-second gap — concurrency is on the blacklist |
| Proxy visibility | Looks at the default gateway | Audits **all 4 proxy planes** (TUN / WinINET / WinHTTP / `*_proxy` env vars) |
| Hijacked readings | Reports the tunnel's 228 ms as your latency | Auto-flags `TUN_ICMP_HIJACKED` / `TUN_DNS_HIJACKED` and demands a **TUN-OFF baseline** |
| DNS benchmark | Tests one resolver, or silently rewrites your config | **6 resolvers, serial**, with a timeout circuit breaker and Fake-IP band detection |
| Wi-Fi depth | Signal-strength percentage | Native `WlanScan` BSS IE: band, channel, **20/40/80/160 MHz width**, RSSI, **802.11k/v/r** |
| Speedtest honesty | Treats HTTP `000` / `302` / a single-stream cap as the ceiling | Validates HTTP status, runs **1-stream and 4-stream**, reports INVALID when it is invalid |
| Portability | Hardcodes `以太网` / `WLAN 2` | **Runtime adapter discovery**, zero hardcoded adapter names or locales |
| Reversibility | Edits the registry and forgets | Dry-Run by default, dual-switch authorization gate, `undo_<timestamp>.ps1` for every change |
| Multi-environment | Edit DNS by hand | `home` / `campus` / `lab` profiles, auto-switched by gateway MAC or SSID, with rollback |

---

## Safety boundaries

- **The audit is strictly read-only**: no NIC, DNS, env var, service or proxy change; no credential, UUID or encrypted database content is read or printed.
- **Code-level authorization gate**: `apply-net-tweaks.ps1` and `net-profile.ps1` default to `-DryRun` and refuse to run without `-Execute -ConfirmedByUser`. An inquisitive question ("is that ok then?") is not authorization.
- **Logged and reversible**: every mutation is logged under `%LOCALAPPDATA%\windows-network-ops\logs\` and paired with a generated `undo_<timestamp>.ps1`.
- **Privilege boundary**: user-scoped `HKCU` proxy cleanup happens **before** UAC elevation, never inside the elevated child process.
- **Blacklist**: no concurrent probes, no hardcoded localized adapter names, no physical probe without `--noproxy "*"`, and `000`/`302`/`500` are never reported as a bandwidth ceiling.

---

## File map

```text
windows-network-ops/
├── SKILL.md                           # 5-stage workflow, serial discipline, auth gate, blacklist
├── README.md / README.en.md           # This page
├── CHANGELOG.md / LICENSE             # Release narrative + MIT license
├── .claude-plugin/marketplace.json    # Claude Code plugin manifest
├── .github/workflows/ci.yml           # Windows CI: born-ready files, frontmatter, self-check
├── assets/demo.gif                    # Redacted real-session replay
├── demo/                              # captured_session.json + render_demo_gif.py
├── references/diagnosis-playbook.md   # Bottleneck classification, L2/Mesh decoding, 9-metric table
├── scripts/                           # net-audit, net-common, apply-net-tweaks, net-profile,
│                                      # offline-baseline, verify-skill, build_skill (PowerShell 5.1 / Python)
├── examples/real-audit-case.md        # Full redacted real-world case
└── tests/                             # test-prompts.json + validate_frontmatter.py
```

---

## Verification and testing

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify-skill.ps1
```

The gate checks: `SKILL.md` frontmatter validity (forced UTF-8, so a zh-CN code page cannot cause a false failure), **PowerShell 5.1 AST parsing** of every script, a **privacy scan** (private paths, API keys, hardcoded MACs; machine-specific strings live in the gitignored `.privacy-denylist.local`), and **zero-argument Dry-Run smoke tests** proving the adapter discovery really needs no adapter arguments.

---

## License

[MIT](LICENSE)
