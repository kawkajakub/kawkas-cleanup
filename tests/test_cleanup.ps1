# Tests for the pure helper functions in cleanup.ps1 (no admin, no Pester).
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_cleanup.ps1
# The script itself is never run or dot-sourced: only its top-level functions are loaded.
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
foreach ($need in 'Resolve-UninstallCommand','Test-TrustedExeLocation','Get-RestorePruneDecision') {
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
  Report-Case 'location: empty untrusted'        (-not (Test-TrustedExeLocation '')) ''

  # --- restore-point decision ---
  $desc = 'After disk cleanup (Claude)'
  $idA = '{AAAAAAAA-0000-0000-0000-000000000001}'
  $idB = '{BBBBBBBB-0000-0000-0000-000000000002}'
  $idH = '{CCCCCCCC-0000-0000-0000-000000000003}'
  $idN = '{DDDDDDDD-0000-0000-0000-000000000004}'
  $before = @(
    [pscustomobject]@{ ID = $idA; ClientAccessible = $true },
    [pscustomobject]@{ ID = $idB; ClientAccessible = $true },
    [pscustomobject]@{ ID = $idH; ClientAccessible = $false })
  $newShadow = [pscustomobject]@{ ID = $idN; ClientAccessible = $true }
  $oldPoint = [pscustomobject]@{ SequenceNumber = 10; Description = 'Windows Update' }
  $newPoint = [pscustomobject]@{ SequenceNumber = 11; Description = $desc }
  $otherNewPoint = [pscustomobject]@{ SequenceNumber = 11; Description = 'Something else' }

  $d = Get-RestorePruneDecision $before 10 @($oldPoint, $newPoint) (@($before) + $newShadow) $desc
  $ids = @($d.DeleteIds) | Sort-Object
  Report-Case 'restore: new point + new shadow -> old accessible IDs only' ($d.Ok -and ($ids.Count -eq 2) -and ($ids -contains $idA) -and ($ids -contains $idB) -and -not ($ids -contains $idN) -and -not ($ids -contains $idH)) "Ok=$($d.Ok) ids=$($ids -join ',')"

  $d = Get-RestorePruneDecision $before 10 @($oldPoint) (@($before) + $newShadow) $desc
  Report-Case 'restore: new shadow, no new point -> empty' ((-not $d.Ok) -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok) reason=$($d.Reason)"

  $d = Get-RestorePruneDecision $before 10 @($oldPoint) @($before) $desc
  Report-Case 'restore: no new point, no new shadow -> empty' ((-not $d.Ok) -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok)"

  $d = Get-RestorePruneDecision $before 10 @($oldPoint, $newPoint) @($before) $desc
  Report-Case 'restore: new point, no new shadow -> empty' ((-not $d.Ok) -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok)"

  $d = Get-RestorePruneDecision $before 10 @($oldPoint, $otherNewPoint) (@($before) + $newShadow) $desc
  Report-Case 'restore: new point with other description -> empty' ((-not $d.Ok) -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok)"

  $d = Get-RestorePruneDecision @() 0 @($newPoint) @($newShadow) $desc
  Report-Case 'restore: nothing before -> nothing to delete' ($d.Ok -and (@($d.DeleteIds).Count -eq 0)) "Ok=$($d.Ok)"
}
finally {
  Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
}
Report-Case 'temp folder cleaned up' (-not (Test-Path -LiteralPath $tmpRoot)) $tmpRoot

Write-Host ''
if ($failures -gt 0) { Write-Host "$failures test(s) FAILED" -ForegroundColor Red; exit 1 }
Write-Host 'All tests passed' -ForegroundColor Green
exit 0
