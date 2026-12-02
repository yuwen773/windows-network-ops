# ============================================================
# Windows Network Ops - Offline TUN-OFF Physical Baseline Runner
# Run locally while TUN is disabled; re-enable TUN afterwards and
# let the agent read offline_baseline_latest.log.
# ============================================================

param(
    [int]$PingCount = 30,
    [switch]$SpeedtestOnly,
    [string]$DomesticDownloadUrl = "https://dldir1v6.qq.com/weixin/Windows/WeChatSetup.exe",
    [int]$ParallelStreams = 4
)

$ErrorActionPreference = "Continue"
. (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "net-common.ps1")

$logDir    = Join-Path $env:LOCALAPPDATA "windows-network-ops\logs"
$ts        = Get-Date -Format "yyyyMMdd_HHmmss"
$logFile   = Join-Path $logDir "offline_baseline_$ts.log"
$latestLog = Join-Path $logDir "offline_baseline_latest.log"
$upFile    = Join-Path $logDir "tmp_upload_20mb.bin"
Initialize-NetLogFile -LogFile $logFile
function Log { param([string]$t) Write-NetLog -Text $t -LogFile $logFile }

Log "============================================================"
Log "Offline TUN-OFF Physical Baseline: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
Log "============================================================"

# Verify TUN is OFF
$tunUp = @(Get-ActiveTunAdapters)
if ($tunUp.Count -gt 0) {
    Log "[ABORT] TUN adapter still UP: $($tunUp.Name -join ', '). Disable TUN first and re-run."
    exit 1
}
Log "[OK] No active TUN adapter detected."

# Warn if stale proxy env vars exist (curl still bypasses via --noproxy "*")
$staleEnv = @()
foreach ($k in @("http_proxy", "https_proxy", "all_proxy")) {
    $v = [Environment]::GetEnvironmentVariable($k, "User")
    if ($v) { $staleEnv += "$k=$v" }
}
if ($staleEnv.Count -gt 0) {
    Log "[WARN] Stale User proxy env vars detected (bypassed via --noproxy *): $($staleEnv -join '; ')"
}

$gwInfo = Get-PhysicalGatewayInfo
$gw = if ($gwInfo.IP) { $gwInfo.IP } else { "192.168.1.1" }
Log "Physical Default Gateway: $gw (MAC: $($gwInfo.MAC))"

