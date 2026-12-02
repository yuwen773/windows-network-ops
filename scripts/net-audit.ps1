# ============================================================
# Windows Network Ops - Stage 1 Strictly-Serial Read-Only Audit
# Read-only: modifies zero system settings.
# ============================================================

param(
    [int]$PingCount = 30,
    [switch]$SkipSpeedtest,
    [switch]$SkipWifiScan,
    [string]$EthernetName = "",
    [string]$WlanName = "",
    [string]$DomesticDownloadUrl = "https://dldir1v6.qq.com/weixin/Windows/WeChatSetup.exe",
    [int]$ParallelStreams = 4
)

$ErrorActionPreference = "Continue"
. (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "net-common.ps1")

$logDir    = Join-Path $env:LOCALAPPDATA "windows-network-ops\logs"
$ts        = Get-Date -Format "yyyyMMdd_HHmmss"
$logFile   = Join-Path $logDir "net_audit_$ts.log"
$latestLog = Join-Path $logDir "net_audit_latest.log"
Initialize-NetLogFile -LogFile $logFile
function Log { param([string]$t) Write-NetLog -Text $t -LogFile $logFile }

$nics = Get-PhysicalNetworkAdapters -EthernetOverride $EthernetName -WlanOverride $WlanName
$ethName  = $nics.EthernetName
$wlanName = $nics.WlanName

Log "============================================================"
Log "Windows Network Ops Read-Only Audit: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
Log "Auto-Discovered Physical NICs -> Ethernet='$ethName' | WLAN='$wlanName'"
Log "Log: $logFile"
Log "============================================================"

# 0. Preflight: Privilege, 4-Plane Proxy Surface, Clean IP/GW/DNS, ARP
Log "`n=== [0/5] Preflight: Admin, 4-Plane Proxy Surface, IP/DNS & L2 ARP ==="
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Log "IsAdmin: $isAdmin"

$tunUp = @(Get-ActiveTunAdapters)
Log ("Plane 1 (TUN Adapters Up): " + $(if ($tunUp.Count -gt 0) { ($tunUp | ForEach-Object { "$($_.Name) [$($_.InterfaceDescription)]" }) -join "; " } else { "(none)" }))

$winInet = Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction SilentlyContinue
Log ("Plane 2 (WinINET): ProxyEnable=$($winInet.ProxyEnable) | ProxyServer=$($winInet.ProxyServer) | AutoConfigURL=$($winInet.AutoConfigURL)")

$winHttp = @(netsh.exe winhttp show proxy) -join " "
Log ("Plane 3 (WinHTTP): " + ($winHttp -replace "\s+", " ").Trim())

Log "Plane 4 (Env Proxy Vars):"
foreach ($scope in @("User", "Machine")) {
    $hits = @()
    foreach ($k in @("http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY")) {
        $v = [Environment]::GetEnvironmentVariable($k, $scope)
        if ($v) { $hits += "$k=$v" }
    }
    Log ("  [$scope]: " + $(if ($hits.Count -gt 0) { $hits -join " ; " } else { "(none)" }))
}

$procs = @(Get-Process | Where-Object { $_.ProcessName -match "neko|sing|clash|mihomo|v2ray|xray|flclash|hiddify" } | Select-Object Id, ProcessName)
Log ("Active Proxy Processes: " + $(if ($procs.Count -gt 0) { ($procs | ForEach-Object { "$($_.ProcessName)(PID:$($_.Id))" }) -join ", " } else { "(none)" }))

Log "`n--- Active Adapters & Unwrapped IP / Gateway / DNS ---"
$upNics = @(Get-NetAdapter | Where-Object { $_.Status -eq "Up" })
Log ($upNics | Select-Object Name, InterfaceDescription, Status, LinkSpeed, MacAddress | Format-Table -AutoSize | Out-String -Width 200)

