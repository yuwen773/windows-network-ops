# ============================================================
# Windows Network Ops - Automated Skill Verification Gate
# Validates: quick_validate.py, PS 5.1 AST, zero-hardcode/privacy
# scan, zero-arg Dry-Run smoke tests, and optional live read-only timing.
# ============================================================

param(
    [switch]$RunLiveAudit
)

$ErrorActionPreference = "Continue"
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$skillDir  = Split-Path -Parent $scriptDir
$failures  = @()

function Pass { param([string]$m) Write-Host "[PASS] $m" -ForegroundColor Green }
function Fail { param([string]$m) Write-Host "[FAIL] $m" -ForegroundColor Red; $script:failures += $m }

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "Windows Network Ops - Skill Verification Gate" -ForegroundColor Cyan
Write-Host "Skill Dir: $skillDir" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan

# 1. skill-creator quick_validate.py (if available)
#    Look in both known install roots. The validator is invoked with -X utf8 on
#    purpose: on a non-UTF-8 system locale (GBK on zh-CN Windows) Python would
#    otherwise decode this UTF-8 SKILL.md with the ANSI code page and abort with
#    UnicodeDecodeError - a false failure that has nothing to do with the skill.
$validator = @(
    (Join-Path $env:USERPROFILE ".agents\skills\skill-creator\scripts\quick_validate.py"),
    (Join-Path $env:USERPROFILE ".claude\skills\skill-creator\scripts\quick_validate.py")
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

$pythonExe = (Get-Command python -ErrorAction SilentlyContinue).Source
if ($validator -and $pythonExe) {
    $prevPyUtf8 = $env:PYTHONUTF8
    try {
        $env:PYTHONUTF8 = "1"
        $vOut = & $pythonExe -X utf8 $validator $skillDir 2>&1
    } finally {
        if ($null -eq $prevPyUtf8) { Remove-Item Env:PYTHONUTF8 -ErrorAction SilentlyContinue }
        else { $env:PYTHONUTF8 = $prevPyUtf8 }
    }
    if ($LASTEXITCODE -eq 0) { Pass "quick_validate.py: $($vOut -join ' ')" }
    else { Fail "quick_validate.py failed: $($vOut -join ' ')" }
} else {
    Write-Host "[SKIP] quick_validate.py unavailable (validator or python not found)" -ForegroundColor Yellow
}

# 2. PowerShell 5.1 AST syntax check for every script in scripts/
$psFiles = @(Get-ChildItem -Path $scriptDir -Filter "*.ps1" | Sort-Object Name)
foreach ($f in $psFiles) {
    $tokens = $null; $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    if ($errors.Count -eq 0) { Pass "AST syntax OK: $($f.Name)" }
    else { Fail "AST syntax error in $($f.Name): $($errors -join '; ')" }
}

# 3. Zero-Hardcode & Privacy Static Gate
#    Only publicly unsafe literals are banned here: private user paths, API keys
#    and hardcoded MAC addresses. Machine-specific strings (your real SSID, your
#    adapter names) belong in .privacy-denylist.local - a gitignored file next to
#    SKILL.md - so a published skill never carries someone else's network, while
#    the maintainer still gets a strict check on their own machine.
$patterns = New-Object System.Collections.Generic.List[string]
$patterns.Add('C:\\Users\\(?!dev\\|user\\|YourName|runneradmin|runner|Administrator|Default|Public|<user>|<name>|<username>)[A-Za-z0-9._<>-]+')
$patterns.Add('sk-[A-Za-z0-9]{20,}')
$patterns.Add('ghp_[A-Za-z0-9]{20,}')
$patterns.Add('AKIA[0-9A-Z]{16}')
$patterns.Add('-----BEGIN (?:RSA |OPENSSH |EC )?PRIVATE KEY-----')
$patterns.Add('(?i)(?<![0-9a-f])(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}(?![0-9a-f])')

$localDenylist = Join-Path $skillDir ".privacy-denylist.local"
if (Test-Path -LiteralPath $localDenylist) {
    Get-Content -LiteralPath $localDenylist -Encoding UTF8 | ForEach-Object {
        $line = $_.Trim()
        if ($line -and -not $line.StartsWith('#')) { $patterns.Add($line) }
    }
}
$forbiddenPattern = ($patterns | ForEach-Object { "(?:$_)" }) -join '|'

$scanFiles = @(Get-ChildItem -Path $skillDir -Recurse -File | Where-Object {
    $_.Name -ne '.privacy-denylist.local' -and
    $_.FullName -notmatch '\\\.git\\' -and
    $_.Extension -notin @('.gif','.png','.jpg','.ico')
})
$leaks = @()
foreach ($sf in $scanFiles) {
    $hits = @(Select-String -Path $sf.FullName -Pattern $forbiddenPattern -ErrorAction SilentlyContinue)
    foreach ($h in $hits) { $leaks += "$($sf.Name):$($h.LineNumber) -> $($h.Line.Trim())" }
}
if ($leaks.Count -eq 0) {
    Pass "No private path / secret / hardcoded MAC across $($scanFiles.Count) skill files"
} else {
    # Parenthesize the whole expression: in command argument mode
    # `Fail "x" + $y` would bind only "x" to the parameter and silently drop
    # the leak list - a gate that fails without saying why.
    Fail ("Hardcode/Privacy hits found:" + [Environment]::NewLine + "  " + ($leaks -join ([Environment]::NewLine + "  ")))
}

# 4. Zero-arg Dry-Run Gate (proves dynamic physical NIC discovery works with zero adapter args)
$tweakOut = @(powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scriptDir "apply-net-tweaks.ps1") -ClearProxyEnv -SetDns "223.5.5.5,119.29.29.29" -TuneEthernet -Prefer5GHz 2>&1)
if ($LASTEXITCODE -eq 0 -and ($tweakOut -join "`n") -match "Auto-NIC Ethernet='.+'") {
    Pass "apply-net-tweaks.ps1 zero-arg Dry-Run OK (auto-discovered physical NICs)"
} else {
    Fail "apply-net-tweaks.ps1 zero-arg Dry-Run failed (exit=$LASTEXITCODE)"
}