if (-not $SpeedtestOnly) {
    Log "`n--- Adapters, Unwrapped IP/DNS & ARP ---"
    $upNics = @(Get-NetAdapter | Where-Object { $_.Status -eq "Up" })
    Log ($upNics | Select-Object Name, InterfaceDescription, Status, LinkSpeed, MacAddress | Format-Table -AutoSize | Out-String -Width 200)
    foreach ($nic in $upNics) {
        $v4   = @((Get-NetIPAddress -InterfaceAlias $nic.Name -AddressFamily IPv4 -ErrorAction SilentlyContinue).IPAddress) -join ", "
        $dns4 = @((Get-DnsClientServerAddress -InterfaceAlias $nic.Name -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses) -join ", "
        Log ("NIC [{0}] IPv4={1} | DNS4={2}" -f $nic.Name, $v4, $dns4)
    }
    Log ((arp.exe -a) | Out-String)

    Start-Sleep -Seconds 1
    Log "`n=== [1/4] Serial Ping Gateway ($gw) $PingCount pkts ==="
    $pGw = @(ping.exe -n $PingCount $gw)
    Log (Parse-PingStats -Target $gw -Lines $pGw -Sent $PingCount)

    Start-Sleep -Seconds 1
    Log "`n=== [2/4] Serial Ping 1.1.1.1 $PingCount pkts ==="
    $pCf = @(ping.exe -n $PingCount 1.1.1.1)
    Log (Parse-PingStats -Target "1.1.1.1" -Lines $pCf -Sent $PingCount)

    Start-Sleep -Seconds 1
    Log "`n=== [3/4] Serial 5-Hop Tracert (Multi-NAT Check) ==="
    Log ((tracert.exe -h 5 -d 1.1.1.1) | Out-String)
    Start-Sleep -Seconds 1
    Log ((tracert.exe -h 5 -d 223.5.5.5) | Out-String)

    Start-Sleep -Seconds 1
    Log "`n=== [4/4] Serial DNS Benchmark ==="
    $nics = Get-PhysicalNetworkAdapters
    $primaryNic = if ($nics.Ethernet -and $nics.Ethernet.Status -eq "Up") { $nics.EthernetName } elseif ($nics.WlanName) { $nics.WlanName } else { "" }
    $physDns = if ($primaryNic) {
        (Get-DnsClientServerAddress -InterfaceAlias $primaryNic -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses | Select-Object -First 1
    } else { $gw }
    if (-not $physDns) { $physDns = $gw }

    $servers = @(
        @{ Name = "PhysicalDefaultDNS"; IP = $physDns },
        @{ Name = "RouterDNS";          IP = $gw },
        @{ Name = "AliDNS";             IP = "223.5.5.5" },
        @{ Name = "DNSPod";             IP = "119.29.29.29" },
        @{ Name = "Cloudflare";         IP = "1.1.1.1" },
        @{ Name = "GoogleDNS";          IP = "8.8.8.8" }
    )
    $domains = @("www.jd.com", "www.bilibili.com", "www.zhihu.com")
    foreach ($s in $servers) {
        $times = @(); $details = @()
        foreach ($d in $domains) {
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
            if (-not $ok -and $msR -ge 5000) { $details += "SKIPPED_REMAINING(timeout_circuit_breaker)"; break }
        }
        $avg = if ($times.Count -gt 0) { [math]::Round(($times | Measure-Object -Average).Average, 2) } else { -1 }
        Log ("[{0} ({1})] Avg={2}ms | {3}" -f $s.Name, $s.IP, $avg, ($details -join " ; "))
    }
}

# Serial Physical Speedtest (ALWAYS passes --noproxy "*")
Start-Sleep -Seconds 1
Log "`n=== Serial Physical Speedtest (--noproxy *) ==="
$dlMulti = Invoke-ParallelCurlDownload -Url $DomesticDownloadUrl -TotalMB 48 -Streams $ParallelStreams -MaxSeconds 20
Log ("Download Domestic   (48MB, {0}-stream): ok={1}/{0} http=[{2}] bytes={3} time={4}s => {5} Mbps" -f $dlMulti.Streams, $dlMulti.StreamsOK, $dlMulti.HttpCodes, $dlMulti.Bytes, $dlMulti.Seconds, $dlMulti.Mbps)

Start-Sleep -Seconds 1
$dlCf = curl.exe --noproxy "*" -4 -s -o NUL --max-time 25 -w "http=%{http_code} bytes=%{size_download} time=%{time_total}s speed_Bps=%{speed_download}" "https://speed.cloudflare.com/__down?bytes=50000000"
$dlCfMbps = if ($dlCf -match 'http=200' -and $dlCf -match 'speed_Bps=(\d+(?:\.\d+)?)') { [math]::Round(([double]$matches[1] * 8) / 1000000, 2) } else { "INVALID" }
Log "Download Cloudflare (50MB, direct):   $dlCf => $dlCfMbps Mbps"

$fs = [System.IO.File]::Create($upFile); $fs.SetLength(20971520); $fs.Close()
Start-Sleep -Seconds 1
$ulCf = curl.exe --noproxy "*" -4 -s -o NUL --max-time 25 -X POST --data-binary "@$upFile" -w "http=%{http_code} bytes=%{size_upload} time=%{time_total}s speed_Bps=%{speed_upload}" "https://speed.cloudflare.com/__up"
$ulCfMbps = if ($ulCf -match 'http=200' -and $ulCf -match 'speed_Bps=(\d+(?:\.\d+)?)') { [math]::Round(([double]$matches[1] * 8) / 1000000, 2) } else { "INVALID" }
Log "Upload   Cloudflare (20MB, direct):   $ulCf => $ulCfMbps Mbps"

Start-Sleep -Seconds 1
$ulCn = curl.exe --noproxy "*" -4 -s -L --post301 --post302 --post303 -o NUL --max-time 25 -X POST -H "Referer: https://test.nju.edu.cn/" --data-binary "@$upFile" -w "http=%{http_code} bytes=%{size_upload} time=%{time_total}s speed_Bps=%{speed_upload}" "https://test.nju.edu.cn/backend/empty.php"
$ulCnMbps = if ($ulCn -match 'http=(200|100)' -and $ulCn -match 'speed_Bps=(\d+(?:\.\d+)?)') { [math]::Round(([double]$matches[1] * 8) / 1000000, 2) } else { "INVALID" }
Log "Upload   NJU CN     (20MB, direct):   $ulCn => $ulCnMbps Mbps"

Remove-Item -Force $upFile -ErrorAction SilentlyContinue
Copy-Item -Force $logFile $latestLog
Log "`n[DONE] Log saved to: $latestLog"
Write-Host "`nYou can re-enable TUN now and tell the agent to read: $latestLog" -ForegroundColor Cyan
