# 真实审计全案：TUN 把所有测量都染了一遍

> **脱敏说明**：本篇所有**测量值均为实机真实读数**；SSID、BSSID、MAC 地址、IP 地址、用户目录路径已替换为占位符。完整原始日志在 `%LOCALAPPDATA%\windows-network-ops\logs\net_audit_<timestamp>.log`。

- **环境**：Windows 11 开发机，Intel(R) Wi-Fi 6 AX200 160MHz，链路上行 865 Mbps，开了 TUN 分流（Meta Tunnel / clash-verge 系）
- **审计命令**：`powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\net-audit.ps1`
- **原则**：全流程只读，一个字节都没改。

---

## 阶段 0：预检与 4 代理平面

```text
Auto-Discovered Physical NICs -> Ethernet='以太网' | WLAN='WLAN 2'
IsAdmin: False

Plane 1 (TUN Adapters Up): Mihomo [Meta Tunnel]
Plane 2 (WinINET): ProxyEnable=0 | ProxyServer=127.0.0.1:7897
Plane 3 (WinHTTP): no proxy configured
Plane 4 (Env Proxy Vars): [User] none | [Machine] none
Active Proxy Processes: clash-verge, clash-verge-service, verge-mihomo
```

**读出来的三件事**：

1. 网卡名 `以太网` / `WLAN 2` 是**运行时动态发现**的——脚本里没有任何一行写死过它们，中文系统下照样跑通；
2. 代理不是一个而是**四个平面**：TUN 虚拟网卡是 `Up` 的、WinINET 里 `ProxyEnable=0` 但 `ProxyServer` 仍指向 `127.0.0.1:7897`、WinHTTP 没配、用户/系统环境变量干净。只看"系统代理开关"会得出"我没开代理"的错误结论；
3. `ProxyEnable=0` 却仍然有代理在跑——因为真正接管流量的是 **TUN 模式**。这一条决定了后面所有的读数该怎么解释。

## 阶段 1：Wi-Fi 深扫（BSS IE）

```text
SSID=<SSID> | BSSID=<BSSID> | 2.4GHz | Ch=6  | 20MHz  | -66dBm(78%) | WiFi6 | 11kvr=kv-
SSID=<SSID> | BSSID=<BSSID> | 5GHz   | Ch=44 | 160MHz | -67dBm(75%) | WiFi6 | 11kvr=kv-
SSID=<SSID> | BSSID=<BSSID> | 5GHz   | Ch=44 | 160MHz | -48dBm(89%) | WiFi6 | 11kvr=kv-
SSID=<SSID> | BSSID=<BSSID> | 2.4GHz | Ch=1  | 20MHz  | -50dBm(88%) | WiFi6 | 11kvr=kv-
```

同一个 AP 的两个频段同时在广播：**2.4 GHz 落在 Ch6 / 20 MHz**，5 GHz 落在 **Ch44 / 160 MHz**，最强的一个 5 GHz BSS 是 **-48 dBm**。只看"信号格数"的工具会给出一个介于两者之间的中间值，然后建议你"靠近路由器"——而真正的事实是：**当前连着的可能是带宽只有 1/11、信号还弱 18 dB 的那一个**。

`11kvr=kv-` 说明路由器开了 802.11k/v 的邻居报告与漫游辅助，漫游策略有优化空间（技能里的 `RoamMedium` / `RoamMedHigh` 就是给这一项用的）。

## 阶段 2：分流与 Fake-IP

```text
www.baidu.com    | A: 198.18.0.18 [Fake-IP]
www.taobao.com   | A: 198.18.1.229 [Fake-IP]
www.qq.com       | A: 198.18.1.230 [Fake-IP]
www.google.com   | A: 198.18.0.114 [Fake-IP]
github.com       | A: 198.18.0.133 [Fake-IP]
chatgpt.com      | A: 198.18.0.122 [Fake-IP]
DNS Identity -> whoami.akamai.net: 198.18.1.231
Outbound Domestic (--noproxy *): <IPv6> from <province> <ISP>
```

所有域名都落在 `198.18.0.0/15`——这是代理客户端的 **Fake-IP 段**，说明 DNS 解析结果不是真实地址，**"DNS 解析耗时"测的其实是本地代理进程的处理耗时**。这一步如果不先做，后面任何基于 DNS 的结论都是错的。

## 阶段 3：延迟、丢包、抖动（串行 30 包）

