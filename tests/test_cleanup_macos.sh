#!/bin/zsh -f
# Tests for the functions in the macOS cleanup.sh (no sudo, nothing to install).
# Run: /bin/zsh -f tests/test_cleanup_macos.sh
# cleanup.sh and scan.sh are never run: cleanup.sh is only loaded, and its main part starts only when it is run.
# Files are created and deleted only inside one random folder in the temp folder, which plays a whole computer.
# Real system paths are only given to functions that return a verdict.
emulate -R zsh
setopt extended_glob no_nomatch
HERE=${0:A:h}
SKILL=$HERE/../skills/macos-disk-cleanup
TARGET=${CLEANUP_UNDER_TEST:-$SKILL/scripts/cleanup.sh}
source "$TARGET" || exit 1
typeset -i PASSED=0 FAILED=0
START=$EPOCHREALTIME

report() { if (( $2 )); then (( PASSED++ )); print -r -- "PASS  $1"; else (( FAILED++ )); print -r -- "FAIL  $1  ${3:-}"; fi }
# check NAME CONDITION...: passes when the command returns 0
check() { local name=$1; shift; if "$@"; then report "$name" 1; else report "$name" 0 "[$*]"; fi }
same() { local name=$1; if [[ "$2" == "$3" ]]; then report "$name" 1; else report "$name" 0 "got [$2] expected [$3]"; fi }
like() { local name=$1; if [[ "$2" == ${~3} ]]; then report "$name" 1; else report "$name" 0 "got [$2] expected like [$3]"; fi }
there() { [[ -e "$1" || -L "$1" ]] }
gone() { ! there "$1" }

# ------------------------------------------------------------
#  A made-up computer
# ------------------------------------------------------------
ROOT=$(/usr/bin/mktemp -d "$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)kawka-cleanup-test.XXXXXXXX") || exit 1
ROOT=$(/bin/realpath "$ROOT")
[[ "$ROOT" == /private/var/folders/*/kawka-cleanup-test.???????? && -d "$ROOT" && -O "$ROOT" ]] || { print -r -- "unexpected test folder: $ROOT"; exit 1 }
zmodload zsh/system
MAIN_PID=$sysparams[pid]
finish() {
  # Child processes inherit this trap; only the test itself may clean up.
  (( sysparams[pid] == MAIN_PID )) || return 0
  # Only the folder made above: its name was checked and it belongs to this user.
  [[ "$ROOT" == /private/var/folders/*/kawka-cleanup-test.???????? ]] && /bin/rm -rfx -- "$ROOT"
}
trap finish EXIT
trap 'exit 130' INT TERM

export HOME=$ROOT/users/anna
T=$ROOT/tmp SCRIPTS=$HOME/DiskCleanup APPS=$ROOT/apps
LIB=$HOME/Library CACHES=$HOME/Library/Caches SUPPORT="$HOME/Library/Application Support" DL=$HOME/Downloads
OUT=$ROOT/outside
put() { local one; for one in "$@"; do [[ -d "${one:h}" ]] || /bin/mkdir -p -- "${one:h}"; print -r -- "content of ${one:t}" > "$one"; done }
/bin/mkdir -p "$T" "$SCRIPTS" "$APPS" "$DL" "$OUT" "$HOME"/{Documents,Desktop,Pictures,Movies,Music,Herd/site,.ssh,.gnupg,.config,.claude} \
  "$LIB"/{Mail,Messages,Keychains,CloudStorage,'Mobile Documents',Preferences} "$SUPPORT"/{Claude,Herd,MobileSync} "$HOME/Dropbox" \
  "$LIB/Developer/Xcode/Archives" "$LIB/Developer/CoreSimulator/Devices" "$ROOT/users/bob/Library/Caches/pip"
put "$OUT/precious.txt" "$SCRIPTS/cleanup.sh" "$HOME/Documents/letter.txt" "$CACHES/pip/a" "$CACHES/Homebrew/b"
LOG_FILE=$SCRIPTS/cleanup_log.txt
check 'the protected folders are worked out' build_context "$HOME" "$T" "$SCRIPTS" "$APPS"

refused() { # name, path, mode, expected reason
  if check_path "$2" "$3"; then report "refused: $1" 0 'it was ALLOWED'; else like "refused: $1" "$V_WHY" "*$4*"; fi
}
allowed() { if check_path "$2" "$3"; then report "allowed: $1" 1; else report "allowed: $1" 0 "$V_WHY"; fi }

# --- how the path is written ---
refused 'empty' '' Whole 'empty path'
refused 'only spaces' '   ' Whole 'empty path'
refused 'relative' 'Library/Caches/pip' Whole 'not a full path'
refused 'leading dash' '-rf' Whole 'not a full path'
refused 'unexpanded ~user' '~root/x' Whole 'not a full path'
refused '..' "$CACHES/pip/../../../Documents" Whole '".."'
refused '.. at the end' "$CACHES/pip/.." Contents '".."'
refused '.' "$CACHES/./pip" Whole '"."'
refused 'star' "$DL/*.dmg" Whole 'wildcard'
refused 'question mark' "$DL/a?.dmg" Whole 'wildcard'
refused 'backslash' "$DL/a\\b" Whole 'backslash'
refused 'line break' "$DL/a"$'\n'"b" Whole 'control character'
refused 'escape character' "$DL/a"$'\e'"[2J" Whole 'control character'
refused 'command in the path' "$DL/\$(id)" Whole '$ sign'
refused 'unknown variable' '$USER/Library/Caches/pip' Whole '$ sign'
refused 'unknown mode' "$CACHES/pip" All 'unknown mode'
refused 'mode in lower case' "$CACHES/pip" whole 'unknown mode'
expand_home '~/Library'; same '~ is the home folder' "$REPLY" "$HOME/Library"
expand_home '$HOME/Library'; same '$HOME is the home folder' "$REPLY" "$HOME/Library"
expand_home '$HOMEx/Library'; same '$HOMEx is left alone' "$REPLY" '$HOMEx/Library'
expand_home '~bob/Library'; same '~bob is left alone' "$REPLY" '~bob/Library'

# --- system, other disks, other people ---
refused 'root of the disk' / Contents 'root of the disk'
refused 'many slashes' /// Contents 'root of the disk'
for p in /System/Library/Caches /Library/Caches /usr/local /opt/homebrew /Applications/Some.app /bin; do refused "$p" "$p" Whole 'a system folder'; done
refused '/Volumes' /Volumes/Backup/x Whole 'a system folder or another disk'
refused 'home through /System/Volumes/Data' "/System/Volumes/Data$HOME/Library/Caches/pip" Whole 'a system folder'
refused '/tmp is /private/tmp' /tmp/something Whole '/private'
refused '/private/tmp' /private/tmp/something Whole '/private'
refused '/TMP in capitals' /TMP/something Whole '/private'
refused '/var is /private/var' /var/db/x Whole '/private'
refused '/etc is /private/etc' /etc/hosts Whole '/private'
refused '/Users/someone' /Users/someone-else/Library/Caches/pip Whole 'another user'
refused 'another user next to mine' "$ROOT/users/bob/Library/Caches/pip" Whole 'another user'
refused 'the folder of all users' "$ROOT/users" Contents '*'
refused 'my whole home' "$HOME" Contents 'contains a protected'
refused 'Library' "$LIB" Contents 'contains a protected'
refused 'all of Caches' "$CACHES" Contents 'contains a protected'

# --- personal and protected folders ---
for p in Documents Desktop Pictures Movies Music Herd .ssh .gnupg .config .claude Dropbox OneDrive 'Google Drive' .Trash \
  Library/Mail Library/Messages Library/Keychains Library/CloudStorage 'Library/Mobile Documents' Library/Preferences 'Library/Group Containers' \
  'Library/Application Support/Herd' 'Library/Application Support/Claude' 'Library/Application Support/MobileSync' \
  Library/Developer/Xcode/Archives Library/Developer/CoreSimulator/Devices Library/Caches/com.anthropic.claudefordesktop; do
  refused "~/$p" "$HOME/$p/Cache" Whole 'protected folder'
done
refused 'personal folder itself' "$HOME/Documents" Contents 'protected folder'
refused 'cache of the Dropbox app' "$SUPPORT/Dropbox/GPUCache" Contents 'synchronised with a cloud'
refused 'Claude logs' "$LIB/Logs/Claude" Contents 'Claude folder'
refused 'Claude updates' "$CACHES/com.anthropic.claudefordesktop.ShipIt" Whole 'Claude folder'
refused 'ordinary folder at home' "$HOME/Projects" Whole 'not on the list'
refused 'Library/Containers' "$LIB/Containers/com.example.app/Data" Contents 'not on the list'
refused 'JetBrains (it holds the local history)' "$CACHES/JetBrains" Contents 'not on the list'
refused 'token of huggingface' "$HOME/.cache/huggingface" Contents 'not on the list'
refused 'all of .cache' "$HOME/.cache" Contents 'main folder'
refused 'cache of macOS' "$CACHES/com.apple.Safari" Contents 'belongs to macOS'
refused 'almost the right name' "$CACHES/pip2" Contents 'not on the list'
refused 'app folder itself' "$SUPPORT/Slack" Contents 'not on the list'
refused 'site data of a browser' "$SUPPORT/Google/Chrome/Default/IndexedDB" Contents 'not on the list'
refused 'the folder of this script' "$SCRIPTS" Whole 'folder this script runs from'
refused 'a file of this script' "$SCRIPTS/plan.json" Whole 'folder this script runs from'

