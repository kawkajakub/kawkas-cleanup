# Catalogue of places to clean (macOS)

Ratings: **[safe]** comes back by itself · **[trade-off]** safe, but has a cost · **[ask]** only after the user confirms · **[NEVER]** do not touch

`cleanup.sh` accepts the safe and trade-off folders below and single named items in Downloads, and refuses every other path. A new safe place must be added here **and** in `allow_rules` (the same text in `cleanup.sh` and `scan.sh`), with a test. `~/Library/Caches` is not accepted as a whole: some apps keep things there that do not come back.

## Caches and junk (group A)

| Path | Rating | Notes |
|---|---|---|
| The user's temp folder (`folders.temp` in the report, `/private/var/folders/…/T`) | safe | Mode `Contents`. Only items in which everything is older than 2 days. Folders of Claude, everything that holds a `com.apple.*` item at any level, projects with `.git`, sockets and open files always stay. Old Remotion bundles (`remotion-webpack-bundle-*`) are here. |
| Chrome, Edge, Brave, Arc, Vivaldi, Opera, Chromium: `Cache`, `Code Cache`, `GPUCache` and other graphics caches, `Service Worker/CacheStorage`, in `~/Library/Caches/<browser>/<profile>` and `~/Library/Application Support/<browser>/<profile>` | safe | The browser must be closed. Sites download their offline data again. |
| Firefox `~/Library/Caches/Firefox/Profiles/*/cache2`, `startupCache` | safe | Firefox closed. |
| The same cache folders directly in `~/Library/Application Support/<app>`, or in its `Partitions/<name>` | safe | Discord (also Canary and PTB), Slack, Notion, VS Code (also Insiders), GitHub Desktop and other Electron apps. The app must be closed: a place is also skipped when any file in the app's folder is open. |
| VS Code and Cursor `CachedData`, `CachedExtensionVSIXs` | safe | |
| `~/Library/Application Support/Steam/config/htmlcache` | safe | Steam closed. |
| `~/Library/Caches/com.spotify.client` | safe | Spotify closed. |
| `~/Library/Containers/com.microsoft.teams2/Data/Library/Caches` | safe | The only accepted place in Containers. |
| `~/Library/Caches/*.ShipIt`, `~/Library/Caches/*-updater` | safe | Downloaded updates. The app downloads them again; the installed version does not change. |
| `~/Library/Caches/`: `Homebrew`, `pip`, `Yarn`, `pnpm`, `node-gyp`, `typescript`, `electron`, `electron-builder`, `composer`, `CocoaPods`, `org.swift.swiftpm`, `org.carthage.CarthageKit`, `go-build` | safe | Packages are downloaded again. A folder with a `.git` inside is refused; use the tool's own command then (`brew cleanup`). |
| `~/.npm/_cacache`, `_logs`, `_npx`; `~/.composer/cache`, `~/.yarn/berry/cache`, `~/.bun/install/cache`, `~/.cargo/registry/cache` and `src` | safe | |
| `~/.cache/`: `pip`, `node`, `node-gyp`, `typescript`, `esbuild`, `prisma`, `composer`, `go-build`, `yarn`, `fontconfig` | safe | Only these. `~/.cache` as a whole is refused. |
| `~/Library/Logs`, `~/Library/Logs/DiagnosticReports` | safe | Judged item by item; logs of Claude and macOS stay. If something crashes often, look at the reports first. |

## Installers (group B)

| Path | Rating | Notes |
|---|---|---|
| `.dmg`, `.pkg`, `.iso`, `.xip` in `~/Downloads` | safe* | By an explicit list of names (mode `Whole`), never by a wildcard. *Check that the app is installed, and that it can still be downloaded (old paid versions often cannot). |
| ZIPs in Downloads | ask | Look whether they were unpacked or belong to an app. A ZIP can hold the only copy of someone's work. |
| `.app` in Downloads | ask | It may be the copy the user really starts. Compare with `/Applications`. |
| Copies: `file (1).ext`, `file 2.ext`, `file-2.ext`, `file copy.ext` | safe | Only when every byte is the same as in the original (the script checks). A copy that is open in a program stays. |

## Xcode (group C)

