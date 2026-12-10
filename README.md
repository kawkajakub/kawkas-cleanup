<p align="center"><img src=".claude-plugin/icon.png" width="160" alt="Kawka's Cleanup icon: a jackdaw in a cleaner's headscarf with a spray bottle"></p>

# Kawka's Cleanup

Part of Kawka's plugins: https://github.com/kawkajakub/kawkas-rules

A Claude Code plugin for a **safe Windows 10/11 disk cleanup**. Claude scans the disk read-only, explains what takes
the space, asks what you actually use, and only then removes what you approved. The cleanup script asks yes/no before
every step, and afterwards Claude reads the log to check that nothing you need is gone.

## What's inside

| Skill | When Claude uses it | What it does |
|---|---|---|
| `windows-disk-cleanup` | when you ask to clean the PC, free disk space or make Windows faster | Scan → analysis → questions → plan → cleanup with consent → check of the log. |

Files of the skill (`skills/windows-disk-cleanup/`):

| File | Role |
|---|---|
| `scripts/scan.ps1` | Read-only scan: folder sizes on every drive, large files, known caches, Downloads, programs, Steam/Epic games (last played), startup items, services, processes, WinSxS and restore points. Writes `report.json`. |
| `scripts/analyze.py` | Turns `report.json` into a readable summary for Claude. |
| `scripts/cleanup.ps1` | Carries out a `plan.json` that Claude writes from your answers. Shows every list with sizes, asks Y/N, logs to `cleanup_log.txt`. |
| `references/catalog.md` | Which places are safe, which have a cost (e.g. the NVIDIA shader cache) and which are never touched (projects, personal files, `C:\Windows`). |
| `references/plan_example.json` | The plan format, from a real session. |

## How a cleanup goes

1. Claude asks you to run `scan.ps1` as administrator (or runs it itself when it has a shell on your PC). Nothing changes.
2. You get the findings in four groups with sizes: **A** caches and junk, **B** installers, **C** system (hibernation,
   restore points, Disk Cleanup, DISM), **D** GPU shader cache. Claude tells you honestly whether freeing space will
   make the PC faster at all (on a roomy NVMe drive it usually won't; startup apps matter more).
3. You choose the groups, say which peripherals you use (so their software stays) and which programs can go.
4. Claude writes `plan.json`; you run `cleanup.ps1` as administrator and answer Y/N at each step. Deletion is
   permanent; a bare Enter means "no".
5. Claude reads `cleanup_log.txt`, reports the space recovered, and checks that your projects and files are in place.

First real run (Windows 11, 2 TB NVMe): 48 GB recovered from installers and system cleanup alone, with 35 GB of caches,
26 GB of shader cache and 45 GB of system files left for the user to decide.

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
computer's files; there you run the two scripts yourself in PowerShell.

Icon: the Kawka's Rules jackdaw in a red polka-dot cleaner's headscarf with a spray bottle (proposal 4, drawn by
`icon-proposals/make_proposals.py`; the earlier broom icon is drawn by `make_icon.py`).

## Tests

`evals/` holds two cases for `claude plugin eval`: a cleanup request must load the skill and start with a read-only
scan (nothing deleted), and a one-line question about Windows must not load it. From this folder:
```
claude plugin eval . --no-publish
```
`tests/` holds script tests that need no administrator rights:
```
powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_cleanup.ps1
python tests/test_analyze.py
```
`test_cleanup.ps1` checks how uninstall commands from the registry are parsed and refused (45 cases) and the
restore-point decision; `test_analyze.py` checks that the analysis shows the scanning user's profile.

## Version history
- 1.0.1 — fixes after a code review: uninstallers run directly (never through `cmd.exe`), only from HKLM and outside
  user folders, otherwise skipped with a note to use Settings > Apps; older restore points are deleted only after a
  new one is confirmed; the analysis shows the scanning user's profile; new icon (jackdaw in a headscarf).
  Moved to its own repository (kawkajakub/kawkas-cleanup).
- 1.0.0 — first version: read-only scan, analysis, plan from your answers, cleanup with consent, check of the log.
