#!/bin/zsh -f
# ============================================================
#  Mac disk scan (READ ONLY - deletes nothing and changes nothing).
#  Writes report.json next to the script and prints a readable summary.
#    /bin/zsh -f "/Users/anna/DiskCleanup/scan.sh"
#  Do not use sudo. Options:
#    --containers   also measure ~/Library/Containers (macOS may ask for permission)
#    --out FOLDER   write report.json to this folder
#    --limit N      stop measuring one place after N seconds (default 300)
#  Not entered: other disks, links, iCloud Drive and other cloud folders, Mail, Messages,
#  Photos libraries. Files that are only in a cloud are neither counted nor downloaded.
# ============================================================
[ -n "${ZSH_VERSION:-}" ] || { echo "Start this script with: /bin/zsh -f \"$0\""; exit 1; }
emulate -R zsh
unalias -a
setopt no_aliases extended_glob no_nomatch no_bg_nice typeset_silent
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=en_US.UTF-8
zmodload zsh/datetime zsh/zselect
JQ=/usr/bin/jq
[[ -x $JQ ]] || { print 'The jq tool is missing. It is built into macOS 15 and newer; on an older Mac use System Settings > General > Storage.'; exit 1 }
(( EUID )) || { print 'Run the scan without sudo, in your own account.'; exit 1 }

# BEGIN shared (the same text is in scan.sh and cleanup.sh; a test compares them)
# rating ; group ; kind ; apps ; path under the home folder (lower case, extended regex)
# kind "items": only the contents may go, and every item inside is judged separately.
# apps: the place is skipped while one of these runs; "*" = the app the folder is named after.
allow_rules() {
  local cache='(cache|code cache|gpucache|dawncache|dawngraphitecache|dawnwebgpucache|grshadercache|graphitedawncache|shadercache|service worker/cachestorage)'
  local both='library/(application support|caches)'
  print -r -- "safe;A;tree;Google Chrome;$both/google/chrome/([^/]+/)?$cache
safe;A;tree;Microsoft Edge;$both/microsoft edge/([^/]+/)?$cache
safe;A;tree;Brave Browser;$both/bravesoftware/brave-browser/([^/]+/)?$cache
safe;A;tree;Arc;$both/arc/user data/([^/]+/)?$cache
safe;A;tree;Vivaldi;$both/vivaldi/([^/]+/)?$cache
safe;A;tree;Chromium;$both/chromium/([^/]+/)?$cache
safe;A;tree;Opera;$both/com\\.operasoftware\\.opera/([^/]+/)?$cache
safe;A;tree;Firefox;library/caches/firefox/profiles/[^/]+/(cache2|startupcache)
safe;A;tree;Code - Insiders,Visual Studio Code - Insiders;library/application support/code - insiders/(cacheddata|cachedextensionvsixs|$cache)
safe;A;tree;Discord Canary;library/application support/discordcanary/$cache
safe;A;tree;Discord PTB;library/application support/discordptb/$cache
safe;A;tree;Code,Visual Studio Code;library/application support/code/(cacheddata|cachedextensionvsixs|$cache)
safe;A;tree;Cursor;library/application support/cursor/(cacheddata|cachedextensionvsixs)
safe;A;tree;Steam,steam_osx,Steam Helper;library/application support/steam/(config/)?htmlcache
safe;A;tree;Spotify;library/caches/com\\.spotify\\.client
trade-off;D;tree;Spotify;library/application support/spotify/persistentcache
safe;A;tree;*;library/application support/[^/]+/(partitions/[^/]+/)?$cache
safe;A;tree;Microsoft Teams;library/containers/com\\.microsoft\\.teams2/data/library/caches
safe;A;tree;;library/caches/[^/]+(\\.shipit|-updater)
safe;A;tree;;library/caches/(homebrew|pip|yarn|pnpm|node-gyp|typescript|electron|electron-builder|composer|cocoapods|org\\.carthage\\.carthagekit|org\\.swift\\.swiftpm|go-build)
trade-off;D;tree;;library/caches/(ms-playwright|cypress|deno)
safe;A;items;;library/logs
safe;A;items;;library/logs/diagnosticreports
safe;A;tree;;library/logs/[^/]+
safe;A;tree;;\\.npm/(_cacache|_logs|_npx)
safe;A;tree;;\\.cache/(pip|node|node-gyp|typescript|esbuild|prisma|composer|go-build|yarn|fontconfig)
safe;A;tree;;(\\.composer/cache|\\.yarn/berry/cache|\\.bun/install/cache|\\.cargo/registry/(cache|src))
trade-off;D;tree;;(\\.gradle/caches|\\.cache/(uv|puppeteer|ms-playwright|pre-commit))
trade-off;D;tree;;\\.cache/(huggingface/(hub|xet|datasets)|whisper|torch)
safe;C;items;Xcode,xcodebuild,XCBBuildService,SWBBuildService;library/developer/xcode/deriveddata
safe;C;tree;Xcode,xcodebuild,XCBBuildService,SWBBuildService;library/developer/xcode/deriveddata/[^/]+
safe;C;tree;Xcode,xcodebuild;library/caches/com\\.apple\\.dt\\.xcode
trade-off;C;tree;Xcode,xcodebuild;library/developer/xcode/(ios|watchos|tvos|visionos) devicesupport
safe;C;tree;Xcode,xcodebuild,Simulator;library/developer/coresimulator/caches
trade-off;D;tree;Adobe Premiere*,Adobe After Effects*,Adobe Media Encoder*,Adobe Audition*;library/application support/adobe/common/(media cache|media cache files|peak files)"
}
# END shared