foreach ($nic in $upNics) {
    $v4   = @((Get-NetIPAddress -InterfaceAlias $nic.Name -AddressFamily IPv4 -ErrorAction SilentlyContinue).IPAddress) -join ", "
    $v6   = @((Get-NetIPAddress -InterfaceAlias $nic.Name -AddressFamily IPv6 -ErrorAction SilentlyContinue | Where-Object { $_.PrefixOrigin -ne "WellKnown" -and $_.IPAddress -notmatch "^fe80" }).IPAddress) -join ", "
    $gw4  = @((Get-NetRoute -InterfaceAlias $nic.Name -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue).NextHop) -join ", "
    $dns4 = @((Get-DnsClientServerAddress -InterfaceAlias $nic.Name -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses) -join ", "
    $dns6 = @((Get-DnsClientServerAddress -InterfaceAlias $nic.Name -AddressFamily IPv6 -ErrorAction SilentlyContinue).ServerAddresses) -join ", "
    $mtu4 = (Get-NetIPInterface -InterfaceAlias $nic.Name -AddressFamily IPv4 -ErrorAction SilentlyContinue).NlMtu
    Log ("NIC [{0}] IPv4={1} | GW4={2} | DNS4={3} | MTU4={4} | IPv6={5} | DNS6={6}" -f $nic.Name, $v4, $gw4, $dns4, $mtu4, $v6, $dns6)
}

$gwInfo = Get-PhysicalGatewayInfo
$physGw = if ($gwInfo.IP) { $gwInfo.IP } else { "192.168.1.1" }
Log "Physical Default Gateway: $physGw (MAC: $($gwInfo.MAC))"

Log "`n--- L2 ARP Table ---"
Log ((arp.exe -a) | Out-String)

# 1. Physical NIC Advanced Properties & Native WlanScan BSS IE
Log "`n=== [1/5] Physical NIC Properties & Deep Wi-Fi Scan ==="
if ($ethName) {
    Log "--- $ethName Key Properties ---"
    Log (Get-NetAdapterAdvancedProperty -Name $ethName -ErrorAction SilentlyContinue | Where-Object { $_.RegistryKeyword -in @("GigaLite", "EnableGreenEthernet", "*FlowControl", "*EEE", "*SpeedDuplex") } | Select-Object DisplayName, RegistryKeyword, DisplayValue | Format-Table -AutoSize | Out-String -Width 160)
}
if ($wlanName) {
    Log "--- $wlanName Key Properties ---"
    Log (Get-NetAdapterAdvancedProperty -Name $wlanName -ErrorAction SilentlyContinue | Where-Object { $_.RegistryKeyword -in @("RoamingPreferredBandType", "RoamAggressiveness", "ChannelWidth24", "ChannelWidth52") } | Select-Object DisplayName, RegistryKeyword, DisplayValue | Format-Table -AutoSize | Out-String -Width 160)
}
Log "--- netsh wlan show interfaces ---"
Log ((netsh.exe wlan show interfaces) | Out-String)

if (-not $SkipWifiScan) {
    $wlanCode = @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public class NetOpsWlan {
    [DllImport("wlanapi.dll")] public static extern uint WlanOpenHandle(uint v, IntPtr r, out uint nv, out IntPtr h);
    [DllImport("wlanapi.dll")] public static extern uint WlanCloseHandle(IntPtr h, IntPtr r);
    [DllImport("wlanapi.dll")] public static extern uint WlanEnumInterfaces(IntPtr h, IntPtr r, out IntPtr list);
    [DllImport("wlanapi.dll")] public static extern uint WlanScan(IntPtr h, ref Guid g, IntPtr s, IntPtr ie, IntPtr r);
    [DllImport("wlanapi.dll")] public static extern uint WlanGetNetworkBssList(IntPtr h, ref Guid g, IntPtr s, int t, bool sec, IntPtr r, out IntPtr list);
    [DllImport("wlanapi.dll")] public static extern void WlanFreeMemory(IntPtr p);
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct IF_INFO { public Guid Guid; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Desc; public int State; }
    [StructLayout(LayoutKind.Sequential)]
    public struct SSID { public uint Len; [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] Data; }
    [StructLayout(LayoutKind.Sequential)]
    public struct RATES { public uint Len; [MarshalAs(UnmanagedType.ByValArray, SizeConst = 126)] public ushort[] Data; }
    [StructLayout(LayoutKind.Sequential)]
    public struct BSS {
        public SSID Ssid; public uint PhyId; [MarshalAs(UnmanagedType.ByValArray, SizeConst = 6)] public byte[] Bssid;
        public int BssType; public int PhyType; public int Rssi; public uint Quality;
        [MarshalAs(UnmanagedType.U1)] public bool InReg; public ushort Beacon;
        public ulong Ts; public ulong HostTs; public ushort Cap; public uint FreqKHz;
        public RATES Rates; public uint IeOff; public uint IeSize;
    }
    public static string Scan() {
        var sb = new StringBuilder(); uint nv; IntPtr h;
        if (WlanOpenHandle(2, IntPtr.Zero, out nv, out h) != 0) return "WlanOpenHandle failed";
        try {
            IntPtr ifList; if (WlanEnumInterfaces(h, IntPtr.Zero, out ifList) != 0) return "WlanEnumInterfaces failed";
            try {
                int count = Marshal.ReadInt32(ifList);
                IntPtr cur = IntPtr.Add(ifList, 8);
                for (int i = 0; i < count; i++) {
                    var info = (IF_INFO)Marshal.PtrToStructure(cur, typeof(IF_INFO));
                    Guid g = info.Guid;
                    WlanScan(h, ref g, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
                    System.Threading.Thread.Sleep(4000);
                    IntPtr bssPtr;
                    if (WlanGetNetworkBssList(h, ref g, IntPtr.Zero, 3, false, IntPtr.Zero, out bssPtr) == 0 && bssPtr != IntPtr.Zero) {
                        try {
                            int n = Marshal.ReadInt32(bssPtr, 4);
                            sb.AppendLine("Total BSS entries: " + n);
                            int sz = Marshal.SizeOf(typeof(BSS));
                            IntPtr ep = IntPtr.Add(bssPtr, 8);
                            for (int j = 0; j < n; j++) {
                                IntPtr tp = IntPtr.Add(ep, j * sz);
                                var b = (BSS)Marshal.PtrToStructure(tp, typeof(BSS));
                                string ssid = Encoding.UTF8.GetString(b.Ssid.Data, 0, (int)Math.Min(b.Ssid.Len, 32));
                                string bssid = BitConverter.ToString(b.Bssid).Replace("-", ":").ToLower();
                                uint fm = b.FreqKHz / 1000;
                                int ch = fm >= 5000 ? (int)((fm - 5000) / 5) : (fm == 2484 ? 14 : (int)((fm - 2407) / 5));
                                string band = fm >= 5000 ? "5GHz" : "2.4GHz";
                                string w = "20MHz"; bool k = false, v = false, r = false, he = false;
                                if (b.IeSize > 0 && b.IeSize < 65536) {
                                    byte[] ies = new byte[b.IeSize];
                                    Marshal.Copy(IntPtr.Add(tp, (int)b.IeOff), ies, 0, (int)b.IeSize);
                                    int p = 0;
                                    while (p + 2 <= ies.Length) {
                                        byte id = ies[p], len = ies[p + 1];
                                        if (p + 2 + len > ies.Length) break;
                                        if (id == 61 && len >= 2 && (ies[p + 3] & 0x04) != 0) w = "40MHz";
                                        else if (id == 192 && len >= 3) {
                                            byte cw = ies[p + 2], s0 = ies[p + 3], s1 = ies[p + 4];
                                            if (cw == 1) w = (s1 != 0 && Math.Abs(s1 - s0) == 8) ? "160MHz" : "80MHz";
                                            else if (cw == 2) w = "160MHz";
                                        }
                                        else if (id == 54) r = true;
                                        else if (id == 70) k = true;
                                        else if (id == 127 && len >= 3 && (ies[p + 4] & 0x08) != 0) v = true;
                                        else if (id == 255 && len >= 1 && (ies[p + 2] == 35 || ies[p + 2] == 36)) he = true;
                                        p += 2 + len;
                                    }
                                }
                                sb.AppendLine(string.Format("SSID={0,-18} | BSSID={1} | {2,-6} | Ch={3,-3} | {4,-6} | {5}dBm({6}%) | {7} | 11kvr={8}{9}{10}",
                                    ssid == "" ? "(hidden)" : ssid, bssid, band, ch, w, b.Rssi, b.Quality, he ? "WiFi6" : ("PHY" + b.PhyType), k ? "k" : "-", v ? "v" : "-", r ? "r" : "-"));
                            }
                        } finally { WlanFreeMemory(bssPtr); }
                    }
                    cur = IntPtr.Add(cur, Marshal.SizeOf(typeof(IF_INFO)));
                }
            } finally { WlanFreeMemory(ifList); }
        } finally { WlanCloseHandle(h, IntPtr.Zero); }
        return sb.ToString();
    }
}
"@
    try {
        if (-not ("NetOpsWlan" -as [type])) { Add-Type -TypeDefinition $wlanCode }
        Log "--- Native WlanScan BSS IE (Width + 802.11k/v/r) ---"
        Log ([NetOpsWlan]::Scan())
    } catch {
        Log "[WARN] Native WlanScan failed: $($_.Exception.Message)"
    }
}

# 2. Split-Routing, Fake-IP & DNS Leak Check
Log "`n=== [2/5] Split-Routing, Fake-IP & DNS Leak Check ==="
foreach ($d in @("www.baidu.com", "www.taobao.com", "www.qq.com", "www.google.com", "github.com", "chatgpt.com")) {
    $res = Resolve-DnsName -Name $d -Type A -ErrorAction SilentlyContinue
    $ips = @($res | Where-Object { $_.QueryType -eq "A" } | Select-Object -ExpandProperty IPAddress) -join ", "
    $tag = if ($ips -match "^198\.18\.") { " [Fake-IP]" } else { "" }
    Log ("{0,-16} | A: {1}{2}" -f $d, $ips, $tag)
}
$ak = @((Resolve-DnsName -Name "whoami.akamai.net" -Type A -ErrorAction SilentlyContinue | Where-Object { $_.QueryType -eq "A" }).IPAddress) -join ", "
$gg = @((Resolve-DnsName -Name "o-o.myaddr.l.google.com" -Type TXT -ErrorAction SilentlyContinue | Where-Object { $_.QueryType -eq "TXT" }).Strings) -join " | "
Log "DNS Identity -> whoami.akamai.net: $ak | o-o.myaddr.l.google.com: $gg"
Log ("Outbound Domestic (--noproxy *): " + (curl.exe --noproxy "*" -4 -s --max-time 6 https://myip.ipip.net))
Log ("Outbound Foreign  (--noproxy *): " + (curl.exe --noproxy "*" -4 -s --max-time 6 https://api4.ipify.org))

Start-Sleep -Seconds 1

# 3. Serial Ping & Tracert
Log "`n=== [3/5] Serial Ping ($PingCount pkts each) & 5-Hop Tracert ==="
$pGw = @(ping.exe -n $PingCount $physGw)
Log (Parse-PingStats -Target $physGw -Lines $pGw -Sent $PingCount)
Start-Sleep -Seconds 1
$pCf = @(ping.exe -n $PingCount 1.1.1.1)
Log (Parse-PingStats -Target "1.1.1.1" -Lines $pCf -Sent $PingCount)
Start-Sleep -Seconds 1
Log "--- tracert -h 5 -d 1.1.1.1 ---"
Log ((tracert.exe -h 5 -d 1.1.1.1) | Out-String)
Start-Sleep -Seconds 1
Log "--- tracert -h 5 -d 223.5.5.5 ---"
Log ((tracert.exe -h 5 -d 223.5.5.5) | Out-String)

Start-Sleep -Seconds 1

# 4. Serial DNS Benchmark (with fast-fail timeout circuit breaker)
Log "`n=== [4/5] Serial DNS Latency Benchmark (with Timeout Circuit Breaker) ==="
$defaultDns = if ($tunUp.Count -gt 0) {
    (Get-DnsClientServerAddress -InterfaceAlias $tunUp[0].Name -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses | Select-Object -First 1
} elseif ($ethName) {
    (Get-DnsClientServerAddress -InterfaceAlias $ethName -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses | Select-Object -First 1
} elseif ($wlanName) {
    (Get-DnsClientServerAddress -InterfaceAlias $wlanName -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses | Select-Object -First 1
} else { $physGw }
if (-not $defaultDns) { $defaultDns = $physGw }

$dnsServers = @(
    @{ Name = "DefaultDNS"; IP = $defaultDns },
    @{ Name = "RouterDNS";  IP = $physGw },
    @{ Name = "AliDNS";     IP = "223.5.5.5" },
    @{ Name = "DNSPod";     IP = "119.29.29.29" },
    @{ Name = "Cloudflare"; IP = "1.1.1.1" },
    @{ Name = "GoogleDNS";  IP = "8.8.8.8" }
)
$dnsDomains = @("www.jd.com", "www.bilibili.com", "www.zhihu.com")
foreach ($s in $dnsServers) {
    $times = @(); $details = @(); $fastFailed = $false
    foreach ($d in $dnsDomains) {
        $ok = $true; $ipOut = ""
        $ms = (Measure-Command {
            try {
                $r = Resolve-DnsName -Name $d -Server $s.IP -Type A -DnsOnly -NoHostsFile -ErrorAction Stop
                $ipOut = @($r | Where-Object { $_.QueryType -eq "A" } | Select-Object -ExpandProperty IPAddress | Select-Object -First 1) -join ""
            } catch { $ok = $false; $ipOut = "ERR" }
        }).TotalMilliseconds
        $msR = [math]::Round($ms, 2)
        if ($ok) { $times += $msR }
        $details += "${d}:${msR}ms(${ipOut})"
        # Circuit breaker: skip remaining queries if first query timed out (>5s ERR)
        if (-not $ok -and $msR -ge 5000) {
            $fastFailed = $true
            $details += "SKIPPED_REMAINING(timeout_circuit_breaker)"
            break
        }
    }
    $avg = if ($times.Count -gt 0) { [math]::Round(($times | Measure-Object -Average).Average, 2) } else { -1 }
    $flags = @()
    if ($fastFailed) { $flags += "DNS_TIMEOUT_FASTFAIL" }
    if ($s.IP -in @("1.1.1.1", "8.8.8.8") -and $avg -gt 0 -and $avg -lt 6) { $flags += "TUN_DNS_HIJACKED" }
    $flagTxt = if ($flags.Count -gt 0) { " [FLAG: $($flags -join ', ')]" } else { "" }
    Log ("[{0} ({1})] Avg={2}ms{3} | {4}" -f $s.Name, $s.IP, $avg, $flagTxt, ($details -join " ; "))
}

# 5. Serial Speedtest (auto-detect CLI or 4-stream parallel curl --noproxy "*")
if (-not $SkipSpeedtest) {
    Start-Sleep -Seconds 1
    Log "`n=== [5/5] Serial Speedtest (--noproxy *) ==="
    $cliTool = @("speedtest", "speedtest-cli", "librespeed-cli") | ForEach-Object { Get-Command $_ -ErrorAction SilentlyContinue } | Select-Object -First 1
    if ($cliTool) { Log "Detected CLI speedtest tool: $($cliTool.Source)" }

    $upFile = Join-Path $logDir "tmp_upload_20mb.bin"
    $fs = [System.IO.File]::Create($upFile); $fs.SetLength(20971520); $fs.Close()

    $dlCf = curl.exe --noproxy "*" -4 -s -o NUL --max-time 25 -w "http=%{http_code} bytes=%{size_download} time=%{time_total}s speed_Bps=%{speed_download}" "https://speed.cloudflare.com/__down?bytes=50000000"
    $dlCfMbps = if ($dlCf -match 'http=200' -and $dlCf -match 'speed_Bps=(\d+(?:\.\d+)?)') { [math]::Round(([double]$matches[1] * 8) / 1000000, 2) } else { "INVALID" }
    Log "Download Cloudflare (50MB, 1-stream): $dlCf => $dlCfMbps Mbps"

    Start-Sleep -Seconds 1
    $ulCf = curl.exe --noproxy "*" -4 -s -o NUL --max-time 25 -X POST --data-binary "@$upFile" -w "http=%{http_code} bytes=%{size_upload} time=%{time_total}s speed_Bps=%{speed_upload}" "https://speed.cloudflare.com/__up"
    $ulCfMbps = if ($ulCf -match 'http=200' -and $ulCf -match 'speed_Bps=(\d+(?:\.\d+)?)') { [math]::Round(([double]$matches[1] * 8) / 1000000, 2) } else { "INVALID" }
    Log "Upload   Cloudflare (20MB):           $ulCf => $ulCfMbps Mbps"

    Start-Sleep -Seconds 1
    $dlMulti = Invoke-ParallelCurlDownload -Url $DomesticDownloadUrl -TotalMB 48 -Streams $ParallelStreams -MaxSeconds 20
    Log ("Download Domestic   (48MB, {0}-stream): ok={1}/{0} http=[{2}] bytes={3} time={4}s => {5} Mbps" -f $dlMulti.Streams, $dlMulti.StreamsOK, $dlMulti.HttpCodes, $dlMulti.Bytes, $dlMulti.Seconds, $dlMulti.Mbps)

    Start-Sleep -Seconds 1
    $ulCn = curl.exe --noproxy "*" -4 -s -L --post301 --post302 --post303 -o NUL --max-time 25 -X POST -H "Referer: https://test.nju.edu.cn/" --data-binary "@$upFile" -w "http=%{http_code} bytes=%{size_upload} time=%{time_total}s speed_Bps=%{speed_upload}" "https://test.nju.edu.cn/backend/empty.php"
    $ulCnMbps = if ($ulCn -match 'http=(200|100)' -and $ulCn -match 'speed_Bps=(\d+(?:\.\d+)?)') { [math]::Round(([double]$matches[1] * 8) / 1000000, 2) } else { "INVALID" }
    Log "Upload   NJU CN     (20MB):           $ulCn => $ulCnMbps Mbps"

    Remove-Item -Force $upFile -ErrorAction SilentlyContinue
}

Copy-Item -Force $logFile $latestLog
Log "`nAudit complete. Saved to: $logFile"