foreach ($act in @("List", "Status", "Auto")) {
    $pOut = @(powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scriptDir "net-profile.ps1") -Action $act 2>&1)
    if ($LASTEXITCODE -eq 0) { Pass "net-profile.ps1 -Action $act zero-arg OK" }
    else { Fail "net-profile.ps1 -Action $act failed (exit=$LASTEXITCODE): $($pOut -join ' ')" }
}

$swOut = @(powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scriptDir "net-profile.ps1") -Action Switch -Name campus 2>&1)
if ($LASTEXITCODE -eq 0 -and ($swOut -join "`n") -match "DRY-RUN") {
    Pass "net-profile.ps1 -Action Switch -Name campus zero-arg Dry-Run OK"
} else {
    # A missing profile is an environment gap, not a broken script: seed the
    # fixture from the machine's own current state and retry once.
    $null = @(powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scriptDir "net-profile.ps1") -Action Save -Name campus 2>&1)
    $swOut = @(powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scriptDir "net-profile.ps1") -Action Switch -Name campus 2>&1)
    if ($LASTEXITCODE -eq 0 -and ($swOut -join "`n") -match "DRY-RUN") {
        Pass "net-profile.ps1 -Action Switch -Name campus Dry-Run OK (profile fixture seeded)"
    } else {
        Fail "net-profile.ps1 -Action Switch -Name campus Dry-Run failed (exit=$LASTEXITCODE)"
    }
}

# 5. Optional Live Read-Only Audit Timing & Circuit Breaker Gate
if ($RunLiveAudit) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $aOut = @(powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scriptDir "net-audit.ps1") -PingCount 2 -SkipSpeedtest -SkipWifiScan 2>&1)
    $sw.Stop()
    $sec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    $txt = $aOut -join "`n"
    if ($LASTEXITCODE -eq 0 -and $txt -match "Auto-Discovered Physical NICs" -and $sec -lt 30) {
        $cbHit = if ($txt -match "DNS_TIMEOUT_FASTFAIL") { " (DNS circuit breaker active)" } else { "" }
        Pass "net-audit.ps1 live read-only smoke OK in ${sec}s$cbHit"
    } else {
        Fail "net-audit.ps1 live smoke failed or too slow (${sec}s, exit=$LASTEXITCODE)"
    }
}

Write-Host "`n============================================================" -ForegroundColor Cyan
if ($failures.Count -eq 0) {
    Write-Host "ALL VERIFICATION GATES PASSED!" -ForegroundColor Green
    exit 0
} else {
    Write-Host "VERIFICATION FAILED ($($failures.Count) issues):" -ForegroundColor Red
    foreach ($x in $failures) { Write-Host "  - $x" -ForegroundColor Red }
    exit 1
}
