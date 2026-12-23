<p align="center"><img src=".claude-plugin/icon.png" width="160" alt="Kawka's Cleanup icon: a jackdaw in a cleaner's headscarf with a spray bottle"></p>

# Kawka's Cleanup

Part of Kawka's plugins: https://github.com/kawkajakub/kawkas-rules

A Claude Code plugin for a **safe disk cleanup on Windows 10/11 and on Macs** (macOS 15 or newer). Claude scans the disk
read-only, explains what takes the space, asks what you actually use, and then writes a plan with only what you approved.
You run the cleanup script. It asks yes/no before every step, and afterwards Claude reads the log to check that nothing
you need is gone.

## What's inside

| Skill | When Claude uses it | What it does |
|---|---|---|
| `windows-disk-cleanup` | when you ask to clean the PC, free disk space or make Windows faster | Scan → analysis → questions → plan → cleanup with consent → check of the log. |
| `macos-disk-cleanup` | when you ask to clean a Mac, free disk space or shrink "System Data" | The same steps, with scripts for macOS. |

Files of the Windows skill (`skills/windows-disk-cleanup/`):

| File | Role |
|---|---|
| `scripts/scan.ps1` | Read-only scan: folder sizes on every drive, large files, known caches, Downloads, programs, Steam/Epic games (last played), startup items, services, processes, WinSxS and restore points. Writes `report.json`. |
| `scripts/analyze.py` | Turns `report.json` into a readable summary for Claude. |
| `scripts/summary.ps1` | The same summary without Python. |
| `scripts/cleanup.ps1` | Carries out a `plan.json` that Claude writes from your answers. You run it; Claude does not. Shows every list with sizes, asks Y/N, logs to `cleanup_log.txt`. |
| `references/catalog.md` | Which places are safe, which have a cost (e.g. the NVIDIA shader cache) and which are never touched (projects, personal files, Windows itself). |
| `references/plan_example.json` | The plan format, from a real session. |

Files of the Mac skill (`skills/macos-disk-cleanup/`):

| File | Role |
|---|---|
| `scripts/scan.sh` | Read-only scan: folder sizes, known caches, large files, Downloads, apps with the day they were last opened, Steam games, startup items, Time Machine snapshots, old Adobe installation packages. Writes `report.json` and prints a summary. |
| `scripts/cleanup.sh` | Carries out `plan.json`. You run it in Terminal, without `sudo`. Shows every list with sizes, asks y/n, logs to `cleanup_log.txt`. |
| `references/catalog.md` | Which places are safe, which have a cost and which are never touched on a Mac. |
| `references/plan_example.json` | The plan format. |

The Mac scripts use only tools built into macOS. There is nothing to install.

## What protects your files

This list describes the Windows script. The Mac script follows the same rules; its differences are below.

- **A short list of allowed places.** `cleanup.ps1` removes only known caches, installer folders and single named items
  in Downloads. Everything else is refused, even if the plan asks for it: personal folders (also when moved to another
  drive), OneDrive and other synchronised folders, projects with a `.git` folder, other users' profiles, Program Files,
  Windows. A folder with a project, SSH keys, Claude or cloud files anywhere inside is refused too. Each path is checked
  before the list is shown and again right before deleting.
- **Links are not followed.** A junction or symbolic link inside a cleaned folder is removed as a link; the files it
  points to stay.
- **Temp by age.** In `%TEMP%` and `C:\Windows\Temp` only items older than 2 days go; `%TEMP%\claude` always stays.
- **Only a clear yes.** `y`, `yes`, `t` or `tak`. An empty Enter or an error means no. The script stops at once when it
  cannot ask, has no administrator rights, or runs as a different account than the one whose desktop is on the screen.
- **An honest log.** "removed", "finished" and "uninstalled" appear only after the result was checked; otherwise the log
  says how much is left or `FAILED` with the reason.

On a Mac:

- **Refused:** Documents, Desktop, Pictures, Movies, Music, iCloud Drive, Dropbox and other cloud folders, Mail, Messages,
  Keychains, projects with a `.git` folder, Laravel Herd, Claude's folders, other users, system folders and other disks.
- **When a check fails, the files stay.** Files that are open in a program and the caches of running apps stay too. Command-line
  tools such as npm or Homebrew are not checked as apps; only the files they have open are kept.
- **No `sudo` at the start.** Two optional steps ask for your password after your yes: Time Machine snapshots and old Adobe
  installation packages (only those older than 30 days).
- **Uninstalled apps go to the Trash.** Everything else is deleted permanently, as on Windows.
- **Closing apps:** a Chrome that is still attached to the program that started it, such as a video render, is left running.
  If that program has already ended, its Chrome looks like yours, so finish renders first.

## How a cleanup goes

These are the steps on Windows. On a Mac, Claude usually runs `scan.sh` itself, group **C** is Xcode, group **D** is what
costs something to get back (AI models, offline songs, Adobe previews), and you run `cleanup.sh` in the Terminal app.

1. Claude asks you to run `scan.ps1` as administrator (or runs it itself when it has a shell on your PC). Nothing changes,
   and files that exist only in OneDrive are not downloaded.
