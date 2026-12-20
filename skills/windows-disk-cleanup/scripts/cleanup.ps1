# ============================================================
#  Disk cleanup driven by a plan (plan.json next to the script, or -PlanPath).
#  The USER runs this in their own PowerShell window as ADMINISTRATOR; Claude does not.
#  Every step shows what it will remove and how much, and asks for consent
#  (Y/N; T for "tak" also works; anything else means no). Deletion is PERMANENT
#  (bypasses the Recycle Bin). Log: cleanup_log.txt next to the script.
#  Only known junk folders, installer folders and named items in Downloads can be
#  removed: Test-CleanupPath refuses everything else, whatever the plan says.
# ============================================================
param([string]$PlanPath = '')
$ErrorActionPreference = 'SilentlyContinue'

# ------------------------------------------------------------
#  Who and where: session checks, known folders, protected places
# ------------------------------------------------------------

# Returns '' when a question can be asked, otherwise the reason why not.
function Get-NonInteractiveReason([string[]]$commandLine, [bool]$inputRedirected, [bool]$userInteractive) {
  if (-not $userInteractive) { return 'this session has no desktop' }
  foreach ($word in @($commandLine)) { if ($word -match '^[-/\u2013\u2014\u2015]{1,2}noni') { return 'PowerShell was started with -NonInteractive' } }
  if ($inputRedirected) { return 'the input is redirected, so no question can be answered' }
  return ''
}
# Only a clear yes counts. Empty Enter, anything else and every error mean NO.
function Test-Yes($answer) { return ([string]$answer -match '^\s*(y|yes|t|tak)\s*$') }
function Ask([string]$q) {
  $answer = ''
  # Keys pressed before the question was on the screen must not answer it. (Some hosts have no such buffer.)
  try { $Host.UI.RawUI.FlushInputBuffer() } catch { }
  try { $answer = Read-Host "$q (Y/N)" -ErrorAction Stop } catch { return $false }
  return (Test-Yes $answer)
}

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

# The desktop must belong to the account that runs this script. Otherwise %TEMP%,
# %LOCALAPPDATA% and Downloads would point to the administrator's profile.
function Get-DesktopUserProblem([string]$mySid, $desktopUsers) {
  $sids = @(@($desktopUsers) | Where-Object { $_ } | ForEach-Object { [string]$_.Sid })
  if ($sids.Count -eq 0) { return 'cannot tell whose desktop this is (explorer.exe is not running in this session)' }
  if (-not $mySid -or ($sids -contains '')) { return 'cannot tell whose desktop this is (the owner of explorer.exe cannot be read)' }
  foreach ($other in $sids) { if ($other -ne $mySid) { return 'this window runs as a different account than the one that owns the desktop' } }
  return ''
}
# All checks before anything is done or written. Returns '' or what to tell the user.
function Get-StopReason([string[]]$commandLine, [bool]$inputRedirected, [bool]$userInteractive, [bool]$adminOk, [string]$mySid, [string]$accountName, $desktopUsers) {
  $ErrorActionPreference = 'Stop'
  $why = Get-NonInteractiveReason $commandLine $inputRedirected $userInteractive
  if ($why) { return "$why.`nThis script asks before every step. Run it yourself in a normal PowerShell window opened as administrator." }
  if (-not $adminOk) { return "no administrator rights.`nOpen PowerShell with `"Run as administrator`" and try again." }
  $why = Get-DesktopUserProblem $mySid $desktopUsers
  if ($why) {
    return (@("$why.",
      "This window runs as $accountName, so Temp, AppData and Downloads would be those of that account.",
      'What to do: have an administrator make your own account an administrator for the cleanup',
      '(Settings > Accounts > Other users), sign out and in again, and run this script once more.',
      'Without that, use Settings > System > Storage > Temporary files in your own account.') -join "`n")
  }
  return ''
}