# --- tricky spellings (a Mac disk does not see capitals or the form of accents) ---
refused 'DOCUMENTS in capitals' "$HOME/DOCUMENTS/x" Whole 'protected folder'
refused 'trailing slash' "$HOME/Documents/" Contents 'protected folder'
refused 'double slashes' "$HOME//Documents//x" Whole 'protected folder'
refused 'home in capitals' "${(U)HOME}/documents" Contents '*'
nfd=$'Zdje\u0328cia' nfc=$'Zdj\u0119cia'
/bin/mkdir -p "$HOME/$nfd"
fold "$HOME/$nfc"; G_TREES+=("$REPLY")
refused 'accents: other form than on the disk' "$HOME/$nfd/x" Whole 'protected folder'
refused 'accents: same form as in the list' "$HOME/$nfc" Contents 'protected folder'
put "$DL/$nfd.dmg"
allowed 'accents: file in Downloads in the other form' "$DL/$nfc.dmg" Whole
same 'accents: the real name is used' "$V_PATH" "$DL/$nfd.dmg"
allowed 'capitals: known cache' "$HOME/library/CACHES/PIP" Contents
same 'capitals: the real name is used' "$V_PATH" "$CACHES/pip"
allowed 'trailing slash on a cache' "$CACHES/pip/" Contents

# --- links ---
ln -s "$OUT" "$CACHES/Yarn"
ln -s "$OUT" "$DL/link"
ln -s "$OUT/precious.txt" "$DL/link.dmg"
put "$OUT/pip/x"
ln -s "$OUT" "$HOME/.cache"
refused 'the cache is a link' "$CACHES/Yarn" Contents 'symbolic link'
refused 'a folder above is a link' "$HOME/.cache/pip" Contents 'symbolic link'
refused 'link in Downloads' "$DL/link" Whole 'symbolic link'
refused 'through a link in Downloads' "$DL/link/precious.txt" Whole 'symbolic link'
refused 'link to a file' "$DL/link.dmg" Whole 'symbolic link'
refused 'path through a file' "$CACHES/pip/a/b" Whole 'through a file'
/bin/rm -- "$HOME/.cache" "$CACHES/Yarn"

# --- Downloads and what is hidden inside ---
put "$DL/setup.dmg" "$DL/name with [brackets] & spaces.zip" "$DL/-rf" "$DL/repo/deep/er/.git/HEAD" "$DL/worktree/.git" "$DL/copy/Home/.ssh/id" \
  "$DL/old mac/Family.photoslibrary/x" "$DL/unpacked/.claude/settings.json" "$DL/web/node_modules/claude-code/index.js" "$DL/cloudy/Dropbox/x" "$DL/film/My.FCPBUNDLE/x"
allowed 'named file in Downloads' "$DL/setup.dmg" Whole
allowed 'brackets, & and spaces' "$DL/name with [brackets] & spaces.zip" Whole
allowed 'name that starts with a dash' "$DL/-rf" Whole
refused 'all of Downloads' "$DL" Contents 'main folder'
refused 'Downloads, Whole' "$DL" Whole 'main folder'
refused 'folder in Downloads, Contents' "$DL/repo" Contents 'mode Whole'
refused '.git deep inside' "$DL/repo" Whole 'protected folder: .git'
refused 'a .git file (worktree)' "$DL/worktree" Whole 'project with a .git'
refused 'below a .git project' "$DL/repo/deep/er/build.zip" Whole 'project with a .git'
refused '.ssh deep inside' "$DL/copy" Whole 'protected folder: .ssh'
refused 'photo library inside' "$DL/old mac" Whole 'photo library'
refused 'video project inside, capitals' "$DL/film" Whole 'media library'
refused 'Claude folder inside' "$DL/unpacked" Whole 'Claude folder'
refused 'cloud folder inside' "$DL/cloudy" Whole 'synchronised with a cloud'
allowed 'a package called claude-code in node_modules' "$DL/web" Whole
put "$DL/locked/inner/x"; /bin/chmod 000 "$DL/locked/inner"
refused 'a part cannot be read' "$DL/locked" Whole 'cannot be read'
/bin/chmod 755 "$DL/locked/inner"
/usr/bin/mkfifo "$DL/pipe"
refused 'not a normal file' "$DL/pipe" Whole 'not a normal file'
G_MOUNTS+=("${(L)DL}/web/disk"); refused 'a disk mounted inside' "$DL/web" Whole 'mounted inside'; G_MOUNTS[-1]=()
keep_devices=("$G_DEVICES[@]"); G_DEVICES=(1); refused 'on another disk' "$DL/setup.dmg" Whole 'another disk'; G_DEVICES=("$keep_devices[@]")
G_READY=0; refused 'nothing is known about the computer' "$DL/setup.dmg" Whole 'not known'; G_READY=1

# --- allowed places: every row of the catalogue ---
for p in 'Library/Caches/Google/Chrome/Default/Cache' 'Library/Application Support/Google/Chrome/Profile 1/Service Worker/CacheStorage' \
  'Library/Application Support/BraveSoftware/Brave-Browser/Default/GPUCache' 'Library/Caches/Firefox/Profiles/ab.default/cache2' \
  'Library/Application Support/discord/Code Cache' 'Library/Application Support/Slack/Partitions/x/Cache' 'Library/Application Support/Code/CachedData' \
  'Library/Application Support/Steam/config/htmlcache' Library/Caches/com.spotify.client 'Library/Application Support/Spotify/PersistentCache' \
  Library/Containers/com.microsoft.teams2/Data/Library/Caches Library/Caches/com.github.GitHubClient.ShipIt Library/Caches/notion-updater \
  Library/Caches/Homebrew Library/Caches/ms-playwright Library/Logs/DiagnosticReports Library/Logs .npm/_cacache .cache/puppeteer .cache/huggingface/hub .gradle/caches \
  Library/Developer/Xcode/DerivedData 'Library/Developer/Xcode/iOS DeviceSupport' Library/Developer/CoreSimulator/Caches Library/Caches/com.apple.dt.Xcode \
  'Library/Application Support/Adobe/Common/Media Cache Files'; do allowed "~/$p" "$HOME/$p" Contents; done
# iOS has a program file called MobileSync. The folder of that name holds the backups of an iPhone.
SUPPORT_FILES="$LIB/Developer/Xcode/iOS DeviceSupport" IPHONE="$LIB/Developer/Xcode/iOS DeviceSupport/iPhone15,5 27.3 (24C69)"
put "$IPHONE/Symbols/PrivateFrameworks/MobileSync.framework/MobileSync" "$IPHONE/Info.plist"
allowed 'iPhone files of Xcode with a file called MobileSync' "$SUPPORT_FILES" Contents
allowed 'the iPhone files of one iOS version' "$IPHONE" Whole
put "$IPHONE/deep/MobileSync/Backup/x"
refused 'a folder called MobileSync deep inside' "$SUPPORT_FILES" Contents 'contains a backup'
refused 'a folder called MobileSync inside one iOS version' "$IPHONE" Whole 'contains a backup'
/bin/mv "$IPHONE/deep/MobileSync" "$OUT/MobileSync"; ln -s "$OUT/MobileSync" "$IPHONE/deep/mobilesync"
refused 'a link called MobileSync deep inside' "$SUPPORT_FILES" Contents 'contains a backup'
/bin/rm "$IPHONE/deep/mobilesync"; put "$IPHONE/deep/MobileSync"
refused 'a file called MobileSync in another folder' "$SUPPORT_FILES" Contents 'contains a backup'
/bin/mv "$IPHONE/deep" "$ROOT/deep-used"
put "$IPHONE/MobileSync.framework/MobileSync/Backup/x"
refused 'a folder called MobileSync in a framework' "$SUPPORT_FILES" Contents 'contains a backup'
/bin/mv "$IPHONE/MobileSync.framework" "$ROOT/framework-used"
put "$DL/archive/MobileSync.framework/MobileSync"
refused 'the same program file outside Xcode' "$DL/archive" Whole 'contains a backup'; /bin/mv "$DL/archive" "$ROOT/archive-used"
put "$DL/xcode-copy/Library/Developer/Xcode/iOS DeviceSupport/iPhone/MobileSync.framework/MobileSync"
refused 'a copy of the Xcode folder in Downloads' "$DL/xcode-copy" Whole 'contains a backup'; /bin/mv "$DL/xcode-copy" "$ROOT/xcode-copy-used"
put "$DL/MobileSync"; refused 'a file called MobileSync in Downloads' "$DL/MobileSync" Whole 'a backup'; /bin/mv "$DL/MobileSync" "$ROOT/mobilesync-used"
refused 'Logs, Whole' "$LIB/Logs" Whole 'main folder'
refused 'DerivedData, Whole' "$LIB/Developer/Xcode/DerivedData" Whole 'mode Contents'
allowed 'the temp folder' "$T" Contents
refused 'the temp folder, Whole' "$T" Whole 'main folder'
refused 'Claude in the temp folder' "$T/claude-501/x" Whole 'Claude folder'
refused 'file with mode Contents' "$CACHES/pip/a" Contents 'needs a folder'
allowed 'missing cache' "$CACHES/go-build" Contents
same 'missing cache is reported as missing' "$V_EXISTS" 0
# A user who is called Claude can still clean, and Claude's folders stay protected.
/bin/mkdir -p "$ROOT/users/claude/Library/Caches/pip" "$ROOT/users/claude/.claude"
( build_context "$ROOT/users/claude" "$T" "$SCRIPTS" "$APPS" && check_path "$ROOT/users/claude/Library/Caches/pip" Contents ); check 'a user called claude can clean' test $? = 0
( build_context "$ROOT/users/claude" "$T" "$SCRIPTS" "$APPS"; ! check_path "$ROOT/users/claude/.claude/x" Whole ); check 'the .claude folder of that user is protected' test $? = 0
# Dropbox somewhere else, found in its own settings
print -r -- "{\"personal\":{\"path\":\"$DL/My Box\"}}" > "$ROOT/info.json"
/bin/mkdir -p "$HOME/.dropbox" "$DL/My Box"; /bin/cp "$ROOT/info.json" "$HOME/.dropbox/info.json"
( build_context "$HOME" "$T" "$SCRIPTS" "$APPS"; check_path "$DL/My Box/x.zip" Whole; [[ "$V_WHY" == *'protected folder'* ]] ); check 'Dropbox folder from its settings is protected' test $? = 0
print -r -- '{broken' > "$HOME/.dropbox/info.json"
( ! build_context "$HOME" "$T" "$SCRIPTS" "$APPS" ); check 'Dropbox settings that cannot be read: nothing is cleaned' test $? = 0
/bin/rm -- "$HOME/.dropbox/info.json"

