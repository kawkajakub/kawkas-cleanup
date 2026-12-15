---
name: windows-disk-cleanup
description: Safely clean up and speed up a Windows 10/11 PC - read-only disk scan, analysis, a plan built from the user's answers, cleanup with consent at every step, and verification. Use when the user asks to clean their computer, free disk space, remove unneeded files, or make Windows faster (e.g. "wyczyść komputer", "zwolnij miejsce na dysku").
---

# Windows disk cleanup

A procedure proven in practice: **scan (read only) → analysis → questions → plan → cleanup with consent → verification**. Never delete anything without showing the list and getting the user's yes. Deletion in the scripts is permanent (it bypasses the Recycle Bin). Talk to the user in their language.

**Who runs what.** Claude may run `scan.ps1`, `analyze.py` and `summary.ps1` (they only read). **`cleanup.ps1` is always run by the user**, in their own PowerShell window opened as administrator. Claude never runs it, not even with an empty plan or to test it, and never deletes plan items with its own commands.

Files of this skill (paths relative to the folder this file is in):
- `scripts/scan.ps1`: writes `report.json` next to itself. It records folder sizes on every fixed drive, large files, known caches, the Downloads folder, programs, Steam/Epic games with last-played dates, startup items, scheduled tasks, services and processes, plus WinSxS and restore points when run as admin. It also records whose desktop it is, where the personal folders really are and which folders are synchronised with a cloud. Files that exist only online are not counted or downloaded. It changes nothing.
- `scripts/analyze.py`: turns `report.json` into a readable summary.
- `scripts/summary.ps1`: prints the same summary in PowerShell, for computers without Python.
- `scripts/cleanup.ps1`: carries out `plan.json`, run by the user. Before every step it shows the list with sizes and asks Y/N, and it logs everything to `cleanup_log.txt`. It refuses every path that is not a known safe place (section 4).
- `references/catalog.md`: safety ratings of typical places (safe / trade-off / ask / NEVER). **Read it before building a plan.**
- `references/plan_example.json`: the plan format, from a real session.

## 1. Access and scan

Work out how you can reach the computer:
- **A shell on the user's computer** (Claude Code on Windows, or a `device_bash` tool): copy the scripts to a working folder, `%USERPROFILE%\DiskCleanup` (not Documents or Desktop: those are often in OneDrive, and the report lists the user's files). Run `scan.ps1` yourself. Without administrator rights it works too, only WinSxS and restore points are missing; if you need them, ask the user to run the scan as below.
- **File tools only** (`device_list_dir` / `device_stage_files` / `device_commit_files`, no shell): call `get_device_info`, ask for access to the user's folder (`device_request_folder_access` on `~`), write `scan.ps1` to `~\DiskCleanup\` with `device_commit_files`, then ask the user to run it in PowerShell as administrator. Write the user's real folder into the command, never `$env:USERPROFILE` or `~`: in a window opened with another administrator's password those mean that administrator's folder.
  ```
  powershell -ExecutionPolicy Bypass -File "C:\Users\Anna\DiskCleanup\scan.ps1"
  ```
  `The argument '...' to the -File parameter does not exist` means a wrong path: compare it with where you put the script.
  The scan takes 2–5 minutes; step 8 (DISM) is often the slowest. Then fetch `report.json` with `device_stage_files`. **If the report is only a few dozen bytes, the script failed.** Look at the file before drawing any conclusions.
- Overwriting an existing file with `device_commit_files` needs a `device_stage_files` of that file first, and its `mtimeMs` passed as `expectedMtimeMs`.

## 2. Analysis

