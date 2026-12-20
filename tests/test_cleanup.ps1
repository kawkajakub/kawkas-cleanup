# Tests for the functions in cleanup.ps1 (no admin, no Pester).
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_cleanup.ps1
# cleanup.ps1 and scan.ps1 are never run or dot-sourced: only their functions are loaded.
# Files are created and deleted only inside one random folder in %TEMP%.
$ErrorActionPreference = 'Stop'
$target = Join-Path $PSScriptRoot '..\skills\windows-disk-cleanup\scripts\cleanup.ps1'
$failures = 0

function Report-Case([string]$name, [bool]$passed, [string]$detail) {
  if ($passed) { Write-Host "PASS  $name" }
  else { Write-Host "FAIL  $name  $detail" -ForegroundColor Red; $script:failures++ }
}

# --- load functions via the AST ---
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $target).Path, [ref]$tokens, [ref]$parseErrors)
Report-Case 'cleanup.ps1 parses with 0 errors' (@($parseErrors).Count -eq 0) ("errors: " + (@($parseErrors) -join '; '))
$funcs = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)
foreach ($f in $funcs) { Invoke-Expression $f.Extent.Text }
foreach ($need in 'Resolve-UninstallCommand','Test-TrustedExeLocation','Get-RestorePruneDecision','Test-CleanupPath','Remove-SafeTree','Get-RemovableItems') {
  Report-Case "function $need loaded" ([bool](Get-Command $need -CommandType Function -ErrorAction SilentlyContinue)) ''
}

# --- fake uninstallers in a folder whose name has a space ---
$tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ("cleanup test " + [guid]::NewGuid().ToString('N'))
$appDir = Join-Path $tmpRoot 'My App'
New-Item -ItemType Directory -Path $appDir -Force | Out-Null
$fakeExe = Join-Path $appDir 'unins000.exe'
$fakeBat = Join-Path $appDir 'uninstall.bat'
$fakeCmd = Join-Path $appDir 'cmd.exe'
foreach ($p in $fakeExe, $fakeBat, $fakeCmd) { [IO.File]::WriteAllBytes($p, [byte[]]@()) }
$msiExe = Join-Path $env:SystemRoot 'System32\msiexec.exe'
$guid = '{12345678-ABCD-ef01-2345-6789ABCDEF01}'

function Test-Resolve([string]$name, [string]$raw, [bool]$expectOk, [string]$expectExe, [string]$expectArgs) {
  $r = Resolve-UninstallCommand $raw
  if (-not $expectOk) {
    Report-Case $name (-not $r.Ok) "expected refusal, got Ok exe=[$($r.Exe)] args=[$($r.Arguments)]"
    return
  }
  $passed = $r.Ok -and ($r.Exe -eq $expectExe) -and ($r.Arguments -ceq $expectArgs)
  Report-Case $name $passed "got Ok=$($r.Ok) exe=[$($r.Exe)] args=[$($r.Arguments)] reason=[$($r.Reason)]"
}