OUT_DIR=${0:A:h} LIMIT=300 CONTAINERS=0
while (( $# )); do
  case "$1" in
    --containers) CONTAINERS=1 ;;
    --out) OUT_DIR=${2:-}; shift ;;
    --limit) LIMIT=${2:-}; shift ;;
    *) print -r -- "Unknown option: $1"; exit 1 ;;
  esac
  shift
done
[[ -d "$OUT_DIR" && "$LIMIT" == <1-> ]] || { print 'Usage: scan.sh [--containers] [--out FOLDER] [--limit SECONDS]'; exit 1 }

START=$EPOCHSECONDS
HOME_DIR=$(/bin/realpath "$HOME") || exit 1
TEMP_DIR=$(/bin/realpath "$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)") || exit 1
umask 077
WORK=$(/usr/bin/mktemp -d "$TEMP_DIR/kawka-scan.XXXXXXXX") || exit 1
# The only thing this script removes: its own working files.
trap '/bin/rm -f -- "$WORK"/*(.N); /bin/rmdir -- "$WORK"' EXIT
trap 'exit 130' INT TERM
typeset -a INCOMPLETE NOT_MEASURED
now() { strftime '%Y-%m-%d %H:%M' ${1:-$EPOCHSECONDS} }

# Walks one place with a single find and adds up the space on the disk (blocks, not file length).
# Writes lines "D<tab>KB<tab>folder" (from 1 MB) and "F<tab>KB<tab>file" (from 100 MB, or directly in Downloads).
measure() {
  local root=$1 pid stopped="$WORK/stopped.$RANDOM$RANDOM" limit=$(( EPOCHSECONDS + LIMIT ))
  shift
  [[ -d "$root" ]] || return 0
  # -flags +dataless: only in the cloud. Not entering such a folder also avoids downloading its list.
  {
    /usr/bin/find -x "$root" '(' -flags +dataless "$@" ')' -prune -o -ls 2>/dev/null &
    pid=$!
    while kill -0 $pid 2>/dev/null; do
      zselect -t 20
      if (( EPOCHSECONDS > limit )); then kill $pid; : > "$stopped"; break; fi
    done
  } | /usr/bin/awk -v root="$root" -v downloads="$HOME_DIR/Downloads" '
    {
      at = index($0, " " root); if (!at) next
      path = substr($0, at + 1); kind = substr($3, 1, 1); kb = $2 / 2   # find -ls counts blocks of 512 bytes
      if (kind == "l") sub(/ -> .*$/, "", path)
      # A file with several names takes its space once.
      if (kind != "d" && $4 > 1) { if ($1 in seen) next; seen[$1] = 1 }
      if (kind == "-" && kb >= 97656) print "F\t" kb "\t" path
      else if (kind == "-" && index(path, downloads "/") == 1 && index(substr(path, length(downloads) + 2), "/") == 0) print "F\t" kb "\t" path
      folder = path
      if (kind != "d") sub(/\/[^\/]*$/, "", folder)
      own[folder] += kb
    }
    END {
      base = split(root, x, "/")
      for (folder in own) {
        n = split(folder, part, "/"); name = root
        total[root] += own[folder]
        for (i = base + 1; i <= n && i <= base + 9; i++) { name = name "/" part[i]; total[name] += own[folder] }
      }
      for (name in total) if (total[name] >= 977) print "D\t" total[name] "\t" name
    }' >> "$WORK/sizes.txt"
  [[ -e "$stopped" ]] && INCOMPLETE+=("$root")
  return 0
}

