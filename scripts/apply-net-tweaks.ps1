# ============================================================
# Windows Network Ops - Authorized, Logged & Reversible Tuner
# Default: Dry-Run preview (modifies nothing).
# Use -Execute -ConfirmedByUser to apply with auto-generated undo script.
# Executes user-scoped HKCU proxy cleanup BEFORE UAC elevation.
# ============================================================

param(
    [switch]$Execute,
    [switch]$ConfirmedByUser,
    [switch]$ClearProxyEnv,
    [string]$SetDns = "",
    [switch]$TuneEthernet,
    [switch]$Prefer5GHz,
    [string]$EthernetName = "",
    [string]$WlanName = "",
    [string]$PreUndoFile = "",
    [switch]$Elevated
)

$ErrorActionPreference = "Stop"
$scriptPath = $MyInvocation.MyCommand.Path
. (Join-Path (Split-Path -Parent $scriptPath) "net-common.ps1")

$logDir    = Join-Path $env:LOCALAPPDATA "windows-network-ops\logs"
$ts        = Get-Date -Format "yyyyMMdd_HHmmss"
$logFile   = Join-Path $logDir "apply_tweaks_$ts.log"
$latestLog = Join-Path $logDir "apply_tweaks_latest.log"
$undoFile  = if ($PreUndoFile) { $PreUndoFile } else { Join-Path $logDir "undo_net_tweaks_$ts.ps1" }

if ($Execute -and -not $ConfirmedByUser) {
    Write-Error "Refusing to execute without -ConfirmedByUser after explicit user authorization."
    exit 1
}

$nics = Get-PhysicalNetworkAdapters -EthernetOverride $EthernetName -WlanOverride $WlanName
$ethName  = $nics.EthernetName
$wlanName = $nics.WlanName

$needsAdmin = ($SetDns -ne "") -or $TuneEthernet -or $Prefer5GHz
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# Execute User-scoped HKCU proxy cleanup in CURRENT user context BEFORE UAC elevation
$userProxyResult = $null
if ($ClearProxyEnv -and -not $Elevated) {
    $userProxyResult = Clear-UserProxyEnvVars -Execute:$Execute
}

