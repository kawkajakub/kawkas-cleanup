---
name: macos-disk-cleanup
description: Safely free disk space on a Mac (macOS 15 or newer) - read-only disk scan, analysis, a plan built from the user's answers, cleanup with consent at every step, and verification. Use only when the computer to clean is a Mac and the user asks to clean it, free disk space, remove unneeded files, or shrink "System Data" (e.g. "wyczyść Maca", "mało miejsca na MacBooku", "zwolnij miejsce na dysku" on a Mac). Not for Windows PCs.
---

# macOS disk cleanup

The same procedure as for Windows: **scan (read only) → analysis → questions → plan → cleanup with consent → verification**. Never delete anything without showing the list and getting the user's yes. Deletion in the script is permanent (it bypasses the Trash); only uninstalled apps go to the Trash. Talk to the user in their language.

**Who runs what.** Claude may run `scan.sh` (it only reads). **`cleanup.sh` is always run by the user**, in their own Terminal window, without `sudo`. Claude never runs it, not even with an empty plan or to test it, and never deletes plan items with its own commands.

Files of this skill (paths relative to the folder this file is in):
- `scripts/scan.sh`: writes `report.json` next to itself (or to `--out FOLDER`) and prints a readable summary. It records folder sizes, known caches, large files, Downloads, apps with the day they were last opened, Steam games, startup items, snapshots. Cloud folders, Mail, Messages and Photos are not entered, and files that are only in a cloud are neither counted nor downloaded.
- `scripts/cleanup.sh`: carries out `plan.json`. Before every step it shows the list with sizes and asks y/n, and it logs everything to `cleanup_log.txt`. It refuses every path that is not a known safe place.
- `references/catalog.md`: safety ratings of typical places. **Read it before building a plan.**
- `references/plan_example.json`: the plan format.

Both scripts use only tools built into macOS. `jq` is built in since macOS 15; on an older Mac they stop, and the user can use System Settings > General > Storage. Do not install anything.

## 1. Scan