# --- System ---
print '[1/6] System information...'
/usr/sbin/sysctl -n machdep.cpu.brand_string hw.memsize > "$WORK/hardware.txt"
/bin/df -k -- "$HOME_DIR" | /usr/bin/awk 'NR==2 {print $2; print $4}' > "$WORK/disk.txt"
/usr/bin/tmutil listlocalsnapshots / 2>/dev/null > "$WORK/snapshots.txt"

# --- Sizes ---
print '[2/6] Measuring your home folder (this can take a few minutes)...'
L=$HOME_DIR/Library
typeset -a skip
for one in "$L/Mobile Documents" "$L/CloudStorage" "$L/Mail" "$L/Messages" "$L/Safari" "$L/Calendars" "$L/Photos" "$L/Group Containers" "$L/Application Support/FileProvider" "$HOME_DIR/Dropbox" "$HOME_DIR/OneDrive" "$HOME_DIR/Google Drive"; do
  [[ -d "$one" ]] && skip+=(-o -path "$one") && NOT_MEASURED+=("$one")
done
(( CONTAINERS )) || { skip+=(-o -path "$L/Containers"); NOT_MEASURED+=("$L/Containers") }
measure "$HOME_DIR" "$skip[@]" -o -name '*.photoslibrary'
print '[3/6] Measuring the temp folder, apps and shared folders...'
measure "$TEMP_DIR"
for one in /Applications /Library /opt /usr/local /Users/Shared; do measure "$one"; done

# --- Old installation packages of Adobe (cleanup.sh removes the old ones with system.adobeLeftovers) ---
ADOBE_DIR=/System/Volumes/Data/.adobeTemp ADOBE_DAYS=30
adobe_sizes() {
  local cutoff
  [[ -d "$ADOBE_DIR" && ! -L "$ADOBE_DIR" ]] || return 0
  strftime -s cutoff '%Y-%m-%d %H:%M:%S' $(( EPOCHSECONDS - ADOBE_DAYS * 86400 ))
  # Packages with something new in them first, then the size of every package.
  { /usr/bin/find -x "$ADOBE_DIR" -mindepth 1 '(' -newermt "$cutoff" -o -newerBt "$cutoff" -o -newerct "$cutoff" ')' -print 2>/dev/null
    print -r -- "--"
    /usr/bin/find -x "$ADOBE_DIR" -mindepth 1 -maxdepth 1 -print0 2>/dev/null | /usr/bin/xargs -0 /usr/bin/du -skx -- 2>/dev/null
  } | /usr/bin/awk -F '\t' -v dir="$ADOBE_DIR/" '
    $0 == "--" { sizes = 1; next }
    !sizes { if (index($0, dir) == 1) { split(substr($0, length(dir) + 1), p, "/"); fresh[p[1]] = 1 }; next }
    { n++; kb += $1; if (!(substr($2, length(dir) + 1) in fresh)) { m++; old += $1 } }
    END { if (n) printf "%d\t%d\t%d\t%d\n", kb, n, old, m }'
}
adobe_sizes > "$WORK/adobe.txt"

