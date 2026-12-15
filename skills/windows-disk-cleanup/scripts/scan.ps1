# ============================================================
#  Disk scan - READ ONLY. This script deletes and changes nothing.
#  Collects: folder sizes, large files, caches, Downloads, games, programs,
#  startup items, services, system state -> report.json next to the script.
#  Files that exist only in the cloud (OneDrive) are not counted and never opened,
#  so the scan does not download them. Junctions and links are not followed.
# ============================================================
$ErrorActionPreference = 'SilentlyContinue'
$outDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$sw = [Diagnostics.Stopwatch]::StartNew()
Write-Host "Disk scan (read only). Administrator: $isAdmin" -ForegroundColor Cyan

# BEGIN shared (the same text is in scan.ps1 and cleanup.ps1; a test compares them)
# Users whose desktop (explorer.exe) runs in this session.
function Get-DesktopUsers {
  $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
  $bySid = @{}
  foreach ($proc in @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$sessionId")) {
    if (-not $proc) { continue }
    $ownerSid = ''
    $ownerName = ''
    try { $ownerSid = [string](Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid -ErrorAction Stop).Sid } catch { $ownerSid = '' }
    try { $ownerName = (New-Object Security.Principal.SecurityIdentifier $ownerSid).Translate([Security.Principal.NTAccount]).Value } catch { $ownerName = '' }
    $bySid[$ownerSid] = [pscustomobject]@{ Sid = $ownerSid; Name = $ownerName; UserDir = (Get-UserDir $ownerSid) }
  }
  return @($bySid.Values)
}
function Get-UserDir([string]$sid) {
  if (-not $sid) { return '' }
  $item = Get-Item -LiteralPath "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid" -ErrorAction SilentlyContinue
  if (-not $item) { return '' }
  return ([string]$item.GetValue('ProfileImagePath')).TrimEnd('\')
}
# Real locations of the user's folders from the registry (they may be moved to another
# drive or to OneDrive), plus the default ones. Returns Protected and Downloads.
function Get-KnownFolders([string]$sid, [string]$userDir) {
  $protected = @()
  $downloads = @("$userDir\Downloads")
  foreach ($leaf in 'Documents','Pictures','Videos','Music','Desktop','Saved Games','Favorites','Contacts','3D Objects') { $protected += "$userDir\$leaf" }
  $notPersonal = 'AppData','Local AppData','Cache','Cookies','History','{A520A1A4-1780-4FF6-BD18-167343C5AF16}'
  $item = Get-Item -LiteralPath "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders" -ErrorAction SilentlyContinue
  if ($item) {
    foreach ($name in $item.GetValueNames()) {
      $value = [string]$item.GetValue($name, '', 'DoNotExpandEnvironmentNames')
      $value = [regex]::Replace($value, '%USERPROFILE%', $userDir.Replace('$', '$$'), 'IgnoreCase')
      $value = [Environment]::ExpandEnvironmentVariables($value).TrimEnd('\')
      if (-not $value -or ($notPersonal -contains $name)) { continue }
      if ($name -eq '{374DE290-123F-4565-9164-39C4925E467B}') { $downloads = @($value) + $downloads }
      elseif ($name -eq '{7D83EE9B-2244-4E70-B1F5-5393042AF1E4}') { $downloads += $value }   # LocalDownloads
      elseif (-not "$value\".StartsWith("$userDir\AppData\", [StringComparison]::OrdinalIgnoreCase)) { $protected += $value }
    }
  }
  return [pscustomobject]@{ Protected = @($protected | Sort-Object -Unique); Downloads = @($downloads | Select-Object -Unique) }
}
# Folders kept in sync with a cloud: deleting there deletes everywhere.
function Get-SyncRoots([string]$sid) {
  $roots = @($env:OneDrive, $env:OneDriveConsumer, $env:OneDriveCommercial)
  foreach ($account in @(Get-ChildItem -LiteralPath "Registry::HKEY_USERS\$sid\Software\Microsoft\OneDrive\Accounts" -ErrorAction SilentlyContinue)) {
    if ($account) { $roots += [string]$account.GetValue('UserFolder') }
  }
  foreach ($provider in @(Get-ChildItem -LiteralPath 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\SyncRootManager' -ErrorAction SilentlyContinue)) {
    if (-not $provider) { continue }
    $list = $provider.OpenSubKey('UserSyncRoots')
    if ($list) { foreach ($name in $list.GetValueNames()) { $roots += [string]$list.GetValue($name) } }
  }
  return @($roots | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') } | Sort-Object -Unique)
}
# END shared

Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class BigFile { public string Path; public long Size; public string Modified; }
public static class DiskScan {
  public static Dictionary<string,long> Dirs = new Dictionary<string,long>(StringComparer.OrdinalIgnoreCase);
  public static List<BigFile> Big = new List<BigFile>();
  public static long BigThreshold = 100L*1024*1024;
  public static long DirThreshold = 25L*1024*1024;
  public static int MaxDepth = 8;
  public static long Scan(string path) { return Walk(new DirectoryInfo(path), 0, true); }
  public static long Measure(string path) { return IsLink(path) ? 0 : Walk(new DirectoryInfo(path), 0, false); }
  // Offline, RecallOnOpen, RecallOnDataAccess: the content is in the cloud, not on this disk.
  public static bool IsOnlineOnly(FileAttributes a) { return ((int)a & 0x00441000) != 0; }
  // Junctions and symbolic links, but not OneDrive folders (they are reparse points too).
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 4)]
  struct FindData {
    public uint Attributes; public long Created; public long Accessed; public long Written; public uint SizeHigh; public uint SizeLow; public uint Tag; public uint Reserved;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string ShortName;
  }
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr FindFirstFileW(string path, out FindData data);
  [DllImport("kernel32.dll")] static extern bool FindClose(IntPtr handle);
  public static bool IsLink(string path) {
    FindData data;
    if (path.Length <= 3) return false;
    IntPtr handle = FindFirstFileW(path.TrimEnd('\\'), out data);
    if (handle == new IntPtr(-1)) return true; // cannot tell: do not go in
    FindClose(handle);
    return (data.Attributes & 0x400) != 0 && (data.Tag & 0x20000000) != 0;
  }
  static long Walk(DirectoryInfo di, int depth, bool record) {
    long total = 0;
    try {
      foreach (FileInfo f in di.EnumerateFiles()) {
        try {
          if (IsOnlineOnly(f.Attributes)) continue;
          long l = f.Length; total += l;
          if (record && l >= BigThreshold) { BigFile b = new BigFile(); b.Path = f.FullName; b.Size = l; b.Modified = f.LastWriteTime.ToString("yyyy-MM-dd"); Big.Add(b); }
        } catch {}
      }
    } catch {}
    try {
      foreach (DirectoryInfo d in di.EnumerateDirectories()) {
        try {
          if (IsOnlineOnly(d.Attributes)) continue; // listing it could start a download
          if ((d.Attributes & FileAttributes.ReparsePoint) != 0 && IsLink(d.FullName)) continue;
        } catch { continue; }
        total += Walk(d, depth + 1, record);
      }
    } catch {}
    if (record && depth <= MaxDepth && total >= DirThreshold) Dirs[di.FullName] = total;
    return total;
  }
}
"@

$rep = [ordered]@{}
$rep.generated = (Get-Date).ToString('yyyy-MM-dd HH:mm')
$rep.isAdmin = $isAdmin

# --- Whose computer is it: the user whose desktop (explorer.exe) is on the screen ---
# The administrator account that runs the scan can be a different one; then the desktop
# user's folders are measured, not the administrator's.
$me = [Security.Principal.WindowsIdentity]::GetCurrent()
$desktop = @(Get-DesktopUsers)
$owner = $(if ($desktop.Count -eq 1 -and $desktop[0].UserDir) { $desktop[0] } else { [pscustomobject]@{ Sid = $me.User.Value; Name = $me.Name; UserDir = [Environment]::GetFolderPath('UserProfile') } })
$sameUser = ($desktop.Count -eq 1 -and $desktop[0].Sid -eq $me.User.Value)
$U = $owner.UserDir
$known = Get-KnownFolders $owner.Sid $U
$syncRoots = @(Get-SyncRoots $owner.Sid)
$hkcu = "Registry::HKEY_USERS\$($owner.Sid)"
$dlDir = $known.Downloads[0]
$dlSynced = @($syncRoots | Where-Object { "$dlDir\".StartsWith("$_\", [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
$rep.users = [ordered]@{
  scanRunBy = $me.Name
  desktopUsers = @($desktop | ForEach-Object { [ordered]@{ name=$_.Name; sid=$_.Sid; profile=$_.UserDir } })
  sameUser = $sameUser
}
$rep.folders = [ordered]@{ downloads = $dlDir; downloadsSynced = $dlSynced; personal = @($known.Protected); synced = $syncRoots }
if (-not $sameUser) { Write-Host "Note: this window runs as $($me.Name), the desktop belongs to: $(($desktop | ForEach-Object { $_.Name }) -join ', ')" -ForegroundColor Yellow }

# --- System ---
Write-Host "[1/9] System information..."
$os = Get-CimInstance Win32_OperatingSystem
$rep.system = [ordered]@{
  os = $os.Caption; version = $os.Version; build = $os.BuildNumber; userProfile = $U
  lastBoot = $os.LastBootUpTime.ToString('yyyy-MM-dd HH:mm')
  ramGB = [math]::Round($os.TotalVisibleMemorySize/1MB,1); ramFreeGB = [math]::Round($os.FreePhysicalMemory/1MB,1)
  cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
  powerPlan = (powercfg /getactivescheme) -join ' '
  hiberfilGB = [math]::Round(((Get-ChildItem 'C:\' -Force -Filter 'hiberfil.sys').Length)/1GB,2)
  pagefile = @(Get-CimInstance Win32_PageFileUsage | ForEach-Object { [ordered]@{ name=$_.Name; allocatedMB=$_.AllocatedBaseSize; currentMB=$_.CurrentUsage; peakMB=$_.PeakUsage } })
  storageSenseOn = (Get-ItemProperty "$hkcu\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy").'01'
  gameMode = (Get-ItemProperty "$hkcu\Software\Microsoft\GameBar").AutoGameModeEnabled
}
$rep.drives = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object { [ordered]@{ drive=$_.DeviceID; label=$_.VolumeName; sizeGB=[math]::Round($_.Size/1GB,1); freeGB=[math]::Round($_.FreeSpace/1GB,1) } })
$rep.physicalDisks = @(Get-PhysicalDisk | ForEach-Object { [ordered]@{ name=$_.FriendlyName; media=[string]$_.MediaType; bus=[string]$_.BusType; sizeGB=[math]::Round($_.Size/1GB,0); health=[string]$_.HealthStatus } })
try {
  $sh = New-Object -ComObject Shell.Application
  $rb = 0; foreach ($i in $sh.NameSpace(10).Items()) { $rb += [int64]$i.ExtendedProperty('Size') }
  $rep.system.recycleBinGB = [math]::Round($rb/1GB,2)
} catch {}

# --- Full scan of all fixed drives ---
foreach ($d in $rep.drives) {
  Write-Host "[2/9] Scanning drive $($d.drive) (this can take a few minutes)..."
  [void][DiskScan]::Scan($d.drive + '\')
}
$rep.dirs = @([DiskScan]::Dirs.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { [ordered]@{ p=$_.Key; mb=[math]::Round($_.Value/1MB) } })
$rep.bigFiles = @([DiskScan]::Big | Sort-Object Size -Descending | Select-Object -First 250 | ForEach-Object { [ordered]@{ p=$_.Path; mb=[math]::Round($_.Size/1MB); modified=$_.Modified } })

# --- Known caches / junk ---
Write-Host "[3/9] Measuring known cache folders..."
$L = "$U\AppData\Local"; $RO = "$U\AppData\Roaming"; $LL = "$U\AppData\LocalLow"
if ($sameUser) { $L = $env:LOCALAPPDATA; $RO = $env:APPDATA }
$patterns = @(
  "$L\Temp","C:\Windows\Temp","C:\Windows\SoftwareDistribution\Download","C:\Windows\LiveKernelReports","C:\Windows\Minidump",
  "C:\Windows\Logs\CBS","C:\ProgramData\Microsoft\Windows\WER","$L\Microsoft\Windows\WER","$L\CrashDumps","$L\CrashReportClient",
  "$L\D3DSCache","$L\NVIDIA\DXCache","$L\NVIDIA\GLCache","$LL\NVIDIA\PerDriverVersion","$L\AMD\DxCache","$L\AMD\DxcCache","$L\AMD\VkCache","$L\AMD\GLCache",
  "$L\npm-cache","$RO\npm-cache","$L\pip\cache","$L\Yarn\Cache","$L\Composer","$U\.cache","$U\.gradle\caches","$U\.nuget\packages","$L\ms-playwright",
  "$L\Microsoft\Windows\INetCache","$L\Microsoft\Windows\Explorer",
  "$L\Google\Chrome\User Data\*\Cache","$L\Google\Chrome\User Data\*\Code Cache","$L\Google\Chrome\User Data\*\Service Worker\CacheStorage",
  "$L\Microsoft\Edge\User Data\*\Cache","$L\Microsoft\Edge\User Data\*\Code Cache","$L\Microsoft\Edge\User Data\*\Service Worker\CacheStorage",
  "$L\Opera Software\*\Cache","$RO\Opera Software\*\Code Cache","$RO\Opera Software\*\Service Worker\CacheStorage","$L\BraveSoftware\Brave-Browser\User Data\*\Cache",
  "$RO\discord\Cache","$RO\discord\Code Cache","$L\Discord\packages","$L\Spotify\Data","$L\Steam\htmlcache","$L\SquirrelTemp","$L\Downloaded Installations",
  "$L\UnrealEngine","$L\CapCut\User Data\Cache","$L\CapCut\User Data\Projects","$RO\Code\Cache","$RO\Code\CachedData","$RO\Code\CachedExtensionVSIXs",
  "$L\Packages\MSTeams_8wekyb3d8bbwe\LocalCache","$RO\Microsoft\Teams","$L\EADesktop","$L\Riot Games","$L\FACEIT","$L\Battle.net","$L\GitHubDesktop",
  "C:\AMD","C:\NVIDIA","C:\Intel","C:\ProgramData\Package Cache","C:\ProgramData\NVIDIA Corporation\Downloader","C:\Windows.old","C:\`$WINDOWS.~BT","C:\`$WinREAgent",
  "C:\Program Files (x86)\Steam\steamapps\shadercache","C:\Program Files (x86)\Steam\steamapps\downloading","C:\Program Files (x86)\Steam\steamapps\temp",
  "C:\Windows\Installer"
)
$rep.knownCaches = @()
foreach ($pat in $patterns) {
  foreach ($p in (Resolve-Path -Path $pat -ErrorAction SilentlyContinue)) {
    $b = [DiskScan]::Measure($p.ProviderPath)
    if ($b -gt 0) { $rep.knownCaches += [ordered]@{ p=$p.ProviderPath; mb=[math]::Round($b/1MB) } }
  }
}

# --- Downloads (top level: files and folders) ---
# Online-only files show 0 MB on this disk and online = true.
$rep.downloads = @(Get-ChildItem -LiteralPath $dlDir -Force | ForEach-Object {
  $online = [DiskScan]::IsOnlineOnly($_.Attributes)
  $sz = if ($online) { 0 } elseif ($_.PSIsContainer) { [DiskScan]::Measure($_.FullName) } else { $_.Length }
  [ordered]@{ name=$_.Name; dir=$_.PSIsContainer; mb=[math]::Round($sz/1MB,1); modified=$_.LastWriteTime.ToString('yyyy-MM-dd'); online=$online } })

# --- Programs ---
Write-Host "[4/9] Installed programs..."
$keys = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',"$hkcu\Software\Microsoft\Windows\CurrentVersion\Uninstall\*"
$rep.apps = @(Get-ItemProperty $keys | Where-Object { $_.DisplayName -and -not $_.SystemComponent -and -not $_.ParentKeyName } | Sort-Object DisplayName -Unique | ForEach-Object {
  [ordered]@{ name=$_.DisplayName; ver=$_.DisplayVersion; pub=$_.Publisher; date=$_.InstallDate; mb=[math]::Round(([int64]$_.EstimatedSize)/1KB); loc=$_.InstallLocation; key=$_.PSChildName } })
$rep.storeApps = @(Get-AppxPackage | Where-Object { -not $_.IsFramework -and $_.SignatureKind -ne 'System' } | ForEach-Object { [ordered]@{ name=$_.Name; full=$_.PackageFullName; nonRemovable=$_.NonRemovable } })

# --- Games ---
Write-Host "[5/9] Games (Steam, Epic)..."
$rep.steamGames = @()
$steam = (Get-ItemProperty "$hkcu\Software\Valve\Steam").SteamPath
if ($steam) {
  $libs = @($steam.Replace('/','\'))
  $vdf = "$steam\steamapps\libraryfolders.vdf"
  if (Test-Path $vdf) { foreach ($m in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"')) { $libs += $m.Groups[1].Value.Replace('\\','\') } }
  foreach ($lib in ($libs | ForEach-Object { $_.TrimEnd('\') } | Sort-Object -Unique)) {
    foreach ($acf in (Get-ChildItem "$lib\steamapps\appmanifest_*.acf")) {
      $t = Get-Content $acf.FullName -Raw
      $g = { param($k) $m = [regex]::Match($t, '"' + $k + '"\s+"([^"]*)"'); if ($m.Success) { $m.Groups[1].Value } }
      $lp = & $g 'LastPlayed'
      $rep.steamGames += [ordered]@{ name=(& $g 'name'); lib=$lib; gb=[math]::Round(([int64](& $g 'SizeOnDisk'))/1GB,1)
        lastPlayed = $(if ($lp -and $lp -ne '0') { ([DateTimeOffset]::FromUnixTimeSeconds([int64]$lp)).LocalDateTime.ToString('yyyy-MM-dd') } else { 'never/unknown' }) }
    }
  }
}
$rep.epicGames = @(Get-ChildItem 'C:\ProgramData\Epic\EpicGamesLauncher\Data\Manifests\*.item' | ForEach-Object { $j = Get-Content $_.FullName -Raw | ConvertFrom-Json; [ordered]@{ name=$j.DisplayName; loc=$j.InstallLocation; gb=[math]::Round(([int64]$j.InstallSize)/1GB,1) } })

# --- Startup, scheduled tasks, services ---
Write-Host "[6/9] Startup items, scheduled tasks, services..."
$approved = @{}
foreach ($k in "$hkcu\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run","$hkcu\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder",'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run','HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32','HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder') {
  $item = Get-Item $k
  if ($item) { foreach ($n in $item.GetValueNames()) { $v = $item.GetValue($n); if ($v) { $approved[$n] = ($v[0] -eq 2 -or $v[0] -eq 6) } } }
}
$rep.startup = @(Get-CimInstance Win32_StartupCommand | ForEach-Object { $en = $true; if ($approved.ContainsKey($_.Name)) { $en = $approved[$_.Name] }; [ordered]@{ name=$_.Name; cmd=$_.Command; where=$_.Location; enabled=$en } })
$rep.tasks = @(Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' } | ForEach-Object { [ordered]@{ name=$_.TaskName; path=$_.TaskPath; state=[string]$_.State; exe=(($_.Actions | Select-Object -First 1).Execute) } })
$rep.services = @(Get-CimInstance Win32_Service | Where-Object { $_.StartMode -eq 'Auto' -and $_.PathName -and $_.PathName -notmatch '(?i)\\Windows\\(system32|SysWOW64|servicing|Microsoft.NET)' } | ForEach-Object { [ordered]@{ name=$_.Name; display=$_.DisplayName; state=$_.State; path=$_.PathName } })

# --- Processes ---
Write-Host "[7/9] Processes..."
$rep.processCount = (Get-Process).Count
$rep.topProcesses = @(Get-Process | Group-Object ProcessName | ForEach-Object { [ordered]@{ name=$_.Name; count=$_.Count; mb=[math]::Round((($_.Group | Measure-Object WorkingSet64 -Sum).Sum)/1MB) } } | Sort-Object { $_.mb } -Descending | Select-Object -First 30)

# --- Admin only ---
Write-Host "[8/9] System data (needs admin; DISM can take 1-3 minutes)..."
if ($isAdmin) {
  $rep.componentStore = (dism /Online /Cleanup-Image /AnalyzeComponentStore /English) -join "`n"
  $rep.shadowStorage = (vssadmin list shadowstorage) -join "`n"
  $rep.restorePoints = @(Get-ComputerRestorePoint | ForEach-Object { $_.Description })
}

Write-Host "[9/9] Writing the report..."
$rep.scanSeconds = [math]::Round($sw.Elapsed.TotalSeconds)
$path = Join-Path $outDir 'report.json'
$rep | ConvertTo-Json -Depth 6 -Compress | Out-File -FilePath $path -Encoding UTF8
Write-Host "Done in $($rep.scanSeconds) s. Report: $path" -ForegroundColor Green
Write-Host "You can close this window and go back to Claude." -ForegroundColor Green
