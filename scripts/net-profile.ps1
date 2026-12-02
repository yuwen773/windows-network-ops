# ============================================================
# Windows Network Ops - Multi-Environment Network Profile Manager
# Supports: List, Status, Save, Switch (Dry-Run default), Auto
# Locale-independent semantic WLAN properties + dynamic NIC discovery
# + current-user HKCU proxy cleanup BEFORE UAC elevation.
# ============================================================

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("List", "Status", "Save", "Switch", "Auto")]
    [string]$Action,
    [string]$Name = "",
    [string]$Description = "",
    [switch]$AddCurrentMatchers,
    [switch]$Execute,
    [switch]$ConfirmedByUser,
    [string]$EthernetName = "",
    [string]$WlanName = "",
    [string]$PreUndoFile = "",
    [switch]$Elevated
)

$ErrorActionPreference = "Stop"
$scriptPath = $MyInvocation.MyCommand.Path
. (Join-Path (Split-Path -Parent $scriptPath) "net-common.ps1")

$baseDir    = Join-Path $env:LOCALAPPDATA "windows-network-ops"
$profileDir = Join-Path $baseDir "profiles"
$logDir     = Join-Path $baseDir "logs"
New-Item -ItemType Directory -Force -Path $profileDir, $logDir | Out-Null

$nics = Get-PhysicalNetworkAdapters -EthernetOverride $EthernetName -WlanOverride $WlanName
$ethName  = $nics.EthernetName
$wlanName = $nics.WlanName

