# Windows Network Diagnosis Playbook

Consult this reference during Stage 1–4 analysis to avoid false positives, decode L2/Mesh
topologies, disclose side effects, and format the final before/after report.

## 1. The 4-Plane Windows Proxy Surface

Always audit all 4 planes before attributing CLI failures or speed drops to the ISP or router:

| Plane | How to Check | Hidden Failure Mode |
| :--- | :--- | :--- |
| **1. TUN virtual NIC & routes** | `Get-NetAdapter`, `route print -4`, `Get-NetIPInterface` | Hijacks ICMP (`<1ms TTL=64`) and UDP:53; MTU mismatch (`9000` vs `1500`); IPv6 left on physical NIC without TUN IPv6 |
| **2. WinINET system proxy** | `HKCU:\...\Internet Settings` (`ProxyEnable`, `ProxyServer`) | Stale `ProxyEnable=1` breaks browsers/Electron apps when proxy exits |
| **3. WinHTTP proxy** | `netsh winhttp show proxy` | Affects Windows services / updates independently of WinINET |
| **4. Env vars (`*_proxy`)** | `[Environment]::GetEnvironmentVariable($k, "User" / "Machine")` | Redundant when TUN is ON (forces `curl`/`git`/`pip`/`npm` through local HTTP port); causes instant `0.6ms ECONNREFUSED` (`http=000`) when proxy is closed! |

**Rule**: For physical/direct `curl.exe` probes, always pass `--noproxy "*"` (and clear stale
process env vars when simulating a fresh shell after cleaning User env vars).

## 2. TUN Distortion & False-Positive Rules

Never conclude a router/ISP fault from TUN-ON data if any distortion signature matches:

| Observation (TUN ON) | Distortion Signature | Required Verification |
| :--- | :--- | :--- |
| `ping 1.1.1.1` < 2ms, `TTL=64` | `TUN_ICMP_HIJACKED` (local virtual stack responds) | Run `offline-baseline.ps1` with TUN OFF |
| `tracert 1.1.1.1` hop 1 = `1.1.1.1` `<1ms` | `TUN_TRACE_HIJACKED` (hides multi-NAT & real hops) | Run `offline-baseline.ps1` with TUN OFF |
| `1.1.1.1` / `8.8.8.8` DNS < 5ms returning domestic CDN IPs | `TUN_DNS_HIJACKED` (port 53 intercepted + cached) | Run `offline-baseline.ps1` with TUN OFF |
| `192.168.1.1` DNS times out (11s) or gateway ping spikes to 100ms+ | Possible TUN/NIC conflict rather than dead router DNS | Verify in TUN-OFF baseline before blaming router DNS |
| `whoami.akamai.net` returns local ISP DNS while `o-o.myaddr.l.google.com` returns proxy ECS | Blacklist (GFW-list) DNS leak on unlisted foreign domains | Check proxy client routing mode (GFW blacklist vs Bypass-CN whitelist) |

## 3. L2 Topology & Mesh Backhaul Forensics

Cross-reference `arp -a` MAC addresses against `WlanScan` BSSIDs (same OUI / nearby last byte):

- **Wired Ethernet ping to gateway (`192.168.x.1`)**:
  - `<1 ms` (max 1–2 ms): True full-wired path to main gateway.
  - **`2–5 ms` constant baseline** on a wired PC plugged into a sub-router: Strong indicator
    the sub-router's wired uplink is disconnected/broken (dead switch port, bad RJ45 crimp,
    loose wall jack) and **silently fell back to 5GHz wireless Mesh backhaul**, or passes
    through a degraded 100M hub.
- **True Mesh vs Naive Same-SSID Repeater**:
  - True Mesh / EasyMesh: Beacons advertise `802.11k` and/or `802.11v` (`11kvr`), paired
    hidden backhaul BSSIDs appear on the same 5GHz channel, and nodes coordinate roaming.
  - Note: When `WLAN` is disconnected, `netsh wlan show networks mode=bssid` may show only
    cached profiles; trigger `WlanScan` via `wlanapi.dll`, and note that distant 2.4GHz
    BSSIDs may only fully populate when the Wi-Fi radio is active.
