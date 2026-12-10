# ============================================================
#  Disk cleanup driven by a plan (plan.json next to the script, or -PlanPath).
#  Run as ADMINISTRATOR. Every step shows what it will remove and how much,
#  and asks for consent (Y/N; T for "tak" also works). Deletion is PERMANENT
#  (bypasses the Recycle Bin). Log: cleanup_log.txt next to the script.
# ============================================================
param([string]$PlanPath = '')
$ErrorActionPreference = 'SilentlyContinue'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $PlanPath) { $PlanPath = Join-Path $scriptDir 'plan.json' }
$logFile = Join-Path $scriptDir 'cleanup_log.txt'
$adminOk = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $adminOk) { Write-Host 'Run PowerShell as administrator and try again.' -ForegroundColor Red; exit 1 }
if (-not (Test-Path -LiteralPath $PlanPath)) { Write-Host "Plan not found: $PlanPath" -ForegroundColor Red; exit 1 }
$plan = Get-Content -LiteralPath $PlanPath -Raw -Encoding UTF8 | ConvertFrom-Json

function Write-Log([string]$msg) { $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg"; Add-Content -Path $logFile -Value $line -Encoding UTF8; Write-Host $msg }
function Get-FreeGB { [math]::Round((Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace / 1GB, 2) }
function Resolve-PlanPath([string]$raw) { return [Environment]::ExpandEnvironmentVariables($raw) }
function Get-SizeMB([string]$target) {
  if (-not (Test-Path -LiteralPath $target)) { return 0 }
  $it = Get-Item -LiteralPath $target -Force
  if (-not $it.PSIsContainer) { return [math]::Round($it.Length / 1MB) }
  $sum = (Get-ChildItem -LiteralPath $target -Recurse -Force -File | Measure-Object Length -Sum).Sum
  return [math]::Round([double]$sum / 1MB)
}
function Ask([string]$q) { return ((Read-Host "$q (Y/N)") -match '^[YyTt]') }

# Uninstall strings come from the registry and are run elevated, so they are never
# passed to cmd.exe. Returns Ok, Exe, Arguments, Reason.
function New-UninstallResult([bool]$ok, [string]$exe, [string]$arguments, [string]$reason) {
  return [pscustomobject]@{ Ok = $ok; Exe = $exe; Arguments = $arguments; Reason = $reason }
}
function Resolve-UninstallCommand([string]$raw) {
  if ([string]::IsNullOrWhiteSpace($raw)) { return (New-UninstallResult $false '' '' 'empty uninstall string') }
  if ($raw -match '[&|<>^%\r\n]') { return (New-UninstallResult $false '' '' 'uninstall string contains shell characters') }
  $cmd = $raw.Trim()
  $exe = ''
  $arguments = ''
  if ($cmd -match '^"?(?:[^"]*\\)?msiexec(?:\.exe)?"?(?:\s|/|$)') {
    $guidRx = '(?:^|\s|")/[XxIi]\s*(\{[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\})(?=\s|$)'
    $msiRest = $cmd -replace '^"?(?:[^"]*\\)?msiexec(?:\.exe)?"?', ' '
    $guidMatch = [regex]::Match($msiRest, $guidRx)
    if (-not $guidMatch.Success) { return (New-UninstallResult $false '' '' 'msiexec without /X or /I and a product GUID') }
    $exe = Join-Path $env:SystemRoot 'System32\msiexec.exe'
    $arguments = '/x ' + $guidMatch.Groups[1].Value
  } elseif ($cmd -match '^"([^"]+)"\s*(.*)$') {
    $exe = $Matches[1]
    $arguments = $Matches[2]
  } else {
    if (Test-Path -LiteralPath $cmd -PathType Leaf) {
      $exe = $cmd
    } else {
      foreach ($exeMatch in [regex]::Matches($cmd, '\.exe(?=\s|$)', 'IgnoreCase')) {
        $prefix = $cmd.Substring(0, $exeMatch.Index + 4)
        if (Test-Path -LiteralPath $prefix -PathType Leaf) {
          $exe = $prefix
          $arguments = $cmd.Substring($prefix.Length).TrimStart()
          break
        }
      }
    }
    if (-not $exe) { return (New-UninstallResult $false '' '' 'uninstaller file not found') }
  }
  if ($exe -notmatch '^[A-Za-z]:\\') { return (New-UninstallResult $false $exe '' 'uninstaller path is not an absolute local path') }
  if ($exe -notmatch '\.exe$') { return (New-UninstallResult $false $exe '' 'uninstaller is not an .exe file') }
  if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { return (New-UninstallResult $false $exe '' 'uninstaller file not found') }
  $blocked = 'cmd','powershell','pwsh','wscript','cscript','mshta','rundll32','regsvr32'
  if ($blocked -contains [IO.Path]::GetFileNameWithoutExtension($exe).ToLowerInvariant()) {
    return (New-UninstallResult $false $exe '' 'uninstall string runs a shell or script host')
  }
  return (New-UninstallResult $true $exe $arguments '')
}
# Pure string check: uninstallers stored under the user profile are not trusted.
function Test-TrustedExeLocation([string]$exe) {
  if ([string]::IsNullOrWhiteSpace($exe)) { return $false }
  $full = $exe
  try { $full = [IO.Path]::GetFullPath($exe) } catch { return $false }
  $usersRoot = "$($env:SystemDrive)\Users\"
  return (-not $full.StartsWith($usersRoot, [StringComparison]::OrdinalIgnoreCase))
}

# Restore points: delete older shadows only if a new restore point (higher
# SequenceNumber, our description) AND a new shadow copy both exist.
# Returns Ok, Reason and DeleteIds (client-accessible shadows from the before-set).
function Get-RestorePruneDecision($shadowsBefore, [int64]$maxSeqBefore, $pointsAfter, $shadowsAfter, [string]$description) {
  $beforeIds = @{}
  foreach ($sh in @($shadowsBefore)) { if ($sh -and $sh.ID) { $beforeIds[[string]$sh.ID] = $true } }
  $newPoints = @(@($pointsAfter) | Where-Object { $_ -and ([int64]$_.SequenceNumber -gt $maxSeqBefore) -and ($_.Description -eq $description) })
  $newShadows = @(@($shadowsAfter) | Where-Object { $_ -and $_.ID -and (-not $beforeIds.ContainsKey([string]$_.ID)) })
  if ($newPoints.Count -eq 0) { return [pscustomobject]@{ Ok = $false; Reason = 'no new restore point found'; DeleteIds = @() } }
  if ($newShadows.Count -eq 0) { return [pscustomobject]@{ Ok = $false; Reason = 'no new shadow copy found'; DeleteIds = @() } }
  $toDelete = @(@($shadowsAfter) | Where-Object { $_ -and $_.ClientAccessible -and $_.ID -and $beforeIds.ContainsKey([string]$_.ID) } | ForEach-Object { [string]$_.ID })
  return [pscustomobject]@{ Ok = $true; Reason = ''; DeleteIds = $toDelete }
}

# Group: title, optional note, entries[{path, mode: Contents|Whole}]
function Invoke-Group($grp) {
  Write-Host ''
  Write-Host "=== $($grp.title) ===" -ForegroundColor Cyan
  if ($grp.note) { Write-Host "  $($grp.note)" -ForegroundColor DarkYellow }
  $existing = @()
  $total = 0
  foreach ($e in $grp.entries) {
    $full = Resolve-PlanPath $e.path
    if (Test-Path -LiteralPath $full) {
      $mb = Get-SizeMB $full
      $total += $mb
      $existing += [pscustomobject]@{ Path = $full; Mode = $e.mode }
      Write-Host ("  {0,8} MB  {1}{2}" -f $mb, $full, $(if ($e.mode -eq 'Contents') { '  (contents)' } else { '' }))
    }
  }
  if ($existing.Count -eq 0) { Write-Host '  (nothing to remove)'; return }
  Write-Host ("  TOTAL: {0:N1} GB" -f ($total / 1024)) -ForegroundColor Yellow
  if (-not (Ask '  Delete the above PERMANENTLY?')) { Write-Log "SKIPPED: $($grp.title)"; return }
  foreach ($x in $existing) {
    if ($x.Mode -eq 'Contents') {
      Get-ChildItem -LiteralPath $x.Path -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    } else {
      Remove-Item -LiteralPath $x.Path -Recurse -Force -ErrorAction SilentlyContinue
    }
    $left = Get-SizeMB $x.Path
    if ($left -gt 0) { Write-Log ("  removed: {0}  ({1} MB left in files in use)" -f $x.Path, $left) }
    else { Write-Log ("  removed: {0}" -f $x.Path) }
  }
}

$freeStart = Get-FreeGB
Write-Log "===== Cleanup start. Free on C: $freeStart GB ====="

# 0. Close the apps whose caches are cleaned
if ($plan.closeApps) {
  $names = @($plan.closeApps)
  $running = Get-Process | Where-Object { $names -contains $_.ProcessName } | Select-Object -ExpandProperty ProcessName -Unique
  if ($running) {
    Write-Host "Running: $($running -join ', '). Close games and these apps first." -ForegroundColor Yellow
    if (Ask 'Close them now automatically?') {
      Get-Process | Where-Object { $names -contains $_.ProcessName } | Stop-Process -Force
      Start-Sleep -Seconds 3
      Write-Log "Closed: $($running -join ', ')"
    }
  }
}

# 1. File groups
foreach ($grp in @($plan.groups)) { if ($grp) { Invoke-Group $grp } }

# 2. Identical "file (1).ext" duplicates in Downloads (hash compared)
if ($plan.dedupeDownloads) {
  $dl = Join-Path $env:USERPROFILE 'Downloads'
  Write-Host ''
  Write-Host '=== Identical duplicates in Downloads ===' -ForegroundColor Cyan
  $dupes = @()
  foreach ($f in (Get-ChildItem -LiteralPath $dl -File -Force | Where-Object { $_.BaseName -match '^(.*) \(\d+\)$' })) {
    $orig = Join-Path $dl (($f.BaseName -replace ' \(\d+\)$', '') + $f.Extension)
    if ((Test-Path -LiteralPath $orig) -and ((Get-Item -LiteralPath $orig).Length -eq $f.Length)) {
      if ((Get-FileHash -LiteralPath $orig).Hash -eq (Get-FileHash -LiteralPath $f.FullName).Hash) { $dupes += $f }
    }
  }
  if ($dupes.Count -gt 0) {
    $dupes | ForEach-Object { Write-Host "  $($_.Name)" }
    if (Ask "  Delete $($dupes.Count) identical copies (the originals stay)?") { $dupes | Remove-Item -Force; Write-Log "Removed $($dupes.Count) duplicates in Downloads" }
  } else { Write-Host '  (none)' }
}

# 3. System steps
$sys = $plan.system
if ($sys.cleanmgr) {
  Write-Host ''
  Write-Host '=== Windows Disk Cleanup (updates, old drivers, logs, error reports) ===' -ForegroundColor Cyan
  Write-Host '  Note: afterwards old updates cannot be uninstalled and old driver versions are gone.' -ForegroundColor DarkYellow
  if (Ask '  Run it?') {
    $vc = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches'
    $handlers = 'Active Setup Temp Folders','D3D Shader Cache','Delivery Optimization Files','Device Driver Packages','Downloaded Program Files',
                'Internet Cache Files','Old ChkDsk Files','Setup Log Files','System error memory dump files','System error minidump files',
                'Temporary Files','Temporary Setup Files','Update Cleanup','Windows Error Reporting Files','Windows Upgrade Log Files'
    foreach ($h in $handlers) { if (Test-Path "$vc\$h") { Set-ItemProperty -Path "$vc\$h" -Name 'StateFlags0064' -Value 2 -Type DWord } }
    Write-Host '  Working (a few minutes)...'
    Start-Process -FilePath cleanmgr.exe -ArgumentList '/sagerun:64' -Wait
    Write-Log 'Disk Cleanup (cleanmgr /sagerun:64) finished'
  }
}
if ($sys.dism) {
  Write-Host ''
  Write-Host '=== Windows component store (WinSxS) ===' -ForegroundColor Cyan
  if (Ask '  Run DISM /StartComponentCleanup (without /ResetBase)?') { Dism.exe /Online /Cleanup-Image /StartComponentCleanup; Write-Log 'DISM StartComponentCleanup finished' }
}
if ($sys.hibernateOff) {
  Write-Host ''
  Write-Host '=== Hibernation (hiberfil.sys) ===' -ForegroundColor Cyan
  Write-Host '  Turning it off also turns off Fast Startup. Do not do this on a laptop that you hibernate.'
  if (Ask '  Turn hibernation off?') { powercfg /h off; Write-Log 'Hibernation turned off (powercfg /h off)' }
}
if ($sys.pruneRestorePoints) {
  Write-Host ''
  Write-Host '=== Restore points ===' -ForegroundColor Cyan
  if (Ask '  Create a new restore point and delete all OLDER ones?') {
    $rpDesc = 'After disk cleanup (Claude)'
    $shadowsBefore = @(Get-CimInstance Win32_ShadowCopy)
    $maxSeqBefore = [int64]0
    foreach ($rp in @(Get-ComputerRestorePoint)) { if ($rp -and ([int64]$rp.SequenceNumber -gt $maxSeqBefore)) { $maxSeqBefore = [int64]$rp.SequenceNumber } }
    $cpWarn = @()
    $cpError = ''
    try {
      Checkpoint-Computer -Description $rpDesc -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop -WarningVariable cpWarn
    } catch { $cpError = [string]$_.Exception.Message }
    $decision = $null
    if (-not $cpError) {
      Write-Host '  Waiting for the new restore point (up to 60 s)...'
      $deadline = (Get-Date).AddSeconds(60)
      while ($true) {
        $decision = Get-RestorePruneDecision $shadowsBefore $maxSeqBefore @(Get-ComputerRestorePoint) @(Get-CimInstance Win32_ShadowCopy) $rpDesc
        # A warning (e.g. the 24 h throttle) means no point was made: check once, do not wait.
        if ($decision.Ok -or (@($cpWarn).Count -gt 0) -or ((Get-Date) -ge $deadline)) { break }
        Start-Sleep -Seconds 3
      }
    }
    if ($decision -and $decision.Ok) {
      $removed = 0
      foreach ($shadowId in @($decision.DeleteIds)) {
        if ($shadowId -notmatch '^\{[0-9A-Fa-f-]{36}\}$') { Write-Log "  skipped shadow with unexpected ID: $shadowId"; continue }
        vssadmin delete shadows /shadow="$shadowId" /quiet | Out-Null
        if ($LASTEXITCODE -eq 0) { $removed++ } else { Write-Log "  could not remove shadow $shadowId (vssadmin exit $LASTEXITCODE)" }
      }
      Write-Log "Restore points: new point created; removed $removed of $(@($decision.DeleteIds).Count) older restore points"
    } else {
      if ($cpError) { $why = "Checkpoint-Computer failed: $cpError" }
      elseif (@($cpWarn).Count -gt 0) { $why = "Checkpoint-Computer warning: $(@($cpWarn)[0])" }
      elseif ($decision) { $why = $decision.Reason }
      else { $why = 'unknown' }
      $why = $why -replace '[^\x20-\x7E]', '?'
      Write-Log "Restore points: new point not created ($why) - older points kept"
    }
  }
}

# 4. Uninstall Store (Appx) apps
if ($plan.uninstallAppx) {
  $wanted = @($plan.uninstallAppx)
  $found = @(Get-AppxPackage | Where-Object { $wanted -contains $_.Name })
  Write-Host ''
  Write-Host '=== Store apps to uninstall ===' -ForegroundColor Cyan
  if ($found.Count -gt 0) {
    $found | ForEach-Object { Write-Host "  $($_.Name)" }
    if (Ask '  Uninstall?') { foreach ($pkg in $found) { Remove-AppxPackage -Package $pkg.PackageFullName; Write-Log "Uninstalled: $($pkg.Name)" } }
  } else { Write-Host '  (none found)' }
}

# 5. Uninstall Win32 programs (by exact DisplayName) with the vendor's uninstaller
if ($plan.uninstallWin32) {
  $hklmKeys = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
  $hkcuKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
  foreach ($appName in @($plan.uninstallWin32)) {
    Write-Host ''
    Write-Host "=== Uninstall: $appName ===" -ForegroundColor Cyan
    $fromHkcu = $false
    $entry = Get-ItemProperty $hklmKeys | Where-Object { $_.DisplayName -eq $appName } | Select-Object -First 1
    if (-not $entry) {
      $entry = Get-ItemProperty $hkcuKey | Where-Object { $_.DisplayName -eq $appName } | Select-Object -First 1
      if ($entry) { $fromHkcu = $true }
    }
    if (-not ($entry -and $entry.UninstallString)) { Write-Host '  (not found)'; continue }
    $skipWhy = ''
    $resolved = $null
    if ($fromHkcu) { $skipWhy = 'registered for the current user only (HKCU)' }
    else {
      $resolved = Resolve-UninstallCommand ([string]$entry.UninstallString)
      if (-not $resolved.Ok) { $skipWhy = $resolved.Reason }
      elseif (-not (Test-TrustedExeLocation $resolved.Exe)) { $skipWhy = 'uninstaller is in a user folder' }
    }
    if ($skipWhy) { Write-Log "SKIPPED uninstall: $appName - $skipWhy; uninstall it in Settings > Apps"; continue }
    Write-Host "  Will run: $($resolved.Exe)"
    if ($resolved.Arguments) { Write-Host "  Arguments: $($resolved.Arguments)" } else { Write-Host '  Arguments: (none)' }
    if (Ask '  Start the uninstaller? (finish it in the vendor window)') {
      try {
        if ($resolved.Arguments) { Start-Process -FilePath $resolved.Exe -ArgumentList $resolved.Arguments -Wait -ErrorAction Stop }
        else { Start-Process -FilePath $resolved.Exe -Wait -ErrorAction Stop }
        Write-Log "Started uninstaller: $appName (check in Settings > Apps that it is gone)"
      } catch {
        Write-Log "FAILED uninstall: $appName - $($_.Exception.Message -replace '[^\x20-\x7E]', '?')"
      }
    }
  }
}

$freeEnd = Get-FreeGB
Write-Log ("===== Done. Free on C: {0} GB (was {1} GB) -> recovered {2:N1} GB =====" -f $freeEnd, $freeStart, ($freeEnd - $freeStart))
Write-Host ''
Write-Host 'Done. A restart is recommended.' -ForegroundColor Green