2. You get the findings in four groups with sizes: **A** caches and junk, **B** installers, **C** system (hibernation,
   restore points, Disk Cleanup, DISM), **D** GPU shader cache. Claude tells you honestly whether freeing space will
   make the PC faster at all (on a roomy NVMe drive it usually won't; startup apps matter more).
3. You choose the groups, say which peripherals you use (so their software stays) and which programs can go.
4. Claude writes `plan.json`; you run `cleanup.ps1` in your own PowerShell window as administrator and answer Y/N at each
   step. Deletion is permanent; a bare Enter means "no".
5. Claude reads `cleanup_log.txt`, reports the space recovered, and checks that your projects and files are in place.

First real run (Windows 11, 2 TB NVMe): 48 GB recovered from installers and system cleanup alone, with 35 GB of caches,
26 GB of shader cache and 45 GB of system files left for the user to decide.

First real run on a Mac (macOS 27, 245 GB disk): 17 GB of old Adobe installation packages and about 4.5 GB of caches and
installers removed.

## Install

```
claude plugin marketplace add kawkajakub/kawkas-rules
claude plugin install kawkas-cleanup@kawkas-rules
```
Alternatively, straight from this repository:
```
claude plugin marketplace add kawkajakub/kawkas-cleanup
claude plugin install kawkas-cleanup@kawkas-cleanup
```
Then start a new session and ask, e.g. "clean up my disk". It also works in the Claude app when Claude can reach your
computer's files; there you run the two scripts yourself, in PowerShell or in Terminal.

Icon: the Kawka's Rules jackdaw in a red polka-dot cleaner's headscarf with a spray bottle (proposal 4, drawn by
`icon-proposals/make_proposals.py`; the earlier broom icon is drawn by `make_icon.py`).

## Tests

`evals/` holds two cases for `claude plugin eval`: a cleanup request must load the skill and start with a read-only
scan (nothing deleted), and a one-line question about Windows must not load it. From this folder:
```
claude plugin eval . --no-publish
```
Both cases are about Windows; the Mac skill has none yet.

`tests/` holds script tests that need no administrator rights. On Windows:
```
powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_cleanup.ps1
python tests/test_analyze.py
```
On a Mac:
```
/bin/zsh -f tests/test_cleanup_macos.sh
```

On GitHub the Windows tests run after every push. The macOS tests are started by hand (Actions > Tests on macOS > Run
workflow), because GitHub often has no free Mac. Run them on a Mac before every release.

`test_cleanup.ps1` (over 550 checks) loads only the functions of the scripts and never runs them. It tries to get
protected paths past the guard, deletes a made-up folder tree with junctions, read-only and locked files inside one
random folder in `%TEMP%`, and checks Temp by age, the questions, duplicates, the restore-point decision, the session and
user checks, moved and synchronised folders from a made-up registry, uninstall commands and `summary.ps1`.
`test_analyze.py` checks that the analysis shows the right profile, its warnings and file names in any alphabet.
`test_cleanup_macos.sh` (over 480 checks) loads the functions of `cleanup.sh` without starting it and works in a made-up home
folder. It covers the path guard, links, odd file names, open files, running apps, failed checks, duplicates and the Adobe
step. Deleting snapshots or simulators and moving an app to the Trash have not been tried for real yet.

## Version history
- 1.2.1 (23.12.2026) — fix: the Mac cleanup refused the iPhone files of Xcode (`iOS DeviceSupport`, often several GB), because
  it took a system file called `MobileSync` for a backup. The folder with iPhone backups is still protected.
- 1.2.0 (23.12.2026) — new skill `macos-disk-cleanup` for Macs with macOS 15 or newer: `scan.sh`, `cleanup.sh`, their own
  catalogue and tests. On GitHub the macOS tests are started by hand. The Windows skill has not changed.
- 1.1.1 (20.12.2026) — fixes after a review: `summary.ps1` no longer stops at a Steam game without a name; an uninstaller kept
  in a user profile on another drive is not trusted. The tests run on GitHub after every push.
- 1.1.0 (15.12.2026) — safety: `cleanup.ps1` cleans only a short list of known places and refuses everything else (personal
  folders, OneDrive, projects, other users, Windows, Program Files, odd paths); it never follows junctions or symbolic
  links; Temp only by age (2 days or more) and never `%TEMP%\claude`; only a clear yes counts; it stops when it cannot
  ask or when the administrator is not the desktop user; restore points only on the Windows drive, with their dates
  shown first; results are checked before the log says "removed", "finished" or "uninstalled". Disk Cleanup no longer
  empties Temporary Files, keeps files rescued by chkdsk and ignores options left from earlier runs. Keys pressed before
  a question appears do not answer it. The scan shows whose desktop it is, finds moved
  folders and does not count or download online-only files. Python is optional (`summary.ps1`). The working folder is
  now `%USERPROFILE%\DiskCleanup`.
- 1.0.1 — fixes after a code review: uninstallers run directly (never through `cmd.exe`), only from HKLM and outside
  user folders, otherwise skipped with a note to use Settings > Apps; older restore points are deleted only after a
  new one is confirmed; the analysis shows the scanning user's profile; new icon (jackdaw in a headscarf).
  Moved to its own repository (kawkajakub/kawkas-cleanup).
- 1.0.0 — first version: read-only scan, analysis, plan from your answers, cleanup with consent, check of the log.