Copy both scripts to `~/DiskCleanup` (not Documents or Desktop: those are often in iCloud, and the report lists the user's files). With a shell on the Mac, run it yourself:
```
/bin/zsh -f ~/DiskCleanup/scan.sh
```
With file tools only, ask the user to paste that line into Terminal, then fetch `report.json`. It usually takes 1-5 minutes. macOS may ask whether the program may read Downloads, Documents or Desktop: tell the user beforehand; "Don't Allow" only makes those numbers missing.

- `folders.incomplete`: measuring stopped at the time limit, real sizes are bigger. Run again with `--limit 900`.
- `folders.notMeasured`: places left out on purpose. `--containers` adds `~/Library/Containers` (Docker, sandboxed apps); macOS asks for permission.
- Sizes are decimal, like in Finder, and estimates: copies made by macOS (clones) share space, so deleting one may free less.

## 2. Analysis

Read the summary, then look closer with `jq`, e.g. `jq -r '.dirs[] | select(.p | contains("/Library/Application Support/")) | "\(.mb)\t\(.p)"' report.json`. Look for:
- `knownPlaces` (what the script accepts, with rating and group) and `reportOnly` (what only the user can decide about),
- installers in Downloads compared with `apps`,
- big apps not opened for a long time (`lastOpened` comes from Spotlight; empty means unknown, not never),
- "System Data" in Settings: mostly caches, snapshots, simulators, backups and Docker.

**Be honest about speed.** With plenty of free space, deleting files does not make a Mac faster. When the disk is nearly full, it helps.

## 3. Report to the user and questions

Show the findings by group, with the size of every item: **A** caches and junk, **B** installers, **C** Xcode, **D** things that cost something to get back (AI models, offline songs, Adobe previews). The temp folder counts in full in the report, but only items older than 2 days go. Then ask (AskUserQuestion, multi-select):
1. Which groups to run, and for D which items.
2. Which peripherals and vendor tools the user really uses (Logitech Options+, printer and scanner tools, audio interfaces, docks, Stream Deck...). Leave the software for hardware they use alone.
3. Which apps to uninstall (offer candidates).
4. What to do with big personal files: by default keep them or suggest moving them.

Before planning `closeApps`, ask about running renders and scripts: they often use their own copy of Chrome. Ask about other work in progress too (builds, sites in Laravel Herd) and suggest a commit/push and a Time Machine backup before the cleanup.

## 4. Plan and cleanup

Write `plan.json` with **only what the user approved** and check it with `jq . plan.json`. Rules:
- Every entry needs a full path (it may start with `~/` or `$HOME/`; no other variables) and a `mode`: `Contents` empties the folder, `Whole` removes the file or folder itself. `olderThanDays` is optional, a whole number up to 3650.
- **The script only cleans known places** and writes `REFUSED: <path> - <reason>` for everything else, whatever the plan says. Always refused: personal folders, cloud folders, projects with `.git`, Herd, Claude's folders, `.ssh`, other users, system folders, other disks, paths through a symbolic link, wildcards, `..`, and a folder that holds any of these deep inside. Do not look for a way around a refusal. If the user still wants such an item gone, they delete it themselves in Finder.
- The temp folder: copy `folders.temp` from the report, mode `Contents`; items newer than 2 days always stay.
- List files in Downloads **by explicit name**.
- `closeApps`: a list of app names as in Applications (`"Google Chrome"`), never `true`. The script asks first and then tells them to quit. They may not ask to save, so unsaved work can be lost: tell the user to save first. An app that does not quit is left running, never killed. A copy that is still attached to the program that started it (e.g. Chrome by a Remotion render) is left running, and the log says so. If that program has already ended, its copy looks like the user's own and is closed too. The cache of an app with any running copy is `SKIPPED`. Names that are not running, or that do not run from Applications (Steam is the exception), are named in the log.
- `system.simctlUnavailable`: removes simulators that no longer work. `system.thinLocalSnapshots`: removes local Time Machine snapshots; use it only when the user asked for it. `system.adobeLeftovers`: removes unpacked Adobe installation packages older than 30 days from `/System/Volumes/Data/.adobeTemp` (`adobeLeftovers` in the report; often many GB). It is only a switch, the place is fixed in the script. Ask the user to let Creative Cloud finish its updates first. Only these two steps ask for the password of the Mac, each after its own yes. The user types it in Terminal; never ask for it in the chat.
- `uninstallApps`: exact names of apps directly in `/Applications` or `~/Applications`. Apple's apps, Claude and Herd are refused. For apps with their own uninstaller (Adobe, antivirus, VPN) use that instead.

Put `cleanup.sh` and `plan.json` side by side. The user opens the Terminal app (Cmd+Space, type "Terminal") and pastes, without `sudo`:
```
/bin/zsh -f ~/DiskCleanup/cleanup.sh
```
Warn the user that deletion is permanent and that only `y`/`yes` (or `t`/`tak`) means yes; a bare Enter means "no". The script stops before doing anything when it runs as root, when it cannot ask questions, or when it was started from inside Claude (also from a terminal panel in the Claude app).

## 5. Verification

Read `cleanup_log.txt` and:
- report how much was really recovered (the "Done" line). If it is less than the list promised: snapshots still hold the space, clones shared it, or uninstalled apps are still in the Trash,
- list the `SKIPPED` groups and ask whether that was intentional,
- explain every `REFUSED`, `FAILED` and `NOT fully removed` line; the reason is in it. `removed` and `Uninstalled` are written only after the script has checked the result,
- "Terminal needs Full Disk Access": System Settings > Privacy & Security > Full Disk Access > add Terminal, open a new Terminal window, run again. Suggest switching it off afterwards. A locked item (Finder > Get Info > Locked) gives the same message,
- `kept: <path> - <reason>`: the check itself did not work (or a copy changed), so nothing there was removed. `cannot check which ... are in use` means the same for a whole step. Running the script again later usually helps,
- `left behind (not deleted)`: folders of an uninstalled app. Show them; the user decides and deletes them in Finder,
- check that the important things are still in place: projects, kept installers, personal files,
- recommend a restart, and deleting `~/DiskCleanup` (the report lists private file names).

## Pitfalls

- In zsh `path` is tied to `PATH`: a variable called `path` breaks every command after it.
- `find -ls` counts blocks of 512 bytes, whatever `BLOCKSIZE` says.
- Mac disks ignore capitals and the form of accents. Compare paths only after `canonical_path` and `fold`.
- On a Mac, `*` in zsh returns names with composed accents, while `find` and `lsof` print the form on the disk. Take names from `list_children`, or a "keep this" mark is not recognised.
- `lsof` prints a backslash, a line break and other odd characters in its own way; `load_open_files` turns them back.
- zsh writes a redirected output into a pipe as well (`multios`); the script switches this off.
- A check that fails must keep everything. Never read an empty answer from `find`, `lsof`, `ps` or `mount` as "nothing found" without its exit code.
- macOS deletes files that are open without an error, so the script checks running apps and `lsof` first.
- After a change to `cleanup.sh`, run `tests/test_cleanup_macos.sh`; never test by running the script.

## Next step (optional): speed

Offer a review of login items and background programs (`startup` and `topProcesses` in the report; System Settings > General > Login Items & Extensions). Ask first what the user uses.