# True when $path is $root or lies inside it. Plain text comparison, no disk access.
function Test-InsidePath([string]$path, [string]$root) {
  if (-not $path -or -not $root) { return $false }
  return ($path.TrimEnd('\') + '\').StartsWith($root.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
}
function New-PathVerdict([string]$reason) {
  return [pscustomobject]@{ Ok = ($reason -eq ''); Reason = $reason; Path = ''; Exists = $false; IsFile = $false; IsTemp = $false; Info = $null }
}
# Checks how the path is written and turns it into the real long name, looking up every
# level on the disk. Refuses when any level is a junction or a symbolic link.
function Get-CanonicalPath([string]$rawPath) {
  $ErrorActionPreference = 'Stop'
  try {
    if ([string]::IsNullOrWhiteSpace($rawPath)) { return (New-PathVerdict 'empty path') }
    $text = $rawPath.Replace('/', '\')
    if ($text.Contains('%')) { return (New-PathVerdict 'unknown %VARIABLE% or a % sign in the path') }
    if ($text.StartsWith('\')) { return (New-PathVerdict 'network or device path, or a path without a drive') }
    if ($text -notmatch '^[A-Za-z]:\\') { return (New-PathVerdict 'not a full path (it must start like C:\)') }
    if ($text.Substring(2) -match '[:*?"<>|\x00-\x1F]') { return (New-PathVerdict 'wildcard, stream (:) or another character that is not allowed') }
    $parts = @($text.Substring(3).Split('\') | Where-Object { $_ -ne '' })
    foreach ($part in $parts) {
      if ($part -match '[.\s]$') { return (New-PathVerdict 'a folder name is "." or "..", or ends with a dot or a space') }
      if ($part -match '^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM\d|LPT\d)(\..*)?$') { return (New-PathVerdict 'reserved device name') }
    }
    $current = $text.Substring(0, 1).ToUpperInvariant() + ':\'
    $exists = $true
    $isFile = $false
    foreach ($part in $parts) {
      $name = $part
      if ($exists) {
        if ($isFile) { return (New-PathVerdict 'the path goes through a file') }
        $found = @((New-Object IO.DirectoryInfo $current).GetFileSystemInfos($part))
        if ($found.Count -gt 1) { return (New-PathVerdict 'the name is ambiguous') }
        if ($found.Count -eq 1) {
          if (([int]$found[0].Attributes -band 0x400) -ne 0) { return (New-PathVerdict 'the path is, or goes through, a junction or a symbolic link') }
          $isFile = (([int]$found[0].Attributes -band 0x10) -eq 0)
          $name = $found[0].Name
          # Only a short (8.3) name may turn into a different one.
          if (($part -notmatch '~[0-9]') -and -not [string]::Equals($name, $part, [StringComparison]::OrdinalIgnoreCase)) { return (New-PathVerdict 'the name on the disk is different') }
        } else { $exists = $false }
      }
      if (-not $exists -and ($name -match '~\d')) { return (New-PathVerdict 'short (8.3) name that cannot be resolved') }
      $current = [IO.Path]::Combine($current, $name)
    }
    $result = New-PathVerdict ''
    $result.Path = $current
    $result.Exists = $exists
    $result.IsFile = ($exists -and $isFile)
    return $result
  } catch { return (New-PathVerdict 'the path cannot be checked') }
}
# Everything the guard needs to know about this computer. Reads only.
function Get-ProtectionContext([string]$sid, [string]$userDir, [string]$scriptDir) {
  $plain = { param($p) $c = Get-CanonicalPath $p; if ($c.Ok) { $c.Path } elseif ($p) { ([string]$p).Replace('/', '\').TrimEnd('\') } }
  $special = { param($name) [Environment]::GetFolderPath($name) }
  $winDir = & $special 'Windows'
  $drive = $winDir.Substring(0, 2)
  $localDir = & $plain (& $special 'LocalApplicationData')
  $roamingDir = & $plain (& $special 'ApplicationData')
  $programData = & $plain (& $special 'CommonApplicationData')
  $userDir = & $plain $userDir
  $known = Get-KnownFolders $sid $userDir

  $trees = @("$winDir\System32", "$winDir\SysWOW64", "$winDir\WinSxS", "$winDir\Installer", "$drive\Program Files", "$drive\Program Files (x86)", $env:ProgramW6432)
  foreach ($name in 'ProgramFiles','ProgramFilesX86','MyDocuments','MyPictures','MyVideos','MyMusic','Desktop','DesktopDirectory',
                    'CommonDocuments','CommonPictures','CommonVideos','CommonMusic','CommonDesktopDirectory') { $trees += & $special $name }
  $trees += $known.Protected
  $trees += "$userDir\Herd", "$userDir\.config\herd", "$userDir\.ssh", "$userDir\.claude", "$localDir\CapCut\User Data\Projects"
  $trees += Get-SyncRoots $sid

  $profilesDir = [string](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList').ProfilesDirectory
  $usersRoots = @("$drive\Users", $profilesDir, [IO.Path]::GetDirectoryName($userDir)) | Where-Object { $_ -and $_.Length -gt 3 } | Sort-Object -Unique
  $downloads = @($known.Downloads | ForEach-Object { & $plain $_ } | Where-Object { $_ -and $_.Length -gt 3 -and -not (Test-InsidePath $userDir $_) } | Sort-Object -Unique)
  $tempRoots = @("$winDir\Temp", "$localDir\Temp")
  foreach ($t in $env:TEMP, $env:TMP) { if ($t -match '[\\/]te?mp[\\/]?$') { $tempRoots += & $plain $t } }

  return [pscustomobject]@{
    UserDir = $userDir; UsersRoots = @($usersRoots); Local = $localDir; Roaming = $roamingDir; LocalLow = "$userDir\AppData\LocalLow"
    ProgramData = $programData; Windows = $winDir; SystemDrive = $drive; ScriptDir = (& $plain $scriptDir)
    FixedDrives = @(Get-CimInstance Win32_Volume -Filter 'DriveType=3' | Where-Object { $_.DriveLetter } | ForEach-Object { [string]$_.DriveLetter })
    Trees = @($trees | Where-Object { $_ } | ForEach-Object { & $plain $_ } | Sort-Object -Unique)
    Downloads = $downloads
    TempRoots = @($tempRoots | Where-Object { $_ } | Sort-Object -Unique)
  }
}

# ------------------------------------------------------------
#  The path guard. When in doubt it refuses.
# ------------------------------------------------------------

# Names that are protected wherever they are, also deep inside a folder. Returns what it is, or ''.
function Get-ProtectedName([string]$name, [bool]$isFile) {
  if ($name -match '^\.(git|ssh|gnupg)$') { return "a protected folder: $name" }
  if ($isFile) { return '' }
  if ($name -match '^\.?(claude|anthropic)') { return 'a Claude folder' }
  if ($name -match '^(OneDrive( - .*)?|Dropbox( \(.*\))?|Google Drive|iCloudDrive|Nextcloud)$') { return 'a folder synchronised with a cloud' }
  return ''
}
# Protected places. Returns the reason to refuse, or ''.
function Get-ProtectedReason([string]$full, [string]$mode, [bool]$isFile, $ctx) {
  if ($full.Length -le 3) { return 'the root of a drive' }
  foreach ($tree in $ctx.Trees) {
    if (Test-InsidePath $full $tree) { return "protected folder: $tree" }
    if (Test-InsidePath $tree $full) { return "contains a protected folder: $tree" }
  }
  $anchors = @($ctx.UsersRoots) + $ctx.UserDir + "$($ctx.UserDir)\AppData" + $ctx.Local + $ctx.Roaming + $ctx.LocalLow + $ctx.ProgramData + $ctx.Windows + @($ctx.Downloads)
  foreach ($anchor in $anchors) { if (Test-InsidePath $anchor $full) { return "is or contains a main folder: $anchor" } }
  $inMyProfile = Test-InsidePath $full $ctx.UserDir
  if (-not $inMyProfile) { foreach ($usersRoot in $ctx.UsersRoots) { if (Test-InsidePath $full $usersRoot) { return 'the profile of another user' } } }

  # The user's own folder name does not count (the user may be called Claude).
  $below = $(if ($inMyProfile) { $full.Substring($ctx.UserDir.Length + 1) } else { $full.Substring(3) })
  $names = @($below.Split('\'))
  for ($i = 0; $i -lt $names.Count; $i++) {
    $what = Get-ProtectedName $names[$i] ($isFile -and ($i -eq $names.Count - 1))
    if ($what) { return $what }
  }
  if (Test-InsidePath $full $ctx.ScriptDir) { return 'the folder this script runs from' }
  if ((Test-InsidePath $ctx.ScriptDir $full) -and -not (($ctx.TempRoots -contains $full) -and ($mode -eq 'Contents'))) { return 'contains the folder this script runs from' }

  # Projects: a .git here or in any folder above, Downloads and the root of the drive included.
  # The search ends at the other main folders. Remotion's bundles are the one exception.
  if ($names -notcontains 'remotion-tmp') {
    $dir = $full
    while ($dir -and (($anchors -notcontains $dir) -or ($ctx.Downloads -contains $dir))) {
      if (Test-PathExists ($dir.TrimEnd('\') + '\.git')) { return "a project with a .git folder: $dir" }
      $dir = [IO.Path]::GetDirectoryName($dir)
    }
  }
  return ''
}
# The only places that may be cleaned (see references/catalog.md). Returns '' or the reason to refuse.
function Get-NotAllowedReason([string]$full, [string]$mode, $ctx) {
  $notListed = 'not on the list of places this script may clean'
  $emptyOnly = 'only the contents of this folder may be removed (mode Contents)'
  foreach ($tempRoot in $ctx.TempRoots) {
    if (Test-InsidePath $full $tempRoot) { if (($full -eq $tempRoot) -and ($mode -ne 'Contents')) { return $emptyOnly } else { return '' } }
  }
  foreach ($dl in $ctx.Downloads) {
    if (Test-InsidePath $full $dl) { if ($mode -eq 'Whole') { return '' } else { return 'in Downloads only single named items may be removed (mode Whole)' } }
  }
  $browser = '(Google\\Chrome|Microsoft\\Edge|BraveSoftware\\Brave-Browser)\\User Data\\[^\\]+\\(Cache|Code Cache|GPUCache|Service Worker\\CacheStorage)'
  $appCache = '(?!Microsoft\\|Packages\\)[^\\]+\\(Cache|Code Cache|GPUCache)'
  $localRule = 'CrashDumps|D3DSCache|SquirrelTemp|npm-cache|[^\\]+-updater|Microsoft\\Windows\\WER|Spotify\\Data|Steam\\htmlcache|CapCut\\User Data\\Cache' +
               '|Packages\\MSTeams_8wekyb3d8bbwe\\LocalCache\\Microsoft\\MSTeams|NVIDIA\\(DXCache|GLCache)|NVIDIA Corporation\\NV_Cache' +
               "|AMD\\(DxCache|DxcCache|VkCache|GLCache)|$browser|$appCache"
  $rules = @(
    @($ctx.Windows, 'LiveKernelReports'),
    @($ctx.ProgramData, 'Microsoft\\Windows\\WER|NVIDIA Corporation\\(NVIDIA App\\UpdateFramework\\ota-artifacts|Downloader|NV_Cache)'),
    @($ctx.Local, $localRule),
    @($ctx.LocalLow, 'NVIDIA\\PerDriverVersion\\(DXCache|GLCache)'),
    @($ctx.Roaming, $appCache))
  foreach ($rule in $rules) {
    if (-not (Test-InsidePath $full $rule[0])) { continue }
    $relative = $full.Substring($rule[0].Length).TrimStart('\')
    if ($relative -notmatch "^($($rule[1]))(\\|$)") { return $notListed }
    if (($relative -match '^(LiveKernelReports|Microsoft\\Windows\\WER)$') -and ($mode -ne 'Contents')) { return $emptyOnly }
    return ''
  }
  foreach ($vendor in 'Autodesk\WI','AMD','NVIDIA') { if (Test-InsidePath $full "$($ctx.SystemDrive)\$vendor") { return '' } }
  if ($full -match '\\remotion-tmp(\\|$)') { return '' }
  return $notListed
}
# THE guard. Called for every plan entry before the list is shown and again right before
# deleting. Returns Ok, Reason, Path (real long name), Exists, IsFile, IsTemp, Info (Get-TreeInfo).
function Test-CleanupPath([string]$rawPath, [string]$mode, $ctx) {
  $ErrorActionPreference = 'Stop'
  try {
    if (('Contents','Whole') -notcontains $mode) { return (New-PathVerdict 'unknown mode (use Contents or Whole)') }
    foreach ($need in 'UserDir','Local','Roaming','LocalLow','ProgramData','Windows','SystemDrive','ScriptDir','FixedDrives','Trees','UsersRoots','TempRoots') {
      if (-not $ctx -or -not $ctx.$need) { return (New-PathVerdict "the protected folders are not known ($need)") }
    }
    if (($rawPath -match '^([A-Za-z]:)') -and ($ctx.FixedDrives -notcontains $Matches[1])) { return (New-PathVerdict 'not a local fixed drive') }
    $verdict = Get-CanonicalPath $rawPath
    if (-not $verdict.Ok) { return $verdict }
    $full = $verdict.Path
    $why = Get-ProtectedReason $full $mode $verdict.IsFile $ctx
    if (-not $why) { $why = Get-NotAllowedReason $full $mode $ctx }
    if (-not $why -and $verdict.IsFile -and ($mode -eq 'Contents')) { $why = 'mode Contents needs a folder, this is a file' }
    foreach ($tempRoot in $ctx.TempRoots) { if (Test-InsidePath $full $tempRoot) { $verdict.IsTemp = $true } }
    # What is inside. A Temp root is checked item by item in Get-RemovableItems instead.
    if (-not $why -and $verdict.Exists -and ($ctx.TempRoots -notcontains $full)) {
      $verdict.Info = Get-TreeInfo $full
      if ($verdict.Info.Keep) { $why = "contains $($verdict.Info.Keep)" }
    }
    $verdict.Ok = (-not $why)
    $verdict.Reason = [string]$why
    return $verdict
  } catch { return (New-PathVerdict 'the path cannot be checked') }
}

# ------------------------------------------------------------
#  Measuring and deleting. Neither ever goes through a junction or a symbolic link.
#  The \\?\ prefix makes long paths and odd names (ending with a dot) exact.
# ------------------------------------------------------------

function Test-PathExists([string]$full) { return ([IO.File]::Exists("\\?\$full") -or [IO.Directory]::Exists("\\?\$full")) }
# Offline, RecallOnOpen, RecallOnDataAccess, Pinned, Unpinned: a sync client looks after it.
function Test-CloudAttributes([int]$bits) { return (($bits -band 0x5C1000) -ne 0) }
# True when a folder above $full is a junction or a link now, or cannot be read.
function Test-LinkAbove([string]$full) {
  $end = $full.LastIndexOf('\')
  try {
    while ($end -gt 2) {
      if (([int][IO.File]::GetAttributes('\\?\' + $full.Substring(0, $end)) -band 0x400) -ne 0) { return $true }
      $end = $full.LastIndexOf('\', $end - 1)
    }
  } catch { return $true }
  return $false
}
# One walk: size, newest date, and the first thing inside that must be kept (Keep). Something
# counts as new when it was written OR created lately (old files unpacked or moved into a new
# folder keep their old dates).
function Get-TreeInfo([string]$full) {
  $info = [pscustomobject]@{ Bytes = [int64]0; Files = 0; Newest = [datetime]::MinValue; Keep = ''; Unreadable = $false }
  $first = New-Object IO.FileInfo "\\?\$full"
  if ([IO.Directory]::Exists("\\?\$full")) { $first = New-Object IO.DirectoryInfo "\\?\$full" }
  $todo = New-Object 'Collections.Generic.Stack[object]'
  $todo.Push($first)
  while ($todo.Count -gt 0) {
    $item = $todo.Pop()
    try {
      $bits = [int]$item.Attributes
      if ($bits -eq -1) { $info.Unreadable = $true; continue }
      $isFolder = (($bits -band 0x10) -ne 0)
      if (-not $info.Keep -and ($isFolder -or $item.Name.StartsWith('.'))) {
        # Inside node_modules a name like claude-code is a public npm package, not the user's data.
        $info.Keep = Get-ProtectedName $item.Name (-not $isFolder -or ($item.FullName -like '*\node_modules\*'))
      }
      if (Test-CloudAttributes $bits) { if (-not $info.Keep) { $info.Keep = 'files synchronised with a cloud' }; continue }
      if ($item.CreationTime -gt $info.Newest) { $info.Newest = $item.CreationTime }
      if (($bits -band 0x410) -eq 0x10) { foreach ($child in $item.GetFileSystemInfos()) { $todo.Push($child) }; continue }
      $info.Files++
      if (($bits -band 0x400) -eq 0) { $info.Bytes += $item.Length }
      if ($item.LastWriteTime -gt $info.Newest) { $info.Newest = $item.LastWriteTime }
    } catch { $info.Unreadable = $true }
  }
  if (($info.Files -eq 0) -and ($first.LastWriteTime -gt $info.Newest)) { $info.Newest = $first.LastWriteTime }
  return $info
}
# The only function that deletes. A junction or a link is removed as a link; its target is not touched.
# The folders above are checked for every single item: another program may swap one for a link meanwhile.
function Remove-SafeTree([string]$full) {
  if ($full.StartsWith('\\?\')) { $full = $full.Substring(4) }
  if (Test-LinkAbove $full) { return }
  $item = "\\?\$full"
  $attributes = $null
  try { $attributes = [IO.File]::GetAttributes($item) } catch { return }
  $isFolder = (([int]$attributes -band 0x10) -ne 0)
  $isLink = (([int]$attributes -band 0x400) -ne 0)
  if ($isFolder -and -not $isLink) {
    try { foreach ($child in (New-Object IO.DirectoryInfo $item).GetFileSystemInfos()) { Remove-SafeTree $child.FullName } } catch { }
  }
  $wasReadOnly = (([int]$attributes -band 1) -ne 0)
  try {
    if ($wasReadOnly) { [IO.File]::SetAttributes($item, [IO.FileAttributes]::Normal) }
    if ($isFolder) { [IO.Directory]::Delete($item, $false) } else { [IO.File]::Delete($item) }
  } catch { if ($wasReadOnly) { try { [IO.File]::SetAttributes($item, $attributes) } catch { } } }
}
# olderThanDays from the plan; -1 = invalid. Temp folders always get at least 2 days.
function Get-MinAgeDays($value, [bool]$isTemp) {
  $days = 0
  if ($null -ne $value) { if ("$value" -match '^[0-9]{1,5}$') { $days = [int]"$value" } else { return -1 } }
  if ($isTemp -and ($days -lt 2)) { $days = 2 }
  return $days
}
# What exactly would be removed for an entry that passed the guard: Path and Bytes of each item.
function Get-RemovableItems($verdict, [string]$mode, [int]$days, $ctx, [datetime]$now) {
  $candidates = @()
  if ($mode -eq 'Whole') { $candidates = @($verdict.Path) }
  elseif ($mode -eq 'Contents') { $candidates = @((New-Object IO.DirectoryInfo "\\?\$($verdict.Path)").GetFileSystemInfos() | ForEach-Object { "$($verdict.Path)\$($_.Name)" }) }
  foreach ($candidate in $candidates) {
    $bytes = [int64]-1
    if ($verdict.IsTemp) {
      if (Get-ProtectedName $candidate.Substring($candidate.LastIndexOf('\') + 1) $false) { continue }
      if ((Test-InsidePath $ctx.ScriptDir $candidate) -or (Test-InsidePath $candidate $ctx.ScriptDir)) { continue }
    }
    if ($days -gt 0) {
      $info = Get-TreeInfo $candidate
      if (-not $info -or $info.Keep -or $info.Unreadable -or ($info.Newest -gt $now.AddDays(-$days))) { continue }
      $bytes = $info.Bytes
    }
    [pscustomobject]@{ Path = $candidate; Bytes = $bytes }
  }
}
function Get-ItemsMB($items, $verdict) {
  $sum = [int64]0
  foreach ($it in @($items)) { if ($it.Bytes -lt 0) { return [math]::Round($verdict.Info.Bytes / 1MB, 1) }; $sum += $it.Bytes }
  return [math]::Round($sum / 1MB, 1)
}
# Deletes the items and returns the log line. "removed" only when nothing is left.
function Remove-Items([string]$label, $items) {
  $all = @($items)
  foreach ($it in $all) {
    Remove-SafeTree $it.Path
    if (Test-LinkAbove $it.Path) { return "  REFUSED: $label - a folder above it was moved or became a link while deleting; the rest was left alone" }
  }
  $left = @($all | Where-Object { Test-PathExists $_.Path })
  if ($left.Count -eq 0) { return "  removed: $label  (items: $($all.Count))" }
  $leftBytes = [int64]0
  foreach ($it in $left) { $leftBytes += (Get-TreeInfo $it.Path).Bytes }
  return ("  NOT fully removed: {0}  (left: {1} MB in {2} of {3} items - in use or no access)" -f $label, [math]::Round($leftBytes / 1MB, 1), $left.Count, $all.Count)
}

# Duplicates: "file (1).ext" next to an identical "file.ext". Returns the path of the original or ''.
function Get-DuplicateOriginal([IO.FileInfo]$copy) {
  try {
    if ($copy.BaseName -notmatch '^(.+) \(\d+\)$') { return '' }
    $original = New-Object IO.FileInfo ($copy.DirectoryName + '\' + $Matches[1] + $copy.Extension)
    if (-not $original.Exists -or ($original.Length -ne $copy.Length)) { return '' }
    # Links and cloud files are left alone (hashing an online-only file would download it).
    foreach ($file in $copy, $original) { if ((([int]$file.Attributes -band 0x410) -ne 0) -or (Test-CloudAttributes $file.Attributes)) { return '' } }
    $hashes = @($copy, $original | ForEach-Object { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256 -ErrorAction Stop).Hash })
    if (($hashes.Count -eq 2) -and $hashes[0] -and ($hashes[0] -eq $hashes[1])) { return $original.FullName }
  } catch { }
  return ''
}
# Longest name first, so "a (1) (1)" goes before "a (1)" and each copy still has its original.
function Get-DuplicateDownloads([string]$folder) {
  $files = @()
  try { $files = @((New-Object IO.DirectoryInfo $folder).GetFiles()) } catch { }
  return @($files | Where-Object { Get-DuplicateOriginal $_ } | Sort-Object { $_.Name.Length } -Descending)
}

# ------------------------------------------------------------
#  Helpers of the other steps
# ------------------------------------------------------------

function Write-Log([string]$msg) { $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg"; Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8; Write-Host $msg }
function Get-PlainText([string]$text) { return ($text -replace '[^\x20-\x7E]', '?') }
function Get-FreeGB { [math]::Round((Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'").FreeSpace / 1GB, 2) }
function Resolve-PlanPath([string]$raw) { return [Environment]::ExpandEnvironmentVariables($raw) }
# Names from the plan (closeApps, uninstallAppx, uninstallWin32). Only text counts: to PowerShell
# the value true is equal to every name, so "closeApps": true would mean all programs.
function Get-PlanNames([string]$field, $value) {
  foreach ($one in @($value)) {
    if (($one -is [string]) -and $one.Trim()) { $one } else { Write-Log "  REFUSED: $field - must be a list of names in quotes" }
  }
}
# Uninstalls one Store app package and returns the log line. Several packages can share a name,
# so the check afterwards looks for exactly this one.
function Uninstall-StoreApp($pkg) {
  $problem = ''
  try {
    Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop
    $left = @(Get-AppxPackage -Name $pkg.Name -ErrorAction Stop | Where-Object { $_.PackageFullName -eq $pkg.PackageFullName })
    if ($left.Count -gt 0) { $problem = 'Windows still lists the app' }
  } catch { $problem = Get-PlainText $_.Exception.Message }
  if ($problem) { return "FAILED uninstall: $($pkg.Name) - $problem" }
  return "Uninstalled: $($pkg.Name)"
}
# Log line for a program that reports success with an exit code.
function Get-ExitMessage([string]$what, $code) {
  if ($null -eq $code) { return "FAILED: $what - it did not start or gave no exit code" }
  if ($code -eq 0) { return "$what finished" }
  if ($code -eq 3010) { return "$what finished (a restart is needed)" }
  return "FAILED: $what - exit code $code"
}
# Disk Cleanup handlers: 2 = run, 0 = leave alone. Temporary Files is left out on purpose:
# this script cleans Temp itself, by age and without %TEMP%\claude. Old ChkDsk Files is left out
# too: those are files rescued after a disk error, on every drive, maybe the only copy.
function Get-CleanmgrFlag([string]$handler) {
  $wanted = 'Active Setup Temp Folders','D3D Shader Cache','Delivery Optimization Files','Device Driver Packages','Downloaded Program Files',
            'Internet Cache Files','Setup Log Files','System error memory dump files','System error minidump files',
            'Temporary Setup Files','Update Cleanup','Windows Error Reporting Files','Windows Upgrade Log Files'
  if ($wanted -contains $handler) { return 2 } else { return 0 }
}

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
# Pure string check: uninstallers stored under a user profile are not trusted. $usersRoots: where the
# profiles really are (they may be on another drive); <system drive>\Users always counts.
function Test-TrustedExeLocation([string]$exe, [string[]]$usersRoots = @()) {
  if ([string]::IsNullOrWhiteSpace($exe)) { return $false }
  $full = $exe
  try { $full = [IO.Path]::GetFullPath($exe) } catch { return $false }
  foreach ($usersRoot in @("$($env:SystemDrive)\Users") + @($usersRoots)) { if (Test-InsidePath $full $usersRoot) { return $false } }
  return $true
}

# Restore points: shadow copies of the system volume only (other drives may hold backups).
function Get-SystemShadows($shadows, [string]$volumeId) {
  if (-not $volumeId) { return @() }
  return @(@($shadows) | Where-Object { $_ -and $_.ID -and ($_.VolumeName -eq $volumeId) })
}
# Delete older shadows only if a new restore point (higher SequenceNumber, our description)
# AND a new shadow copy of the system volume both exist.
# Returns Ok, Reason and DeleteIds (client-accessible shadows from the before-set).
function Get-RestorePruneDecision($shadowsBefore, [int64]$maxSeqBefore, $pointsAfter, $shadowsAfter, [string]$description, [string]$volumeId) {
  if (-not $volumeId) { return [pscustomobject]@{ Ok = $false; Reason = 'the system volume is not known'; DeleteIds = @() } }
  $beforeIds = @{}
  foreach ($sh in @($shadowsBefore)) { if ($sh -and $sh.ID) { $beforeIds[[string]$sh.ID] = $true } }
  $mine = @(Get-SystemShadows $shadowsAfter $volumeId)
  $newPoints = @(@($pointsAfter) | Where-Object { $_ -and ([int64]$_.SequenceNumber -gt $maxSeqBefore) -and ($_.Description -eq $description) })
  $newShadows = @($mine | Where-Object { -not $beforeIds.ContainsKey([string]$_.ID) })
  if ($newPoints.Count -eq 0) { return [pscustomobject]@{ Ok = $false; Reason = 'no new restore point found'; DeleteIds = @() } }
  if ($newShadows.Count -eq 0) { return [pscustomobject]@{ Ok = $false; Reason = 'no new shadow copy found'; DeleteIds = @() } }
  $toDelete = @($mine | Where-Object { $_.ClientAccessible -and $beforeIds.ContainsKey([string]$_.ID) } | ForEach-Object { [string]$_.ID })
  return [pscustomobject]@{ Ok = $true; Reason = ''; DeleteIds = $toDelete }
}

# Group: title, optional note, entries[{path, mode: Contents|Whole, optional olderThanDays}]
function Invoke-Group($grp, $ctx) {
  Write-Host ''
  Write-Host "=== $($grp.title) ===" -ForegroundColor Cyan
  if ($grp.note) { Write-Host "  $($grp.note)" -ForegroundColor DarkYellow }
  $shown = @()
  $total = 0
  foreach ($e in @($grp.entries)) {
    if (-not $e) { continue }
    $mode = [string]$e.mode
    $verdict = Test-CleanupPath (Resolve-PlanPath ([string]$e.path)) $mode $ctx
    if (-not $verdict.Ok) { Write-Log "  REFUSED: $($e.path) - $($verdict.Reason)"; continue }
    $days = Get-MinAgeDays $e.olderThanDays $verdict.IsTemp
    if ($days -lt 0) { Write-Log "  REFUSED: $($e.path) - olderThanDays must be a whole number"; continue }
    if (-not $verdict.Exists) { continue }
    $items = @(Get-RemovableItems $verdict $mode $days $ctx (Get-Date))
    if ($items.Count -eq 0) { continue }
    $mb = Get-ItemsMB $items $verdict
    $total += $mb
    $approved = @{}
    foreach ($it in $items) { $approved[$it.Path] = $true }
    $shown += [pscustomobject]@{ Path = $verdict.Path; Mode = $mode; Days = $days; Approved = $approved }
    $extra = ''
    if ($mode -eq 'Contents') { $extra += "  (contents, items: $($items.Count))" }
    if ($days -gt 0) { $extra += "  (only older than $days days)" }
    Write-Host ("  {0,9:N1} MB  {1}{2}" -f $mb, $verdict.Path, $extra)
  }
  if ($shown.Count -eq 0) { Write-Host '  (nothing to remove)'; return }
  Write-Host ("  TOTAL: {0:N1} GB" -f ($total / 1024)) -ForegroundColor Yellow
  if (-not (Ask '  Delete the above PERMANENTLY?')) { Write-Log "SKIPPED: $($grp.title)"; return }
  foreach ($x in $shown) {
    # The same guard again: things may have changed while the question was open.
    $verdict = Test-CleanupPath $x.Path $x.Mode $ctx
    if (-not $verdict.Ok) { Write-Log "  REFUSED: $($x.Path) - $($verdict.Reason)"; continue }
    $items = @()
    if ($verdict.Exists) { $items = @(Get-RemovableItems $verdict $x.Mode $x.Days $ctx (Get-Date) | Where-Object { $x.Approved.ContainsKey($_.Path) }) }
    if ($items.Count -eq 0) { Write-Log "  nothing left to remove: $($x.Path)"; continue }
    Write-Log (Remove-Items $x.Path $items)
  }
}

# Identical "file (1).ext" duplicates in Downloads (hash compared)
function Invoke-Dedupe($ctx) {
  Write-Host ''
  Write-Host '=== Identical duplicates in Downloads ===' -ForegroundColor Cyan
  $dupes = @()
  foreach ($dl in $ctx.Downloads) {
    if (-not (Test-PathExists $dl)) { continue }
    # A probe name: Downloads that is a link or lies in OneDrive is refused before any file is read.
    $verdict = Test-CleanupPath "$dl\cleanup probe" 'Whole' $ctx
    if (-not $verdict.Ok) { Write-Log "  REFUSED: $dl - $($verdict.Reason)"; continue }
    foreach ($copy in @(Get-DuplicateDownloads $dl)) {
      $verdict = Test-CleanupPath $copy.FullName 'Whole' $ctx
      if ($verdict.Ok) { $dupes += $copy } else { Write-Log "  REFUSED: $($copy.FullName) - $($verdict.Reason)" }
    }
  }
  if ($dupes.Count -eq 0) { Write-Host '  (none)'; return }
  $dupes | ForEach-Object { Write-Host "  $($_.FullName)" }
  if (-not (Ask "  Delete $($dupes.Count) identical copies (the originals stay)?")) { Write-Log 'SKIPPED: duplicates in Downloads'; return }
  foreach ($copy in $dupes) {
    $copy.Refresh()
    $verdict = Test-CleanupPath $copy.FullName 'Whole' $ctx
    if (-not $verdict.Ok -or -not (Get-DuplicateOriginal $copy)) { Write-Log "  kept: $($copy.FullName) (changed since the list was shown)"; continue }
    Write-Log (Remove-Items $verdict.Path @([pscustomobject]@{ Path = $verdict.Path }))
  }
}

# ============================================================
#  Checks before anything is done or written
# ============================================================
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$adminOk = ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$mySid = [string]$identity.User.Value
$stopWhy = 'the checks before the start failed'
$stopWhy = Get-StopReason ([Environment]::GetCommandLineArgs()) ([Console]::IsInputRedirected) ([Environment]::UserInteractive) $adminOk $mySid $identity.Name @(Get-DesktopUsers)
if ($stopWhy) { Write-Host "Stopped, nothing was changed: $stopWhy" -ForegroundColor Red; exit 1 }
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $PlanPath) { $PlanPath = Join-Path $scriptDir 'plan.json' }
$logFile = Join-Path $scriptDir 'cleanup_log.txt'
if (-not (Test-Path -LiteralPath $PlanPath)) { Write-Host "Plan not found: $PlanPath" -ForegroundColor Red; exit 1 }
$plan = $null
try { $plan = Get-Content -LiteralPath $PlanPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop } catch { $plan = $null }
if (-not $plan) { Write-Host "The plan is not valid JSON: $PlanPath" -ForegroundColor Red; exit 1 }
$guard = $null
try { $guard = Get-ProtectionContext $mySid ([Environment]::GetFolderPath('UserProfile')) $scriptDir } catch { $guard = $null }
if (-not $guard) { Write-Host 'Stopped, nothing was changed: the protected folders could not be worked out.' -ForegroundColor Red; exit 1 }
$sys32 = Join-Path $env:SystemRoot 'System32'

$freeStart = Get-FreeGB
Write-Log "===== Cleanup start. Free on $($env:SystemDrive) $freeStart GB ====="

# 0. Close the apps whose caches are cleaned
if ($plan.closeApps) {
  $names = @(Get-PlanNames 'closeApps' $plan.closeApps)
  $running = Get-Process | Where-Object { $names -contains $_.ProcessName } | Select-Object -ExpandProperty ProcessName -Unique
  if ($running) {
    Write-Host "Running: $($running -join ', '). Save your work and close games and these apps first." -ForegroundColor Yellow
    if (Ask 'Close them now by force? Unsaved work in them will be LOST.') {
      Get-Process | Where-Object { $names -contains $_.ProcessName } | Stop-Process -Force
      Start-Sleep -Seconds 3
      $still = @(Get-Process | Where-Object { $names -contains $_.ProcessName } | Select-Object -ExpandProperty ProcessName -Unique)
      if ($still.Count -gt 0) { Write-Log "Still running: $($still -join ', ') (their files in use will stay)" }
      else { Write-Log "Closed: $($running -join ', ')" }
    }
  }
}

# 1. File groups
foreach ($grp in @($plan.groups)) { if ($grp) { Invoke-Group $grp $guard } }

# 2. Duplicates in Downloads
if ($plan.dedupeDownloads) { Invoke-Dedupe $guard }

# 3. System steps
$sys = $plan.system
if ($sys.cleanmgr) {
  Write-Host ''
  Write-Host '=== Windows Disk Cleanup (updates, old drivers, logs, error reports) ===' -ForegroundColor Cyan
  Write-Host '  Note: afterwards old updates cannot be uninstalled and old driver versions are gone.' -ForegroundColor DarkYellow
  if (Ask '  Run it?') {
    $problem = ''
    $exitCode = $null
    try {
      # Profile 64 may hold flags from earlier runs (e.g. Downloads, Recycle Bin): switch those off.
      foreach ($key in @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches' -ErrorAction Stop)) {
        $flag = Get-CleanmgrFlag $key.PSChildName
        if (($flag -eq 0) -and ($null -eq $key.GetValue('StateFlags0064'))) { continue }
        Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches\$($key.PSChildName)" -Name 'StateFlags0064' -Value $flag -Type DWord -ErrorAction Stop
      }
      Write-Host '  Working (a few minutes)...'
      $exitCode = (Start-Process -FilePath "$sys32\cleanmgr.exe" -ArgumentList '/sagerun:64' -Wait -PassThru -ErrorAction Stop).ExitCode
    } catch { $problem = Get-PlainText $_.Exception.Message }
    if ($problem) { Write-Log "FAILED: Disk Cleanup - $problem" } else { Write-Log (Get-ExitMessage 'Disk Cleanup (cleanmgr /sagerun:64)' $exitCode) }
  } else { Write-Log 'SKIPPED: Disk Cleanup' }
}
if ($sys.dism) {
  Write-Host ''
  Write-Host '=== Windows component store (WinSxS) ===' -ForegroundColor Cyan
  if (Ask '  Run DISM /StartComponentCleanup (without /ResetBase)?') {
    $global:LASTEXITCODE = $null
    & "$sys32\Dism.exe" /Online /Cleanup-Image /StartComponentCleanup
    Write-Log (Get-ExitMessage 'DISM StartComponentCleanup' $LASTEXITCODE)
  } else { Write-Log 'SKIPPED: DISM' }
}
if ($sys.hibernateOff) {
  Write-Host ''
  Write-Host '=== Hibernation (hiberfil.sys) ===' -ForegroundColor Cyan
  Write-Host '  Turning it off also turns off Fast Startup. Do not do this on a laptop that you hibernate.'
  if (Ask '  Turn hibernation off?') {
    $global:LASTEXITCODE = $null
    & "$sys32\powercfg.exe" /h off
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) { Write-Log (Get-ExitMessage 'powercfg /h off' $exitCode) }
    elseif (Test-PathExists "$($env:SystemDrive)\hiberfil.sys") { Write-Log 'FAILED: powercfg /h off - hiberfil.sys is still there' }
    else { Write-Log 'Hibernation turned off (powercfg /h off)' }
  } else { Write-Log 'SKIPPED: hibernation' }
}
if ($sys.pruneRestorePoints) {
  Write-Host ''
  Write-Host "=== Restore points (drive $($env:SystemDrive) only) ===" -ForegroundColor Cyan
  $volumeId = [string](Get-CimInstance Win32_Volume -Filter "DriveLetter='$($env:SystemDrive)'").DeviceID
  $shadowsBefore = @(Get-CimInstance Win32_ShadowCopy)
  $older = @(Get-SystemShadows $shadowsBefore $volumeId | Where-Object { $_.ClientAccessible } | Sort-Object InstallDate)
  Write-Host "  Restore points (shadow copies) now: $($older.Count)"
  foreach ($sh in $older) { Write-Host ("    {0:yyyy-MM-dd HH:mm}" -f $sh.InstallDate) }
  if ($older.Count -eq 0) { Write-Host '  (nothing to remove)' }
  elseif (Ask "  Create a new restore point and delete these $($older.Count) OLDER ones?") {
    $rpDesc = 'After disk cleanup (Claude)'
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
        $decision = Get-RestorePruneDecision $shadowsBefore $maxSeqBefore @(Get-ComputerRestorePoint) @(Get-CimInstance Win32_ShadowCopy) $rpDesc $volumeId
        # A warning (e.g. the 24 h throttle) means no point was made: check once, do not wait.
        if ($decision.Ok -or (@($cpWarn).Count -gt 0) -or ((Get-Date) -ge $deadline)) { break }
        Start-Sleep -Seconds 3
      }
    }
    if ($decision -and $decision.Ok) {
      foreach ($shadowId in @($decision.DeleteIds)) {
        if ($shadowId -notmatch '^\{[0-9A-Fa-f-]{36}\}$') { Write-Log "  skipped shadow with unexpected ID: $shadowId"; continue }
        $global:LASTEXITCODE = $null
        & "$sys32\vssadmin.exe" delete shadows /shadow="$shadowId" /quiet | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Log "  could not remove shadow $shadowId (vssadmin exit $LASTEXITCODE)" }
      }
      $leftIds = @(Get-CimInstance Win32_ShadowCopy | ForEach-Object { [string]$_.ID })
      $removed = @(@($decision.DeleteIds) | Where-Object { $leftIds -notcontains $_ }).Count
      if ($leftIds.Count -eq 0) { Write-Log 'FAILED: restore points - Windows lists no shadow copies now; check System Protection' }
      else { Write-Log "Restore points: new point created; removed $removed of $(@($decision.DeleteIds).Count) older restore points" }
    } else {
      if ($cpError) { $why = "Checkpoint-Computer failed: $cpError" }
      elseif (@($cpWarn).Count -gt 0) { $why = "Checkpoint-Computer warning: $(@($cpWarn)[0])" }
      elseif ($decision) { $why = $decision.Reason }
      else { $why = 'unknown' }
      Write-Log "Restore points: new point not created ($(Get-PlainText $why)) - older points kept"
    }
  } else { Write-Log 'SKIPPED: restore points' }
}

# 4. Uninstall Store (Appx) apps
if ($plan.uninstallAppx) {
  $wanted = @(Get-PlanNames 'uninstallAppx' $plan.uninstallAppx)
  $found = @(Get-AppxPackage | Where-Object { $wanted -contains $_.Name })
  Write-Host ''
  Write-Host '=== Store apps to uninstall ===' -ForegroundColor Cyan
  if ($found.Count -gt 0) {
    $found | ForEach-Object { Write-Host "  $($_.Name)" }
    if (Ask '  Uninstall?') {
      foreach ($pkg in $found) { Write-Log (Uninstall-StoreApp $pkg) }
    } else { Write-Log 'SKIPPED: Store apps' }
  } else { Write-Host '  (none found)' }
}

# 5. Uninstall Win32 programs (by exact DisplayName) with the vendor's uninstaller
if ($plan.uninstallWin32) {
  $hklmKeys = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
  $hkcuKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
  foreach ($appName in @(Get-PlanNames 'uninstallWin32' $plan.uninstallWin32)) {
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
      elseif (-not (Test-TrustedExeLocation $resolved.Exe $guard.UsersRoots)) { $skipWhy = 'uninstaller is in a user folder' }
    }
    if ($skipWhy) { Write-Log "SKIPPED uninstall: $appName - $skipWhy; uninstall it in Settings > Apps"; continue }
    Write-Host "  Will run: $($resolved.Exe)"
    if ($resolved.Arguments) { Write-Host "  Arguments: $($resolved.Arguments)" } else { Write-Host '  Arguments: (none)' }
    if (-not (Ask '  Start the uninstaller? (finish it in the vendor window)')) { Write-Log "SKIPPED uninstall: $appName - not confirmed" }
    else {
      try {
        if ($resolved.Arguments) { Start-Process -FilePath $resolved.Exe -ArgumentList $resolved.Arguments -Wait -ErrorAction Stop }
        else { Start-Process -FilePath $resolved.Exe -Wait -ErrorAction Stop }
        $stillThere = @(Get-ItemProperty $hklmKeys | Where-Object { $_.DisplayName -eq $appName }).Count -gt 0
        if ($stillThere) { Write-Log "Started uninstaller: $appName - still in the program list; check in Settings > Apps that it is gone" }
        else { Write-Log "Uninstalled: $appName (no longer in the program list)" }
      } catch { Write-Log "FAILED uninstall: $appName - $(Get-PlainText $_.Exception.Message)" }
    }
  }
}

$freeEnd = Get-FreeGB
Write-Log ("===== Done. Free on {3} {0} GB (was {1} GB) -> recovered {2:N1} GB =====" -f $freeEnd, $freeStart, ($freeEnd - $freeStart), $env:SystemDrive)
Write-Host ''
Write-Host 'Done. A restart is recommended.' -ForegroundColor Green