- **Multi-NAT Check (`tracert`)**:
  - Hop 1 `192.168.x.1` -> Hop 2 `100.64.0.0/10` (ISP CGNAT) = **NO home multi-NAT** (normal).
  - Hop 1 `192.168.3.1` -> Hop 2 `192.168.1.1` = **Double NAT inside home** (sub-router in Router mode instead of Bridge/AP mode).

## 4. PowerShell 5.1 & Binary-Safe Gotchas

- Never pipe `Get-NetIPConfiguration` straight into `Format-List` for Gateway/DNS (outputs
  unreadable `MSFT_NetRoute` / `MSFT_DNSClientServerAddress` CIM wrappers). Always query
  `Get-NetIPAddress`, `Get-NetRoute`, and `Get-DnsClientServerAddress` explicitly.
- Wrap dynamic collections in `@(...)` before `.Count` or indexing.
- Never `Get-Content` unknown `.log`/`.db` files blindly; call `Test-IsBinaryFile` (from
  `scripts/net-common.ps1`) to detect NUL (`0x00`) or high non-printable byte ratios and
  skip encrypted/binary logs cleanly.
- Never clear User `HKCU` `*_proxy` env vars AFTER `Start-Process -Verb RunAs` elevation:
  on corporate/lab PCs where the UAC admin account differs from the logged-in user, that
  wipes the wrong account's `HKCU`. Always clean User env vars in the current user process
  BEFORE elevating.
- Never hardcode localized NIC names (e.g. `"Ethernet"` / `"Wi-Fi"` or CJK equivalents) or
  localized `DisplayValue` strings in profiles; use `Get-PhysicalNetworkAdapters` and
  semantic property resolution (`Resolve-NicPropertyDisplayValue`).
- Single-stream domestic CDN downloads (e.g. `dldir1v6.qq.com`) often cap individual TCP
  streams at ~20–25 Mbps; use `Invoke-ParallelCurlDownload` (4 streams) or an installed
  `speedtest`/`librespeed-cli` binary before concluding broadband is throttled.
- When changing multiple `Ethernet` advanced properties, pass `-NoRestart` to all but the
  final property so the link only drops once (and warn that Windows may auto-connect `WLAN`
  during the 2-second Ethernet bounce).

## 5. Side-Effect Disclosure Checklist

Always warn the user upfront before applying or recommending these changes:

- **Deleting `http_proxy`/`https_proxy`/`all_proxy` env vars**: CLI tools (`git`/`pip`/`curl`)
  rely on TUN or explicit per-shell proxy; if TUN is ever disabled in favor of port-only
  proxy, CLI tools won't auto-proxy unless re-enabled.
- **Switching physical DNS to `223.5.5.5` + `119.29.29.29`**: Router-local hostnames (e.g.,
  `e.home`, `nas.local`) require direct IP access.
- **Disabling Ethernet `GigaLite` / `EnableGreenEthernet` / `*FlowControl`**: Negligible
  milliwatt standby power increase; brief 2–3s link reset (may trigger Wi-Fi auto-connect).
- **Setting WLAN `RoamingPreferredBandType` to 5GHz Preferred**: At extreme multi-wall
  edge locations, PC clings to weak 5GHz longer instead of dropping early to 2.4GHz.
- **Reducing 5GHz channel width `160MHz -> 80MHz`**: Halves max PHY link rate (`2400 ->
  1200 Mbps`, harmless for `<= 1000 Mbps` broadband), improves SNR by +3 dB and avoids DFS
  radar eviction on wireless backhaul.
- **Switching proxy routing from GFW Blacklist to Bypass-CN Whitelist**: Eliminates foreign
  DNS leaks, but rare unlisted domestic/campus sites must be added to direct-domain rules.

## 6. Mandatory 9-Metric Before vs After Table

Every final comparison report MUST include all 9 rows (marking TUN-ON vs TUN-OFF clearly):

1. 有线 / 无线协商速率 (Wired / Wireless LinkSpeed)
2. 下载速度 (Download speed — note endpoint & stream type)
3. 上传速度 (Upload speed — note endpoint)
4. 平均延迟 (Average latency — gateway & `1.1.1.1`)
5. 抖动 (Jitter — mean consecutive `|RTT_i - RTT_{i-1}|`)
6. 丢包率 (Packet loss %)
7. 信道 (2.4GHz & 5GHz channels)
8. 信道宽度 (2.4GHz & 5GHz channel width in MHz)
9. DNS 耗时 (Default DNS & fastest public DNS in ms)
