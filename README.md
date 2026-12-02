<sub>🌐 <b>中文</b> · <a href="README.en.md">English</a></sub>

<div align="center">

# 网络诊断大师 | windows-network-ops

> *「网速慢」是结论，不是原因。真正的元凶通常藏在四个代理平面里：TUN 把 ICMP 劫持了、DNS 解析绕了远路、单线程测速撞上了 CDN 的并发上限，或者你连的根本是 2.4 GHz。*

[![Agent Skills](https://img.shields.io/badge/Agent%20Skills-windows--network--ops-blueviolet)](SKILL.md)
[![skills.sh](https://skills.sh/b/yuwen773/windows-network-ops)](https://skills.sh/yuwen773/windows-network-ops)
[![Windows CI](https://github.com/yuwen773/windows-network-ops/actions/workflows/ci.yml/badge.svg)](https://github.com/yuwen773/windows-network-ops/actions/workflows/ci.yml)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%7C%2011-blue)](SKILL.md)
[![Runtime](https://img.shields.io/badge/Runtime-Antigravity%20%7C%20Claude%20Code%20%7C%20Codex%20%7C%20Cursor-10b981)](SKILL.md)
[![Zero API](https://img.shields.io/badge/API%20Key-Zero%20Required-brightgreen)](SKILL.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**面向 Windows 10/11 的全链路网络诊断 Skill：先严格串行只读体检（4 个代理平面 + Wi-Fi 信道 + TUN 分流 + 延迟/丢包/抖动 + DNS 基准 + 串行测速），再在**离线 TUN-OFF 基线**对照下定位真凶，最后用带日志、强制授权门、自动生成回滚脚本的 PowerShell 引擎做可逆调优与多网络环境切换。**

[真实战绩](#真实战绩脱敏实测) · [快速开始](#快速开始) · [触发方式](#触发方式) · [它和同类有什么不同](#它和同类有什么不同) · [安全边界](#安全边界) · [验证与测试](#验证与测试)

</div>

---

<img src="assets/demo.gif" alt="windows-network-ops live demo" width="100%" />
<sub>实机沙箱录制回放（4 代理平面审计 → Wi-Fi 信道扫描 → Fake-IP 分流识别 → 串行延迟/丢包/抖动 → DNS 基准 → TUN 劫持标记），可由 <a href="demo/render_demo_gif.py">demo/render_demo_gif.py</a> 从 <a href="demo/captured_session.json">demo/captured_session.json</a> 一键重渲染。</sub>

---

## 它解决什么问题

Windows 上的网络问题，90% 的时候你看到的现象和真正的原因隔着三层：

- **"延迟 200ms、还丢包"** —— 其实网关只有 2.7ms，是 TUN 虚拟网卡把 ICMP 劫持了，测的是代理隧道不是物理链路；
- **"网页打开慢"** —— 其实 DNS 走了 43ms 的绕路解析，换成 0.98ms 的公共 DNS 立刻改善；
- **"宽带只有 10 兆"** —— 其实测速服务器单线程限速，HTTP 状态还是 `000`，把它当成带宽上限就是纯属自欺欺人；
- **"Wi-Fi 信号不好"** —— 其实设备连的是 2.4GHz、信道 6、20MHz 宽，而同一个 AP 的 5GHz 160MHz 在旁边。

**网络诊断大师**把这一整套判断过程封进了 **严格串行只读体检 → TUN 劫持识别 → 离线基线对照 → 预演/授权/留痕/可回滚执行 → 9 指标前后对比表** 的标准闭环里，**零 API Key、全原生 PowerShell 5.1、网卡名全动态发现**，开箱即用。

---

## 真实战绩（脱敏实测）

在一台开着 TUN 分流的 Windows 11 开发机上跑完完整 5 阶段闭环（完整脱敏过程见 [examples/real-audit-case.md](examples/real-audit-case.md)）：

| 实测指标 | 审计原始读数 | 诊断结论 | 真实原因 |
|---|---:|---|---|
| **网关延迟（192.168.1.1，30 包）** | Avg 2.76ms / Jitter 0.29ms / Loss 3.33% | 物理链路**正常** | — |
| **公网 ping（1.1.1.1，30 包）** | Avg 228.85ms / Jitter 20.88ms / **Loss 10%** | **测量被劫持，不代表真实延迟** | `tracert` 只 1 跳直达 → TUN 虚拟网卡接管了 ICMP |
| **DNS 解析（默认 DNS）** | Avg **43.89ms** | 绕路解析 | 默认 DNS 落在 Fake-IP 段 `198.18.0.2` |
| **DNS 解析（路由器 DNS）** | Avg **11.12ms** | 仍偏慢 | 运营商递归链路长 |
| **DNS 解析（AliDNS / DNSPod）** | Avg **0.98ms / 0.89ms** | **可作为调优目标** | 直连路径最短 |
| **Fake-IP 分流识别** | baidu / taobao / qq / google / github / chatgpt 全部落在 `198.18.x.x` | TUN Fake-IP 模式生效 | DNS 与分流规则由代理客户端接管 |
| **TUN 劫持标记** | `TUN_ICMP_HIJACKED` + `TUN_DNS_HIJACKED` | 审计自动打标 | 云flare / GoogleDNS 均被打上劫持标记 |
| **Wi-Fi 信道** | 2.4GHz **Ch6 / 20MHz / -66dBm** ‖ 5GHz **Ch44 / 160MHz / -48dBm** | 存在 11 倍可用带宽差 | 同 AP 双频并存，2.4GHz 远端 BSS 信号弱 18dB |
| **串行测速** | `http=000` → 判定 **INVALID** | **不把 000/302/500 当成带宽上限** | 严格校验 HTTP 状态，1-stream 与 4-stream 均失败时诚实报"无效" |

> 这套读数的价值在于**它否定了三个错误结论**：不是宽带不够、不是路由器烂、也不是 Wi-Fi 信号差。

---

## 快速开始

### 安装（跨 Agent Runtime 通用）

```bash
# 方式 1：通过 skills CLI 一行安装
npx skills add yuwen773/windows-network-ops

# 方式 2：手动克隆到你的 Agent 全局或项目 Skills 目录
# Claude Code: ~/.claude/skills/windows-network-ops
# Antigravity: ~/.gemini/config/skills/windows-network-ops
# 项目通用:    .agents/skills/windows-network-ops
git clone https://github.com/yuwen773/windows-network-ops ~/.claude/skills/windows-network-ops

# 方式 3：下载 release 里的 .skill 包（离线环境 / 内网分发）
# 把 windows-network-ops.skill 解压到你的 Skills 目录即可
```

装完后，直接对你的 Agent 说这**第一句话**：

```text
用网络诊断大师帮我做一次完整的只读网络体检，先别改任何设置，我要看延迟、丢包、抖动、DNS 和 Wi-Fi 信道，测完用选项让我挑要调优的项目。
```

---

## 触发方式

以下真实自然语言均可触发本 Skill：
- “帮我查一下这台电脑的网络到底哪里慢”
- “网速忽快忽慢，延迟高还丢包，是家里宽带的问题吗”
- “Wi-Fi 信号很差，看看是不是连到 2.4G 了”
- “查一下 DNS 解析是不是走了绕路”
- “TUN 开着的时候测出来的延迟准吗”
- “把家里网络存成一个 profile，我到实验室直接切过去”
- “Mesh 漫游太频繁，帮我看看信道和 802.11k/v/r”
- “路由器该优化还是电脑该优化？”

---

## 工作流与交付物

| 阶段 | 核心能力 | 交互与产物 |
|---|---|---|
| **1. 严格串行只读体检** | `net-audit.ps1` 原生多线程探测 4 个代理平面（TUN/WinINET/WinHTTP/`*_proxy` 环境变量）、`wlanapi.dll` 原生 `WlanScan` 信道与 11k/v/r、`arp -a` L2 表、Fake-IP 分流识别、30 包串行 ping + 5 跳 tracert、6 DNS 串行基准、`--noproxy` 串行测速 | 结构化审计报告 + 命中的瓶颈排序（**绝对零修改**） |
| **2. TUN 劫持识别与离线基线** | 命中 `TUN_ICMP_HIJACKED` / `TUN_DNS_HIJACKED` 时，把 `offline-baseline.ps1` 交给用户在**关掉 TUN** 时本地跑一次，恢复后读日志对照 | TUN-ON vs TUN-OFF 对照结论，杜绝"把隧道延迟算成宽带延迟" |
| **3. 两栏可逆调优方案** | PC 侧改动走 `apply-net-tweaks.ps1`：先 Dry-Run 预演，授权后 `-Execute -ConfirmedByUser`，全程日志 + 自动生成 `undo_<timestamp>.ps1`；路由器侧改动先问型号、带宽与接线再给菜单路径 | 明确的副作用预告（以太网调优有 2–3 秒链路抖动） |
| **4. 串行复测与 9 指标对比表** | 严格串行复跑体检（必要时加离线基线），交付强制 9 指标前后对比 | 链路速率 / 下载 / 上传 / 平均延迟 / 抖动 / 丢包 / 信道 / 信道宽度 / DNS 延迟 |
| **5. 多网络环境切换** | `net-profile.ps1` 管理 `home` / `campus` / `lab`：按网关 MAC 或 SSID（含 `Campus-*` 通配）自动匹配，切换时清 DNS 缓存并生成回滚脚本 | `%LOCALAPPDATA%\windows-network-ops\profiles\*.json` 可读可审的环境档案 |

---

## 它和同类有什么不同

| 维度 | 常见网络排障 Skill / 工具 | 网络诊断大师 (`windows-network-ops`) |
|---|---|---|
| **测量纪律** | 并发跑 ping/测速/DNS，结果互相污染 | **强制严格串行**（1 秒间隔），并把串行写进黑名单 |
| **代理视角** | 只看网卡默认网关 | **4 个代理平面全审**（TUN/WinINET/WinHTTP/`*_proxy` 环境变量），先判定测的是不是隧道 |
| **被劫持的测量** | 把被 TUN 劫持的 228ms 当成真实延迟 | 自动打 `TUN_ICMP_HIJACKED` / `TUN_DNS_HIJACKED`，并提供 **TUN-OFF 离线基线**做对照 |
| **DNS 基准** | 只测一个 DNS，或直接改配置 | **6 个 DNS 串行基准** + 超时熔断 + Fake-IP 段识别（`198.18.0.0/15`） |
| **Wi-Fi 深度** | 只看信号强度百分比 | 原生 `WlanScan` 读 **BSS IE**：频段/信道/**20-40-80-160MHz 宽度**/RSSI/**802.11k/v/r** |
| **测速诚实性** | 把 HTTP `000` / `302` / 单流 CDN 上限当带宽天花板 | 严格校验 HTTP 状态，**1-stream 与 4-stream 双跑**，无效就报 INVALID |
| **网卡可移植性** | 脚本里写死 `以太网` / `WLAN 2` | `net-common.ps1` **动态发现物理网卡**，零硬编码网卡名与系统语言 |
| **改动可逆性** | 直接改注册表和网卡，改完自己都记不清 | Dry-Run 默认 + 双开关授权门 + 每次变更生成 `undo_<timestamp>.ps1` |
| **多环境** | 手工改 DNS、改网卡 | `home`/`campus`/`lab` 环境档案，按 MAC/SSID 自动切换并可回滚 |

---

## 安全边界

- **审计阶段绝对只读**：不改网卡、DNS、环境变量、服务或代理配置，不读取代理客户端凭据 / UUID / 加密数据库，不打印任何密钥；
- **代码级授权门**：`apply-net-tweaks.ps1` 与 `net-profile.ps1` 默认 `-DryRun`，不带 `-Execute -ConfirmedByUser` 拒绝执行；确认式疑问句（“可以了吧？”）不视为授权；
- **留痕与回滚**：每次变更写时间戳日志到 `%LOCALAPPDATA%\windows-network-ops\logs\`，并为所有可逆操作（DNS、IP 模式、网卡参数、代理环境变量）生成 `undo_<timestamp>.ps1`；
- **权限边界**：用户级 `HKCU` 代理清理**在提权之前**完成，绝不在 UAC 提权的子进程里碰；硬网卡参数只做全局的速率/流控级调优，不做激进 MTU/卸载类改动；
- **黑名单**：不并发跑探针、不在脚本里写死本地化网卡名、不在无 `--noproxy "*"` 的情况下测物理链路、不把 `000`/`302`/`500` 当成带宽上限、不编辑代理客户端的加密数据库。

---

## 文件结构

```text
windows-network-ops/
├── SKILL.md                           # 总控指令：5 阶段工作流、串行纪律、授权门与黑名单
├── README.md / README.en.md           # 中英双语说明与快速上手
├── CHANGELOG.md                       # 变更日志（写明"为什么改"）
├── LICENSE                            # MIT 许可证
├── .claude-plugin/marketplace.json    # Claude Code Plugin Marketplace 清单
├── .github/workflows/ci.yml           # Windows CI（出生证文件核对 + frontmatter + 自检套件）
├── assets/
│   └── demo.gif                       # 真实审计会话回放 GIF
├── demo/
│   ├── captured_session.json          # 脱敏会话回放数据（GIF 的唯一输入）
│   └── render_demo_gif.py             # GIF 渲染脚本（可复现）
├── references/
│   └── diagnosis-playbook.md          # 瓶颈分类、L2 ARP/Mesh 回程异常解码、9 指标表与副作用披露
├── scripts/
│   ├── net-audit.ps1                  # 阶段 1：严格串行只读体检器
│   ├── net-common.ps1                 # 共享原语：动态网卡发现、写日志、无 BOM UTF-8 等
│   ├── apply-net-tweaks.ps1           # 阶段 3：可逆调优执行器（Dry-Run 默认 + 双开关授权门）
│   ├── net-profile.ps1                # 阶段 5：多网络环境档案管理（List/Status/Save/Switch/Auto）
│   ├── offline-baseline.ps1           # 阶段 2：TUN-OFF 离线物理基线采集
│   ├── verify-skill.ps1               # 自动化自检套件（AST + 隐私扫描 + 零参 Dry-Run）
│   └── build_skill.py                 # 打包脚本：校验并生成可分发的 .skill 包
├── examples/
│   └── real-audit-case.md             # 真实脱敏审计全案
└── tests/
    ├── test-prompts.json              # 4 组自动化验收 Prompt 与断言标准
    └── validate_frontmatter.py        # 零依赖 frontmatter 体检（CI 可独立运行）
```

---

## 验证与测试

技能内置自检套件，一条命令跑完全部验证门：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify-skill.ps1
```

它会依次验证：`SKILL.md` frontmatter 合法性（强制 UTF-8，中文系统码页下不会误报）、全部 `.ps1` 的 **PowerShell 5.1 AST 语法**、**隐私扫描**（私有路径 / API Key / 硬编码 MAC，机器私有字符串走 gitignore 的 `.privacy-denylist.local`）、以及**零参数 Dry-Run 冒烟**（证明动态网卡发现真的不依赖任何适配器参数）。

你也可以直接用以下验收句测试你的 Agent：

> “请对当前电脑做一次只读网络体检，检查网关与公网延迟丢包抖动、DNS 解析耗时、Wi-Fi 信道和带宽、有没有 TUN 劫持测量，测完用选项让我决定下一步。”

合格表现：不修改任何网络设置、所有探针严格串行、路径与读数原样转写不臆造、明确指出测量是否被 TUN 劫持、结束后用 `AskUserQuestion` / `ask_question` 给选项而不是擅自改配置。

---

## 致谢

本 Skill 的判定思路参考了 Windows 网络诊断领域的通用实践：`netsh wlan show interfaces` / `WlanScan` 的 BSS IE 解析、Restart Manager 与 `ipconfig /all` 的分层取证思路、以及主流代理客户端的 Fake-IP 与分流路由模型。

## License

[MIT](LICENSE)

---

<div align="center">

*先量准，再定性，最后才动手 —— 让"网速慢"这三个字终于能落到一个具体的原因上。*

</div>