| Path | Rating | Notes |
|---|---|---|
| `~/Library/Developer/Xcode/DerivedData` | safe | Xcode closed, and no `xcodebuild` running. The next build is slower. Builds with a `.git` inside (Swift packages) stay; remove those in Xcode > Settings > Locations. |
| `~/Library/Developer/Xcode/iOS DeviceSupport` (also watchOS, tvOS, visionOS) | trade-off | Several GB for each iOS version. It is copied from the device again when it is connected. |
| `~/Library/Developer/CoreSimulator/Caches`, `~/Library/Caches/com.apple.dt.Xcode` | safe | Xcode and Simulator closed. |
| Simulators that no longer work (`system.simctlUnavailable`) | trade-off | Runs `simctl delete unavailable` after showing the list. Their test data goes too. |
| `~/Library/Developer/Xcode/Archives` | ask | Needed to read crash reports of published apps. Only reported; removed in Xcode > Window > Organizer. |
| `~/Library/Developer/CoreSimulator/Devices` | ask | Simulators in use. Only reported; removed in Xcode > Window > Devices and Simulators. |

## Things that cost something to get back (group D)

| Path | Rating | Notes |
|---|---|---|
| `~/.cache/huggingface/hub` (also `xet`, `datasets`), `~/.cache/whisper`, `~/.cache/torch` | trade-off | AI models, often many GB, downloaded again on next use. Ask which ones are used. `~/.cache/huggingface` as a whole is refused: it holds the login token. |
| `~/Library/Caches/ms-playwright`, `Cypress`, `deno`; `~/.cache/puppeteer`, `ms-playwright`, `uv`, `pre-commit`; `~/.gradle/caches` | trade-off | Tests or builds fail until the browsers or packages are installed again. |
| `~/Library/Application Support/Spotify/PersistentCache` | trade-off | Also holds songs saved for offline listening. |
| Adobe `~/Library/Application Support/Adobe/Common/Media Cache`, `Media Cache Files`, `Peak Files` | trade-off | Premiere, After Effects, Audition and Media Encoder closed. They are made again when a project is opened, which takes time. |

## System

| Item | Rating | Notes |
|---|---|---|
| Local Time Machine snapshots (`system.thinLocalSnapshots`) | ask | Only through `tmutil`, dates shown first, needs the password. They are a safety net when the backup disk is not connected. macOS removes them by itself when space runs out, so usually leave them. |
| Old Adobe packages in `/System/Volumes/Data/.adobeTemp` (`system.adobeLeftovers`) | ask | Creative Cloud unpacks installers there (Photoshop, InDesign, Media Encoder...) and often leaves them, many GB over the years. The installed apps do not run from there. Needs the password, because the files belong to root. Only folders named with a UUID in which everything is older than 30 days, owned by root and not open; everything else stays. Not while an Adobe installer or updater is running. |
| Apps (`uninstallApps`) | ask | Moved to the Trash, not deleted. Leftover folders are only listed: they may hold the user's data. |
| The Trash | ask | The user empties it in Finder. |
| `/System`, `/Library`, `/usr`, `/opt`, `/private/tmp`, "System Data" in Settings | NEVER | macOS looks after them. |

## Never delete automatically

- Documents, Desktop, Pictures, Movies, Music, Photos libraries, Final Cut, iMovie and Logic projects.
- iCloud Drive, `~/Library/CloudStorage`, Dropbox, OneDrive, Google Drive: deleting there also deletes the copy in the cloud and on other devices.
- Mail, Messages, Keychains, `Containers` and `Group Containers` (except Teams above), Preferences.
- `~/.ssh`, `~/.gnupg`, `~/.config`, other hidden settings folders, homes of other users.
- Development projects, everything with a `.git`, `~/Herd` and Herd's settings.
- iPhone and iPad backups (`~/Library/Application Support/MobileSync`): often the only backup. Only reported; removed in Finder > iPhone > Manage Backups.
- `~/Library/Caches/JetBrains`: also holds the local history of the user's files.
- Docker (`~/Library/Containers/com.docker.docker`): databases live in its volumes. The user runs `docker system prune` knowingly.
- CapCut on a Mac keeps its cache in `~/Movies/CapCut`, next to the projects: clear it in CapCut's settings.
- Claude's folders: `~/.claude`, `~/Library/Application Support/Claude`, its caches, logs and temp folders. They can be big; the user decides about them in the app.

## Speed

A Mac needs some free space (keep at least 10-15% free) for swap and updates; when the disk is nearly full, freeing space does help. Otherwise deleting files does not make it faster. Real gains come from login items and background programs (System Settings > General > Login Items & Extensions).