Python is optional. Check it with `py -3 --version`, then `python --version`. Use the one that prints a version number (the Microsoft Store stub prints none), e.g. `py -3 analyze.py report.json`. If neither does, do not install Python; run the PowerShell version, which prints the same sections:
```
powershell -NoProfile -ExecutionPolicy Bypass -File summary.ps1 report.json
```
The first section says whose desktop it is. **If the scan ran as a different account than the desktop user** (a standard account, with an administrator's password typed in), say so now: `cleanup.ps1` will refuse to run like that, because Temp, AppData and Downloads would be the administrator's. The user's own account must be an administrator for the cleanup; otherwise suggest Settings > System > Storage > Temporary files.

Then drill into suspicious folders (filter `dirs` by path prefix, in Python or with `Where-Object`). In particular look for:
- caches that come back by themselves (`knownCaches`, `*-updater` folders, `remotion-tmp`, `LiveKernelReports`),
- installers in Downloads and extracted installation media (`C:\Autodesk\WI`, `C:\AMD`, `C:\NVIDIA`), compared with the installed programs,
- big system files (`hiberfil.sys`, restore points, WinSxS with "Component Store Cleanup Recommended: Yes"),
- GPU shader caches,
- games with their last-played date (Steam keeps it in `appmanifest`),
- startup items, services and tasks from hardware vendors, especially duplicated ones (e.g. ASUS AI Suite III next to Armoury Crate, AMD Adrenalin with an NVIDIA card).

**Be honest about speed.** When an NVMe/SSD drive has plenty of free space, deleting files will not make the PC faster. Say so plainly. Real gains come from startup items and background software.

## 3. Report to the user and questions

Show the findings grouped by risk, with the size in GB of every item:
- **A. Caches and junk**: they come back by themselves.
- **B. Installers and extracted packages**: they can be downloaded again.
- **C. System**: hibernation, restore points, Disk Cleanup, DISM.
- **D. GPU shader cache**: at the cost of stutter in games for their first few runs.

Then ask (AskUserQuestion, multi-select):
1. Which groups (A–D) to run.
2. Which peripherals and vendor tools the user actually uses (Logitech G HUB, Razer Synapse, Corsair iCUE, ASUS Armoury Crate…). Leave the software for hardware they use alone.
3. Which programs to uninstall (offer groups of candidates from the report).
4. What to do with big personal files (videos, ZIPs): by default keep them or suggest moving them, never delete them unless asked explicitly.

Also ask about work in progress (e.g. sites in Laravel Herd). Promise that you will not touch their folders, and check the plan for that. Suggest a commit/push before the cleanup.

## 4. Plan and cleanup

Write `plan.json` (format: `references/plan_example.json`) with **only what the user approved**. Backslashes must be doubled (`\\`): write it with Python's `json.dump` or PowerShell's `ConvertTo-Json -Depth 6`, or check the finished file with `Get-Content plan.json -Raw | ConvertFrom-Json`. Rules:
- Every entry needs a full path (`%VARIABLES%` are fine) and a `mode`: `Contents` empties the folder, `Whole` removes the file or folder itself. `olderThanDays` is optional: only items in which every file and folder is at least that old are removed.
- **The script only cleans known places** and writes `REFUSED: <path> - <reason>` for everything else, whatever the plan says. Allowed: the safe and trade-off rows of the catalogue, and single named items in Downloads (`Whole`). Always refused: personal folders at their real location (also when moved to another drive), OneDrive and other synchronised folders, projects with a `.git` folder, Herd, Claude's folders, `.ssh`, other users' profiles, Windows, Program Files, paths through a junction or symbolic link, network drives, wildcards, `..`. A folder that holds a `.git`, `.ssh`, Claude or cloud folder anywhere inside (e.g. an unpacked copy of a profile in Downloads) is refused as a whole. Do not look for a way around a refusal. If the user still wants such an item gone, they delete it themselves in Explorer (it then goes to the Recycle Bin) or in the program it belongs to.
- **Temp** (`%TEMP%`, `C:\Windows\Temp`): use `Contents`. Only items older than 2 days are removed (a higher `olderThanDays` is allowed, a lower one is raised to 2). `%TEMP%\claude`, the script's own folder and projects with `.git` always stay.
- List files in Downloads **by explicit name**, never with a wildcard like `*.exe`. Portable programs (e.g. `OCCT.exe`) are not installers. When Downloads is in OneDrive, nothing in it is removed, duplicates included.
- For Autodesk, keep the newest installers as a backup (see the catalogue).
- `closeApps`: a list with the process names of the apps whose caches you clean (`"chrome"`, `"Discord"`, `"steam"`…), never `true`. The script asks before closing them, but then it closes them by force: tell the user to save their work first, because unsaved work in those apps is lost.
- Uninstalls: `uninstallAppx` (package names from `storeApps`) and `uninstallWin32` (exact `DisplayName` from `apps`). The script runs a Win32 uninstaller directly (never through `cmd.exe`) and only if it is registered machine-wide (HKLM), is an existing `.exe` outside `C:\Users\`, and its command has no shell characters (`& | < > ^ %`); MSI entries always run as `msiexec /x {GUID}`. Programs registered only for the user (HKCU) or with an uninstaller in a user folder are `SKIPPED` - tell the user to remove those in Settings > Apps.
- `pruneRestorePoints` works on the Windows drive only and shows the number and dates of the existing points before asking. It deletes older restore points only after it has confirmed that a new restore point and a new shadow copy really exist. If Windows did not create one (e.g. the once-per-24-hours limit), nothing is deleted.

Put `cleanup.ps1` and `plan.json` side by side and ask the user to run it: Start menu > type "PowerShell" > "Run as administrator", then paste (again with the user's real folder written out, see section 1)
```
powershell -ExecutionPolicy Bypass -File "C:\Users\Anna\DiskCleanup\cleanup.ps1"
```
Warn the user that deletion is permanent and that only `y`/`yes` (or `t`/`tak`) means yes; a bare Enter means "no". The script stops before doing anything when it has no administrator rights, when it cannot ask questions (`-NonInteractive`, redirected input, so also from Claude's shell), or when it runs as a different account than the desktop user.

## 5. Verification

Fetch `cleanup_log.txt` and:
- report how much was actually recovered (the "Done" line),
- list the groups marked `SKIPPED` or missing from the log and ask whether that was intentional (do not repeat anything without consent),
- explain every `REFUSED` line (the reason is in it) and every `FAILED` line (the step did not succeed; the log says why). `finished`, `Uninstalled`, `turned off` and `removed` are written only after the script has checked the result,
- `NOT fully removed: ... (left: X MB in N of M items ...)` means files were in use. Suggest a restart and, if it matters, another run,
- check with `device_list_dir` (or the shell) that the important things are still in place: projects, the installers you kept, personal files,
- for `uninstallWin32`, `Uninstalled` means the program has left the program list. "Started uninstaller ... still in the program list" is common, because vendor uninstallers (e.g. AMD) open their own window and the script goes on after a few seconds. **Then ask whether the program is really gone.** A line `SKIPPED uninstall: <name> - <reason>; uninstall it in Settings > Apps` means the script refused to run that uninstaller (HKCU-only entry, uninstaller in a user folder, or an unsafe command): guide the user to remove it in Settings > Apps. A `FAILED uninstall` line means the uninstaller could not be started, or Windows reported an error for a Store app.
- for restore points, `Restore points: new point not created (...) - older points kept` means nothing was deleted; tell the user why (often the 24-hour limit). Otherwise the log says how many older points were removed.
- Finally, recommend a restart.

## Pitfalls learned in practice

- **PowerShell variable names are case-insensitive.** `$R` overwrites `$r`, and a report turns into a single string. After every change to a script, check for collisions:
  ```
  grep -oiE '\$[a-z_][a-z0-9_]*' file.ps1 | sort -u | awk '{l=tolower($0); c[l]++; n[l]=n[l]" "$0} END{for(k in c) if(c[k]>1) print "COLLISION:"n[k]}'
  ```
- Windows PowerShell 5.1: `Add-Type` compiles C# 5 (no tuples, `$"..."` or `out var`), and there are no `??` or `? :` operators. Keep console messages ASCII-only (a script without a BOM garbles accented letters).
- `Out-File -Encoding UTF8` writes a BOM, so in Python read with `encoding='utf-8-sig'`.
- `Select-Object -Unique` is case-sensitive (Steam library paths come out twice). Use `Sort-Object -Unique`.
- In Windows PowerShell 5.1 `Remove-Item -Recurse` can go through a junction and delete the files it points to. `cleanup.ps1` therefore deletes only with its own `Remove-SafeTree`, and every path goes through `Test-CleanupPath`. After a change to either, run `tests/test_cleanup.ps1`; never test by running the script.
- OneDrive folders are reparse points too, so "skip every reparse point" skips all of OneDrive. `scan.ps1` looks at the kind of link.
- The device tools do not measure folder sizes, and recursive listings stop at 2000 entries. Always measure with the script, not with `device_list_dir`.

## Next step (optional): speed

Once the space is sorted, offer a review of the startup items and services in the report: take apps the user starts by hand anyway out of startup (OP.GG, Spotify, Steam, development servers like Herd), and uninstall duplicated vendor software. Always ask first what the user actually uses.