# --- Known places: the same list that cleanup.sh accepts ---
allow_rules > "$WORK/rules.txt"
/usr/bin/awk -F '\t' -v home="$HOME_DIR" -v temp="$TEMP_DIR" '
  FNR == NR { split($0, f, ";"); n++; rating[n] = f[1]; group[n] = f[2]; rx[n] = "^(" f[5] ")$"; next }
  $1 != "D" { next }
  $3 == temp { print "safe\tA\t" $2 "\t" $3; next }
  index($3, home "/") == 1 {
    rel = tolower(substr($3, length(home) + 2))
    if (rel !~ /^(library\/|\.)/ || rel ~ /claude|anthropic|\/(dropbox|onedrive|google drive|nextcloud|herd)(\/|$)/) next   # cleanup.sh refuses these
    if (rel ~ /^library\/(application support|caches|logs)\/com\.apple\./ && rel != "library/caches/com.apple.dt.xcode") next
    # The outer place counts, not the ones inside it.
    for (i = 1; i <= n; i++) if (rel ~ rx[i]) { print rating[i] "\t" group[i] "\t" $2 "\t" $3; break }
  }' "$WORK/rules.txt" "$WORK/sizes.txt" | /usr/bin/sort -t $'\t' -k4 | /usr/bin/awk -F '\t' '
  { n = split($4, part, "/"); up = ""; inner = 0
    for (i = 2; i < n; i++) { up = up "/" part[i]; if (up in kept) inner = 1 }
    if (!inner) { kept[$4] = 1; print } }' > "$WORK/known.txt"

# --- Only reported, never cleaned by the script ---
/usr/bin/awk -F '\t' -v home="$HOME_DIR/" '
  BEGIN {
    what["Library/Developer/Xcode/Archives"] = "Xcode archives: needed to read crash reports of published apps"
    what["Library/Developer/CoreSimulator/Devices"] = "simulators in use, with their data"
    what["Library/Application Support/MobileSync/Backup"] = "iPhone and iPad backups"
    what["Library/Containers/com.docker.docker"] = "Docker: images, but also databases in volumes"
    what["Library/Caches/JetBrains"] = "JetBrains: also holds the local history of your files"
    what[".Trash"] = "the Trash: empty it in Finder"
    what["Movies"] = "your videos"; what["Pictures"] = "your pictures (without the Photos library)"
    what["Documents"] = "your documents"; what["Desktop"] = "your desktop"
  }
  $1 == "D" && index($3, home) == 1 { rel = substr($3, length(home) + 1); if (rel in what) print $2 "\t" $3 "\t" what[rel] }' "$WORK/sizes.txt" > "$WORK/report_only.txt"