try {
  Test-Resolve 'quoted, no args'                "`"$fakeExe`""                   $true  $fakeExe ''
  Test-Resolve 'quoted, with args'              "`"$fakeExe`" /S /LOG=`"x y`""   $true  $fakeExe '/S /LOG="x y"'
  Test-Resolve 'unquoted with spaces, no args'  "$fakeExe"                       $true  $fakeExe ''
  Test-Resolve 'unquoted with spaces + args'    "$fakeExe /SILENT /norestart"    $true  $fakeExe '/SILENT /norestart'
  Test-Resolve 'MsiExec.exe /X{GUID}'           "MsiExec.exe /X$guid"            $true  $msiExe  "/x $guid"
  Test-Resolve 'MsiExec.exe /I{GUID}'           "MsiExec.exe /I$guid"            $true  $msiExe  "/x $guid"
  Test-Resolve 'msiexec full path, quoted /x'   "`"$msiExe`" /qb /x $guid"       $true  $msiExe  "/x $guid"
  Test-Resolve 'msiexec without GUID'           'MsiExec.exe /X'                 $false '' ''
  Test-Resolve 'msiexec bad GUID'               'MsiExec.exe /X{1234-5678}'      $false '' ''
  Test-Resolve 'msiexec /x{GUID} /qn & calc'    "msiexec /x$guid /qn & calc"     $false '' ''
  Test-Resolve '"exe" & calc.exe'               "`"$fakeExe`" & calc.exe"        $false '' ''
  Test-Resolve 'pipe |'                         "`"$fakeExe`" | more"            $false '' ''
  Test-Resolve 'redirect >'                     "`"$fakeExe`" > out.txt"         $false '' ''
  Test-Resolve 'caret ^'                        "`"$fakeExe`" ^/S"               $false '' ''
  Test-Resolve 'percent %TEMP%'                 "`"$fakeExe`" %TEMP%\x"          $false '' ''
  Test-Resolve 'newline'                        "`"$fakeExe`"`r`ncalc.exe"       $false '' ''
  Test-Resolve 'empty'                          ''                               $false '' ''
  Test-Resolve 'missing exe (quoted)'           "`"$appDir\nothere.exe`" /S"     $false '' ''
  Test-Resolve 'missing exe (unquoted)'         "$appDir\nothere.exe /S"         $false '' ''
  Test-Resolve 'relative path'                  'My App\unins000.exe /S'         $false '' ''
  Test-Resolve 'UNC path'                       '"\\server\share\unins000.exe" /S' $false '' ''
  Test-Resolve '.bat file'                      "`"$fakeBat`""                   $false '' ''
  Test-Resolve 'cmd.exe /c x'                   'cmd.exe /c x'                   $false '' ''
  Test-Resolve 'system cmd.exe full path'       "`"$env:SystemRoot\System32\cmd.exe`" /c x" $false '' ''
  Test-Resolve 'fake cmd.exe in app folder'     "`"$fakeCmd`" /c x"              $false '' ''
  Test-Resolve 'rundll32'                       "`"$env:SystemRoot\System32\rundll32.exe`" x.dll,Uninstall" $false '' ''
  Test-Resolve 'garbage'                        'not a command at all'           $false '' ''

  # --- location check ---
  $sd = $env:SystemDrive
  Report-Case 'location: Program Files trusted'  (Test-TrustedExeLocation "$sd\Program Files\App\unins000.exe") ''
  Report-Case 'location: Windows trusted'        (Test-TrustedExeLocation $msiExe) ''
  Report-Case 'location: user AppData untrusted' (-not (Test-TrustedExeLocation "$sd\Users\someone\AppData\Local\App\unins.exe")) ''
  Report-Case 'location: lower-case users untrusted' (-not (Test-TrustedExeLocation "$($sd.ToLower())\users\someone\x.exe")) ''
  Report-Case 'location: .. into Users untrusted' (-not (Test-TrustedExeLocation "$sd\Program Files\..\Users\someone\x.exe")) ''
  Report-Case 'location: temp test folder untrusted' (-not (Test-TrustedExeLocation $fakeExe)) "(temp is $tmpRoot)"
  Report-Case 'location: profile on another drive untrusted' (-not (Test-TrustedExeLocation 'D:\Users\Ann\AppData\Local\App\unins.exe' @("$sd\Users", 'D:\Users'))) ''
  Report-Case 'location: another drive outside the profiles trusted' (Test-TrustedExeLocation 'D:\Apps\App\unins.exe' @("$sd\Users", 'D:\Users')) ''
  Report-Case 'location: the script passes the real profile folders' ($ast.Extent.Text.Contains('Test-TrustedExeLocation $resolved.Exe $guard.UsersRoots')) ''
  Report-Case 'location: empty untrusted'        (-not (Test-TrustedExeLocation '')) ''

  # --- restore-point decision ---
  $desc = 'After disk cleanup (Claude)'
  $idA = '{AAAAAAAA-0000-0000-0000-000000000001}'
  $idB = '{BBBBBBBB-0000-0000-0000-000000000002}'
  $idH = '{CCCCCCCC-0000-0000-0000-000000000003}'
  $idN = '{DDDDDDDD-0000-0000-0000-000000000004}'
  $idD = '{EEEEEEEE-0000-0000-0000-000000000005}'
  $volC = '\\?\Volume{cccccccc-0000-0000-0000-000000000000}\'
  $volD = '\\?\Volume{dddddddd-0000-0000-0000-000000000000}\'
  $before = @(
    [pscustomobject]@{ ID = $idA; ClientAccessible = $true; VolumeName = $volC },
    [pscustomobject]@{ ID = $idB; ClientAccessible = $true; VolumeName = $volC },
    [pscustomobject]@{ ID = $idH; ClientAccessible = $false; VolumeName = $volC },
    [pscustomobject]@{ ID = $idD; ClientAccessible = $true; VolumeName = $volD })
  $newShadow = [pscustomobject]@{ ID = $idN; ClientAccessible = $true; VolumeName = $volC }
  $oldPoint = [pscustomobject]@{ SequenceNumber = 10; Description = 'Windows Update' }
  $newPoint = [pscustomobject]@{ SequenceNumber = 11; Description = $desc }
  $otherNewPoint = [pscustomobject]@{ SequenceNumber = 11; Description = 'Something else' }

  $d = Get-RestorePruneDecision $before 10 @($oldPoint, $newPoint) (@($before) + $newShadow) $desc $volC
  $ids = @($d.DeleteIds) | Sort-Object
  Report-Case 'restore: new point + new shadow -> old accessible IDs only' ($d.Ok -and ($ids.Count -eq 2) -and ($ids -contains $idA) -and ($ids -contains $idB) -and -not ($ids -contains $idN) -and -not ($ids -contains $idH) -and -not ($ids -contains $idD)) "Ok=$($d.Ok) ids=$($ids -join ',')"

  $d = Get-RestorePruneDecision $before 10 @($oldPoint) (@($before) + $newShadow) $desc $volC
  Report-Case 'restore: new shadow, no new point -> empty' ((-not $d.Ok) -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok) reason=$($d.Reason)"

  $d = Get-RestorePruneDecision $before 10 @($oldPoint) @($before) $desc $volC
  Report-Case 'restore: no new point, no new shadow -> empty' ((-not $d.Ok) -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok)"

  $d = Get-RestorePruneDecision $before 10 @($oldPoint, $newPoint) @($before) $desc $volC
  Report-Case 'restore: new point, no new shadow -> empty' ((-not $d.Ok) -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok)"

  $d = Get-RestorePruneDecision $before 10 @($oldPoint, $otherNewPoint) (@($before) + $newShadow) $desc $volC
  Report-Case 'restore: new point with other description -> empty' ((-not $d.Ok) -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok)"

  $d = Get-RestorePruneDecision @() 0 @($newPoint) @($newShadow) $desc $volC
  Report-Case 'restore: nothing before -> nothing to delete' ($d.Ok -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok)"

  $newOnD = [pscustomobject]@{ ID = $idN; ClientAccessible = $true; VolumeName = $volD }
  $d = Get-RestorePruneDecision $before 10 @($oldPoint, $newPoint) (@($before) + $newOnD) $desc $volC
  Report-Case 'restore: new shadow on another drive does not count' ((-not $d.Ok) -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok)"

  $d = Get-RestorePruneDecision $before 10 @($oldPoint, $newPoint) (@($before) + $newShadow) $desc ''
  Report-Case 'restore: system volume unknown -> empty' ((-not $d.Ok) -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok)"
  Report-Case 'restore: list for the question is drive C only' (@(Get-SystemShadows $before $volC).Count -eq 3 -and @(Get-SystemShadows $before '').Count -eq 0) ''

# ============================================================
#  Path guard, deletion, Temp age, questions, duplicates, session checks.
#  Everything that deletes works on a small made-up computer inside $tmpRoot.
#  Real system paths are only given to functions that return a verdict.
# ============================================================

# Functions run here with the same error setting as in cleanup.ps1.
function Invoke-AsInScript([scriptblock]$code) { $ErrorActionPreference = 'SilentlyContinue'; & $code }
function Assert-InTestRoot([string]$path) {
  if (($tmpRoot -notmatch '\\cleanup test [0-9a-f]{32}$') -or -not (Test-InsidePath $path $tmpRoot)) { throw "TEST STOPPED: $path is outside the test folder" }
}
function New-TestFile([string]$path, [int]$daysOld = 0, [int]$size = 10) {
  Assert-InTestRoot $path
  $when = (Get-Date).AddDays(-$daysOld)
  $newDirs = @()
  $dir = [IO.Path]::GetDirectoryName($path)
  while (-not [IO.Directory]::Exists($dir)) { $newDirs += $dir; $dir = [IO.Path]::GetDirectoryName($dir) }
  [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
  foreach ($dir in $newDirs) { [IO.Directory]::SetCreationTime($dir, $when) }
  [IO.File]::WriteAllBytes($path, (New-Object byte[] $size))
  [IO.File]::SetCreationTime($path, $when)
  [IO.File]::SetLastWriteTime($path, $when)
}
function New-TestJunction([string]$link, [string]$goal) {
  Assert-InTestRoot $link
  Assert-InTestRoot $goal
  [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($link))
  New-Item -ItemType Junction -Path $link -Target $goal | Out-Null
}
function Remove-InTest([string]$path) { Assert-InTestRoot ($path -replace '^\\\\\?\\', ''); Invoke-AsInScript { Remove-SafeTree $path } }
function Test-Guard([string]$name, [string]$path, [string]$mode, [bool]$expectOk, $ctx, [string]$reasonLike = '*') {
  $v = Invoke-AsInScript { Test-CleanupPath $path $mode $ctx }
  $passed = ($null -ne $v) -and ($v.Ok -eq $expectOk) -and ($expectOk -or ($v.Reason -and ($v.Reason -like $reasonLike)))
  Report-Case "guard: $name" $passed "path=[$path] mode=[$mode] Ok=$($v.Ok) reason=[$($v.Reason)]"
}

  $tmpRoot = (Get-CanonicalPath $tmpRoot).Path   # long names, in case %TEMP% is written as 8.3
  $pc = "$tmpRoot\pc"
  $me = "$pc\Users\me"
  $fake = [pscustomobject]@{
    UserDir = $me; UsersRoots = @("$pc\Users"); Local = "$me\AppData\Local"; Roaming = "$me\AppData\Roaming"; LocalLow = "$me\AppData\LocalLow"
    ProgramData = "$pc\ProgramData"; Windows = "$pc\Windows"; SystemDrive = $pc; ScriptDir = "$me\DiskCleanup"
    FixedDrives = @($tmpRoot.Substring(0, 2)); Downloads = @("$me\Downloads"); TempRoots = @("$pc\Windows\Temp", "$me\AppData\Local\Temp")
    Trees = @("$pc\Windows\System32", "$pc\Program Files", "$me\Documents", "$me\Herd", "$me\OneDrive", "$me\AppData\Local\CapCut\User Data\Projects")
  }
  $cache = "$me\AppData\Local\App\Cache"
  New-TestFile "$cache\a.bin"
  New-TestFile "$me\Documents\important.txt"
  New-TestFile "$me\Downloads\setup.exe"
  New-TestFile "$me\Downloads\tools\x.bin"
  New-TestFile "$me\Downloads\claude-setup.exe"
  New-TestFile "$me\Downloads\holder\deep\project\.git\config"
  New-TestFile "$me\Downloads\project\.git\config"
  New-TestFile "$me\Downloads\project\src\a.txt"
  New-TestFile "$me\DiskCleanup\cleanup.ps1"
  New-TestFile "$pc\code\video\.git\HEAD"
  New-TestFile "$pc\code\video\remotion-tmp\bundle.js"
  New-TestFile "$pc\Autodesk\WI\setup.exe"
  New-TestJunction "$me\AppData\Local\LinkApp\Cache" "$me\Documents"
  New-TestJunction "$me\AppData\Local\LinkUp" "$cache"
  New-TestFile "$me\AppData\Local\CloudApp\Cache\online.bin"
  [IO.File]::SetAttributes("$me\AppData\Local\CloudApp\Cache\online.bin", [IO.FileAttributes]::Offline)

  # --- how the path is written ---
  Test-Guard 'normal cache, Contents'       $cache                                 'Contents' $true  $fake
  Test-Guard 'normal cache, Whole'          $cache                                 'Whole'    $true  $fake
  Test-Guard 'forward slashes are normalised' $cache.Replace('\', '/')             'Contents' $true  $fake
  Test-Guard 'double and trailing slashes'  ($cache.Replace('\Local\', '\\Local\\') + '\') 'Contents' $true $fake
  Test-Guard 'upper case'                   $cache.ToUpper()                       'Contents' $true  $fake
  Test-Guard 'lower-case mode'              $cache                                 'contents' $true  $fake
  foreach ($bad in '', ' ', '\', '/', '.', '..', 'C:', 'C:Windows\Temp', 'Windows\Temp', '\Windows\Temp', '/Windows/Temp', '~\Downloads\a.exe', 'file:///C:/Windows/Temp',
                   '\\server\share\Cache', '//server/share/Cache', '\\localhost\C$\Windows\Temp', '\\?\C:\Windows\Temp', '//?/C:/Windows/Temp', '\\.\C:\Windows\Temp', '\??\C:\Windows\Temp',
                   'HKLM:\Software', 'Env:\PATH', "C:\Windows\Temp`n", "C:\Windows\Te`0mp", 'C:\Windows\Temp"', ' C:\Windows\Temp') {
    Test-Guard "form refused [$($bad -replace '[\x00-\x1F]', '?')]" $bad 'Contents' $false $fake
  }
  foreach ($tail in '\..\Cache', '\..\..\..\..\Documents', '\.', '\...', '\*', '\a?.bin', '\*.bin', ':stream', '::$DATA', '::$INDEX_ALLOCATION', '.', ' ', '\a.bin.', '\a.bin ', '.\x', '\%NOT_A_VARIABLE%', '\%', '\NUL', '\con.txt', '\a|b', '\<', '\CACHE0~1') {
    Test-Guard "tail refused [$tail]" "$cache$tail" 'Whole' $false $fake
  }
  # .NET drops some blank characters at the end of a name and would then find the file next to it.
  New-TestFile "$me\Downloads\doc.txt"
  foreach ($blank in 0xA0, 0x85, 0x2003, 0x3000) { Test-Guard ('blank U+{0:X4} at the end' -f $blank) "$me\Downloads\doc.txt$([char]$blank)" 'Whole' $false $fake '*ends with*' }
  foreach ($hidden in 0x200B, 0xAD) {
    $v = Invoke-AsInScript { Test-CleanupPath "$me\Downloads\doc.txt$([char]$hidden)" 'Whole' $fake }
    Report-Case ('guard: hidden U+{0:X4} is not taken for the file next to it' -f $hidden) (-not $v.Exists) "$($v.Path)"
  }
  foreach ($badMode in '', 'contents ', 'Delete', 'All', 'Whole,Contents', '*', '1') { Test-Guard "mode refused [$badMode]" $cache $badMode $false $fake 'unknown mode*' }
  Test-Guard 'Contents of a file'           "$cache\a.bin"                         'Contents' $false $fake '*this is a file'
  Test-Guard 'path through a file'          "$cache\a.bin\x"                       'Whole'    $false $fake '*through a file'
  Test-Guard 'missing folder is fine'       "$me\AppData\Local\Other\Cache"        'Contents' $true  $fake
  $empty = [pscustomobject]@{ UserDir = $me; Trees = @() }
  Test-Guard 'no protection data -> refuse' $cache 'Contents' $false $empty '*not known*'
  Test-Guard 'null protection data -> refuse' $cache 'Contents' $false $null '*not known*'
  $otherDrive = $fake.PSObject.Copy(); $otherDrive.FixedDrives = @('Q:')
  Test-Guard 'drive that is not local and fixed' $cache 'Contents' $false $otherDrive 'not a local fixed drive'

  # --- links, projects, cloud, script folder ---
  Test-Guard 'target is a junction'         "$me\AppData\Local\LinkApp\Cache"      'Contents' $false $fake '*junction*'
  Test-Guard 'target is a junction (Whole)' "$me\AppData\Local\LinkApp\Cache"      'Whole'    $false $fake '*junction*'
  Test-Guard 'parent is a junction'         "$me\AppData\Local\LinkApp\Cache\sub"  'Whole'    $false $fake '*junction*'
  Test-Guard 'junction to an allowed place' "$me\AppData\Local\LinkUp\Cache"       'Whole'    $false $fake '*junction*'
  Test-Guard 'project in Downloads'         "$me\Downloads\project"                'Whole'    $false $fake '*.git*'
  Test-Guard 'inside a project'             "$me\Downloads\project\src"            'Whole'    $false $fake '*.git*'
  Test-Guard 'folder that holds a project'  "$me\Downloads\holder"                 'Whole'    $false $fake '*.git*'
  Test-Guard '.git itself'                  "$pc\code\video\.git"                  'Whole'    $false $fake '*.git*'
  # Downloads itself, or the drive it is on, may be a project too (the disk is made up here: only the named .git exists).
  foreach ($case in @("$me\Downloads\.git", "$me\Downloads\tools", "$me\Downloads"), @('Q:\Downloads\.git', 'Q:\Downloads\tools\a', 'Q:\Downloads'), @('Q:\.git', 'Q:\Downloads\a.exe', 'Q:\'), @("$me\.git", "$me\Downloads\tools", '')) {
    $movedToo = $fake.PSObject.Copy(); $movedToo.Downloads = @("$me\Downloads", 'Q:\Downloads')
    $why = & { function Test-PathExists([string]$full) { $full -eq $case[0] }; Get-ProtectedReason $case[1] 'Whole' $false $movedToo }
    $expected = $(if ($case[2]) { "a project with a .git folder: $($case[2])" } else { '' })
    Report-Case "guard: $($case[0].Replace($me, '~')) and $($case[1].Replace($me, '~'))" ($why -ceq $expected) "[$why]"
  }
  Test-Guard 'remotion-tmp in a project'    "$pc\code\video\remotion-tmp"          'Whole'    $true  $fake
  Test-Guard 'the project next to it'       "$pc\code\video"                       'Whole'    $false $fake
  Test-Guard 'cache with cloud files'       "$me\AppData\Local\CloudApp\Cache"     'Contents' $false $fake '*cloud*'
  Test-Guard 'script folder'                "$me\DiskCleanup"                      'Whole'    $false $fake '*this script*'
  $scriptInCache = $fake.PSObject.Copy(); $scriptInCache.ScriptDir = "$cache\run"
  Test-Guard 'cache that holds the script'  $cache                                 'Contents' $false $scriptInCache '*this script*'

  # --- Downloads ---
  Test-Guard 'Downloads: named file'        "$me\Downloads\setup.exe"              'Whole'    $true  $fake
  Test-Guard 'Downloads: named folder'      "$me\Downloads\tools"                  'Whole'    $true  $fake
  Test-Guard 'Downloads: Claude installer file' "$me\Downloads\claude-setup.exe"   'Whole'    $true  $fake
  Test-Guard 'Downloads itself, Whole'      "$me\Downloads"                        'Whole'    $false $fake '*main folder*'
  Test-Guard 'Downloads itself, Contents'   "$me\Downloads"                        'Contents' $false $fake '*main folder*'
  Test-Guard 'Downloads: Contents of a folder' "$me\Downloads\tools"               'Contents' $false $fake '*mode Whole*'
  # The same names are protected deep inside: e.g. an unpacked copy of a profile.
  foreach ($name in '.ssh', '.gnupg', '.git', 'Claude', '.claude', 'AnthropicClaude', 'OneDrive', 'OneDrive - Firm', 'Dropbox', 'Google Drive') {
    New-TestFile "$me\Downloads\copy of $name\old\$name\f"
    Test-Guard "Downloads: folder with $name inside" "$me\Downloads\copy of $name" 'Whole' $false $fake 'contains a*'
  }
  New-TestFile "$me\Downloads\papers\OneDrive"
  Test-Guard 'Downloads: folder with a file called OneDrive' "$me\Downloads\papers" 'Whole' $true $fake
  New-TestFile "$me\AppData\Local\npm-cache\_npx\1\node_modules\@anthropic-ai\claude-code\cli.js"
  Test-Guard 'npm-cache with the claude-code package' "$me\AppData\Local\npm-cache" 'Contents' $true $fake
  New-TestFile "$me\AppData\Local\npm-cache\_npx\1\node_modules\x\.ssh\id"
  Test-Guard 'npm-cache with .ssh inside'  "$me\AppData\Local\npm-cache" 'Contents' $false $fake 'contains a*'
  Remove-InTest "$me\AppData\Local\npm-cache"
  $dlInCloud = $fake.PSObject.Copy(); $dlInCloud.Downloads = @("$me\OneDrive\Downloads")
  Test-Guard 'Downloads kept in OneDrive'   "$me\OneDrive\Downloads\setup.exe"     'Whole'    $false $dlInCloud '*OneDrive*'
  $dlBusiness = $fake.PSObject.Copy(); $dlBusiness.Downloads = @("$me\OneDrive - Firm\Downloads")
  Test-Guard 'Downloads in an unregistered OneDrive' "$me\OneDrive - Firm\Downloads\setup.exe" 'Whole' $false $dlBusiness '*cloud*'

  # --- allowed and refused places on the made-up computer ---
  $al = "$me\AppData\Local"
  foreach ($ok in "$pc\Autodesk\WI", "$pc\AMD", "$pc\NVIDIA", "$al\foo-updater", "$al\npm-cache", "$al\pip\Cache", "$me\AppData\Roaming\Code\GPUCache", "$al\Temp\old", "$pc\ProgramData\NVIDIA Corporation\NV_Cache") { Test-Guard "allowed [$($ok.Substring($pc.Length))]" $ok 'Whole' $true $fake }
  foreach ($no in $pc, "$pc\Users", "$pc\Users\other", "$pc\Users\other\AppData\Local\App\Cache", "$pc\Users\Public\Downloads\x.exe", $me, "$me\AppData", $al, "$me\AppData\Roaming", "$me\AppData\LocalLow", "$pc\ProgramData", "$pc\Windows", "$pc\Program Files",
                  "$pc\Program Files\App\Cache", "$pc\Windows\System32\x", "$pc\Windows\Fonts", "$pc\Windows\remotion-tmp", "$me\Documents\a", "$me\Herd\site\remotion-tmp", "$me\.ssh\id", "$me\.config\herd", "$me\Photos", "$pc\Photos", "$pc\Games\save", "$pc\Autodesk",
                  "$al\Google\Chrome\User Data", "$al\Google\Chrome\User Data\Default", "$al\Google\Chrome\User Data\Default\File System", "$al\Google\Chrome\User Data\Default\Login Data", "$al\CapCut\User Data", "$al\CapCut\User Data\Projects\p", "$al\Packages", "$al\Packages\Some.App\LocalCache",
                  "$al\Microsoft", "$al\Microsoft\TokenBroker\Cache", "$al\Microsoft\Outlook", "$al\Spotify", "$al\Claude-Data\Cache", "$al\AnthropicClaude", "$al\claude-updater", "$me\AppData\Roaming\Claude\Cache", "$me\.claude", "$al\Temp\claude", "$al\Temp\claude\x", "$al\Temp", "$pc\ProgramData\Package Cache", "$pc\pagefile.sys") {
    Test-Guard "refused [$($no.Substring($pc.Length))]" $no 'Whole' $false $fake
  }
  # A user who is called Claude can still clean, and Claude's folders stay protected.
  $named = $fake.PSObject.Copy()
  $named.UserDir = "$pc\Users\Claude"; $named.Local = "$pc\Users\Claude\AppData\Local"; $named.Roaming = "$pc\Users\Claude\AppData\Roaming"; $named.LocalLow = "$pc\Users\Claude\AppData\LocalLow"
  Test-Guard 'user called Claude: cache'    "$($named.Local)\CrashDumps" 'Contents' $true $named
  Test-Guard 'user called Claude: Claude'   "$($named.Local)\Claude" 'Contents' $false $named 'a Claude folder'

  # --- the real computer: verdicts only, nothing is deleted ---
  $mySid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  $myDir = [Environment]::GetFolderPath('UserProfile')
  $real = Invoke-AsInScript { Get-ProtectionContext $mySid $myDir "$myDir\DiskCleanup" }
  Report-Case 'real: system drive is a fixed drive' ($real.FixedDrives -contains $env:SystemDrive) ($real.FixedDrives -join ',')
  $planFile = Join-Path $PSScriptRoot '..\skills\windows-disk-cleanup\references\plan_example.json'
  $example = Get-Content -LiteralPath $planFile -Raw -Encoding UTF8 | ConvertFrom-Json
  $entryCount = 0
  foreach ($grp in $example.groups) {
    foreach ($e in $grp.entries) {
      $entryCount++
      Test-Guard "real: plan_example [$($e.path)]" (Resolve-PlanPath $e.path) $e.mode $true $real
      Report-Case "plan_example: olderThanDays valid [$($e.path)]" ((Get-MinAgeDays $e.olderThanDays $false) -ge 0) "$($e.olderThanDays)"
    }
  }
  Report-Case 'plan_example has entries' ($entryCount -ge 20) "$entryCount"
  # The safe and trade-off rows of references/catalog.md that are not in the example plan
  foreach ($e in '%ProgramData%\Microsoft\Windows\WER|Contents', '%LOCALAPPDATA%\Microsoft\Windows\WER|Contents', '%LOCALAPPDATA%\Microsoft\Edge\User Data\Default\Cache|Contents', '%LOCALAPPDATA%\Microsoft\Edge\User Data\Profile 1\Code Cache|Contents',
                 '%LOCALAPPDATA%\Microsoft\Edge\User Data\Default\GPUCache|Contents', '%APPDATA%\discord\GPUCache|Contents', '%LOCALAPPDATA%\some-updater|Whole', 'C:\projects\video\remotion-tmp|Whole', '%USERPROFILE%\Downloads\file (1).pdf|Whole',
                 'C:\AMD|Whole', 'C:\NVIDIA|Whole', '%ProgramData%\NVIDIA Corporation\NV_Cache|Contents', '%LOCALAPPDATA%\NVIDIA Corporation\NV_Cache|Contents', '%LOCALAPPDATA%\AMD\DxCache|Contents', '%LOCALAPPDATA%\AMD\DxcCache|Contents', '%LOCALAPPDATA%\AMD\VkCache|Contents') {
    $pair = $e.Split('|')
    Test-Guard "real: catalogue [$($pair[0])]" (Resolve-PlanPath $pair[0]) $pair[1] $true $real
  }
  $realNo = @('C:\', 'C:\Windows', 'C:\Windows\System32', 'C:\Windows\System32\config', 'C:\Windows\SysWOW64', 'C:\Windows\WinSxS', 'C:\Windows\WinSxS\Temp', 'C:\Windows\Installer', 'C:\Windows\Prefetch', 'C:\Program Files', 'C:\Program Files (x86)\Steam\steamapps\common',
              'C:\PROGRA~1', 'C:\PROGRA~1\Common Files', 'C:/Program Files/Common Files', 'C:\PROGRA~9', 'C:\Users', 'C:\Users\Public', 'C:\Users\Default\AppData\Local\Temp', 'C:\Documents and Settings', 'C:\Users\All Users', 'C:\ProgramData', 'C:\ProgramData\Microsoft', 'C:\ProgramData\Package Cache',
              'C:\pagefile.sys', 'C:\hiberfil.sys', 'C:\swapfile.sys', 'C:\System Volume Information', 'C:\$Recycle.Bin', 'C:\Recovery', 'Z:\Cache', $myDir, "$myDir\AppData", "$myDir\Herd", "$myDir\Herd\site", "$myDir\.config\herd", "$myDir\.ssh", "$myDir\.claude", "$myDir\.gitconfig",
              "$myDir\AppData\Local\Application Data", "$myDir\Downloads", "$($real.Local)\Claude", "$($real.Local)\Claude-3p\x", "$($real.Local)\Temp\claude", $real.Local, $real.Roaming, "$($real.Local)\Microsoft\Windows\INetCache")
  foreach ($name in 'MyDocuments','MyPictures','MyVideos','MyMusic','DesktopDirectory') { $where = [Environment]::GetFolderPath($name); if ($where) { $realNo += $where; $realNo += "$where\some file.txt"; $realNo += "$where\remotion-tmp" } }
  $realNo += "$myDir\Saved Games\x"
  foreach ($no in $realNo) { foreach ($mode in 'Whole','Contents') { Test-Guard "real: refused $mode [$no]" $no $mode $false $real } }
  foreach ($no in 'C:\Windows\Temp', 'C:\Windows\LiveKernelReports', $real.TempRoots[0]) { Test-Guard "real: only Contents [$no]" $no 'Whole' $false $real '*mode Contents*' }

  # --- measuring and deleting never enter a link ---
  $victim = "$pc\victim"
  New-TestFile "$victim\keep.txt" 0 5000
  New-TestFile "$victim\sub\keep2.txt" 0 5000
  $tree = "$al\App2\Cache"
  New-TestFile "$tree\one.bin" 0 1000
  New-TestFile "$tree\ro\readonly.bin" 0 1000
  [IO.File]::SetAttributes("$tree\ro\readonly.bin", [IO.FileAttributes]::ReadOnly)
  [IO.File]::SetAttributes("$tree\ro", [IO.FileAttributes]::ReadOnly)
  New-TestJunction "$tree\link" $victim
  New-TestJunction "$tree\deep\deeper\link" $victim
  New-TestJunction "$tree\loop" $tree
  [void][IO.Directory]::CreateDirectory("$pc\gone")
  New-TestJunction "$tree\dangling" "$pc\gone"
  Remove-InTest "$pc\gone"
  [IO.File]::WriteAllText("\\?\$tree\ends with dot.", 'x')
  [void][IO.Directory]::CreateDirectory("\\?\$tree\$('long name ' * 12)end\$('long name ' * 12)end")
  [IO.File]::WriteAllText("\\?\$tree\$('long name ' * 12)end\$('long name ' * 12)end\file.txt", 'x')
  $info = Invoke-AsInScript { Get-TreeInfo $tree }
  Report-Case 'size: links are not followed' ($info.Bytes -eq 2002 -and -not $info.Unreadable) "Bytes=$($info.Bytes) Unreadable=$($info.Unreadable)"
  $v = Invoke-AsInScript { Test-CleanupPath $tree 'Contents' $fake }
  $items = @(Invoke-AsInScript { Get-RemovableItems $v 'Contents' 0 $fake (Get-Date) })
  foreach ($it in $items) { Assert-InTestRoot $it.Path }
  $line = Invoke-AsInScript { Remove-Items $tree $items }
  Report-Case 'delete Contents: folder stays and is empty' ([IO.Directory]::Exists($tree) -and @([IO.Directory]::GetFileSystemEntries($tree)).Count -eq 0) "$([IO.Directory]::GetFileSystemEntries($tree) -join '; ')"
  Report-Case 'delete Contents: log says removed' ($line -like '  removed:*') $line
  Report-Case 'delete Contents: link targets untouched' ([IO.File]::Exists("$victim\keep.txt") -and [IO.File]::Exists("$victim\sub\keep2.txt")) ''

  New-TestJunction "$al\App3\Cache\x\link" $victim
  New-TestFile "$al\App3\Cache\x\f.bin"
  Remove-InTest "$al\App3\Cache"
  Report-Case 'delete Whole: folder gone' (-not (Test-PathExists "$al\App3\Cache") -and [IO.Directory]::Exists("$al\App3")) ''
  Report-Case 'delete Whole: link target untouched' ([IO.File]::Exists("$victim\keep.txt") -and [IO.File]::Exists("$victim\sub\keep2.txt")) ''
  New-TestJunction "$pc\straight" $victim
  Remove-InTest "$pc\straight"
  Report-Case 'delete a junction itself: only the link goes' (-not (Test-PathExists "$pc\straight") -and [IO.File]::Exists("$victim\keep.txt")) ''

  New-TestFile "$al\App4\Cache\free.bin" 0 1000
  New-TestFile "$al\App4\Cache\in\locked.bin" 0 2MB
  $lock = [IO.File]::Open("$al\App4\Cache\in\locked.bin", 'Open', 'Read', 'None')
  try {
    $line = Invoke-AsInScript { Remove-Items 'LABEL' @([pscustomobject]@{ Path = "$al\App4\Cache\free.bin" }, [pscustomobject]@{ Path = "$al\App4\Cache\in" }) }
    Report-Case 'locked file: the rest goes, the log says what is left' (($line -like '*NOT fully removed: LABEL*') -and ($line -match '2 MB in 1 of 2') -and -not (Test-PathExists "$al\App4\Cache\free.bin") -and (Test-PathExists "$al\App4\Cache\in\locked.bin")) $line
  } finally { $lock.Close() }
  Report-Case 'remove a missing path: no error' ((Invoke-AsInScript { Remove-Items 'X' @([pscustomobject]@{ Path = "$pc\nothing" }) }) -like '  removed:*') ''

  # The folder above is swapped for a junction after the list was made.
  New-TestFile "$victim\data\keep3.txt"
  New-TestFile "$al\App5\Cache\data\x.bin"
  $v = Invoke-AsInScript { Test-CleanupPath "$al\App5\Cache" 'Contents' $fake }
  $items = @(Invoke-AsInScript { Get-RemovableItems $v 'Contents' 0 $fake (Get-Date) })
  Remove-InTest "$al\App5\Cache"
  New-TestJunction "$al\App5\Cache" $victim
  $line = Invoke-AsInScript { Remove-Items 'swap' $items }
  Report-Case 'swap: parent became a junction, its target is untouched' (($items.Count -eq 1) -and ($line -like '  REFUSED: swap*') -and [IO.File]::Exists("$victim\data\keep3.txt")) $line
  foreach ($deep in "$al\App5\Cache\data\keep3.txt", "\\?\$al\App5\Cache\data") { Remove-InTest $deep }
  Report-Case 'swap: Remove-SafeTree itself never works below a junction' ([IO.File]::Exists("$victim\data\keep3.txt")) ''
  Remove-InTest "$al\App5\Cache"
  $line = Invoke-AsInScript { Remove-Items 'swap' $items }
  Report-Case 'swap: parent gone, not logged as removed' ($line -like '  REFUSED: swap*') $line

  # --- Temp: only old items, never claude or the script folder ---
  $temp = "$al\Temp"
  New-TestFile "$temp\old.txt" 5
  New-TestFile "$temp\new.txt" 0
  New-TestFile "$temp\yesterday.txt" 1
  New-TestFile "$temp\old dir\a\old.txt" 9
  New-TestFile "$temp\mixed dir\a\old.txt" 9
  New-TestFile "$temp\mixed dir\b\c\new.txt" 0
  New-TestFile "$temp\unpacked today\old date.txt" 9
  [IO.File]::SetCreationTime("$temp\unpacked today\old date.txt", (Get-Date))
  New-TestFile "$temp\moved today\old date.txt" 9
  [IO.Directory]::SetCreationTime("$temp\moved today", (Get-Date))
  New-TestFile "$temp\new folder inside\old date.txt" 9
  [void][IO.Directory]::CreateDirectory("$temp\new folder inside\sub")
  New-TestFile "$temp\holds claude\claude\old.txt" 9
  New-TestFile "$temp\holds keys\.ssh\old.txt" 9
  New-TestFile "$temp\claude\old.txt" 9
  New-TestFile "$temp\claude-1234\old.txt" 9
  New-TestFile "$temp\repo\.git\old.txt" 9
  New-TestFile "$temp\tool\run\cleanup.ps1" 9
  [void][IO.Directory]::CreateDirectory("$temp\new empty dir")
  New-TestJunction "$temp\new link" $victim
  $inTemp = $fake.PSObject.Copy(); $inTemp.ScriptDir = "$temp\tool\run"
  $v = Invoke-AsInScript { Test-CleanupPath $temp 'Contents' $inTemp }
  Report-Case 'temp: folder accepted as Temp' ($v.Ok -and $v.IsTemp) $v.Reason
  $got = @(Invoke-AsInScript { Get-RemovableItems $v 'Contents' (Get-MinAgeDays $null $v.IsTemp) $inTemp (Get-Date) } | ForEach-Object { Split-Path $_.Path -Leaf } | Sort-Object)
  Report-Case 'temp: only items older than 2 days, by the newest file or folder' (($got -join '|') -eq 'old dir|old.txt') ($got -join '|')
  $got = @(Invoke-AsInScript { Get-RemovableItems $v 'Contents' 7 $inTemp (Get-Date) } | ForEach-Object { Split-Path $_.Path -Leaf })
  Report-Case 'temp: olderThanDays 7' (($got -join '|') -eq 'old dir') ($got -join '|')
  $v = Invoke-AsInScript { Test-CleanupPath "$temp\new.txt" 'Whole' $fake }
  Report-Case 'temp: a new item named directly is kept too' ($v.Ok -and $v.IsTemp -and @(Invoke-AsInScript { Get-RemovableItems $v 'Whole' (Get-MinAgeDays 0 $v.IsTemp) $fake (Get-Date) }).Count -eq 0) $v.Reason
  Report-Case 'age: Temp minimum is 2' ((Get-MinAgeDays $null $true) -eq 2 -and (Get-MinAgeDays 0 $true) -eq 2 -and (Get-MinAgeDays 1 $true) -eq 2 -and (Get-MinAgeDays 30 $true) -eq 30) ''
  Report-Case 'age: elsewhere as given' ((Get-MinAgeDays $null $false) -eq 0 -and (Get-MinAgeDays 5 $false) -eq 5) ''
  foreach ($badAge in -1, 'abc', '', 1.5, '2 days', @(1, 2), 1234567, $true, "$([char]0x0665)$([char]0x0660)") { Report-Case "age: invalid [$($badAge -replace '[^\x20-\x7E]', '?')]" ((Get-MinAgeDays $badAge $true) -eq -1) "$(Get-MinAgeDays $badAge $true)" }
  foreach ($bits in 0x1000, 0x40000, 0x400000, 0x80000, 0x100000, 0x400020) { Report-Case ('cloud attribute 0x{0:X}' -f $bits) (Test-CloudAttributes ([Enum]::ToObject([IO.FileAttributes], $bits))) '' }
  foreach ($bits in 0x20, 0x10, 0x400, 0x3, 0x80) { Report-Case ('not a cloud attribute 0x{0:X}' -f $bits) (-not (Test-CloudAttributes $bits)) '' }

  # --- questions ---
  foreach ($yes in 'y', 'Y', 'yes', 'YES', 't', 'T', 'tak', ' y ') { Report-Case "answer yes [$yes]" (Test-Yes $yes) '' }
  foreach ($no in '', ' ', $null, 'n', 'no', 'nie', 'yep', 'yy', 'tomorrow', 'ty', 'not yes', 'y n', '1', 'ok', 'true', $true) { Report-Case "answer no [$no]" (-not (Test-Yes $no)) '' }
  $script:answer = ''
  function Read-Host { [CmdletBinding()] param([string]$Prompt) if ($script:answer -is [scriptblock]) { & $script:answer } else { $script:answer } }
  $script:answer = 'y';                        Report-Case 'Ask: y' ((Invoke-AsInScript { Ask 'q' }) -eq $true) ''
  $script:answer = '';                         Report-Case 'Ask: empty Enter is no' ((Invoke-AsInScript { Ask 'q' }) -eq $false) ''
  $script:answer = { throw 'no console' };     Report-Case 'Ask: an error is no' ((Invoke-AsInScript { Ask 'q' }) -eq $false) ''
  $script:answer = { Write-Error 'broken' };   Report-Case 'Ask: a soft error is no' ((Invoke-AsInScript { Ask 'q' }) -eq $false) ''

  # --- a whole group, with the question answered by the test ---
  $script:logged = @()
  function Write-Log([string]$msg) { $script:logged += $msg }
  function New-Plan($entries) { return ([pscustomobject]@{ title = 'G'; entries = @($entries) } | ConvertTo-Json -Depth 5 | ConvertFrom-Json) }
  function Reset-Group { $script:logged = @(); New-TestFile "$al\G1\Cache\a.bin"; New-TestFile "$al\G2\Cache\b.bin" }
  $plan3 = New-Plan @(@{ path = "$al\G1\Cache"; mode = 'Contents' }, @{ path = "$me\Documents"; mode = 'Contents' }, @{ path = "$al\G2\Cache" }, @{ path = "$al\G2\Cache"; mode = 'Contents'; olderThanDays = 'x' })
  Reset-Group
  $script:answer = ''
  Invoke-AsInScript { Invoke-Group $plan3 $fake } 6>$null
  Report-Case 'group: no answer, nothing deleted' ([IO.File]::Exists("$al\G1\Cache\a.bin") -and (@($script:logged) -contains 'SKIPPED: G')) ($script:logged -join ' / ')
  Reset-Group
  $script:answer = 'y'
  Invoke-AsInScript { Invoke-Group $plan3 $fake } 6>$null
  Report-Case 'group: yes deletes only the accepted entry' (-not [IO.File]::Exists("$al\G1\Cache\a.bin") -and [IO.File]::Exists("$me\Documents\important.txt") -and [IO.File]::Exists("$al\G2\Cache\b.bin")) ($script:logged -join ' / ')
  Report-Case 'group: refused entries are logged' (@($script:logged | Where-Object { $_ -like '*REFUSED*' }).Count -eq 3) ($script:logged -join ' / ')
  Reset-Group
  $script:answer = { Remove-InTest "$al\G1\Cache"; New-TestJunction "$al\G1\Cache" "$me\Documents"; 'y' }
  Invoke-AsInScript { Invoke-Group $plan3 $fake } 6>$null
  Report-Case 'group: folder swapped for a junction during the question' ([IO.File]::Exists("$me\Documents\important.txt") -and @($script:logged | Where-Object { $_ -like '*REFUSED*junction*' }).Count -eq 1) ($script:logged -join ' / ')
  Remove-InTest "$al\G1\Cache"
  Reset-Group
  $script:answer = { New-TestFile "$al\G1\Cache\came later.bin"; 'y' }
  Invoke-AsInScript { Invoke-Group $plan3 $fake } 6>$null
  Report-Case 'group: an item that was not on the list stays' ([IO.File]::Exists("$al\G1\Cache\came later.bin") -and -not [IO.File]::Exists("$al\G1\Cache\a.bin")) ($script:logged -join ' / ')

  # --- names from the plan: only text, because $true is equal to every name ---
  foreach ($json in 'true', '[true]', '1', '[0]', 'null', '[null]', '""', '[" "]', '{"a":"b"}', '[["chrome"]]') {
    $script:logged = @()
    $value = ('{"closeApps":' + $json + '}' | ConvertFrom-Json).closeApps
    $got = @(Invoke-AsInScript { Get-PlanNames 'closeApps' $value })
    Report-Case "plan names: refused $json" (($got.Count -eq 0) -and ("$($script:logged)" -like '*REFUSED: closeApps*')) "got $($got.Count)"
  }
  $value = ('{"closeApps":["chrome",true,"steam"]}' | ConvertFrom-Json).closeApps
  Report-Case 'plan names: the real names stay' ((@(Invoke-AsInScript { Get-PlanNames 'closeApps' $value }) -join '|') -eq 'chrome|steam') ''
  Report-Case 'plan names: a single name' ((@(Invoke-AsInScript { Get-PlanNames 'closeApps' 'chrome' }) -join '|') -eq 'chrome') ''

  # --- Store apps: both commands are replaced here, nothing is uninstalled ---
  $two = @([pscustomobject]@{ Name = 'Test.App'; PackageFullName = 'Test.App_1' }, [pscustomobject]@{ Name = 'Test.App'; PackageFullName = 'Test.App_2' })
  function Test-StoreApp([scriptblock]$remove) {
    $script:installed = $two
    function Get-AppxPackage { [CmdletBinding()] param($Name) $script:installed }
    function Remove-AppxPackage { [CmdletBinding()] param($Package) & $remove $Package }
    if ((Get-Command Remove-AppxPackage).CommandType -ne 'Function') { throw 'TEST STOPPED: the real Remove-AppxPackage would run' }
    Invoke-AsInScript { foreach ($pkg in $two) { Uninstall-StoreApp $pkg } }
  }
  $got = @(Test-StoreApp { param($package) $script:installed = @($script:installed | Where-Object { $_.PackageFullName -ne $package }) })
  Report-Case 'store app: two packages with one name, both uninstalled' (($got -join '|') -eq 'Uninstalled: Test.App|Uninstalled: Test.App') ($got -join '|')
  $got = @(Test-StoreApp { })
  Report-Case 'store app: still listed is FAILED' (@($got | Where-Object { $_ -like 'FAILED uninstall: Test.App*still lists*' }).Count -eq 2) ($got -join '|')
  $got = @(Test-StoreApp { Write-Error 'no access' -ErrorAction Stop })
  Report-Case 'store app: an error is FAILED' (@($got | Where-Object { $_ -like 'FAILED uninstall: Test.App*no access*' }).Count -eq 2) ($got -join '|')

  # --- duplicates in Downloads ---
  $dup = "$pc\dup"
  [void][IO.Directory]::CreateDirectory($dup)
  foreach ($pair in 'a.pdf|same', 'a (1).pdf|same', 'a (1) (1).pdf|same', 'b.pdf|one1', 'b (1).pdf|two2', 'c (1).pdf|alone', 'd [x].txt|br', 'd [x] (2).txt|br', 'e.txt|in use', 'e (1).txt|in use', 'f(1).txt|same', 'g.txt|cloud', 'g (1).txt|cloud') {
    Assert-InTestRoot $dup
    [IO.File]::WriteAllText("$dup\$($pair.Split('|')[0])", $pair.Split('|')[1])
  }
  [IO.File]::SetAttributes("$dup\g.txt", [IO.FileAttributes]::Offline)
  $lock = [IO.File]::Open("$dup\e.txt", 'Open', 'Read', 'None')
  try { $got = @(Invoke-AsInScript { Get-DuplicateDownloads $dup } | ForEach-Object { $_.Name }) } finally { $lock.Close() }
  Report-Case 'duplicates: only identical copies, originals never' ((($got | Sort-Object) -join '|') -eq 'a (1) (1).pdf|a (1).pdf|d [x] (2).txt') ($got -join '|')
  Report-Case 'duplicates: a copy of a copy goes first' ([array]::IndexOf($got, 'a (1) (1).pdf') -lt [array]::IndexOf($got, 'a (1).pdf')) ($got -join '|')
  Report-Case 'duplicates: missing folder gives nothing' (@(Invoke-AsInScript { Get-DuplicateDownloads "$pc\none" } | Where-Object { $_ }).Count -eq 0) ''
  # The whole step, with the question answered by the test.
  function Write-Pair([string]$folder, [string]$name) {
    Assert-InTestRoot $folder
    [void][IO.Directory]::CreateDirectory($folder)
    foreach ($leaf in "$name.pdf", "$name (1).pdf") { [IO.File]::WriteAllText("$folder\$leaf", 'same') }
  }
  function Get-CopiesLeft([string]$folder) { return (@([IO.Directory]::GetFiles($folder, '* (1).pdf') | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object) -join '|') }
  $dupCtx = $fake.PSObject.Copy(); $dupCtx.Downloads = @("$me\Dup")
  foreach ($name in 'k', 'm', 'n', '50%') { Write-Pair "$me\Dup" $name }
  $script:logged = @()
  $script:answer = ''
  Invoke-AsInScript { Invoke-Dedupe $dupCtx } 6>$null
  Report-Case 'dedupe: no answer, nothing deleted' (((Get-CopiesLeft "$me\Dup").Split('|').Count -eq 4) -and (@($script:logged) -contains 'SKIPPED: duplicates in Downloads')) ($script:logged -join ' / ')
  Report-Case 'dedupe: a copy the guard refuses is not on the list' (@($script:logged | Where-Object { $_ -like '*REFUSED*50% (1).pdf*' }).Count -eq 1) ($script:logged -join ' / ')
  $script:answer = { [IO.File]::WriteAllText("$me\Dup\m (1).pdf", 'mine'); [IO.File]::WriteAllText("$me\Dup\n.pdf", 'mine'); 'y' }
  Invoke-AsInScript { Invoke-Dedupe $dupCtx } 6>$null
  Report-Case 'dedupe: a pair changed during the question stays' ((Get-CopiesLeft "$me\Dup") -eq '50% (1).pdf|m (1).pdf|n (1).pdf') (Get-CopiesLeft "$me\Dup")
  Report-Case 'dedupe: originals stay' (@('k', 'm', 'n', '50%' | Where-Object { -not [IO.File]::Exists("$me\Dup\$_.pdf") }).Count -eq 0) ''
  Write-Pair "$me\Dup" 'k'
  $script:answer = { Remove-InTest "$me\Dup"; Write-Pair "$pc\other" 'k'; New-TestJunction "$me\Dup" "$pc\other"; 'y' }
  Invoke-AsInScript { Invoke-Dedupe $dupCtx } 6>$null
  Report-Case 'dedupe: Downloads swapped for a junction during the question' ((Get-CopiesLeft "$pc\other") -eq 'k (1).pdf') ($script:logged -join ' / ')
  $script:answer = 'y'
  $dupCtx.Downloads = @("$me\OneDrive\Downloads")
  Write-Pair "$me\OneDrive\Downloads" 'k'
  $script:logged = @()
  Invoke-AsInScript { Invoke-Dedupe $dupCtx } 6>$null
  Report-Case 'dedupe: Downloads in OneDrive is refused' (((Get-CopiesLeft "$me\OneDrive\Downloads") -eq 'k (1).pdf') -and ("$($script:logged)" -like '*REFUSED*OneDrive*')) ($script:logged -join ' / ')

  # --- session and user checks ---
  $exe = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
  Report-Case 'session: normal window' ((Get-NonInteractiveReason @($exe, '-NoProfile', '-File', 'C:\non\cleanup.ps1') $false $true) -eq '') ''
  foreach ($flag in '-NonInteractive', '-noninteractive', '-NonI', '/noni', '--NonInteractive', "$([char]0x2013)NonInteractive") { Report-Case "session: refused with [$($flag -replace '[^\x20-\x7E]', '?')]" ((Get-NonInteractiveReason @($exe, $flag) $false $true) -ne '') '' }
  Report-Case 'session: redirected input' ((Get-NonInteractiveReason @($exe) $true $true) -ne '') ''
  Report-Case 'session: no desktop' ((Get-NonInteractiveReason @($exe) $false $false) -ne '') ''
  $alice = [pscustomobject]@{ Sid = 'S-1-5-21-1-1-1-1001' }
  $bob = [pscustomobject]@{ Sid = 'S-1-5-21-1-1-1-1002' }
  Report-Case 'user: same person' ((Get-DesktopUserProblem $alice.Sid @($alice)) -eq '') ''
  Report-Case 'user: another administrator' ((Get-DesktopUserProblem $bob.Sid @($alice)) -like '*different account*') ''
  Report-Case 'user: two desktops, one is not mine' ((Get-DesktopUserProblem $alice.Sid @($alice, $bob)) -ne '') ''
  Report-Case 'user: no explorer' ((Get-DesktopUserProblem $alice.Sid @()) -ne '') ''
  Report-Case 'user: owner unknown' ((Get-DesktopUserProblem $alice.Sid @([pscustomobject]@{ Sid = '' })) -ne '') ''
  Report-Case 'user: own SID unknown' ((Get-DesktopUserProblem '' @($alice)) -ne '') ''
  Report-Case 'stop: all is well' ((Get-StopReason @($exe) $false $true $true $alice.Sid 'PC\Alice' @($alice)) -ceq '') ''
  Report-Case 'stop: cannot ask' ((Get-StopReason @($exe, '-NonInteractive') $false $true $true $alice.Sid 'PC\Alice' @($alice)) -like '*-NonInteractive*') ''
  Report-Case 'stop: redirected input' ((Get-StopReason @($exe) $true $true $true $alice.Sid 'PC\Alice' @($alice)) -like '*redirected*') ''
  Report-Case 'stop: no administrator rights' ((Get-StopReason @($exe) $false $true $false $alice.Sid 'PC\Alice' @($alice)) -like '*Run as administrator*') ''
  Report-Case 'stop: another account' ((Get-StopReason @($exe) $false $true $true $bob.Sid 'PC\Bob' @($alice)) -like '*runs as PC\Bob*') ''

  # --- system steps ---
  Report-Case 'exit code: 0' ((Get-ExitMessage 'X' 0) -eq 'X finished') ''
  Report-Case 'exit code: 3010' ((Get-ExitMessage 'X' 3010) -like 'X finished (a restart*') ''
  Report-Case 'exit code: error' ((Get-ExitMessage 'X' 5) -like 'FAILED: X*5') ''
  Report-Case 'exit code: none' ((Get-ExitMessage 'X' $null) -like 'FAILED: X*') ''
  foreach ($off in 'DownloadsFolder', 'Recycle Bin', 'Temporary Files', 'Previous Installations', 'Old ChkDsk Files', 'Anything new') { Report-Case "cleanmgr: never [$off]" ((Get-CleanmgrFlag $off) -eq 0) '' }
  Report-Case 'cleanmgr: Update Cleanup on' ((Get-CleanmgrFlag 'Update Cleanup') -eq 2) ''

  # --- how cleanup.ps1 is built ---
  $source = [IO.File]::ReadAllText((Resolve-Path $target).Path)
  $commands = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
  Report-Case 'source: no Remove-Item or its aliases' (@($commands | Where-Object { 'Remove-Item','ri','rm','rmdir','rd','del','erase' -contains $_.GetCommandName() }).Count -eq 0) ''
  # Keys pressed too early are dropped right before every question, and Ask is the only place that asks.
  $askText = @($funcs | Where-Object { $_.Name -eq 'Ask' })[0].Extent.Text
  Report-Case 'source: Ask drops early keys right before Read-Host' ($askText -match '(?m)^\s*try \{ \$Host\.UI\.RawUI\.FlushInputBuffer\(\) \} catch \{ \}\r?\n\s*try \{ \$answer = Read-Host ') $askText
  Report-Case 'source: Read-Host only in Ask' (@($commands | Where-Object { $_.GetCommandName() -eq 'Read-Host' }).Count -eq 1) ''
  $closeAsk = @($commands | Where-Object { $_.GetCommandName() -eq 'Ask' -and $_.Extent.Text -match 'Close them' })
  Report-Case 'source: closing apps warns about unsaved work' (($closeAsk.Count -eq 1) -and ($closeAsk[0].Extent.Text -match 'by force.*Unsaved work')) ''
  $deletes = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and "$($n.Member)" -eq 'Delete' }, $true))
  $home1 = @($deletes | ForEach-Object { $up = $_.Parent; while ($up -and $up -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $up = $up.Parent }; "$($up.Name)" } | Sort-Object -Unique)
  Report-Case 'source: only Remove-SafeTree deletes' (($home1 -join ',') -eq 'Remove-SafeTree') ($home1 -join ',')
  $mainCalls = @($commands | Where-Object { $up = $_.Parent; while ($up -and $up -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $up = $up.Parent }; -not $up })
  $at = { param($name) @($mainCalls | Where-Object { $_.GetCommandName() -eq $name } | ForEach-Object { $_.Extent.StartOffset } | Sort-Object)[0] }
  # Everything that stops the script must really end it, before the first log line, process or file.
  $firstAct = @('Write-Log', 'Stop-Process', 'Invoke-Group', 'Invoke-Dedupe', 'Start-Process' | ForEach-Object { & $at $_ } | Sort-Object)[0]
  $stops = @($ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.IfStatementAst] -and $_.Extent.StartOffset -lt $firstAct -and $_.Extent.Text -match 'Write-Host' })
  $noExit = @($stops | Where-Object { @($_.Clauses[0].Item2.Statements)[-1] -isnot [System.Management.Automation.Language.ExitStatementAst] })
  Report-Case 'source: every stop before the start ends the script' ($noExit.Count -eq 0) (($noExit | ForEach-Object { $_.Clauses[0].Item1.Extent.Text }) -join '; ')
  $conditions = @($stops | ForEach-Object { $_.Clauses[0].Item1.Extent.Text })
  Report-Case 'source: the stops are there' (($conditions -join ' ; ') -ceq '$stopWhy ; -not (Test-Path -LiteralPath $PlanPath) ; -not $plan ; -not $guard') ($conditions -join ' ; ')
  $stopCall = @($mainCalls | Where-Object { $_.GetCommandName() -eq 'Get-StopReason' })
  $given = @($stopCall[0].CommandElements | Select-Object -Skip 1 | ForEach-Object { $_.Extent.Text }) -join ' '
  Report-Case 'source: the stop check gets the real session' (($stopCall.Count -eq 1) -and ($given -ceq '([Environment]::GetCommandLineArgs()) ([Console]::IsInputRedirected) ([Environment]::UserInteractive) $adminOk $mySid $identity.Name @(Get-DesktopUsers)')) $given
  Report-Case 'source: adminOk is the real check' ($source -match '(?m)^\$adminOk = \(\[Security\.Principal\.WindowsPrincipal\]\$identity\)\.IsInRole\(\[Security\.Principal\.WindowsBuiltInRole\]::Administrator\)\r?$') ''
  # Names from the plan are used only through Get-PlanNames.
  $loose = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.MemberExpressionAst] -and $n.Extent.Text -match '^\$plan\.(closeApps|uninstall\w+)$' }, $true) | Where-Object {
    $up = $_.Parent
    -not (($up -is [System.Management.Automation.Language.CommandAst] -and $up.GetCommandName() -eq 'Get-PlanNames') -or ($up.Parent.Parent -is [System.Management.Automation.Language.IfStatementAst])) })
  Report-Case 'source: plan names only through Get-PlanNames' ($loose.Count -eq 0) (($loose | ForEach-Object { $_.Parent.Extent.Text }) -join '; ')
  Report-Case 'source: ASCII only' ($source -notmatch '[^\x00-\x7F]') ''
  $scanFile = (Resolve-Path (Join-Path $PSScriptRoot '..\skills\windows-disk-cleanup\scripts\scan.ps1')).Path
  $scanSource = [IO.File]::ReadAllText($scanFile)
  $sharedText = { param($text) [regex]::Match($text, '(?s)# BEGIN shared.*?# END shared').Value }
  Report-Case 'source: shared functions are the same in both scripts' ((& $sharedText $source).Length -gt 500 -and (& $sharedText $source) -ceq (& $sharedText $scanSource)) ''

  # --- scan.ps1: only its C# helper is loaded; the script is not run ---
  $scanErrors = $null
  $scanAst = [System.Management.Automation.Language.Parser]::ParseFile($scanFile, [ref]$tokens, [ref]$scanErrors)
  Report-Case 'scan.ps1 parses with 0 errors' (@($scanErrors).Count -eq 0) (@($scanErrors) -join '; ')
  $helper = @($scanAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst] }, $true) | Where-Object { $_.Value -like '*class DiskScan*' })
  Add-Type -TypeDefinition $helper[0].Value
  $scanDir = "$pc\scan"
  New-TestFile "$scanDir\a.bin" 0 1000
  New-TestFile "$scanDir\sub\b.bin" 0 1000
  New-TestFile "$scanDir\online.bin" 0 7000
  [IO.File]::SetAttributes("$scanDir\online.bin", [IO.FileAttributes]::Offline)
  New-TestJunction "$scanDir\link" $victim
  Report-Case 'scan: no links, no online-only files' ([DiskScan]::Measure($scanDir) -eq 2000) "$([DiskScan]::Measure($scanDir))"
  Report-Case 'scan: a link measures 0' ([DiskScan]::Measure("$scanDir\link") -eq 0 -and [DiskScan]::IsLink("$scanDir\link") -and -not [DiskScan]::IsLink($scanDir)) ''

  foreach ($bits in 0x1000, 0x40000, 0x400000) { Report-Case ('scan: online only 0x{0:X}' -f $bits) ([DiskScan]::IsOnlineOnly([Enum]::ToObject([IO.FileAttributes], $bits))) '' }
  foreach ($bits in 0x20, 0x400, 0x10) { Report-Case ('scan: not online only 0x{0:X}' -f $bits) (-not [DiskScan]::IsOnlineOnly([Enum]::ToObject([IO.FileAttributes], $bits))) '' }

  # --- known folders from a made-up registry (Get-Item and Get-ChildItem are replaced) ---
  function New-FakeKey($values) {
    $key = [pscustomobject]@{ Values = $values }
    $key | Add-Member ScriptMethod GetValueNames { @($this.Values.Keys) }
    $key | Add-Member ScriptMethod GetValue { param($name) $this.Values[$name] }
    $key | Add-Member ScriptMethod OpenSubKey { param($name) $this.Values[$name] }
    return $key
  }
  $sidX = 'S-1-5-21-9-9-9-1001'
  function Get-FakeKnown($values) {
    Invoke-AsInScript {
      function Get-Item { [CmdletBinding()] param($LiteralPath) if ($LiteralPath -like "*HKEY_USERS\$sidX\*\User Shell Folders") { New-FakeKey $values } }
      Get-KnownFolders $sidX 'C:\Users\Ann'
    }
  }
  $main = '{374DE290-123F-4565-9164-39C4925E467B}'
  $local = '{7D83EE9B-2244-4E70-B1F5-5393042AF1E4}'
  $kf = Get-FakeKnown ([ordered]@{ 'Personal' = 'D:\Docs\'; $main = '%USERPROFILE%\OneDrive\Pobrane'; 'My Pictures' = '%userprofile%\Pics'; 'Local AppData' = '%USERPROFILE%\AppData\Local' })
  Report-Case 'registry: moved folders are protected' (($kf.Protected -contains 'D:\Docs') -and ($kf.Protected -contains 'C:\Users\Ann\Pics') -and ($kf.Protected -contains 'C:\Users\Ann\Documents') -and -not ($kf.Protected -contains 'C:\Users\Ann\AppData\Local')) ($kf.Protected -join '; ')
  Report-Case 'registry: moved Downloads comes first' (($kf.Downloads -join '|') -eq 'C:\Users\Ann\OneDrive\Pobrane|C:\Users\Ann\Downloads') ($kf.Downloads -join '|')
  foreach ($order in @($main, $local), @($local, $main)) {
    $values = [ordered]@{}
    foreach ($id in $order) { $values[$id] = $(if ($id -eq $main) { 'D:\Moved' } else { 'E:\LocalDl' }) }
    $kf = Get-FakeKnown $values
    Report-Case "registry: LocalDownloads is Downloads, not a personal folder [$($order[0].Substring(1, 4)) first]" (($kf.Downloads[0] -eq 'D:\Moved') -and ($kf.Downloads -contains 'E:\LocalDl') -and -not (@($kf.Protected) -match 'Moved|LocalDl')) "$($kf.Downloads -join '|') / $($kf.Protected -join '|')"
  }
  $roots = @(Invoke-AsInScript {
    function Get-ChildItem { [CmdletBinding()] param($LiteralPath)
      if ($LiteralPath -like "*HKEY_USERS\$sidX\*OneDrive\Accounts") { New-FakeKey @{ UserFolder = 'D:\OneDrive - Firm' } }
      if ($LiteralPath -like '*SyncRootManager') { New-FakeKey @{ UserSyncRoots = (New-FakeKey @{ 'S-1' = 'E:\Cloudy\' }) }; New-FakeKey @{} } }
    Get-SyncRoots $sidX })
  Report-Case 'registry: synchronised folders are found' (($roots -contains 'D:\OneDrive - Firm') -and ($roots -contains 'E:\Cloudy')) ($roots -join '|')
  $built = Invoke-AsInScript {
    function Get-KnownFolders { [pscustomobject]@{ Protected = @('D:\Docs'); Downloads = @('D:\Moved') } }
    function Get-SyncRoots { 'E:\Cloudy' }
    Get-ProtectionContext $mySid $myDir "$myDir\DiskCleanup" }
  Report-Case 'registry: the guard uses them' (($built.Trees -contains 'D:\Docs') -and ($built.Trees -contains 'E:\Cloudy') -and ($built.Downloads -contains 'D:\Moved')) ($built.Trees -join '|')

  # --- real known folders and summary.ps1 ---
  $kf = Invoke-AsInScript { Get-KnownFolders $mySid $myDir }
  Report-Case 'known folders: documents and a Downloads path' (($kf.Protected -contains [Environment]::GetFolderPath('MyDocuments')) -and $kf.Downloads.Count -ge 1 -and @($kf.Protected | Where-Object { $_ -match '%' }).Count -eq 0) ($kf.Protected -join '; ')
  $report = [ordered]@{
    system = @{ os = 'Windows 11'; userProfile = 'C:\Users\Bob' }; drives = @(@{ drive = 'C:'; freeGB = 5 })
    users = @{ scanRunBy = 'PC\Admin'; sameUser = $false; desktopUsers = @(@{ name = 'PC\Bob'; profile = 'C:\Users\Bob' }) }; folders = @{ downloads = 'C:\D'; downloadsSynced = $true }
    dirs = @(@{ p = 'C:\Users'; mb = 9000 }, @{ p = 'C:\Users\Bob\Videos'; mb = 400 }, @{ p = 'C:\Users\Alice\Music'; mb = 800 })
    downloads = @(@{ name = 'setup.exe'; dir = $false; mb = 2048; modified = '2026-01-01'; online = $false }, @{ name = 'old.zip'; dir = $false; mb = 10; modified = '2026-01-01'; online = $true })
    steamGames = @(@{ name = $null; gb = 2; lastPlayed = 'never/unknown' }, @{ name = 'Second game'; gb = 1; lastPlayed = '2026-01-01' })
    apps = @(@{ name = 'App after Steam'; mb = 1 })
  }
  $reportFile = "$tmpRoot\report.json"
  $report | ConvertTo-Json -Depth 6 -Compress | Out-File -FilePath $reportFile -Encoding UTF8
  $summaryFile = Join-Path $PSScriptRoot '..\skills\windows-disk-cleanup\scripts\summary.ps1'
  $text = (& powershell -NoProfile -ExecutionPolicy Bypass -File $summaryFile $reportFile) -join "`n"
  Report-Case 'summary.ps1: exit code 0' ($LASTEXITCODE -eq 0) "$LASTEXITCODE"
  foreach ($part in '## C:\Users\Bob', '400 MB  Videos', '9000 MB  C:\Users', 'ran as PC\Admin', 'synchronised with a cloud', 'setup.exe', 'old.zip', 'items: 2, online only: 1', '## Steam games', 'Second game', 'App after Steam') { Report-Case "summary.ps1: shows [$part]" ($text.Contains($part)) '' }
  Report-Case 'summary.ps1: not another user' (-not $text.Contains('Alice')) ''
}
finally {
  Assert-InTestRoot $tmpRoot
  Remove-SafeTree $tmpRoot
}
Report-Case 'temp folder cleaned up' (-not (Test-Path -LiteralPath $tmpRoot)) $tmpRoot

Write-Host ''
if ($failures -gt 0) { Write-Host "$failures test(s) FAILED" -ForegroundColor Red; exit 1 }
Write-Host 'All tests passed' -ForegroundColor Green
exit 0