```text
SUMMARY <gateway>: Sent=30 Recv=29 Loss=3.33% Min=2ms Avg=2.76ms Max=4ms Jitter=0.29ms TTL=64
SUMMARY 1.1.1.1:   Sent=30 Recv=27 Loss=10%   Min=187ms Avg=228.85ms Max=263ms Jitter=20.88ms TTL=52
tracert -h 5 -d 1.1.1.1   -> 1 hop (224 / 212 / 210 ms) -> straight to 1.1.1.1
tracert -h 5 -d 223.5.5.5 -> 1 hop (* / 28 / 28 ms)
```

**这是本次审计最重要的三行**：

- 网关 **2.76 ms / 抖动 0.29 ms** —— 物理链路完全健康；
- 公网 `1.1.1.1` **228.85 ms / 丢包 10% / 抖动 20.88 ms** —— 看起来像"宽带烂到不能用"；
- 但 `tracert` **只有 1 跳**就到 `1.1.1.1` —— 真实公网不可能一跳直达。**ICMP 被 TUN 虚拟网卡接管了**，测到的是代理隧道的往返，不是宽带的往返。

所以正确的结论是：**不是宽带问题，是测量方法撞上了代理**。技能在这一步会自动打上 `TUN_ICMP_HIJACKED`，并要求做阶段 2 的 TUN-OFF 离线基线来对照——在关掉 TUN 的窗口里跑一次 `offline-baseline.ps1`，把日志留在 `%LOCALAPPDATA%\windows-network-ops\logs\offline_baseline_latest.log`，恢复 TUN 后再读，两组数一对，结论就闭合了。

## 阶段 4：DNS 串行基准（6 个解析器）

```text
[DefaultDNS (198.18.0.2)] Avg=43.89ms   <- Fake-IP resolver
[RouterDNS  (192.168.1.1)] Avg=11.12ms
[AliDNS     (223.5.5.5)] Avg=0.98ms
[DNSPod   (119.29.29.29)] Avg=0.89ms
[Cloudflare   (1.1.1.1)] Avg=0.87ms [FLAG: TUN_DNS_HIJACKED]
[GoogleDNS    (8.8.8.8)] Avg=1.02ms [FLAG: TUN_DNS_HIJACKED]
```

默认解析器 **43.89 ms**，公共解析器 **0.9 ms 量级**——差 **43 ms**，摊到每一次域名解析上就是每一次页面加载都要多等 43 ms。

这里有个反直觉的点值得写进黑名单：**看起来最快的两个（Cloudflare 0.87 ms、Google 1.02 ms）恰恰是被劫持的两个**。它们的"低延迟"来自 Fake-IP 本地应答，而不是真的连到了 Cloudflare 的 DNS。技能对这两项自动打 `TUN_DNS_HIJACKED` 标记，就是为了防止把它们当成"最优解"推荐给用户。

## 阶段 5：串行测速

```text
Download Cloudflare (50MB, 1-stream): http=000 bytes=0 time=5.05s => INVALID Mbps
Upload   Cloudflare (20MB):           http=000 bytes=0 time=5.01s => INVALID Mbps
Download Domestic   (48MB, 4-stream): ok=0/4 http=[000,000,000,000] bytes=0 => INVALID Mbps
Upload   Domestic   (20MB):           http=000 bytes=0 time=5.17s => INVALID Mbps
```

4 条流全部 `http=000`，字节数 0。**诚实的结论是"测速无效"，不是"你的宽带是 0 兆"**——很多排障工具在这里会直接把 0 当成带宽上限，然后建议你换宽带。

技能在这条上的规则是硬的：`000` / `302` / `500` 一律不作为带宽结论；单流被 CDN 限速时必须再跑一次 4 并发流；两条都失败就报 INVALID。

---

## 这次审计否定了三个错误结论

| 常见的错误结论 | 本次实测 | 真正的原因 |
|---|---|---|
| "宽带延迟 228 ms，运营商线路太差" | 网关 2.76 ms / 抖动 0.29 ms | TUN 接管了 ICMP，测的是隧道 |
| "Wi-Fi 信号不好，得靠近路由器" | 5GHz Ch44/160MHz **-48 dBm** 可用 | 可能连在 2.4GHz Ch6/20MHz 上 |
| "宽带只有 0 兆，换运营商吧" | 4 条流全部 `http=000` | 探针本身失败，结论无效 |

**留下的真实可执行项**：DNS 换公共解析器（省 ~43 ms/次）；确认当前连的是 5 GHz 160 MHz；TUN 关闭时做一次离线基线，才能拿到不含代理的公网延迟真值。