# ------------------------------------------------------------
#  Deleting
# ------------------------------------------------------------
functions -c load_running real_load_running
load_running() { RUNNING=(finder ' 1'); RUNNING_MAIN=(); return 0 }   # the real ones are tested at the end
items_of() { check_path "$1" "$2" && removable_items "$2" ${3:-0} ${4:-$EPOCHSECONDS} }
remove_all() { local id; item_info "${ITEMS[1]:h}"; id=$ITEM[id]; remove_items "$V_PATH" "$id" "$ITEMS[@]" }

put "$CACHES/Yarn/v6/a" "$CACHES/Yarn/.hidden" "$CACHES/Yarn/a]b[c \"q\" '\$x' \`y\`" "$CACHES/Yarn/-rf" "$CACHES/Yarn/$nfd"
ln -s "$OUT" "$CACHES/Yarn/v6/link"; ln -s "$OUT" "$CACHES/Yarn/toplink"; ln -s "$OUT/precious.txt" "$CACHES/Yarn/filelink"
items_of "$CACHES/Yarn" Contents; same 'all items are listed, hidden ones too' ${#ITEMS} 7
remove_all; like 'cache removed' "$REPLY" '  removed: *\(items: 7\)'
check 'the folder itself stays' test -d "$CACHES/Yarn"
same 'nothing is left in it' "$(/bin/ls -A "$CACHES/Yarn")" ''
check 'the target of the links survives' test -f "$OUT/precious.txt"
check 'the folder the links point to survives' test -f "$OUT/pip/x"

# The folder is swapped for a link after the list was made.
put "$CACHES/Yarn/precious.txt"; items_of "$CACHES/Yarn" Contents
item_info "$CACHES/Yarn"; id=$ITEM[id]
/bin/mv "$CACHES/Yarn" "$ROOT/moved"; ln -s "$OUT" "$CACHES/Yarn"
remove_items "$V_PATH" "$id" "$ITEMS[@]"; like 'swapped for a link: refused' "$REPLY" '*REFUSED*'
check 'swapped for a link: the target survives' test -f "$OUT/precious.txt"
/bin/rm -- "$CACHES/Yarn"; /bin/mkdir "$CACHES/Yarn"; put "$CACHES/Yarn/precious.txt"
remove_items "$V_PATH" "$id" "$ITEMS[@]"; like 'swapped for another folder: refused' "$REPLY" '*REFUSED*'
check 'swapped for another folder: its file survives' test -f "$CACHES/Yarn/precious.txt"
remove_inside "$CACHES" "$id" '../x'; same 'a name with a slash is not passed to rm' $? 3

# "removed" only after checking
put "$CACHES/Yarn/locked file"; /usr/bin/chflags uchg "$CACHES/Yarn/locked file"
items_of "$CACHES/Yarn" Contents; remove_all
like 'locked file: not reported as removed' "$REPLY" '*NOT fully removed*1 of 2 items*Full Disk Access*'
/usr/bin/chflags nouchg "$CACHES/Yarn/locked file"

# A file that a program has open stays.
put "$CACHES/Yarn/open/file" "$CACHES/Yarn/closed"
exec {fd}<"$CACHES/Yarn/open/file"
check 'open files can be listed' load_open_files
check 'the open test file is in the real list' is_open "$CACHES/Yarn/open/file"
# From here on only the files of this test: the full list is slow on a busy Mac.
list_open_files() { /usr/sbin/lsof -w -n -P -p $$ -F n 2>/dev/null }
load_open_files
items_of "$CACHES/Yarn" Contents; check 'an open file stays' test -z "${(@M)ITEMS:#*/open}"
check 'a closed file goes' test -n "${(@M)ITEMS:#*/closed}"
items_of "$CACHES/Yarn" Whole; same 'Whole with an open file inside: nothing goes' ${#ITEMS} 0
exec {fd}<&-; OPEN_FILES=()

# --- age: the clock is moved forward, because the creation date cannot be set back ---
later=$(( EPOCHSECONDS + 10 * 86400 )); strftime -s young '%Y%m%d%H%M' $(( later - 86400 ))
put "$T/old/deep/file" "$T/old file" "$T/young/deep/file" "$T/young file" "$T/claude-501/x" "$T/com.apple.thing/x" "$T/project/.git/HEAD" "$T/remotion-webpack-bundle-x/a.js" "$T/blocked/in/x" "$T/a: b/x" "$T/app/deep/com.apple.thing/x" "$T/app2/Com.Apple.Thing" "$T/$nfd git/.git/HEAD" "$T/$nfd new/x" "$T/$nfd old/x"
/usr/bin/touch -t $young "$T/$nfd new/x" "$T/young/deep/file" "$T/young file"; /bin/chmod 000 "$T/blocked/in"
zmodload zsh/net/socket; ( builtin cd -q "$T"; /bin/mkdir sock; zsocket -l sock/s )
min_age_days '' temp; same 'temp folder: at least 2 days' "$REPLY" 2
min_age_days 1 temp; same 'temp folder: 1 is raised to 2' "$REPLY" 2
min_age_days 30 temp; same 'temp folder: 30 stays 30' "$REPLY" 30
min_age_days 09 tree; same '09 is nine' "$REPLY" 9
for p in bad -1 1.5; do min_age_days $p tree; same "age $p is refused" "$REPLY" -1; done
for p in 3651 25000 99999 999999 99999999999999999999 big; do min_age_days $p tree; same "age $p is too much" "$REPLY" -2; done
min_age_days 3650 tree; same 'age 3650 is accepted' "$REPLY" 3650
items_of "$T" Contents 2; same 'nothing new is removed from the temp folder' ${#ITEMS} 0
items_of "$T" Contents 2 $later
same 'only old items, never claude, .git, sockets or unreadable ones' "${(j:|:)${(@o)ITEMS#$T/}}" "a: b|old|old file|remotion-webpack-bundle-x|$nfd old"
/bin/chmod 755 "$T/blocked/in"
items_of "$T/remotion-webpack-bundle-x" Whole 2; same 'new Remotion bundle stays' ${#ITEMS} 0
items_of "$T/remotion-webpack-bundle-x" Whole 2 $later; same 'old Remotion bundle goes' ${#ITEMS} 1
items_of "$T/young" Whole 2 $later; same 'one new file keeps the whole folder' ${#ITEMS} 0
( build_context "$HOME" "$T" "$T/old/deep" "$APPS"; items_of "$T" Contents 2 $later; (( ${#ITEMS} && ! ${ITEMS[(Ie)$T/old]} )) ); check 'the folder of this script stays when it lies in the temp folder' test $? = 0

refused 'macOS folder deep in the temp folder' "$T/app/deep/com.apple.thing/x" Whole 'belongs to macOS'
# The check itself fails: nothing may go.
items_of "$T" Contents 25000; same 'a date that find cannot read: nothing goes' ${#ITEMS} 0
items_of "$T" Contents 99999; same 'a date before the calendar of find: nothing goes' ${#ITEMS} 0
functions -c find_tree real_find_tree 2>/dev/null
for p in '137:' '1:' '2:' '1:find: something else' "1:find: $T/not there: Permission denied" "0:find: strange"; do
  find_tree() { [[ -n "${p#*:}" ]] && print -r -- "${p#*:}" >&2; return ${p%%:*} }
  items_of "$T" Contents 2 $later; same "find ends with [${p//$T/T}]: nothing goes" ${#ITEMS} 0
  check "find ends with [${p//$T/T}]: the reason is given" test -n "${KEPT_WHY:-}"
done
find_tree() { print -rN -- "$T/old"; print -r -- "find: $T/old file: Permission denied" >&2; return 1 }
items_of "$T" Contents 2 $later; same 'an error about one item keeps that item' "${ITEMS[(Ie)$T/old file]}" 0
check 'and the others may go' test "${ITEMS[(Ie)$T/a: b]}" -gt 0
unfunction find_tree; functions -c real_find_tree find_tree 2>/dev/null

# --- open files with odd names; the real lsof prints some of them in its own way ---
odd=('Tool (1).dmg' 'Tool [1].dmg' '#tool.dmg' 'a^tool.dmg' 'x^Atool.dmg' "$nfd tool.dmg" "$nfc other tool.dmg" $'two\nlines.dmg' 'back\slash.dmg' 'back\new.dmg' $'tab\there.dmg' '~tool|<1>.dmg')
fds=(); /bin/mkdir -p "$CACHES/deno"
for p in "$odd[@]"; do print x > "$CACHES/deno/$p"; exec {fd}<"$CACHES/deno/$p"; fds+=($fd); done
print x > "$CACHES/deno/closed (2).dmg"
load_open_files; items_of "$CACHES/deno" Contents
for p in "$odd[@]"; do same "open file stays: ${(V)p}" "${ITEMS[(Ie)$CACHES/deno/$p]}" 0; done
same 'only the closed one goes' "${(j:|:)${(@)ITEMS:t}}" 'closed (2).dmg'
for p in 'Tool (1).dmg' 'Tool [1].dmg' 'a#tool.dmg' '#tool.dmg' 'a^tool.dmg' "$nfd tool.dmg" '~tool|<1>.dmg'; do
  put "$DL/$p"; exec {fd}<"$DL/$p"; load_open_files
  items_of "$DL/$p" Whole; same "open file named in the plan stays: $p" ${#ITEMS} 0
  exec {fd}<&-; load_open_files; items_of "$DL/$p" Whole; same "closed again, it may go: $p" ${#ITEMS} 1
done
for fd in $fds; do exec {fd}<&-; done
functions -c list_open_files real_list_open_files 2>/dev/null
for p in 'rc137' 'n/a/b
rc0' 'n/bin/zsh
rc137' 'rc0'; do
  list_open_files() { print -r -- "${p%rc*}"; return ${p##*rc} }
  if load_open_files; then report "incomplete list of open files is refused: ${(V)p}" 0; else report "incomplete list of open files is refused: ${(V)p}" 1; fi
done
unfunction list_open_files; functions -c real_list_open_files list_open_files 2>/dev/null
OPEN_FILES=()

# --- Logs and DerivedData are judged item by item ---
put "$LIB/Logs/Claude/main.log" "$LIB/Logs/App/a.log" "$LIB/Logs/com.apple.x/a.log" "$LIB/Developer/Xcode/DerivedData/App-abc/x" "$LIB/Developer/Xcode/DerivedData/Pkg-abc/SourcePackages/checkouts/p/.git/HEAD"
items_of "$LIB/Logs" Contents; same 'Logs: without Claude and macOS' "${(j:|:)${(@)ITEMS#$LIB/Logs/}}" App
items_of "$LIB/Developer/Xcode/DerivedData" Contents; same 'DerivedData: a build with .git inside stays' "${(j:|:)${(@)ITEMS:t}}" App-abc

# --- a whole group, with the question answered by the test ---
ANSWER=1 ASKED=0 HOOK=''
ask() { (( ASKED++ )); [[ -n "$HOOK" ]] && $HOOK; return $ANSWER }
line_of() { print -r -- "E${SEP}${SEP}$1${SEP}$2${SEP}${3:-}" }
logged() { /usr/bin/tail -${2:-3} "$LOG_FILE" | /usr/bin/grep -qF -- "$1" }
group() { run_group "$@" > "$ROOT/screen.txt" 2>&1 }
put "$CACHES/pnpm/a" "$CACHES/pnpm/b"
group 'Group A' 'a note' "$(line_of '~/Library/Caches/pnpm' Contents)" "$(line_of '~/Documents' Contents)"
check 'answer no: nothing is removed' test -f "$CACHES/pnpm/a"
check 'answer no: SKIPPED in the log' logged 'SKIPPED: Group A'
check 'REFUSED with the reason in the log' logged 'REFUSED: ~/Documents - protected folder'
check 'the list shows size and number' /usr/bin/grep -q 'MB .*pnpm  (contents, items: 2)' "$ROOT/screen.txt"
ANSWER=0
add_file() { put "$CACHES/pnpm/new"; /bin/rm -- "$CACHES/pnpm/b"; put "$CACHES/pnpm/other"; /bin/mv "$CACHES/pnpm/other" "$CACHES/pnpm/b" }
HOOK=add_file; group 'Group A' '' "$(line_of '~/Library/Caches/pnpm' Contents)"
check 'answer yes: removed' gone "$CACHES/pnpm/a"
check 'what appeared during the question stays' test -f "$CACHES/pnpm/new"
check 'what was replaced during the question stays' test -f "$CACHES/pnpm/b"
swap() { /bin/mv "$CACHES/pnpm" "$ROOT/pnpm-moved"; ln -s "$OUT" "$CACHES/pnpm" }
HOOK=swap; group 'Group A' '' "$(line_of '~/Library/Caches/pnpm' Contents)"
check 'link made during the question: refused' logged 'symbolic link'
check 'link made during the question: target survives' test -f "$OUT/precious.txt"
gitify() { put "$DL/plain/.git/HEAD" }
put "$DL/plain/x"; HOOK=gitify; group 'Group B' '' "$(line_of "$DL/plain" Whole)"
check 'project made during the question: stays' test -f "$DL/plain/x"
HOOK=''; ASKED=0
group 'Group B' '' "$(line_of "$DL/no such.dmg" Whole)" "$(line_of "$DL/setup.dmg" Whole x)"
same 'nothing to remove: no question' $ASKED 0
check 'wrong age: refused' logged 'olderThanDays must be'
group 'Group B' '' "$(line_of "$DL/setup.dmg" Whole 25000)"; check 'too high age: refused, with the limit' logged 'olderThanDays may be at most 3650'
group 'Group B' '' "$(line_of "$DL/setup.dmg" Whole)" "$(line_of "$DL/-rf" Whole)"
check 'named file removed' gone "$DL/setup.dmg"
check 'file called -rf removed' gone "$DL/-rf"
put "$SUPPORT/discord/Cache/x"
load_running() { RUNNING=(discord ' 1'); return 0 }
group 'Group A' '' "$(line_of "$SUPPORT/discord/Cache" Contents)"
check 'running app: its cache stays' test -f "$SUPPORT/discord/Cache/x"
check 'running app: named in the log' logged 'discord is running'
# An app whose folder has another name than the app: the open files in that folder give it away.
put "$SUPPORT/strangename/Cache/x" "$SUPPORT/strangename/Local Storage/db"
load_running() { RUNNING=(finder ' 1'); return 0 }
functions -c load_open_files real_load_open_files
exec {fd}<"$SUPPORT/strangename/Local Storage/db"
group 'Group A' '' "$(line_of "$SUPPORT/strangename/Cache" Contents)"
check 'app with another name: its cache stays' test -f "$SUPPORT/strangename/Cache/x"
check 'app with another name: said in the log' logged 'the app of the folder strangename is running'
exec {fd}<&-
load_running() { return 1 }
group 'Group A' '' "$(line_of "$SUPPORT/discord/Cache" Contents)"
check 'unknown what runs: the cache stays' test -f "$SUPPORT/discord/Cache/x"
load_running() { RUNNING=(finder ' 1' 'adobe premiere pro 2026' ' 2'); RUNNING_MAIN=(); return 0 }
load_running; running_app 'Adobe Premiere Pro*'; same 'app name with a year' "$REPLY" 'Adobe Premiere Pro*'
running_app 'Adobe Prelude*' Finder2; same 'other app is not running' "$REPLY" ''

# Which programs count as running. The list of processes is made up here.
functions -c list_processes real_list_processes 2>/dev/null
STEAM="$SUPPORT/Steam/Steam.AppBundle/Steam/Contents/MacOS"
uses() { local shown=$1 place=$2; list_processes() { print -r -- " 77 1 $UID $PROC" }; PROC=$3; real_load_running; check_path "$place" Contents; running_app "$V_APPS[@]"; check "running: $shown" test -n "$REPLY" }
uses 'Steam from its own folder' "$SUPPORT/Steam/config/htmlcache" "$STEAM/steam_osx"
same 'Steam can be closed' "${RUNNING_MAIN[steam]:-}" ' 77'
uses 'Steam Helper' "$SUPPORT/Steam/config/htmlcache" "$STEAM/../Frameworks/Steam Helper.app/Contents/MacOS/Steam Helper"
# ps shows a program that was started by name without its folder.
uses 'xcodebuild without Xcode' "$LIB/Developer/Xcode/DerivedData" xcodebuild
uses 'xcodebuild of a beta' "$LIB/Developer/Xcode/DerivedData" /Applications/Xcode-beta.app/Contents/Developer/usr/bin/xcodebuild
uses 'VS Code' "$SUPPORT/Code/Cache" '/Applications/Visual Studio Code.app/Contents/MacOS/Electron'
uses 'VS Code Insiders' "$SUPPORT/Code - Insiders/CachedData" '/Applications/Visual Studio Code - Insiders.app/Contents/MacOS/Electron'
uses 'Discord Canary' "$SUPPORT/discordcanary/Cache" '/Applications/Discord Canary.app/Contents/MacOS/Discord Canary'
uses 'Discord PTB' "$SUPPORT/discordptb/Code Cache" '/Applications/Discord PTB.app/Contents/MacOS/Discord PTB'
uses 'Premiere under a shorter name' "$SUPPORT/Adobe/Common/Media Cache Files" '/Applications/Adobe Premiere 2026/Adobe Premiere 2026.app/Contents/MacOS/Adobe Premiere 2026'
list_processes() { print -r -- " 77 1 $UID /bin/zsh"; return 137 }
if real_load_running; then report 'incomplete list of programs is refused' 0; else report 'incomplete list of programs is refused' 1; fi
unfunction list_processes; functions -c real_list_processes list_processes 2>/dev/null

# --- duplicates ---
put "$DL/a.pdf" "$DL/b.pdf" "$DL/c.pdf"
/bin/cp "$DL/a.pdf" "$DL/a (1).pdf"; /bin/cp "$DL/a.pdf" "$DL/a (1) (1).pdf"; /bin/cp "$DL/a.pdf" "$DL/a copy.pdf"; /bin/cp "$DL/a.pdf" "$DL/a-2.pdf"
print -r -- 'content of X.pdf' > "$DL/b (1).pdf"          # same size, other content
/bin/cp "$DL/c.pdf" "$DL/lonely (1).pdf"                  # no original
ln -s "$DL/c.pdf" "$DL/c (1).pdf"
ANSWER=1; run_dedupe > "$ROOT/dupes.txt"; check 'duplicates, answer no: stay' test -f "$DL/a (1).pdf"
ANSWER=0; run_dedupe > "$ROOT/screen.txt"
for p in 'a (1).pdf' 'a (1) (1).pdf' 'a copy.pdf' 'a-2.pdf'; do check "identical copy removed: $p" gone "$DL/$p"; done
for p in a.pdf b.pdf 'b (1).pdf' 'lonely (1).pdf' 'c (1).pdf'; do check "stays: $p" there "$DL/$p"; done
/bin/cp "$DL/a.pdf" "$DL/a (1).pdf"
check 'the list names the original' /usr/bin/grep -qF 'MB  '"$DL/a (1).pdf  (same as: a.pdf)" "$ROOT/dupes.txt"
check 'the list has a total' /usr/bin/grep -q 'TOTAL: about' "$ROOT/dupes.txt"
exec {fd}<"$DL/a (1).pdf"; run_dedupe > "$ROOT/screen.txt"; exec {fd}<&-
check 'open copy stays' test -f "$DL/a (1).pdf"
check 'open copy: said in the log' logged 'a (1).pdf - it is open in a program'
open_it() { exec {fd}<"$DL/a (1).pdf" }
HOOK=open_it; run_dedupe > "$ROOT/screen.txt"; HOOK=''; exec {fd}<&-
check 'copy opened during the question stays' test -f "$DL/a (1).pdf"
load_open_files() { return 1 }; run_dedupe > "$ROOT/screen.txt"
check 'open files unknown: no copy goes' test -f "$DL/a (1).pdf"
check 'open files unknown: said in the log' logged 'cannot check which files are in use'
unfunction load_open_files; functions -c real_load_open_files load_open_files
change() { print -r -- 'content of A.pdf' > "$DL/a (1).pdf" }
HOOK=change; run_dedupe > "$ROOT/screen.txt"; check 'copy changed during the question: stays' test -f "$DL/a (1).pdf"
/bin/mv "$DL" "$ROOT/real downloads"; ln -s "$ROOT/real downloads" "$DL"
HOOK=''; run_dedupe > "$ROOT/screen.txt"; check 'Downloads is a link: refused' logged 'symbolic link'
/bin/rm -- "$DL"; /bin/mv "$ROOT/real downloads" "$DL"

# --- apps ---
app() { /bin/mkdir -p "$APPS/$1.app/Contents"; print -r -- "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>$2</string></dict></plist>" > "$APPS/$1.app/Contents/Info.plist" }
app 'Old Tool' com.example.oldtool; app Pages com.apple.Pages; app Helper com.anthropic.helper; app Herd de.beyondco.herd; app Odd '../../x'; app Busy com.example.busy
ln -s "$APPS/Old Tool.app" "$APPS/Linked.app"
# The calls are written to a file, because run_uninstall runs this function in a subshell.
move_to_trash() { print -r -- "$1" >> "$ROOT/trashed.txt"; /bin/mkdir -p "$ROOT/trash"; /bin/mv "$1" "$ROOT/trash/" }
trashed() { [[ -f "$ROOT/trashed.txt" ]] && print -r -- "$(<"$ROOT/trashed.txt")" }
app_refused() { run_uninstall "$2" > "$ROOT/screen.txt"; same "app stays: $1" "$(trashed)" ''; [[ -n "$3" ]] && check "app stays, reason: $1" /usr/bin/grep -qF -- "$3" "$ROOT/screen.txt" }
app_refused 'made by Apple' Pages 'made by Apple'
app_refused 'Claude' Helper 'Claude app'
app_refused 'Herd' Herd 'runs your sites'
app_refused 'strange identifier' Odd 'no readable app identifier'
app_refused 'a path' '../apps/Old Tool' 'not a path'
app_refused 'full path' "$APPS/Old Tool.app" 'not a path'
app_refused 'part of a name' Old 'not found'
app_refused 'other capitals' 'old tool' 'not found'
app_refused 'wildcard' 'Old*' 'not found'
app_refused 'a link' Linked 'symbolic link'
load_running() { RUNNING=(busy ' 1'); return 0 }; app_refused 'it is running' Busy 'quit it first'
load_running() { RUNNING=(finder ' 1'); return 0 }
ANSWER=1; app_refused 'answer no' 'Old Tool' 'not confirmed'; ANSWER=0
put "$SUPPORT/Old Tool/data" "$LIB/Preferences/com.example.oldtool.plist"
run_uninstall 'Old Tool' > "$ROOT/screen.txt"; same 'app moved to the Trash' "$(trashed)" "$APPS/Old Tool.app"
check 'the app is gone from its folder' gone "$APPS/Old Tool.app"
check 'leftover folder is reported' logged 'left behind (not deleted)'
check 'leftover folder is not deleted' test -f "$SUPPORT/Old Tool/data"
move_to_trash() { print 'Operation not permitted'; return 1 }; ANSWER=0
run_uninstall Busy > "$ROOT/screen.txt"; check 'failed uninstall is reported as failed' logged 'FAILED uninstall: Busy - macOS did not allow it'

# --- closing apps: the only process that is closed is one started here ---
/bin/sleep 300 & SLEEPER=$!
/bin/sleep 300 & OTHER=$!
load_running() { RUNNING=(outsider ' 5'); RUNNING_MAIN=(terminal2 " $$" claude " $OTHER"); kill -0 $SLEEPER 2>/dev/null && RUNNING_MAIN[sleepy]=" $SLEEPER"; return 0 }
ANSWER=1; run_close_apps Sleepy > "$ROOT/screen.txt"; check 'closing apps, answer no: it runs on' kill -0 $SLEEPER
ANSWER=0; run_close_apps Claude Terminal2 'Not Running' > "$ROOT/screen.txt"
check 'Claude is never closed' kill -0 $OTHER
check 'Claude: named in the log' logged 'is a Claude app' 5
check 'an app that does not run is named in the log' logged 'closeApps: Not Running is not running' 5
run_close_apps Outsider > "$ROOT/screen.txt"; check 'an app from another place is named in the log' logged 'Outsider is running, but it is not an app from Applications'
check 'the app this window runs in is never closed' logged 'this window runs inside Terminal2' 5
run_close_apps Sleepy > "$ROOT/screen.txt" 2>&1; check 'closing apps, answer yes: closed' logged 'Closed: Sleepy'
kill $OTHER
load_running() { RUNNING=(finder ' 1'); RUNNING_MAIN=(); return 0 }

# --- closing apps: a copy started by another program is never closed (made-up list, real processes of this test) ---
/bin/sleep 300 & MINE=$!
/bin/sleep 300 & RENDER=$!
functions -c list_processes real_list_processes; functions -c load_running fake_load_running
load_running() { real_load_running }
CHROME='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
list_processes() {
  print -r -- "    1     0   0 /sbin/launchd"
  print -r -- "  500   400 $UID node"
  kill -0 $MINE 2>/dev/null && print -r -- "$MINE 1 $UID $CHROME"
  print -r -- "$RENDER 500 $UID $CHROME"
  print -r -- "  600     1 $UID /Applications/Twin.app/Contents/MacOS/Twin"
  print -r -- "  601   600 $UID /Applications/Twin.app/Contents/MacOS/Twin"
  print -r -- "  700   999 $UID /Applications/Orphan.app/Contents/MacOS/Orphan"
}
load_running
same 'only the copy with parent 1 can be closed' "${RUNNING_MAIN[google chrome]}" " $MINE"
same 'the other copy: who started it' "${RUNNING_OTHER[google chrome]}" node
same 'a second process of the same app is not another program' "${RUNNING_MAIN[twin]}/${RUNNING_OTHER[twin]:-}" ' 600/'
same 'unknown parent: not closable' "${RUNNING_MAIN[orphan]:-}/${RUNNING_OTHER[orphan]:-}" '/another program'
ANSWER=0; run_close_apps 'Google Chrome' > "$ROOT/screen.txt" 2>&1
if kill -0 $MINE 2>/dev/null; then report 'the copy of the user is closed' 0; else report 'the copy of the user is closed' 1; fi
check 'the copy started by node gets no signal' kill -0 $RENDER
check 'the copy started by node: said in the log' logged 'Google Chrome is also used by another program (node); that copy is left running' 5
ASKED=0; run_close_apps 'Google Chrome' > "$ROOT/screen.txt" 2>&1
same 'only the copy of node runs: no question' $ASKED 0
check 'only the copy of node runs: it stays' kill -0 $RENDER
put "$CACHES/Google/Chrome/Default/Cache/x"
group 'Group A' '' "$(line_of "$CACHES/Google/Chrome/Default/Cache" Contents)"
check 'the cache stays while the copy of node runs' test -f "$CACHES/Google/Chrome/Default/Cache/x"
# An app inside an app (a login item, the alerts helper of Chrome) is not the app the user opened.
real_list() { print -r -- "800 1 $UID /Applications/Foo.app/Contents/Library/LoginItems/Foo Helper.app/Contents/MacOS/Foo Helper" }
functions -c list_processes chrome_processes; functions -c real_list list_processes
load_running; same 'a helper app inside an app cannot be closed' "${RUNNING_MAIN[foo]:-none}" none
check 'a helper app inside an app counts as running' test -n "${RUNNING[foo]:-}"
functions -c chrome_processes list_processes
# When the list of programs fails after the question, nothing is called closed.
/bin/sleep 300 & MINE=$!
LISTS=0 LISTS_OK=1
load_running() { (( ++LISTS > LISTS_OK )) && { RUNNING=(); RUNNING_MAIN=(); return 1 }; real_load_running }
: > "$LOG_FILE"; ANSWER=0; run_close_apps 'Google Chrome' > "$ROOT/screen.txt" 2>&1
check 'programs unknown after the question: no signal' kill -0 $MINE
check 'programs unknown after the question: said in the log' logged 'no app was told to quit'
LISTS=0 LISTS_OK=2; : > "$LOG_FILE"; run_close_apps 'Google Chrome' > "$ROOT/screen.txt" 2>&1
check 'programs unknown after the signal: said in the log' logged 'the result could not be checked'
check 'programs unknown after the signal: not called closed' test -z "$(/usr/bin/grep 'Closed:' "$LOG_FILE")"
kill $MINE 2>/dev/null
load_running() { real_load_running }
kill $RENDER

# --- the iPhone files of Xcode are really removed, but not while Xcode runs ---
list_processes() { print -r -- "  900     1 $UID /Applications/Xcode.app/Contents/MacOS/Xcode" }
group 'Group C' '' "$(line_of "$SUPPORT_FILES" Contents)"
check 'iPhone files of Xcode stay while Xcode runs' test -f "$IPHONE/Info.plist"
list_processes() { print -r -- "  901     1 $UID /System/Library/CoreServices/Finder.app/Contents/MacOS/Finder" }
group 'Group C' '' "$(line_of "$SUPPORT_FILES" Contents)"
check 'iPhone files of Xcode are removed' gone "$IPHONE"
check 'the folder for iPhone files stays' test -d "$SUPPORT_FILES"
check 'the backup outside stays' test -f "$OUT/MobileSync/Backup/x"

# --- old Adobe packages: a made-up folder, no sudo. This user plays root. ---
same 'the place is fixed in the script' "$ADOBE_DIR" /System/Volumes/Data/.adobeTemp
same 'the owner must be root' "$ROOT_UID/$(owned_by_root x 501 && print yes)$(owned_by_root x 0 && print root)" 0/root
list_processes() { print -r -- "9 1 $UID ${BUSY:-/Library/PrivilegedHelperTools/com.adobe.acc.installer.v2}" }
CALLS=$ROOT/calls.txt PASSWORD=0 PWHOOK='' LSOF=ok BUSY=''
owned_by_root() { (( $2 == 0 || $2 == UID )) && [[ "$1" != *"${STRANGER:-nobody}"* ]] }
ask_password() { print password >> "$CALLS"; [[ -n "$PWHOOK" ]] && $PWHOOK; return $PASSWORD }
drop_password() { print drop >> "$CALLS" }
as_root() {
  print -r -- "$@" >> "$CALLS"
  case "$1" in
    /usr/sbin/lsof) [[ "$LSOF" == ok ]] && list_open_files ;;
    /bin/rm) [[ "${@[-1]}" == "$ROOT/adobe/"* ]] && "$@" ;;
  esac
}
functions -c adobe_packages real_adobe_packages
forty=$(( EPOCHSECONDS + 40 * 86400 )); strftime -s recent '%Y%m%d%H%M' $(( forty - 5 * 86400 ))
adobe_packages() { real_adobe_packages $forty }
A=$ROOT/adobe ADOBE_DIR=$ROOT/adobe ROOT_UID=$UID
u() { REPLY=$A/$1$1$1$1$1$1$1$1-0000-4000-8000-000000000000 }
u A; OLD=$REPLY; u B; OLD2=$REPLY
fresh_adobe() {
  /bin/chmod -R u+w "$A" 2>/dev/null; [[ -d "$A" ]] && /bin/mv "$A" "$ROOT/adobe-used-$RANDOM$RANDOM"
  put "$OLD/AdobePhotoshop25-Core.pimx" "$OLD/1/app/x" "$OLD2/customhook/y"; : > "$CALLS"
}
adobe() { run_adobe > "$ROOT/screen.txt" 2>&1 }
fresh_adobe
u 1; put "$REPLY/x"; /usr/bin/touch -t $recent "$REPLY"; NEW=$REPLY
u 2; put "$REPLY/deep/er/x" "$REPLY/z"; /usr/bin/touch -t $recent "$REPLY/deep/er/x"; NEWFILE=$REPLY
u 3; put "$REPLY/.git/HEAD"
u 4; put "$REPLY/x"; /bin/chmod 777 "$REPLY"
u 5; put "$REPLY/x"; /bin/chmod 666 "$REPLY/x"
u 6; ln -s "$OUT" "$REPLY"
u 7; print x > "$REPLY"
u 8; put "$REPLY/x"; STRANGER=88888888-
u 9; put "$REPLY/closed/x"; /bin/chmod 000 "$REPLY/closed"
u C; put "$REPLY/x"; /bin/chmod +a 'everyone allow write' "$REPLY"
u D; put "$REPLY/inner/x"; /bin/chmod +a 'everyone allow add_file,delete_child' "$REPLY/inner"
put "$A/not a uuid/x" "$A/AAAAAAAA-0000-4000-8000-00000000000/x" "$A/${OLD:t}.bak/x"
adobe_folder_problem; same 'Adobe: a good folder is accepted' "$REPLY" ''
adobe_packages; same 'Adobe: only old, clean packages with a UUID name' "${(j: :)${(@o)AD_ITEMS:t}}" "${OLD:t} ${OLD2:t}"
same 'Adobe: the others are counted' $AD_KEPT 14
real_adobe_packages $EPOCHSECONDS; same 'Adobe: nothing is old today' ${#AD_ITEMS} 0
ROOT_UID=12345; adobe_packages; same 'Adobe: files inside with another owner' ${#AD_ITEMS} 0; ROOT_UID=$UID
/bin/chmod 755 "$A/99999999-0000-4000-8000-000000000000/closed"; /bin/mv "$A/99999999-0000-4000-8000-000000000000" "$ROOT/was-closed"
ANSWER=1; adobe; check 'Adobe, answer no: stays' test -d "$OLD"
same 'Adobe, answer no: no password asked' "$(<"$CALLS")" ''
check 'Adobe: the list shows the product' /usr/bin/grep -q 'AdobePhotoshop25-Core (AAAAAAAA)' "$ROOT/screen.txt"
ANSWER=0 PASSWORD=1; adobe; check 'Adobe, wrong password: stays' test -d "$OLD"
check 'Adobe, wrong password: said in the log' logged 'no password or a wrong one; nothing was deleted'
same 'Adobe, wrong password: nothing else is started' "$(<"$CALLS")" $'password\ndrop'
PASSWORD=0 LSOF=bad; adobe; check 'Adobe, open files unknown: stays' test -d "$OLD"
check 'Adobe, open files unknown: said in the log' logged 'cannot check which files are in use; nothing was deleted'
LSOF=ok; exec {fd}<"$OLD2/customhook/y"; : > "$CALLS"; adobe; exec {fd}<&-
check 'Adobe, answer yes: the old package is removed' gone "$OLD"
check 'Adobe: a package in use stays' test -f "$OLD2/customhook/y"
check 'Adobe: a package in use is named in the log' logged 'a program has it open'
for p in "$NEW" "$NEWFILE" "$A/not a uuid" "$A/66666666-0000-4000-8000-000000000000"; do check "Adobe: stays: ${p:t}" there "$p"; done
check 'Adobe: the target of the link survives' test -f "$OUT/precious.txt"
same 'Adobe: the order is password, open files, rm, forget' "$(<"$CALLS")" "password
/usr/sbin/lsof -w -n -P -F n
/bin/rm -rfx -- $OLD
drop"
swap_old() { /bin/mv "$OLD" "$ROOT/swapped-$RANDOM$RANDOM"; put "$OLD/other" }
fresh_adobe; HOOK=swap_old; adobe; HOOK=''
check 'Adobe, package replaced during the question: stays' test -f "$OLD/other"
fresh_adobe; PWHOOK=swap_old; adobe
check 'Adobe, package replaced during the password: stays' test -f "$OLD/other"
fresh_adobe; new_file() { put "$OLD/1/new"; /usr/bin/touch -t $recent "$OLD/1/new" }; PWHOOK=new_file; adobe
check 'Adobe, new file during the password: stays' test -f "$OLD/1/new"
fresh_adobe; swap_all() { /bin/mv "$A" "$ROOT/all-$RANDOM$RANDOM"; put "$OLD/other" }; PWHOOK=swap_all; adobe
check 'Adobe, whole folder replaced: stays' test -f "$OLD/other"
fresh_adobe; start_setup() { BUSY='/Library/Application Support/Adobe/Adobe Desktop Common/HDBox/Setup' }; PWHOOK=start_setup; adobe; PWHOOK=''
check 'Adobe, installer started meanwhile: stays' test -d "$OLD"
adobe; check 'Adobe, installer running: said in the log' logged 'installer or updater is running (Setup)'
for p in '/Volumes/x/Creative Cloud Installer.app/Contents/MacOS/Creative Cloud Installer' '/Library/x/Adobe Update Helper.app/Contents/MacOS/Adobe Update Helper'; do BUSY=$p; load_running; check "Adobe installer: ${p:t}" adobe_installer; done
for p in '/Applications/Utilities/Adobe Creative Cloud/ACC/Creative Cloud.app/Contents/MacOS/Creative Cloud' /Library/PrivilegedHelperTools/com.adobe.acc.installer.v2 '/Applications/Setup.app/Contents/MacOS/Setup'; do
  BUSY=$p; load_running; if adobe_installer; then report "not an Adobe installer: ${p:t}" 0; else report "not an Adobe installer: ${p:t}" 1; fi
done
BUSY=''; fresh_adobe; /usr/bin/chflags uchg "$OLD/1/app/x"; adobe
check 'Adobe, partly removed: said in the log' logged "NOT fully removed: AdobePhotoshop25-Core (AAAAAAAA)" 4
check 'Adobe, partly removed: the count is right' logged 'removed 1 of 2'
/usr/bin/chflags nouchg "$OLD/1/app/x"
adobe_refused() { : > "$CALLS"; adobe; check "Adobe refused: $1" /usr/bin/grep -qF -- "$2" "$ROOT/screen.txt"; same "Adobe refused, no password: $1" "$(<"$CALLS")" '' }
fresh_adobe; /bin/chmod 775 "$A"; adobe_refused 'others may write there' 'can be changed by others than root'; /bin/chmod 755 "$A"
STRANGER=$A; adobe_refused 'wrong owner' 'can be changed by others than root'; STRANGER=''
STRANGER=$ROOT; adobe_refused 'wrong owner of a folder above' 'can be changed by others than root'; STRANGER=''
/bin/chmod +a 'everyone allow add_file' "$A"; adobe_refused 'extra access rule' 'can be changed by others than root'; /bin/chmod -N "$A"
G_MOUNTS+=("${(L)A}/disk"); adobe_refused 'a disk mounted inside' 'mounted inside'; G_MOUNTS[-1]=()
keep_devices=("$G_DEVICES[@]"); G_DEVICES[1]=1; adobe_refused 'on another disk' 'another disk'; G_DEVICES=("$keep_devices[@]")
ln -s "$A" "$ROOT/adobe-link"; ADOBE_DIR=$ROOT/adobe-link; adobe_refused 'a link' 'symbolic link'; ADOBE_DIR=$A
check 'Adobe refused: everything is still there' test -f "$OLD/1/app/x" -a -f "$OLD2/customhook/y"
if [[ -f "$SKILL/scripts/scan.sh" ]]; then
  u D; put "$REPLY/x"; /usr/bin/touch -t $recent "$REPLY/x"
  scanned=$( eval "$(/usr/bin/sed -n '/^adobe_sizes() {/,/^}/p' "$SKILL/scripts/scan.sh")"; ADOBE_DAYS=-1; adobe_sizes )
  field=(${=scanned}); same 'the scan counts the Adobe packages and the old ones' "$field[2]/$field[4]" 3/2
  same 'the scan looks in the same place' "$(/usr/bin/grep -c 'ADOBE_DIR=/System/Volumes/Data/.adobeTemp' "$SKILL/scripts/scan.sh")" 1
fi
unfunction list_processes load_running; functions -c real_list_processes list_processes; functions -c fake_load_running load_running

# --- the whole run on the made-up computer: the real temp folder, /Applications and the system steps are replaced ---
put "$CACHES/composer/x" "$CACHES/node-gyp/y" "$DL/e.pdf"; /bin/cp "$DL/e.pdf" "$DL/e (1).pdf"; app 'Last Tool' com.example.last
cat > "$SCRIPTS/plan.json" <<'JSON'
{"closeApps":["Nothing"],"groups":[{"title":"One","entries":[{"path":"~/Library/Caches/composer","mode":"Contents"},{"path":"~/Documents","mode":"Whole"}]},
{"title":"","note":"n","entries":[{"path":"$HOME/Library/Caches/node-gyp","mode":"Whole"}]}],"dedupeDownloads":true,"system":{"simctlUnavailable":true,"adobeLeftovers":true,"thinLocalSnapshots":true},"uninstallApps":["Last Tool",5]}
JSON
functions -c build_context real_build_context
( SCRIPT_FILE=$SCRIPTS/cleanup.sh; /bin/rm -- "$LOG_FILE"
  check_start() { REPLY='' }
  build_context() { real_build_context "$HOME" "$T" "$SCRIPTS" "$APPS" }
  run_simctl() { log STEP-SIMCTL }; run_snapshots() { log STEP-SNAPSHOTS }; run_adobe() { log STEP-ADOBE }
  move_to_trash() { /bin/mv "$1" "$ROOT/trash/" }
  main ) > "$ROOT/screen.txt" 2>&1
check 'whole run: first group' gone "$CACHES/composer/x"
check 'whole run: last group, without a title' gone "$CACHES/node-gyp"
check 'whole run: duplicate' gone "$DL/e (1).pdf"
check 'whole run: app' gone "$APPS/Last Tool.app"
check 'whole run: documents stay' test -f "$HOME/Documents/letter.txt"
for p in 'Cleanup start. Free on this Mac:' 'REFUSED: ~/Documents' STEP-SIMCTL STEP-ADOBE STEP-SNAPSHOTS 'uninstallApps - must be a list' 'recovered'; do check "whole run: log has $p" logged "$p" 40; done
( SCRIPT_FILE=$SCRIPTS/cleanup.sh; build_context() { return 1 }; check_start() { REPLY='' }; put "$CACHES/composer/x"; main ) > "$ROOT/screen.txt" 2>&1
same 'protected folders unknown: the run stops' "$?" 1
check 'protected folders unknown: nothing is removed' test -f "$CACHES/composer/x"

# --- the plan ---
plan_is() { read_plan "$2"; same "$1" "${(j:/:)PLAN//$SEP/,}" "$3" }
plan_is 'closeApps: true is not a list of names' '{"closeApps":true}' 'C,bad,true'
plan_is 'numbers and empty names are refused' '{"closeApps":["Slack",5,"  "]}' 'C,ok,Slack/C,bad,5/C,bad,  '
plan_is 'path that is not text' '{"groups":[{"title":"t","entries":[{"path":["/"],"mode":"Whole"}]}]}' 'G,t,/E,the path must be text in quotes,["/"],,'
plan_is 'line break in a path' '{"groups":[{"title":"t","entries":[{"path":"/a\nE","mode":"Whole"}]}]}' 'G,t,/E,line break or control character in the path,/a?E,,'
plan_is 'separator in a title' '{"groups":[{"title":"a\u001fb","entries":[]}]}' 'G,a?b,'
plan_is 'entries and groups of a wrong type' '{"groups":["x",{"title":"t","entries":[7]}]}' 'X,group,x/G,t,/X,entry,7'
plan_is 'mode and age of a wrong type' '{"groups":[{"title":"t","entries":[{"path":"/a","mode":true,"olderThanDays":true},{"path":"/b","mode":"Whole","olderThanDays":3}]}]}' 'G,t,/E,,/a,,bad/E,,/b,Whole,3'
plan_is 'age above the limit' '{"groups":[{"title":"t","entries":[{"path":"/a","mode":"Whole","olderThanDays":25000},{"path":"/b","mode":"Whole","olderThanDays":"99999999"},{"path":"/c","mode":"Whole","olderThanDays":3650}]}]}' 'G,t,/E,,/a,Whole,big/E,,/b,Whole,big/E,,/c,Whole,3650'
plan_is 'steps need a real true' '{"dedupeDownloads":"yes","system":{"simctlUnavailable":1,"thinLocalSnapshots":"true"}}' ''
for p in 1 '"true"' '[true]' '"/Users"' false; do plan_is "adobeLeftovers: $p is not a yes" "{\"system\":{\"adobeLeftovers\":$p}}" ''; done
plan_is 'adobeLeftovers' '{"system":{"adobeLeftovers":true}}' 'S,adobe'
plan_is 'steps' '{"dedupeDownloads":true,"system":{"simctlUnavailable":true,"thinLocalSnapshots":true},"uninstallApps":["A b"]}' 'D/S,simctl/S,snapshots/U,ok,A b'
for p in '[]' '"x"' '{' ''; do if read_plan "$p" && (( ${#PLAN} )); then report "bad plan refused: $p" 0; else report "bad plan refused: $p" 1; fi; done
if [[ -f "$SKILL/references/plan_example.json" ]]; then
  read_plan "$(<"$SKILL/references/plan_example.json")"; check 'the example plan can be read' test ${#PLAN} -gt 10
  bad=''
  for line in "${(@M)PLAN:#E*}"; do
    field=("${(@ps:$SEP:)line}"); expand_home "$field[3]"; [[ "$REPLY" == /private/var/folders/* ]] && REPLY=$T${REPLY#/private/var/folders/*/*/T}
    check_path "$REPLY" "$field[4]" || bad+="$field[3]: $V_WHY; "
  done
  same 'every place in the example plan is allowed' "$bad" ''
fi

# --- questions ---
for p in y Y yes YES t T tak ' y '; do check "yes: [$p]" is_yes "$p"; done
for p in '' n no nie yy yep 'y n' ok 1 true ja; do if is_yes "$p"; then report "not a yes: [$p]" 0; else report "not a yes: [$p]" 1; fi; done

# --- the start: nothing without a person at a terminal ---
stops() { like "stops: $1" "$(stop_reason "${@:3}")" "*$2*" }
stops 'root' 'without sudo' 0 1 1 '' "$HOME" "$HOME" /usr/bin/jq
stops 'no terminal for answers' 'not a terminal' 501 0 1 '' "$HOME" "$HOME" /usr/bin/jq
stops 'output goes to a file' 'not a terminal' 501 1 0 '' "$HOME" "$HOME" /usr/bin/jq
stops 'started by Claude' 'inside Claude' 501 1 1 1 "$HOME" "$HOME" /usr/bin/jq
stops 'jq is missing' 'jq tool is missing' 501 1 1 '' "$HOME" "$HOME" "$ROOT/no-jq"
stops 'HOME of somebody else' 'not the home folder' 501 1 1 '' "$ROOT/users/bob" "$HOME" /usr/bin/jq
stops 'empty HOME' 'not the home folder' 501 1 1 '' '' "$HOME" /usr/bin/jq
same 'starts for the user at a terminal' "$(stop_reason 501 1 1 '' "$HOME/" "$HOME" /usr/bin/jq)" ''
( unset CLAUDECODE; check_start </dev/null >/dev/null; [[ "$REPLY" == *'not a terminal'* ]] ); check 'real check with input from /dev/null stops' test $? = 0

# In a pretend terminal: the real check passes there, and keys pressed before a question do not answer it.
zmodload zsh/zpty
print -r -- "source ${(q)TARGET}; unset CLAUDECODE; HOME=\$(/usr/bin/id -P | /usr/bin/awk -F: '{print \$9}')
check_start; print -r -- \"START[\$REPLY]\"; print READY; zselect -t 150
if ask Question; then print ANSWER-YES; else print ANSWER-NO; fi; print END" > "$ROOT/pty.zsh"
zpty -b pty /bin/zsh -f "$ROOT/pty.zsh"
seen='' sent=0 limit=$(( EPOCHSECONDS + 20 ))
while (( EPOCHSECONDS < limit )); do
  if zpty -r -t pty chunk 2>/dev/null; then seen+=$chunk; else zselect -t 5; fi
  if (( sent == 0 )) && [[ "$seen" == *READY* ]]; then zpty -w pty 'y'; sent=1; fi
  if (( sent == 1 )) && [[ "$seen" == *'(y/n)'* ]]; then zselect -t 50; zpty -w pty 'n'; sent=2; fi
  [[ "$seen" == *END* ]] && break
done
zpty -d pty
like 'the real check passes in a terminal' "$seen" '*START\[\]*'
like 'a key pressed too early does not answer' "$seen" '*ANSWER-NO*'

# --- a result that cannot be checked is never reported as done ---
( list_snapshots() { return 1 }; run_snapshots ) > "$ROOT/screen.txt" 2>&1   # stops before the question and before sudo
check 'snapshots: a missing list is a failure' /usr/bin/grep -qF 'FAILED: snapshots' "$ROOT/screen.txt"
( unavailable_simulators() { return 1 }; run_simctl ) > "$ROOT/screen.txt" 2>&1
check 'simulators: a missing list is a failure' /usr/bin/grep -qE 'FAILED: simulators|Xcode is not installed' "$ROOT/screen.txt"
like 'closing apps: the question does not promise force' "$(functions run_close_apps)" '*Tell them to quit now*'
used_kb "$ROOT/not there"; same 'a size that could not be measured is marked' "${USED_MORE:-}" ' or more'

# --- how the scripts are built ---
code=$(<"$TARGET")
tail_line=${${(f)code}[-1]}
print -r -- "main() { print MAIN-STARTED; }"$'\n'"$tail_line" > "$ROOT/start.zsh"
same 'the main part starts when the script is run' "$(/bin/zsh -f "$ROOT/start.zsh")" MAIN-STARTED
same 'the main part does not start when it is loaded' "$(/bin/zsh -f -c 'source "$1"' x "$ROOT/start.zsh")" ''
main_code=${code#*$'\nmain() {'}
like 'main checks the start first' "$main_code" $'[^\n]#\n[^\n]#\n[^\n]#\n[^\n]#\n  check_start*'
same 'files are deleted in two places: remove_inside and the Adobe step' "$(print -r -- "$code" | /usr/bin/grep -cE '/bin/rm|zf_rm|-delete|unlink|rmdir')" 2
same 'sudo is used in four known lines' "$(print -r -- "$code" | /usr/bin/grep -c '/usr/bin/sudo')" 4
same 'as_root runs only lsof and rm' "$(print -r -- "$code" | /usr/bin/grep -o 'as_root /[a-z/]*' | /usr/bin/sort -u | /usr/bin/tr '\n' ' ')" 'as_root /bin/rm as_root /usr/sbin/lsof '
same 'no shell is started with sudo' "$(print -r -- "$code" | /usr/bin/grep -cE '(sudo|as_root).*(/sh|/zsh|/bash| -c | -s | -i )')" 0
same 'nothing from the plan is evaluated' "$(print -r -- "$code" | /usr/bin/grep -cE '(^|[ ;])eval |\$\{\(e|curl|wget')" 0
plain_text $'a\e[2J\u202eb\nc'; same 'control characters never reach the screen' "$REPLY" 'a?[2J?b?c'
shared() { /usr/bin/sed -n '/^# BEGIN shared/,/^# END shared/p' "$1" }
if [[ -f "$SKILL/scripts/scan.sh" ]]; then
  same 'scan.sh and cleanup.sh have the same list of places' "$(shared "$SKILL/scripts/scan.sh")" "$(shared "$SKILL/scripts/cleanup.sh")"
  check 'scan.sh has no syntax errors' /bin/zsh -fn "$SKILL/scripts/scan.sh"
  # The sizes of the scan against du, on the made-up home. Only the function that measures is loaded.
  ( eval "$(/usr/bin/sed -n '/^measure() {/,/^}/p' "$SKILL/scripts/scan.sh")"
    WORK=$ROOT/work LIMIT=30 HOME_DIR=$HOME INCOMPLETE=(); /bin/mkdir -p "$WORK" "$HOME/big/in side"
    /bin/dd if=/dev/zero of="$HOME/big/in side/two mb" bs=1m count=2 2>/dev/null; /bin/ln "$HOME/big/in side/two mb" "$HOME/big/second name"; ln -s "$OUT" "$HOME/big/link"
    measure "$HOME"; scanned=$(/usr/bin/awk -F '\t' -v p="$HOME/big" '$1=="D" && $3==p {printf "%d", $2}' "$WORK/sizes.txt")
    real=$(/usr/bin/du -skx "$HOME/big"); [[ "$scanned" == "${real%%$'\t'*}" && "$scanned" -ge 2048 ]] )
  check 'the scan measures the same as du' test $? = 0
  same 'scan.sh removes only its own working files' "$(/usr/bin/grep -c '/bin/rm' "$SKILL/scripts/scan.sh")" 1
  same 'scan.sh changes nothing' "$(/usr/bin/grep -cE '/bin/mv|-delete|/usr/bin/sudo|thinlocal|simctl delete|defaults write|/usr/bin/trash' "$SKILL/scripts/scan.sh")" 0
fi

# --- the real list of programs (read only) ---
check 'running programs can be listed' real_load_running
check 'this shell is one of them' test -n "${RUNNING[zsh]:-}"

printf '\n%d passed, %d failed, %.0f s\n' $PASSED $FAILED $(( EPOCHREALTIME - START ))
(( FAILED == 0 ))
