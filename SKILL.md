---
name: windows-network-ops
description: >-
  Windows 10/11 network, Wi-Fi/Mesh, TUN/proxy split-routing, DNS, and latency/speed
  diagnostician, reversible tuner, and multi-environment profile switcher. Workflow:
  (1) serial read-only audit across all 4 proxy planes (TUN, WinINET, WinHTTP, *_proxy
  env vars), WlanScan BSS IE (width & 802.11k/v/r), L2 ARP, ping/tracert, DNS, and
  --noproxy speedtest; (2) offline logged TUN-OFF baseline when TUN hijacks probes or
  disconnects the AI session; (3) dry-run + UAC-gated reversible tweaks with undo
  rollback; (4) 9-metric before/after table; (5) multi-env profile save/switch/auto.
  Triggers: 网络诊断, 网络调优, 网速慢, 延迟高, 抖动, 丢包, Wi-Fi信道, Mesh排查,
  有线回程, TUN分流, DNS泄露, DNS测速, 路由器优化, 切换网络环境, 网络场景切换,
  校园网模式, 实验室网络, diagnose Windows network, TUN split routing, switch network profile.
  Do NOT use for Linux/macOS servers, cloud VPC/firewall architecture, or app HTTP code.
---

# Windows Network Ops

Evidence-first, strictly-serial Windows 10/11 network diagnostics, reversible tuning, and
multi-environment profile switching. All scripts dynamically discover physical NICs via
[net-common.ps1](./scripts/net-common.ps1) (zero hardcoded adapter names or OS locales).

## Non-Negotiable Execution Rules

1. **Strict Serial Execution**: Run ping, traceroute, DNS benchmarks, and speedtests one
   after another with a 1-second gap. Concurrent probes cross-contaminate RTT and throughput.
2. **Read-Only Discovery & Interactive Authorization Gate**: Audit first without mutating
   NIC settings, DNS, env vars, services, or proxy configs. Before executing changes, present
   ranked bottlenecks, Dry-Run preview, and side effects; use the host runtime's structured
   choice tool (`ask_question` / `AskUserQuestion`) when choosing tweaks or profiles, and
   execute only after explicit imperative approval.
3. **4-Plane Proxy Audit & TUN-Distortion Guard**: Inspect all 4 Windows proxy planes
   (TUN adapter/routes, WinINET registry, WinHTTP, User+Machine `*_proxy` env vars). Never
   blame router DNS, gateway jitter, or multi-NAT on TUN-ON data when TUN hijacks ICMP or
   UDP:53—verify with an offline TUN-OFF baseline first.
4. **Offline Baseline for TUN-Dependent Sessions**: When disabling TUN would cut off the
   user's connection to the AI agent, hand the user [offline-baseline.ps1](./scripts/offline-baseline.ps1)
   to run locally while TUN is off, then read the saved log once TUN is restored.
5. **Logged & Reversible Mutations**: Apply PC-side tweaks exclusively through
   [apply-net-tweaks.ps1](./scripts/apply-net-tweaks.ps1) or
   [net-profile.ps1](./scripts/net-profile.ps1) (Dry-Run default; `-Execute -ConfirmedByUser`
   after approval). User-scoped `HKCU` proxy cleanup runs BEFORE `RunAs` UAC elevation, and
   every run writes a timestamped `undo_*.ps1` rollback script.

## 5-Stage Workflow

Resolve `<SKILL_DIR>` to the directory containing this `SKILL.md`.

### Stage 1: Strictly-Serial Read-Only Audit

Run [net-audit.ps1](./scripts/net-audit.ps1) (use `-SkipSpeedtest` for rapid triage):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<SKILL_DIR>\scripts\net-audit.ps1"
```

Serially collects:
- **Preflight**: `IsAdmin`, auto-discovered physical Ethernet/WLAN, all 4 proxy planes,
  unwrapped IPv4/IPv6/Gateway/DNS strings, `arp -a` L2 MAC map, active proxy processes.
- **Physical & Wi-Fi**: Wired/WLAN `LinkSpeed`, NIC properties, and native `wlanapi.dll`
  `WlanScan` BSS IEs (SSID, BSSID, band, channel, width `20/40/80/160MHz`, RSSI, `11k/v/r`).
- **TUN & Split-Routing**: Domestic vs foreign A/AAAA (Fake-IP check), DNS identity
  (`whoami.akamai.net`, `o-o.myaddr.l.google.com`), outbound IPv4 (`--noproxy "*"`).
- **Latency & Route**: 30-packet gateway ping, 30-packet `1.1.1.1` ping (auto-flags
  `TUN_ICMP_HIJACKED`), and 5-hop `tracert` (`1.1.1.1` & `223.5.5.5`).
- **DNS Benchmark**: 6 DNS servers with timeout circuit breaker (`DNS_TIMEOUT_FASTFAIL`
  skips redundant timeouts) and `TUN_DNS_HIJACKED` auto-flag.
- **Speedtest**: Serial download then upload (`--noproxy "*"`, 4-stream parallel HTTP
  Range download to avoid single-stream CDN throttling, strict HTTP status validation).

Load [diagnosis-playbook.md](./references/diagnosis-playbook.md) to classify bottlenecks,
decode L2 ARP/Mesh backhaul anomalies, and disclose side effects.

### Stage 2: Offline TUN-OFF Physical Baseline

If Stage 1 flags `TUN_ICMP_HIJACKED`, `TUN_DNS_HIJACKED`, or `DNS_TIMEOUT_FASTFAIL` on
the router gateway:
1. Give the user the offline command to run while TUN is off:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<SKILL_DIR>\scripts\offline-baseline.ps1"
   ```
