# ============================================================
# Windows Network Ops - Shared Deterministic Primitives
# PowerShell 5.1 compatible, zero hardcoded adapter names or locales.
# ============================================================

$script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$script:VirtualNicPattern = 'Virtual|Hyper-V|VMware|VirtualBox|TAP|TUN|Wintun|sing-tun|WireGuard|Tailscale|ZeroTier|Bluetooth|Loopback|Pseudo|Npcap|KM-TEST|RAS|WAN Miniport'

function Write-NetLog {
    param(
        [string]$Text,
        [string]$LogFile
    )
    Write-Host $Text
    if ($LogFile) {
        [System.IO.File]::AppendAllText($LogFile, ($Text + "`r`n"), $script:Utf8NoBom)
    }
}

function Initialize-NetLogFile {
    param([string]$LogFile)
    $dir = Split-Path -Parent $LogFile
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($LogFile, "", $script:Utf8NoBom)
}

function Get-PhysicalNetworkAdapters {
    param(
        [string]$EthernetOverride = "",
        [string]$WlanOverride = ""
    )
    $all = @(Get-NetAdapter -ErrorAction SilentlyContinue)

    $eth = $null
    if ($EthernetOverride) {
        $eth = $all | Where-Object { $_.Name -eq $EthernetOverride } | Select-Object -First 1
    } else {
        $ethCandidates = @($all | Where-Object {
            ($_.MediaType -eq '802.3' -or $_.PhysicalMediaType -match '802\.3') -and
            $_.InterfaceDescription -notmatch $script:VirtualNicPattern -and
            $_.Name -notmatch $script:VirtualNicPattern
        })
        $eth = $ethCandidates | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
        if (-not $eth) { $eth = $ethCandidates | Select-Object -First 1 }
    }

    $wlan = $null
    if ($WlanOverride) {
        $wlan = $all | Where-Object { $_.Name -eq $WlanOverride } | Select-Object -First 1
    } else {
        $wlanCandidates = @($all | Where-Object {
            ($_.MediaType -eq 'Native 802.11' -or $_.PhysicalMediaType -match '802\.11') -and
            $_.InterfaceDescription -notmatch $script:VirtualNicPattern -and
            $_.Name -notmatch $script:VirtualNicPattern
        })
        $wlan = $wlanCandidates | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
        if (-not $wlan) { $wlan = $wlanCandidates | Select-Object -First 1 }
    }

    return [PSCustomObject]@{
        EthernetName = if ($eth)  { $eth.Name }  else { "" }
        WlanName     = if ($wlan) { $wlan.Name } else { "" }
        Ethernet     = $eth
        Wlan         = $wlan
    }
}

function Get-ActiveTunAdapters {
    return @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        ($_.Name -match 'tun|clash|mihomo|sing|wintun' -or $_.InterfaceDescription -match 'tun|wintun|sing') -and
        $_.Status -eq 'Up'
    })
}

function Get-CurrentWifiSsid {
    $lines = @(netsh.exe wlan show interfaces 2>$null)
    foreach ($l in $lines) {
        if ($l -match '^\s*SSID\s*:\s*(.+)$' -and $l -notmatch 'BSSID') {
            return $matches[1].Trim()
        }
    }
    return ""
}

function Get-PhysicalGatewayInfo {
    $gw = (Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceAlias -notmatch 'tun|clash|mihomo|sing|wintun' -and $_.NextHop -ne '0.0.0.0' } |
        Sort-Object RouteMetric, InterfaceMetric | Select-Object -First 1).NextHop
    $mac = ""
    if ($gw) {
        $arpLines = @(arp.exe -a $gw 2>$null)
        foreach ($line in $arpLines) {
            if ($line -match ([regex]::Escape($gw) + '\s+([0-9a-fA-F]{2}(?:-[0-9a-fA-F]{2}){5})')) {
                $mac = $matches[1].ToLower()
                break
            }
        }
    }
    return [PSCustomObject]@{ IP = $gw; MAC = $mac }
}

function Parse-PingStats {
    param(
        [string]$Target,
        [string[]]$Lines,
        [int]$Sent
    )
    $rtts = @()
    $ttls = @()
    foreach ($line in $Lines) {
        if ($line -match '(?:time|时间)[=<](\d+(?:\.\d+)?)\s*ms') {
            $val = [double]$matches[1]
            if ($line -match '<1\s*ms') { $val = 0.5 }
            $rtts += $val
        }
        if ($line -match 'TTL=(\d+)') { $ttls += [int]$matches[1] }
    }
    $recv = $rtts.Count
    $loss = [math]::Round((($Sent - $recv) / [math]::Max($Sent, 1)) * 100, 2)
    if ($recv -gt 0) {
        $avg = [math]::Round(($rtts | Measure-Object -Average).Average, 2)
        $max = ($rtts | Measure-Object -Maximum).Maximum
        $min = ($rtts | Measure-Object -Minimum).Minimum
        $diffs = @()
        for ($i = 1; $i -lt $rtts.Count; $i++) { $diffs += [math]::Abs($rtts[$i] - $rtts[$i - 1]) }
        $jitter = if ($diffs.Count -gt 0) { [math]::Round(($diffs | Measure-Object -Average).Average, 2) } else { 0 }
        $ttl = if ($ttls.Count -gt 0) { $ttls[0] } else { -1 }
        $flag = ""
        if ($Target -eq '1.1.1.1' -and ($avg -lt 5 -or $min -lt 2) -and $ttl -eq 64) { $flag = ' [FLAG: TUN_ICMP_HIJACKED]' }
        return "SUMMARY ${Target}: Sent=$Sent Recv=$recv Loss=${loss}% Min=${min}ms Avg=${avg}ms Max=${max}ms Jitter=${jitter}ms TTL=$ttl$flag"
    }
    return "SUMMARY ${Target}: Sent=$Sent Recv=0 Loss=100%"
}

