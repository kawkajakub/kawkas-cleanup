# ============================================================
#  The same summary as analyze.py, for computers without Python. READ ONLY.
#  Usage: powershell -NoProfile -ExecutionPolicy Bypass -File summary.ps1 [report.json] [-MinMB 300]
# ============================================================
param([string]$ReportPath = '', [int]$MinMB = 300)
$ErrorActionPreference = 'Stop'
if (-not $ReportPath) { $ReportPath = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'report.json' }
if (-not (Test-Path -LiteralPath $ReportPath)) { "Report not found: $ReportPath"; exit 1 }
try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { }
$rep = Get-Content -LiteralPath $ReportPath -Raw -Encoding UTF8 | ConvertFrom-Json
$dirs = @($rep.dirs | Where-Object { $_ })

function Show-Section([string]$title) { ''; "## $title" }
function Get-Cut([string]$text, [int]$max) { if ($text.Length -gt $max) { $text.Substring(0, $max) } else { $text } }
# Folders directly under $parent
function Show-Children([string]$parent, [int]$min, [switch]$FullPath) {
  $start = $parent.TrimEnd('\') + '\'
  foreach ($d in $dirs) {
    if ($d.mb -lt $min -or -not $d.p.StartsWith($start, [StringComparison]::OrdinalIgnoreCase)) { continue }
    $leaf = $d.p.Substring($start.Length)
    if ($leaf -and -not $leaf.Contains('\')) { '{0,9} MB  {1}' -f $d.mb, $(if ($FullPath) { $d.p } else { $leaf }) }
  }
}
function Show-Files($files) {
  foreach ($x in ($files | Sort-Object mb -Descending)) { '{0,8} MB {1}  {2}{3}' -f $x.mb, $x.modified, $x.name, $(if ($x.dir) { '  [folder]' } else { '' }) }
}
function Get-SumGB($files) { '{0:N1}' -f ((@($files) | Measure-Object mb -Sum).Sum / 1024) }

Show-Section 'System'
$rep.system | ConvertTo-Json -Compress
'Drives: ' + (@($rep.drives) | ConvertTo-Json -Compress)
'Physical: ' + (@($rep.physicalDisks) | ConvertTo-Json -Compress)
if ($rep.users) {
  $who = (@($rep.users.desktopUsers) | Where-Object { $_ } | ForEach-Object { "$($_.name) ($($_.profile))" }) -join ', '
  'Desktop user: ' + $(if ($who) { $who } else { 'unknown' })
  if (-not $rep.users.sameUser) { "WARNING: the scan ran as $($rep.users.scanRunBy), not as the desktop user. cleanup.ps1 will refuse to run like this." }
}
if ($rep.folders.downloadsSynced) { "WARNING: Downloads ($($rep.folders.downloads)) is synchronised with a cloud. Nothing in it can be removed by cleanup.ps1." }

foreach ($drv in @($rep.drives | Where-Object { $_ })) { Show-Section "Largest folders on $($drv.drive)\"; Show-Children $drv.drive 1000 -FullPath }
$userDir = ([string]$rep.system.userProfile).TrimEnd('\')
if ($userDir) { foreach ($part in '','\AppData\Local','\AppData\Roaming','\AppData\LocalLow') { Show-Section "$userDir$part"; Show-Children "$userDir$part" $MinMB } }
foreach ($p in 'C:\Program Files','C:\Program Files (x86)','C:\ProgramData','C:\Windows') { Show-Section $p; Show-Children $p $MinMB }

Show-Section 'Known caches (>= 20 MB)'
foreach ($k in ($rep.knownCaches | Where-Object { $_.mb -ge 20 } | Sort-Object mb -Descending)) { '{0,8} MB  {1}' -f $k.mb, $k.p }

Show-Section 'Large files outside game folders'
foreach ($f in @($rep.bigFiles | Where-Object { $_ -and $_.p -notmatch 'steamapps|\\WindowsApps\\|Riot Games|Epic Games|Rockstar Games\\|EA Games' })) { '{0,7} MB {1}  {2}' -f $f.mb, $f.modified, $f.p }

$dl = @($rep.downloads | Where-Object { $_ })
if ($dl.Count -gt 0) {
  $installers = @($dl | Where-Object { -not $_.dir -and $_.name -match '\.(exe|msi|msix|msixbundle|iso|appx|appxbundle)$' })
  $packed = @($dl | Where-Object { $_.dir -or $_.name -match '\.(zip|rar|7z)$' })
  Show-Section 'Downloads: installers'
  Show-Files $installers
  "TOTAL installers: $(Get-SumGB $installers) GB"
  Show-Section 'Downloads: archives and folders (check whether already extracted/installed)'
  Show-Files $packed
  Show-Section 'Downloads: other files >= 100 MB (personal - suggest moving, never deleting)'
  Show-Files @($dl | Where-Object { $_.mb -ge 100 -and $installers -notcontains $_ -and $packed -notcontains $_ })
  "Downloads total: $(Get-SumGB $dl) GB, items: $($dl.Count), online only: $(@($dl | Where-Object { $_.online }).Count)"
}

Show-Section 'Steam games'
$seen = @{}
foreach ($g in @($rep.steamGames | Where-Object { $_ })) { $key = [string]$g.name; if (-not $seen[$key]) { $seen[$key] = $true; '{0,6} GB  last played: {1}  {2}' -f $g.gb, $g.lastPlayed, $g.name } }
if ($rep.epicGames) { Show-Section 'Epic games'; foreach ($g in $rep.epicGames) { '{0,6} GB  {1}' -f $g.gb, $g.name } }

Show-Section 'Programs (MB | install date | name | publisher)'
foreach ($a in @($rep.apps | Where-Object { $_ })) { '{0,6} | {1,-8} | {2} | {3}' -f $a.mb, $a.date, (Get-Cut $a.name 60), (Get-Cut $a.pub 25) }
Show-Section 'Store apps (non-system)'
(@($rep.storeApps | Where-Object { $_ } | ForEach-Object { $_.name }) | Sort-Object -Unique) -join ', '

Show-Section 'Startup items (enabled?)'
foreach ($s in @($rep.startup | Where-Object { $_ })) { '{0,-3} | {1} | {2}' -f $(if ($s.enabled) { 'YES' } else { 'no' }), $s.name, (Get-Cut $s.cmd 100) }
Show-Section 'Scheduled tasks outside Microsoft'
foreach ($t in @($rep.tasks | Where-Object { $_ })) { '{0,-8} | {1}{2} | {3}' -f $t.state, $t.path, $t.name, (Get-Cut $t.exe 80) }
Show-Section 'Automatic services outside Windows'
foreach ($s in @($rep.services | Where-Object { $_ })) { '{0,-7} | {1} | {2}' -f $s.state, $s.display, (Get-Cut $s.path 80) }
Show-Section "Processes: $($rep.processCount) (top by RAM)"
foreach ($p in @($rep.topProcesses | Where-Object { $_ } | Select-Object -First 20)) { '{0,6} MB x{1,-3} {2}' -f $p.mb, $p.count, $p.name }

if ($rep.componentStore) {
  Show-Section 'WinSxS (DISM)'
  $at = $rep.componentStore.IndexOf('Component Store (WinSxS) information')
  if ($at -ge 0) { $rep.componentStore.Substring($at) } else { $rep.componentStore }
}
if ($rep.shadowStorage) {
  Show-Section 'Restore points (VSS)'
  $rep.shadowStorage -split "\r?\n" | Where-Object { $_ -like '*Shadow Copy Storage space*' }
  'Points: ' + (@($rep.restorePoints) -join ', ')
}