2. After the user re-enables TUN, read `%LOCALAPPDATA%\windows-network-ops\logs\offline_baseline_latest.log`.
3. Cross-check TUN-ON vs TUN-OFF before declaring any router, DNS, or cable fault.

### Stage 3: Two-Column Remediation Plan & Reversible Execution

Present ranked bottlenecks in two columns with upfront side-effect warnings:
- **PC-side changes**: Run [apply-net-tweaks.ps1](./scripts/apply-net-tweaks.ps1) in
  Dry-Run preview first; after approval, run with `-Execute -ConfirmedByUser` and verify
  `%LOCALAPPDATA%\windows-network-ops\logs\apply_tweaks_latest.log` + undo script path.
  Warn that Ethernet tuning triggers a 2–3s link bounce (Windows may auto-connect WLAN).
- **Router/hardware changes**: Ask for router models, ISP bandwidth, and physical wiring
  before giving exact admin-UI menu paths.

### Stage 4: Full Serial Re-Test & 9-Metric Comparison Table

Re-run Stage 1 (and Stage 2 when physical baseline changed) strictly serially and deliver
the mandatory 9-metric Before vs After table in [diagnosis-playbook.md](./references/diagnosis-playbook.md):
1. Wired / Wireless LinkSpeed | 2. Download speed | 3. Upload speed | 4. Average latency |
5. Jitter | 6. Packet loss rate | 7. Channel | 8. Channel width | 9. DNS latency.

### Stage 5: Multi-Environment Profile Switching (`home` / `campus` / `lab`)

Hardware-level Ethernet power/flow-control tweaks stay global; per-environment DNS (Static
vs DHCP for captive portals/intranet), IP mode, and locale-independent semantic WLAN
tuning (`5GHz`, `RoamMedium`, `RoamMedHigh`) live in `%LOCALAPPDATA%\windows-network-ops\profiles\*.json`
managed by [net-profile.ps1](./scripts/net-profile.ps1):

- **Inspect profiles & live match**: `-Action List` / `-Action Status`
- **Snapshot a newly tuned environment**: `-Action Save -Name <env> -AddCurrentMatchers`
- **Preview / switch environment**: `-Action Switch -Name <env>` (Dry-Run default; add
  `-Execute -ConfirmedByUser` after approval — clears DNS cache + generates `undo_*.ps1`)
- **Auto-detect by Gateway MAC or SSID**: `-Action Auto` (supports wildcards like `Campus-*`)

## Anti-Pattern Blacklist (Never Do These)

- Never run ping, traceroute, DNS, and speedtest concurrently.
- Never hardcode OS-localized adapter names or localized property strings inside scripts.
- Never run `curl` physical probes without `--noproxy "*"` or ignore User/Machine `*_proxy` env vars.
- Never clean User `HKCU` proxy env vars inside an elevated UAC child process (clean before `RunAs`).
- Never pipe raw `Get-NetIPConfiguration` into `Format-List` for Gateway/DNS in PowerShell 5.1.
- Never `Get-Content` unknown log files without `Test-IsBinaryFile` check first.
- Never edit proxy clients' encrypted binary databases directly or print credentials/UUIDs.
- Never treat HTTP `000`/`302`/`500` or single-stream CDN caps as true broadband ceilings.

## Self-Verification Gate

After modifying any file in this skill, run [verify-skill.ps1](./scripts/verify-skill.ps1)
(AST syntax, zero-hardcode/privacy scan, zero-arg Dry-Run, and `quick_validate.py`) before
keeping changes.