if ($Execute -and $needsAdmin -and -not $isAdmin) {
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    $seedUndo = @(
        "# Auto-generated rollback script: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
        "# Run in an Administrator PowerShell (and current user session for HKCU env vars) to restore.",
        '$ErrorActionPreference = "Continue"'
    )
    if ($userProxyResult -and $userProxyResult.UndoLines.Count -gt 0) {
        $seedUndo += $userProxyResult.UndoLines
    }
    [System.IO.File]::WriteAllText($undoFile, ($seedUndo -join "`r`n") + "`r`n", $script:Utf8NoBom)

    $argList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$scriptPath`"", "-Execute", "-ConfirmedByUser", "-Elevated", "-PreUndoFile", "`"$undoFile`"")
    if ($ethName)      { $argList += @("-EthernetName", "`"$ethName`"") }
    if ($wlanName)     { $argList += @("-WlanName", "`"$wlanName`"") }
    if ($SetDns)       { $argList += @("-SetDns", "`"$SetDns`"") }
    if ($TuneEthernet) { $argList += "-TuneEthernet" }
    if ($Prefer5GHz)   { $argList += "-Prefer5GHz" }

    Write-Host "Requesting Administrator privileges (UAC) for NIC/DNS tweaks..." -ForegroundColor Cyan
    Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList ($argList -join " ") -Wait
    if (Test-Path $latestLog) { Get-Content -Path $latestLog -Encoding UTF8 | Write-Host }
    exit 0
}

Initialize-NetLogFile -LogFile $logFile
function Log { param([string]$t) Write-NetLog -Text $t -LogFile $logFile }

$mode = if ($Execute) { "EXECUTE" } else { "DRY-RUN" }
Log "============================================================"
Log "Windows Network Ops Tuner [$mode]: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
Log "IsAdmin=$isAdmin | Auto-NIC Ethernet='$ethName' | WLAN='$wlanName'"
Log "============================================================"

$undoLines = if ($PreUndoFile -and (Test-Path $PreUndoFile)) {
    @(Get-Content -Path $PreUndoFile -Encoding UTF8)
} else {
    @(
        "# Auto-generated rollback script: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
        "# Run in an Administrator PowerShell to restore pre-tweak network settings.",
        '$ErrorActionPreference = "Continue"'
    )
}

if ($userProxyResult) {
    Log "`n[Action] Clear User *_proxy environment variables (current-user HKCU scope)"
    if ($userProxyResult.Actions.Count -eq 0) {
        Log "  [NO-CHANGE] No User *_proxy variables set."
    } else {
        foreach ($a in $userProxyResult.Actions) { Log "  $a" }
        if (-not $PreUndoFile) { $undoLines += $userProxyResult.UndoLines }
    }
}

if ($SetDns) {
    $dnsList = @($SetDns.Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
    Log "`n[Action] Set IPv4 DNS -> $($dnsList -join ', ') on '$ethName', '$wlanName'"
    foreach ($nic in @($ethName, $wlanName) | Where-Object { $_ }) {
        $curDns = @((Get-DnsClientServerAddress -InterfaceAlias $nic -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
        if ($curDns.Count -gt 0) {
            $joined = ($curDns | ForEach-Object { "'$_'" }) -join ","
            $undoLines += "Set-DnsClientServerAddress -InterfaceAlias '$nic' -ServerAddresses @($joined)"
        } else {
            $undoLines += "Set-DnsClientServerAddress -InterfaceAlias '$nic' -ResetServerAddresses"
        }
        if ($Execute) {
            Set-DnsClientServerAddress -InterfaceAlias $nic -ServerAddresses $dnsList
            Log "  [APPLIED] $nic IPv4 DNS -> $($dnsList -join ', ') (was: $($curDns -join ', '))"
        } else {
            Log "  [DRY-RUN] Would set $nic IPv4 DNS -> $($dnsList -join ', ') (current: $($curDns -join ', '))"
        }
    }
}

if ($TuneEthernet -and $ethName) {
    Log "`n[Action] Disable Ethernet power/flow-control bottlenecks on '$ethName'"
    $ethProps = @(Get-NetAdapterAdvancedProperty -Name $ethName -ErrorAction SilentlyContinue |
        Where-Object { $_.RegistryKeyword -in @("GigaLite", "EnableGreenEthernet", "*FlowControl") })
    for ($i = 0; $i -lt $ethProps.Count; $i++) {
        $p = $ethProps[$i]
        $targetVal = Resolve-NicPropertyDisplayValue -ValidValues $p.ValidDisplayValues -SemanticOrRaw "Off"
        if (-not $targetVal) { Log "  [SKIP] No Off value found for $($p.DisplayName)"; continue }
        $undoLines += "Set-NetAdapterAdvancedProperty -Name '$ethName' -RegistryKeyword '$($p.RegistryKeyword)' -DisplayValue '$($p.DisplayValue)'"
        if ($Execute) {
            if ($i -lt ($ethProps.Count - 1)) {
                Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword $p.RegistryKeyword -DisplayValue $targetVal -NoRestart
            } else {
                Set-NetAdapterAdvancedProperty -Name $ethName -RegistryKeyword $p.RegistryKeyword -DisplayValue $targetVal
            }
            Log "  [APPLIED] $($p.DisplayName) ($($p.RegistryKeyword)): $($p.DisplayValue) -> $targetVal"
        } else {
            Log "  [DRY-RUN] Would set $($p.DisplayName) ($($p.RegistryKeyword)): $($p.DisplayValue) -> $targetVal"
        }
    }
}

if ($Prefer5GHz -and $wlanName) {
    Log "`n[Action] Set WLAN preferred band to 5GHz on '$wlanName'"
    $p = Get-NetAdapterAdvancedProperty -Name $wlanName -ErrorAction SilentlyContinue |
        Where-Object { $_.RegistryKeyword -eq "RoamingPreferredBandType" } | Select-Object -First 1
    if ($p) {
        $targetVal = Resolve-NicPropertyDisplayValue -ValidValues $p.ValidDisplayValues -SemanticOrRaw "5GHz"
        if ($targetVal) {
            $undoLines += "Set-NetAdapterAdvancedProperty -Name '$wlanName' -RegistryKeyword '$($p.RegistryKeyword)' -DisplayValue '$($p.DisplayValue)'"
            if ($Execute) {
                Set-NetAdapterAdvancedProperty -Name $wlanName -RegistryKeyword $p.RegistryKeyword -DisplayValue $targetVal
                Log "  [APPLIED] $($p.DisplayName): $($p.DisplayValue) -> $targetVal"
            } else {
                Log "  [DRY-RUN] Would set $($p.DisplayName): $($p.DisplayValue) -> $targetVal"
            }
        }
    }
}

if ($Execute) {
    [System.IO.File]::WriteAllText($undoFile, ($undoLines -join "`r`n") + "`r`n", $script:Utf8NoBom)
    Log "`n[ROLLBACK READY] Auto-generated undo script: $undoFile"
    Start-Sleep -Seconds 3
    Log "`n=== Post-Apply Verification ==="
    $verifyNames = @($ethName, $wlanName) | Where-Object { $_ }
    Log (Get-NetAdapter -Name $verifyNames -ErrorAction SilentlyContinue | Select-Object Name, Status, LinkSpeed | Format-Table -AutoSize | Out-String -Width 120)
    Log (Get-DnsClientServerAddress -InterfaceAlias $verifyNames -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object InterfaceAlias, ServerAddresses | Format-Table -AutoSize | Out-String -Width 120)
}

Copy-Item -Force $logFile $latestLog
Log "`nFinished [$mode]. Log: $latestLog"