function Test-IsBinaryFile {
    param([string]$Path, [int]$SampleBytes = 512)
    if (-not (Test-Path $Path)) { return $false }
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        try {
            $buf = New-Object byte[] $SampleBytes
            $read = $fs.Read($buf, 0, $SampleBytes)
            if ($read -eq 0) { return $false }
            $nonPrint = 0
            for ($i = 0; $i -lt $read; $i++) {
                $b = $buf[$i]
                if ($b -eq 0) { return $true }
                if ($b -lt 9 -or ($b -gt 13 -and $b -lt 32)) { $nonPrint++ }
            }
            return (($nonPrint / $read) -gt 0.2)
        } finally { $fs.Close() }
    } catch { return $true }
}

function Resolve-NicPropertyDisplayValue {
    param(
        [string[]]$ValidValues,
        [string]$SemanticOrRaw
    )
    if (-not $ValidValues -or $ValidValues.Count -eq 0 -or -not $SemanticOrRaw) { return $null }
    # Exact match first (backward-compatible)
    $exact = @($ValidValues | Where-Object { $_ -eq $SemanticOrRaw } | Select-Object -First 1)
    if ($exact.Count -gt 0) { return $exact[0] }

    $pattern = switch -Regex ($SemanticOrRaw) {
        '^(Off|Disabled|关闭)$'                        { '^(关闭|Disabled|Off)$' }
        '^(5GHz|Prefer5GHz|首选\s*5GHz)'               { '5\s*GHz' }
        '^(2\.4GHz|Prefer24GHz|首选\s*2\.4\s*GHz)'     { '2\.4\s*GHz' }
        '^(Auto|NoPreference|无首选项)'                 { '(无首选项|No Preference|Auto|自动)' }
        '^(RoamLowest|^1\.)'                           { '^(1\.|Lowest|最低)' }
        '^(RoamMedLow|^2\.)'                           { '^(2\.|Medium-Low|中低)' }
        '^(RoamMedium|^3\.)'                           { '^(3\.|Medium$|中间)' }
        '^(RoamMedHigh|^4\.)'                          { '^(4\.|Medium-High|中高)' }
        '^(RoamHighest|^5\.)'                          { '^(5\.|Highest|最高)' }
        default                                        { [regex]::Escape($SemanticOrRaw) }
    }
    $hit = @($ValidValues | Where-Object { $_ -match $pattern } | Select-Object -First 1)
    if ($hit.Count -gt 0) { return $hit[0] }
    return $null
}

function Clear-UserProxyEnvVars {
    param([switch]$Execute)
    $keys = @('http_proxy', 'https_proxy', 'all_proxy', 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY')
    $actions = @()
    $undoLines = @()
    foreach ($k in $keys) {
        $cur = [Environment]::GetEnvironmentVariable($k, 'User')
        if ($null -ne $cur) {
            $undoLines += "[Environment]::SetEnvironmentVariable('$k', '$cur', 'User')"
            if ($Execute) {
                [Environment]::SetEnvironmentVariable($k, $null, 'User')
                $actions += "[APPLIED] Removed User env $k (was: $cur)"
            } else {
                $actions += "[DRY-RUN] Would remove User env $k (current: $cur)"
            }
        }
    }
    return [PSCustomObject]@{ Actions = $actions; UndoLines = $undoLines }
}

function Invoke-ParallelCurlDownload {
    param(
        [string]$Url,
        [int]$TotalMB = 48,
        [int]$Streams = 4,
        [int]$MaxSeconds = 20
    )
    $chunkBytes = [long]([math]::Floor(($TotalMB * 1048576) / $Streams))
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $jobs = @()
    for ($i = 0; $i -lt $Streams; $i++) {
        $start = $i * $chunkBytes
        $end   = $start + $chunkBytes - 1
        $range = "$start-$end"
        $jobs += Start-Job -ScriptBlock {
            param($u, $r, $t)
            curl.exe --noproxy "*" -4 -s -L -o NUL -r $r --max-time $t -w "http=%{http_code} bytes=%{size_download}" $u
        } -ArgumentList $Url, $range, $MaxSeconds
    }
    $null = Wait-Job -Job $jobs -Timeout ($MaxSeconds + 5)
    $sw.Stop()
    $totalBytes = [long]0
    $okStreams = 0
    $codes = @()
    foreach ($j in $jobs) {
        $out = Receive-Job -Job $j -ErrorAction SilentlyContinue
        Remove-Job -Job $j -Force -ErrorAction SilentlyContinue
        $txt = ($out -join " ").Trim()
        if ($txt -match 'http=(\d+)') { $codes += $matches[1] }
        if ($txt -match 'http=(200|206)' -and $txt -match 'bytes=(\d+)') {
            $totalBytes += [long]$matches[1]
            $okStreams++
        }
    }
    $sec = [math]::Max($sw.Elapsed.TotalSeconds, 0.01)
    $mbps = if ($okStreams -gt 0 -and $totalBytes -gt 0) {
        [math]::Round(($totalBytes * 8) / ($sec * 1000000), 2)
    } else {
        "INVALID"
    }
    return [PSCustomObject]@{
        StreamsOK  = $okStreams
        Streams    = $Streams
        HttpCodes  = ($codes -join ',')
        Bytes      = $totalBytes
        Seconds    = [math]::Round($sec, 2)
        Mbps       = $mbps
    }
}