function Get-NicDnsConfig {
    param([string]$Alias)
    if (-not $Alias) { return $null }
    $adapter = Get-NetAdapter -Name $Alias -ErrorAction SilentlyContinue
    if (-not $adapter) { return $null }
    $guid = $adapter.InterfaceGuid
    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$guid"
    $staticNs = ""
    try {
        $reg = Get-ItemProperty -Path $regPath -ErrorAction SilentlyContinue
        if ($reg -and $reg.NameServer) { $staticNs = $reg.NameServer.Trim() }
    } catch {}
    $liveDns = @((Get-DnsClientServerAddress -InterfaceAlias $Alias -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
    $mode = if ($staticNs -ne "") { "Static" } else { "DHCP" }
    $servers = if ($mode -eq "Static") { @($staticNs -split '[,\s]+' | Where-Object { $_ -ne "" }) } else { @() }
    $ipIf = Get-NetIPInterface -InterfaceAlias $Alias -AddressFamily IPv4 -ErrorAction SilentlyContinue
    $dhcpIp = if ($ipIf -and $ipIf.Dhcp -eq "Disabled") { "Static" } else { "DHCP" }
    $staticIpObj = $null
    if ($dhcpIp -eq "Static") {
        $addr = Get-NetIPAddress -InterfaceAlias $Alias -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
        $gw   = (Get-NetRoute -InterfaceAlias $Alias -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue | Select-Object -First 1).NextHop
        if ($addr) {
            $staticIpObj = [PSCustomObject]@{ IPAddress = $addr.IPAddress; PrefixLength = $addr.PrefixLength; Gateway = $gw }
        }
    }
    return [PSCustomObject]@{
        InterfaceAlias = $Alias
        IpMode         = $dhcpIp
        StaticIp       = $staticIpObj
        DnsMode        = $mode
        DnsServers     = $servers
        LiveDns        = $liveDns
    }
}

function Convert-WlanRawToSemantic {
    param([string]$Key, [string]$RawVal)
    if (-not $RawVal) { return "" }
    if ($Key -eq "RoamingPreferredBandType") {
        if ($RawVal -match '5\s*GHz')       { return "5GHz" }
        if ($RawVal -match '2\.4\s*GHz')   { return "2.4GHz" }
        return "Auto"
    }
    if ($Key -eq "RoamAggressiveness") {
        if ($RawVal -match '^(1\.|Lowest|最低)')       { return "RoamLowest" }
        if ($RawVal -match '^(2\.|Medium-Low|中低)')   { return "RoamMedLow" }
        if ($RawVal -match '^(3\.|Medium$|中间)')      { return "RoamMedium" }
        if ($RawVal -match '^(4\.|Medium-High|中高)')  { return "RoamMedHigh" }
        if ($RawVal -match '^(5\.|Highest|最高)')      { return "RoamHighest" }
    }
    return $RawVal
}

function Get-WlanTuningState {
    param([string]$Alias)
    $band = ""; $roam = ""
    if ($Alias -and (Get-NetAdapter -Name $Alias -ErrorAction SilentlyContinue)) {
        $p1 = Get-NetAdapterAdvancedProperty -Name $Alias -ErrorAction SilentlyContinue | Where-Object { $_.RegistryKeyword -eq "RoamingPreferredBandType" } | Select-Object -First 1
        $p2 = Get-NetAdapterAdvancedProperty -Name $Alias -ErrorAction SilentlyContinue | Where-Object { $_.RegistryKeyword -eq "RoamAggressiveness" } | Select-Object -First 1
        if ($p1) { $band = $p1.DisplayValue }
        if ($p2) { $roam = $p2.DisplayValue }
    }
    return [PSCustomObject]@{
        PreferredBand              = $band
        RoamAggressiveness         = $roam
        PreferredBandSemantic      = (Convert-WlanRawToSemantic -Key "RoamingPreferredBandType" -RawVal $band)
        RoamAggressivenessSemantic = (Convert-WlanRawToSemantic -Key "RoamAggressiveness" -RawVal $roam)
    }
}

function Load-AllProfiles {
    $files = @(Get-ChildItem -Path $profileDir -Filter "*.json" -ErrorAction SilentlyContinue | Sort-Object Name)
    $list = @()
    foreach ($f in $files) {
        try {
            $obj = Get-Content -Path $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            $list += [PSCustomObject]@{ File = $f.FullName; Data = $obj }
        } catch {}
    }
    return $list
}

function Find-MatchingProfile {
    param([string]$Ssid, [string]$GwMac)
    $all = @(Load-AllProfiles)
    if ($GwMac) {
        foreach ($item in $all) {
            foreach ($m in @($item.Data.MatchGatewayMacs)) {
                if ($m -and ($m.ToLower() -eq $GwMac.ToLower())) {
                    return [PSCustomObject]@{ Profile = $item.Data; Reason = "GatewayMAC=$GwMac" }
                }
            }
        }
    }
    if ($Ssid) {
        foreach ($item in $all) {
            foreach ($pat in @($item.Data.MatchSsids)) {
                if ($pat -and ($Ssid -like $pat)) {
                    return [PSCustomObject]@{ Profile = $item.Data; Reason = "SSID='$Ssid' matches '$pat'" }
                }
            }
        }
    }
    return $null
}

# --- ACTION: LIST ---
if ($Action -eq "List") {
    $all = @(Load-AllProfiles)
    if ($all.Count -eq 0) {
        Write-Host "No saved profiles in $profileDir" -ForegroundColor Yellow
        exit 0
    }
    $rows = foreach ($item in $all) {
        $d = $item.Data
        $ethDns = if ($d.Ethernet.DnsMode -eq "Static") { ($d.Ethernet.DnsServers -join ",") } else { "DHCP (Auto)" }
        $matchers = (@($d.MatchSsids) + @($d.MatchGatewayMacs) | Where-Object { $_ }) -join "; "
        [PSCustomObject]@{
            Name        = $d.Name
            IpMode      = $d.Ethernet.IpMode
            Dns         = $ethDns
            WlanBand    = $d.WlanTuning.PreferredBand
            Matchers    = $matchers
            Description = $d.Description
        }
    }
    Write-Output ($rows | Format-Table -AutoSize | Out-String -Width 220)
    exit 0
}

# --- ACTION: STATUS ---
if ($Action -eq "Status") {
    $ssid = Get-CurrentWifiSsid
    $gw   = Get-PhysicalGatewayInfo
    $eth  = Get-NicDnsConfig -Alias $ethName
    $wlan = Get-NicDnsConfig -Alias $wlanName
    $wt   = Get-WlanTuningState -Alias $wlanName
    $matched = Find-MatchingProfile -Ssid $ssid -GwMac $gw.MAC

    Write-Output "=== Current Network Environment Status ==="
    Write-Output "Auto-Discovered NICs: Ethernet='$ethName' | WLAN='$wlanName'"
    Write-Output ("Active Wi-Fi SSID   : " + $(if ($ssid) { $ssid } else { "(disconnected)" }))
    Write-Output ("Physical Gateway    : $($gw.IP) (MAC: $($gw.MAC))")
    if ($eth)  { Write-Output ("$ethName IP/DNS     : IP=$($eth.IpMode) | DNS=$($eth.DnsMode) [Static: $($eth.DnsServers -join ',')] [Live: $($eth.LiveDns -join ',')]") }
    if ($wlan) { Write-Output ("$wlanName IP/DNS    : IP=$($wlan.IpMode) | DNS=$($wlan.DnsMode) [Static: $($wlan.DnsServers -join ',')] [Live: $($wlan.LiveDns -join ',')]") }
    Write-Output ("WLAN Tuning         : Band='$($wt.PreferredBand)' ($($wt.PreferredBandSemantic)) | Roam='$($wt.RoamAggressiveness)' ($($wt.RoamAggressivenessSemantic))")
    if ($matched) {
        Write-Output ("Auto-Matched Profile: [$($matched.Profile.Name)] ($($matched.Reason))")
    } else {
        Write-Output "Auto-Matched Profile: (none - run Save -Name <env> -AddCurrentMatchers to bind this environment)"
    }
    exit 0
}

# --- ACTION: SAVE ---
if ($Action -eq "Save") {
    if (-not $Name -or $Name -notmatch '^[a-zA-Z0-9_-]+$') {
        Write-Error "Provide a valid alphanumeric -Name (e.g. home, campus, lab)."
        exit 1
    }
    $ssid = Get-CurrentWifiSsid
    $gw   = Get-PhysicalGatewayInfo
    $eth  = Get-NicDnsConfig -Alias $ethName
    $wlan = Get-NicDnsConfig -Alias $wlanName
    $wt   = Get-WlanTuningState -Alias $wlanName

    $outPath = Join-Path $profileDir "$Name.json"
    $existingSsids = @(); $existingMacs = @(); $existingDesc = $Description; $existingNotes = ""
    if (Test-Path $outPath) {
        try {
            $old = Get-Content -Path $outPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $existingSsids = @($old.MatchSsids | Where-Object { $_ })
            $existingMacs  = @($old.MatchGatewayMacs | Where-Object { $_ })
            if (-not $existingDesc) { $existingDesc = $old.Description }
            if ($old.Notes)         { $existingNotes = $old.Notes }
        } catch {}
    }
    if ($AddCurrentMatchers) {
        if ($ssid -and ($existingSsids -notcontains $ssid))   { $existingSsids += $ssid }
        if ($gw.MAC -and ($existingMacs -notcontains $gw.MAC)) { $existingMacs += $gw.MAC }
    }

    $profileObj = [ordered]@{
        Name             = $Name
        Description      = $existingDesc
        UpdatedAt        = (Get-Date -Format "yyyy-MM-dd HH:mm:ss")
        MatchSsids       = @($existingSsids)
        MatchGatewayMacs = @($existingMacs)
        ClearProxyEnv    = $true
        Ethernet         = [ordered]@{
            Role       = "Ethernet"
            IpMode     = if ($eth) { $eth.IpMode } else { "DHCP" }
            StaticIp   = if ($eth) { $eth.StaticIp } else { $null }
            DnsMode    = if ($eth) { $eth.DnsMode } else { "DHCP" }
            DnsServers = if ($eth) { @($eth.DnsServers) } else { @() }
        }
        Wlan             = [ordered]@{
            Role       = "Wlan"
            IpMode     = if ($wlan) { $wlan.IpMode } else { "DHCP" }
            StaticIp   = if ($wlan) { $wlan.StaticIp } else { $null }
            DnsMode    = if ($wlan) { $wlan.DnsMode } else { "DHCP" }
            DnsServers = if ($wlan) { @($wlan.DnsServers) } else { @() }
        }
        WlanTuning       = [ordered]@{
            PreferredBand      = if ($wt.PreferredBandSemantic) { $wt.PreferredBandSemantic } else { "5GHz" }
            RoamAggressiveness = if ($wt.RoamAggressivenessSemantic) { $wt.RoamAggressivenessSemantic } else { "RoamMedium" }
        }
        Notes            = $existingNotes
    }

    $json = $profileObj | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($outPath, $json + "`r`n", $script:Utf8NoBom)
    Write-Host "[SAVED] Profile '$Name' saved to: $outPath" -ForegroundColor Green
    Write-Output $json
    exit 0
}

# --- ACTION: AUTO -> resolve target profile then fall through to Switch ---
if ($Action -eq "Auto") {
    $ssid = Get-CurrentWifiSsid
    $gw   = Get-PhysicalGatewayInfo
    $matched = Find-MatchingProfile -Ssid $ssid -GwMac $gw.MAC
    if (-not $matched) {
        Write-Host "[NO MATCH] SSID='$ssid', GatewayMAC='$($gw.MAC)' did not match any profile in $profileDir." -ForegroundColor Yellow
        exit 0
    }
    $Name = $matched.Profile.Name
    Write-Host "[AUTO-MATCHED] Profile '$Name' via $($matched.Reason)" -ForegroundColor Cyan
}

# --- ACTION: SWITCH ---
if (-not $Name) { Write-Error "Missing -Name for Switch."; exit 1 }
$profilePath = Join-Path $profileDir "$Name.json"
if (-not (Test-Path $profilePath)) { Write-Error "Profile not found: $profilePath"; exit 1 }

if ($Execute -and -not $ConfirmedByUser) {
    Write-Error "Refusing to switch without -ConfirmedByUser after explicit user authorization."
    exit 1
}

$prof = Get-Content -Path $profilePath -Raw -Encoding UTF8 | ConvertFrom-Json
$ts = Get-Date -Format "yyyyMMdd_HHmmss"
$logFile   = Join-Path $logDir "profile_switch_$ts.log"
$latestLog = Join-Path $logDir "profile_switch_latest.log"
$undoFile  = if ($PreUndoFile) { $PreUndoFile } else { Join-Path $logDir "undo_profile_switch_$ts.ps1" }

# Execute User-scoped HKCU proxy cleanup BEFORE UAC elevation
$userProxyResult = $null
if ($prof.ClearProxyEnv -and -not $Elevated) {
    $userProxyResult = Clear-UserProxyEnvVars -Execute:$Execute
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($Execute -and -not $isAdmin) {
    $seedUndo = @(
        "# Auto-generated rollback before switching to profile '$($prof.Name)' at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
        '$ErrorActionPreference = "Continue"'
    )
    if ($userProxyResult -and $userProxyResult.UndoLines.Count -gt 0) { $seedUndo += $userProxyResult.UndoLines }
    [System.IO.File]::WriteAllText($undoFile, ($seedUndo -join "`r`n") + "`r`n", $script:Utf8NoBom)

    $argList = @(
        "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$scriptPath`"",
        "-Action", "Switch", "-Name", "`"$Name`"", "-Execute", "-ConfirmedByUser", "-Elevated",
        "-PreUndoFile", "`"$undoFile`""
    )
    if ($ethName)  { $argList += @("-EthernetName", "`"$ethName`"") }
    if ($wlanName) { $argList += @("-WlanName", "`"$wlanName`"") }
    Write-Host "Requesting Administrator privileges (UAC) to switch network profile to '$Name'..." -ForegroundColor Cyan
    Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList ($argList -join " ") -Wait
    if (Test-Path $latestLog) { Get-Content -Path $latestLog -Encoding UTF8 | Write-Host }
    exit 0
}

Initialize-NetLogFile -LogFile $logFile
function Log { param([string]$t) Write-NetLog -Text $t -LogFile $logFile }

$mode = if ($Execute) { "EXECUTE" } else { "DRY-RUN" }
Log "============================================================"
Log "Network Profile Switch [$mode] -> '$($prof.Name)' ($(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))"
Log "Auto-NICs: Ethernet='$ethName' | WLAN='$wlanName'"
if ($prof.Description) { Log "Description: $($prof.Description)" }
Log "============================================================"

$undoLines = if ($PreUndoFile -and (Test-Path $PreUndoFile)) {
    @(Get-Content -Path $PreUndoFile -Encoding UTF8)
} else {
    @(
        "# Auto-generated rollback before switching to profile '$($prof.Name)' at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
        '$ErrorActionPreference = "Continue"'
    )
}

if ($userProxyResult) {
    foreach ($a in $userProxyResult.Actions) { Log $a }
    if (-not $PreUndoFile) { $undoLines += $userProxyResult.UndoLines }
}

# 1. Apply IP & DNS dynamically mapped to discovered physical Ethernet and WLAN
$roleMap = @(
    @{ Entry = $prof.Ethernet; Alias = $ethName },
    @{ Entry = $prof.Wlan;     Alias = $wlanName }
)
foreach ($pair in $roleMap) {
    $entry = $pair.Entry
    $alias = $pair.Alias
    if (-not $entry -or -not $alias) { continue }
    $cur = Get-NicDnsConfig -Alias $alias
    if (-not $cur) { Log "[SKIP] Adapter '$alias' not found."; continue }

    if ($cur.DnsMode -eq "Static" -and $cur.DnsServers.Count -gt 0) {
        $j = ($cur.DnsServers | ForEach-Object { "'$_'" }) -join ","
        $undoLines += "Set-DnsClientServerAddress -InterfaceAlias '$alias' -ServerAddresses @($j)"
    } else {
        $undoLines += "Set-DnsClientServerAddress -InterfaceAlias '$alias' -ResetServerAddresses"
    }

    if ($entry.IpMode -eq "DHCP" -and $cur.IpMode -eq "Static") {
        if ($Execute) {
            Set-NetIPInterface -InterfaceAlias $alias -Dhcp Enabled
            Log "[APPLIED] $alias IPv4 -> DHCP"
        } else {
            Log "[DRY-RUN] Would set $alias IPv4 -> DHCP (current: Static)"
        }
    } elseif ($entry.IpMode -eq "Static" -and $entry.StaticIp) {
        if ($Execute) {
            Get-NetIPAddress -InterfaceAlias $alias -AddressFamily IPv4 -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
            New-NetIPAddress -InterfaceAlias $alias -IPAddress $entry.StaticIp.IPAddress -PrefixLength $entry.StaticIp.PrefixLength -DefaultGateway $entry.StaticIp.Gateway | Out-Null
            Log "[APPLIED] $alias IPv4 -> Static $($entry.StaticIp.IPAddress)/$($entry.StaticIp.PrefixLength) GW $($entry.StaticIp.Gateway)"
        } else {
            Log "[DRY-RUN] Would set $alias IPv4 -> Static $($entry.StaticIp.IPAddress)/$($entry.StaticIp.PrefixLength)"
        }
    }

    $targetDns = @($entry.DnsServers | Where-Object { $_ })
    if ($entry.DnsMode -eq "Static" -and $targetDns.Count -gt 0) {
        if ($Execute) {
            Set-DnsClientServerAddress -InterfaceAlias $alias -ServerAddresses $targetDns
            Log "[APPLIED] $alias IPv4 DNS -> Static ($($targetDns -join ', '))"
        } else {
            Log "[DRY-RUN] Would set $alias IPv4 DNS -> Static ($($targetDns -join ', ')) [current: $($cur.DnsMode) ($($cur.LiveDns -join ', '))]"
        }
    } else {
        if ($Execute) {
            Set-DnsClientServerAddress -InterfaceAlias $alias -ResetServerAddresses
            Log "[APPLIED] $alias IPv4 DNS -> DHCP (Auto)"
        } else {
            Log "[DRY-RUN] Would set $alias IPv4 DNS -> DHCP (Auto) [current: $($cur.DnsMode) ($($cur.LiveDns -join ', '))]"
        }
    }
}

# 2. Apply WLAN tuning using locale-independent semantic matcher
if ($prof.WlanTuning -and $wlanName) {
    $wlanPairs = @(
        @{ Key = "RoamingPreferredBandType"; Target = $prof.WlanTuning.PreferredBand },
        @{ Key = "RoamAggressiveness";       Target = $prof.WlanTuning.RoamAggressiveness }
    )
    foreach ($item in $wlanPairs) {
        if (-not $item.Target) { continue }
        $prop = Get-NetAdapterAdvancedProperty -Name $wlanName -ErrorAction SilentlyContinue |
            Where-Object { $_.RegistryKeyword -eq $item.Key } | Select-Object -First 1
        if (-not $prop) { Log "[SKIP] $wlanName does not expose $($item.Key)"; continue }
        $resolved = Resolve-NicPropertyDisplayValue -ValidValues $prop.ValidDisplayValues -SemanticOrRaw $item.Target
        if (-not $resolved) { Log "[SKIP] No matching display value on $wlanName for $($item.Key)='$($item.Target)'"; continue }
        if ($resolved -ne $prop.DisplayValue) {
            $undoLines += "Set-NetAdapterAdvancedProperty -Name '$wlanName' -RegistryKeyword '$($item.Key)' -DisplayValue '$($prop.DisplayValue)'"
            if ($Execute) {
                Set-NetAdapterAdvancedProperty -Name $wlanName -RegistryKeyword $item.Key -DisplayValue $resolved
                Log "[APPLIED] $wlanName $($item.Key): $($prop.DisplayValue) -> $resolved"
            } else {
                Log "[DRY-RUN] Would set $wlanName $($item.Key): $($prop.DisplayValue) -> $resolved"
            }
        } else {
            Log "[NO-CHANGE] $wlanName $($item.Key) already '$($prop.DisplayValue)'"
        }
    }
}

if ($Execute) {
    Clear-DnsClientCache -ErrorAction SilentlyContinue
    Log "[APPLIED] Cleared Windows DNS client cache."
    $undoLines += "Clear-DnsClientCache -ErrorAction SilentlyContinue"
    [System.IO.File]::WriteAllText($undoFile, ($undoLines -join "`r`n") + "`r`n", $script:Utf8NoBom)
    Log "[ROLLBACK READY] $undoFile"
}

if ($prof.Notes) { Log "`n[Profile Notes] $($prof.Notes)" }
Copy-Item -Force $logFile $latestLog
Log "`nFinished [$mode]. Log: $latestLog"
