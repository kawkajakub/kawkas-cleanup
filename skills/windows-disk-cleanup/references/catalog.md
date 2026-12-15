# Catalogue of places to clean (Windows 10/11)

Ratings: **[safe]** comes back by itself · **[trade-off]** safe, but has a cost · **[ask]** only after the user confirms · **[NEVER]** do not touch

`cleanup.ps1` accepts the safe and trade-off folders below and single named items in Downloads, and refuses every other path. A new safe place must be added here **and** in `Get-NotAllowedReason` in `cleanup.ps1`, with a test.

## Caches and junk — group A

| Path | Rating | Notes |
|---|---|---|
| `%TEMP%`, `C:\Windows\Temp` | safe | Mode `Contents`. Only items older than 2 days (by the newest file or folder inside); `%TEMP%\claude` always stays. Files in use are skipped. If PHP keeps sessions in Temp, a local admin panel logs the user out. |
| `C:\Windows\LiveKernelReports\*` | safe | WATCHDOG dumps are often 8–10 GB. Remove them if the PC is not freezing; otherwise diagnose first. |
| `%LOCALAPPDATA%\CrashDumps`, `%LOCALAPPDATA%\Microsoft\Windows\WER`, `C:\ProgramData\Microsoft\Windows\WER` | safe | Crash dumps and error reports. WER folders: mode `Contents`. |
| `%LOCALAPPDATA%\D3DSCache` | safe | Windows' DirectX shader cache. |
| `%LOCALAPPDATA%\SquirrelTemp` | safe | Leftovers of Electron installers. |
| Chrome/Edge/Brave `...\User Data\<profile>\Cache`, `Code Cache`, `GPUCache` | safe | The browser must be closed. |
| Chrome `...\Service Worker\CacheStorage` | safe | Sites download their offline data again. |
| Chrome `...\File System\*` | ask | Site data (e.g. large files fetched by a web app). Clear it via `chrome://settings/content/all` sorted by data, not by hand. |
| `%APPDATA%\discord\Cache`, `Code Cache`, `GPUCache` | safe | The same three folders directly under another app's folder in `%APPDATA%` or `%LOCALAPPDATA%` (e.g. VS Code, pip, Yarn) are accepted too. |
| `%LOCALAPPDATA%\npm-cache` | safe | npm downloads packages again. |
| `%LOCALAPPDATA%\Spotify\Data` | safe | Streaming cache. |
| `%LOCALAPPDATA%\Steam\htmlcache` | safe | Steam closed. |
| CapCut `User Data\Cache` | safe | Projects live in `User Data\Projects`: do not touch those. |
| New Teams `Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams` | safe | The official way to reset the Teams cache. |
| `C:\ProgramData\NVIDIA Corporation\NVIDIA App\UpdateFramework\ota-artifacts`, `...\NVIDIA Corporation\Downloader` | safe | Driver installers downloaded earlier (e.g. 4 GB). |
| `%LOCALAPPDATA%\*-updater` (notion-updater, herd-updater, …) | safe | Downloaded, not yet installed updates (`pending\*.exe`). The app downloads them again; the installed version does not change. |
| Remotion `remotion-tmp` (inside a project folder) | safe | Temporary webpack bundles from renders, ~450 MB each. The only thing that may be removed inside a project; not inside Documents, Herd or another protected folder. |

## Installers — group B

| Path | Rating | Notes |
|---|---|---|
| `Downloads\*.exe/.msi/.msix/.iso` | safe* | Delete by an explicit list of names (mode `Whole`), never by a wildcard. Not possible when Downloads is in OneDrive. *Exception: portable programs (e.g. `OCCT.exe` with `OCCT.config.json` next to it) are apps, not installers: keep them. |
| ZIPs in Downloads that were already extracted or installed | ask | Check in the report whether the program is installed (e.g. GCC → GIGABYTE Control Center). |
| `C:\Autodesk\WI` | trade-off | Installation sources only; the programs do not run from it. Some users report that Inventor updates from the Autodesk app fail after it is deleted, so keep the newest installers (e.g. in Downloads) as a backup. |
| `C:\AMD`, `C:\NVIDIA` | safe | Unpacked driver installers. The drivers do not run from there. |
| Installers in Downloads of versions no longer in the program list | safe | E.g. Inventor 2026 when 2027 is installed. |
| `file (1).ext` duplicates | safe | Only when the hash is identical to the original (the script checks). |

## GPU caches — group D

| Path | Rating | Notes |
|---|---|---|
| `%LOCALAPPDATA%\NVIDIA\DXCache`, `GLCache`, `LocalLow\NVIDIA\PerDriverVersion\DXCache`, `NVIDIA Corporation\NV_Cache` | trade-off | Can reach 20–40 GB. After clearing, games load longer and may stutter for the first few runs. Then set a limit in the NVIDIA App (Graphics settings → Shader Cache Size). |
| `%LOCALAPPDATA%\AMD\DxCache`, `DxcCache`, `VkCache` | trade-off | The same for AMD. |

## System — group C

| Item | Rating | Notes |
|---|---|---|
| Disk Cleanup `cleanmgr /sagerun:64` | trade-off | Afterwards old updates cannot be uninstalled and old driver versions are gone (it removes "Device Driver Packages"). Temporary Files, Downloads, the Recycle Bin and Old ChkDsk Files (files rescued after a disk error, maybe the only copy) are switched off in it. |
| `DISM /Online /Cleanup-Image /StartComponentCleanup` | safe | Without `/ResetBase` (keep that for a critical lack of space). Check `/AnalyzeComponentStore` first. |
| `powercfg /h off` (hiberfil.sys ≈ 40% of RAM) | ask | Fine on a desktop. Also turns off Fast Startup. On a laptop ask whether the user hibernates. |
| Old restore points (VSS) | ask | Windows drive only. Create a new one, delete the older ones. Many users prefer to keep them as a safety net, which is fine. |
| `C:\Windows\WinSxS`, `C:\Windows\Installer`, `System32` | NEVER | Only through DISM and cleanmgr. Explorer overstates WinSxS (hard links). |
| `pagefile.sys` | NEVER | Unless the user knows what they are doing. |

## Never delete automatically

- Development projects: e.g. `%USERPROFILE%\Herd\<site>`, `%USERPROFILE%\.config\herd` (Laravel Herd's PHP/nginx/database config), `.git` repositories, `node_modules` of active projects.
- Personal files: documents, photos, videos (e.g. phone `PXL_*.mp4`), ZIPs with unknown contents. At most suggest moving them.
- OneDrive, Dropbox and other synchronised folders: deleting there also deletes the copy in the cloud and on other computers.
- Profiles of other users, `.ssh`, Program Files.
- Game saves, `Documents\My Games`, `Saved Games`.
- Games: with plenty of free space there is no reason to touch them. Otherwise show "last played" and let the user decide.
- `%LOCALAPPDATA%\Claude*`: protected and needed.

## Speed (matters more than free GB)

On a fast NVMe drive with lots of free space, deleting files will not make the PC faster. Real gains come from:
- turning off unneeded startup items (Task Manager → Startup apps),
- uninstalling duplicated vendor software (e.g. ASUS AI Suite III next to Armoury Crate, AMD Adrenalin with an NVIDIA card, RGB tools for hardware the user does not own),
- starting development servers (Herd: nginx + php-cgi) only when needed.
Always ask first which peripherals the user actually uses (Logitech/Razer/Corsair/ASUS).