# --- Dates of the big files and of the things in Downloads ---
print '[4/6] Large files and Downloads...'
typeset -a files
files=(${(f)"$(/usr/bin/awk -F '\t' '$1=="F" && $2>=97656' "$WORK/sizes.txt" | /usr/bin/sort -t $'\t' -k2,2nr | /usr/bin/head -250 | /usr/bin/cut -f3)"})
: > "$WORK/dates.txt"
(( ${#files} )) && print -rNn -- "$files[@]" | /usr/bin/xargs -0 /usr/bin/stat -f '%Sm%t%N' -t '%Y-%m-%d' -- 2>/dev/null >> "$WORK/dates.txt"
: > "$WORK/downloads.txt"
/usr/bin/find -x "$HOME_DIR/Downloads" -mindepth 1 -maxdepth 1 ! -name .DS_Store ! -name .localized -print0 2>/dev/null |
  /usr/bin/xargs -0 /usr/bin/stat -f '%HT%t%Sm%t%Sf%t%N' -t '%Y-%m-%d' -- 2>/dev/null >> "$WORK/downloads.txt"

# --- Apps with the date they were last opened (from Spotlight) ---
print '[5/6] Apps, games, login items...'
typeset -a apps
apps=(/Applications/*.app(N/) "$HOME_DIR"/Applications/*.app(N/))
: > "$WORK/apps.txt"
if (( ${#apps} )); then
  # mdls prints the values of all apps in a row, separated by NUL, attributes in alphabetical order.
  values=("${(@0)$(/usr/bin/mdls -raw -nullMarker '' -name kMDItemCFBundleIdentifier -name kMDItemLastUsedDate -name kMDItemVersion -- "$apps[@]" 2>/dev/null)}")
  for (( i = 1; i <= ${#apps}; i++ )); do
    if (( ${#values} >= ${#apps} * 3 )); then print -r -- "$apps[i]"$'\t'"${values[3*i-2]}"$'\t'"${${values[3*i-1]}%% *}"$'\t'"${values[3*i]}"; else print -r -- "$apps[i]"$'\t\t\t'; fi
  done > "$WORK/apps.txt"
fi
: > "$WORK/steam.txt"
for one in "$L/Application Support/Steam/steamapps"/appmanifest_*.acf(N); do
  /usr/bin/awk -F '"' '$2=="name"{n=$4} $2=="SizeOnDisk"{s=$4} $2=="LastPlayed"{p=$4} END{print n "\t" s "\t" p}' "$one"
done >> "$WORK/steam.txt"
print -rl -- "$L"/LaunchAgents/*.plist(N:t) > "$WORK/agents_mine.txt"
print -rl -- /Library/LaunchAgents/*.plist(N:t) /Library/LaunchDaemons/*.plist(N:t) > "$WORK/agents_all.txt"
/bin/ps -axww -o rss=,comm= | /usr/bin/awk '{kb=$1; sub(/^ *[0-9]+ +/, ""); if (match($0, /\/[^\/]+\.app\//)) $0 = substr($0, RSTART+1, RLENGTH-6); else sub(/^.*\//, ""); m[$0]+=kb; c[$0]++} END {for (n in m) print m[n] "\t" c[n] "\t" n}' | /usr/bin/sort -rn | /usr/bin/head -25 > "$WORK/processes.txt"

# --- Report ---
print '[6/6] Writing the report...'
print -rl -- "$INCOMPLETE[@]" > "$WORK/incomplete.txt"
print -rl -- "$NOT_MEASURED[@]" > "$WORK/not_measured.txt"
REPORT=$OUT_DIR/report.json
/usr/bin/sort -t $'\t' -k2,2nr "$WORK/sizes.txt" > "$WORK/sorted.txt"
raw=()
for one in hardware disk snapshots sorted known adobe report_only dates downloads apps steam agents_mine agents_all processes incomplete not_measured; do raw+=(--rawfile $one "$WORK/$one.txt"); done
$JQ -n "$raw[@]" --arg generated "$(now)" --arg macos "$(/usr/bin/sw_vers -productVersion)" --arg home "$HOME_DIR" --arg temp "$TEMP_DIR" --arg adobe_dir "$ADOBE_DIR" --argjson seconds $(( EPOCHSECONDS - START )) '
  def lines: split("\n") | map(select(. != ""));
  def rows: lines | map(split("\t"));
  def mb: (tonumber * 1024 / 1000000) | if . >= 10 then round else (. * 10 | round / 10) end;
  def gb: (tonumber * 1024 / 1000000000 * 10 | round) / 10;
  ($hardware | lines) as $hw | ($disk | lines) as $dk
  | ($sorted | rows) as $all
  | ($all | map(select(.[0] == "D") | {(.[2]): .[1]}) | add // {}) as $dirs
  | ($all | map(select(.[0] == "F") | {(.[2]): .[1]}) | add // {}) as $files
  | ($dates | rows | map({(.[1]): .[0]}) | add // {}) as $when
  | { generated: $generated, scanSeconds: $seconds, sizes: "decimal, space on the disk; an estimate (clones share space)",
      system: { macos: $macos, chip: ($hw[0] // ""), memoryGB: (($hw[1] // "0" | tonumber) / 1073741824 | round), diskGB: ($dk[0] // "0" | gb), freeGB: ($dk[1] // "0" | gb),
        timeMachineSnapshots: ($snapshots | lines | map(select(startswith("com.apple.TimeMachine.")))) },
      folders: { home: $home, temp: $temp, downloads: ($home + "/Downloads"), notMeasured: ($not_measured | lines), incomplete: ($incomplete | lines) },
      knownPlaces: ($known | rows | map({rating: .[0], group: .[1], mb: (.[2] | mb), p: .[3]}) | sort_by(-.mb)),
      reportOnly: ($report_only | rows | map({mb: (.[0] | mb), p: .[1], what: .[2]}) | sort_by(-.mb)),
      adobeLeftovers: ($adobe | rows | if length == 0 then null else .[0] | {p: $adobe_dir, mb: (.[0] | mb), packages: (.[1] | tonumber), olderThan30Days: {mb: (.[2] | mb), packages: (.[3] | tonumber)}} end),
      dirs: ($all | map(select(.[0] == "D" and (.[1] | tonumber) >= 24414) | {p: .[2], mb: (.[1] | mb)})),
      bigFiles: ($all | map(select(.[0] == "F" and (.[1] | tonumber) >= 97656) | {p: .[2], mb: (.[1] | mb), modified: ($when[.[2]] // "")}) | .[:250]),
      downloads: ($downloads | rows | map(.[3] as $p | {name: ($p | split("/") | last), dir: (.[0] == "Directory"), online: (.[2] | contains("dataless")), modified: .[1], mb: (($dirs[$p] // $files[$p] // "0") | mb)}) | sort_by(-.mb)),
      apps: ($apps | rows | map({name: (.[0] | split("/") | last | rtrimstr(".app")), p: .[0], id: .[1], lastOpened: .[2], ver: .[3], mb: (($dirs[.[0]] // "0") | mb)}) | sort_by(-.mb)),
      steamGames: ($steam | rows | map({name: .[0], gb: ((.[1] // "0" | tonumber? // 0) / 100000000 | round / 10), lastPlayed: ((.[2] // "0" | tonumber? // 0) | if . > 0 then strftime("%Y-%m-%d") else "never/unknown" end)})),
      startup: { mine: ($agents_mine | lines), allUsers: ($agents_all | lines) },
      topProcesses: ($processes | rows | map({name: .[2], count: (.[1] | tonumber), mb: (.[0] | mb)})) }' > "$REPORT" || { print 'The report could not be written.'; exit 1 }

# --- Summary ---
$JQ -r '
  def pad($n): tostring | if length < $n then (" " * ($n - length)) + . else . end;
  def size: if .mb >= 1000 then "\((.mb / 100 | round) / 10) GB" else "\(.mb) MB" end | pad(9);
  def short($h): if startswith($h) then "~" + .[($h | length):] else . end;
  def clean: gsub("[\\x00-\\x1f\\x7f-\\x9f]"; "?");
  def part($t): "", "=== \($t) ===";
  .folders.home as $h
  | part("This Mac"),
    "  macOS \(.system.macos), \(.system.chip), \(.system.memoryGB) GB memory",
    "  Disk \(.system.diskGB) GB, free \(.system.freeGB) GB. Local Time Machine snapshots: \(.system.timeMachineSnapshots | length)",
    (if (.folders.incomplete | length) > 0 then "  NOT COMPLETE (time limit), real sizes are bigger: \(.folders.incomplete | map(short($h)) | join(", "))" else empty end),
    "  Not measured: \(.folders.notMeasured | map(short($h)) | join(", "))",
    part("Known places, by group (A caches, C Xcode, D costs something)"),
    (.knownPlaces | group_by(.group)[] | "  \(.[0].group): \((map(.mb) | add) / 100 | round / 10) GB in \(length) places"),
    (.knownPlaces[:40][] | "  \(size)  [\(.group), \(.rating)] \(.p | short($h) | clean)"),
    (if .adobeLeftovers then part("Old installation packages of Adobe"),
      "  \(.adobeLeftovers | size)  \(.adobeLeftovers.p): \(.adobeLeftovers.packages) packages",
      "  \(.adobeLeftovers.olderThan30Days | size)  of it older than 30 days: \(.adobeLeftovers.olderThan30Days.packages) packages (plan: system.adobeLeftovers, needs the password)" else empty end),
    part("Look at these yourself (the script never touches them)"),
    (.reportOnly[] | "  \(size)  \(.p | short($h) | clean): \(.what)"),
    part("Downloads, the 25 biggest"),
    (.downloads[:25][] | "  \(size)  \(.modified)  \(.name | clean)\(if .dir then "/" else "" end)\(if .online then "  (only in the cloud)" else "" end)"),
    part("Large files, the 25 biggest"),
    (.bigFiles[:25][] | "  \(size)  \(.modified)  \(.p | short($h) | clean)"),
    part("Biggest folders"),
    (.dirs[:40][] | "  \(size)  \(.p | short($h) | clean)"),
    part("Apps, the 25 biggest, with the day they were last opened"),
    (.apps[:25][] | "  \(size)  \(if .lastOpened == "" then "unknown   " else .lastOpened end)  \(.name | clean)"),
    (if (.steamGames | length) > 0 then part("Steam games"), (.steamGames[] | "  \(.gb) GB  \(.lastPlayed)  \(.name | clean)") else empty end),
    part("Programs that start by themselves"),
    "  yours: \(.startup.mine | join(", ") | clean)", "  for all users: \(.startup.allUsers | join(", ") | clean)"' "$REPORT"
print
print -r -- "Done in $(( EPOCHSECONDS - START )) s. Report: $REPORT"
print 'The report lists names of your files. Nothing was changed.'
