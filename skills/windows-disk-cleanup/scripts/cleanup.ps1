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
    Checkpoint-Computer -Description 'After disk cleanup (Claude)' -RestorePointType 'MODIFY_SETTINGS'
    $shadows = @(Get-CimInstance Win32_ShadowCopy | Where-Object { $_.ClientAccessible } | Sort-Object InstallDate)
    if ($shadows.Count -gt 1) {
      foreach ($s in $shadows[0..($shadows.Count - 2)]) { vssadmin delete shadows /shadow="$($s.ID)" /quiet | Out-Null }
      Write-Log "Removed $($shadows.Count - 1) old restore points, kept the newest"
    } else { Write-Log 'Restore points: nothing to remove' }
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
  $keys = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*','HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
  foreach ($appName in @($plan.uninstallWin32)) {
    Write-Host ''
    Write-Host "=== Uninstall: $appName ===" -ForegroundColor Cyan
    $entry = Get-ItemProperty $keys | Where-Object { $_.DisplayName -eq $appName } | Select-Object -First 1
    if ($entry -and $entry.UninstallString) {
      Write-Host "  Uninstaller: $($entry.UninstallString)"
      if (Ask '  Start the uninstaller? (finish it in the vendor window)') {
        Start-Process -FilePath 'cmd.exe' -ArgumentList "/c `"$($entry.UninstallString)`"" -Wait
        Write-Log "Started uninstaller: $appName (check in Settings > Apps that it is gone)"
      }
    } else { Write-Host '  (not found)' }
  }
}

$freeEnd = Get-FreeGB
Write-Log ("===== Done. Free on C: {0} GB (was {1} GB) -> recovered {2:N1} GB =====" -f $freeEnd, $freeStart, ($freeEnd - $freeStart))
Write-Host ''
Write-Host 'Done. A restart is recommended.' -ForegroundColor Green
