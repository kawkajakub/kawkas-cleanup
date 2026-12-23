#!/bin/zsh -f
# ============================================================
#  Mac disk cleanup driven by a plan (plan.json next to the script, or the first argument).
#  The USER runs this in their own Terminal window; Claude does not.
#    /bin/zsh -f "/Users/anna/DiskCleanup/cleanup.sh"
#  Do NOT start it with sudo: the script works on the home folder of the person who runs it.
#  Two steps ask for the password themselves, after your yes: Time Machine snapshots and Adobe leftovers.
#  Every step shows what it will remove and how much, and asks for consent
#  (y/n; t for "tak" also works; anything else means no). Deletion is PERMANENT
#  (it bypasses the Trash); only uninstalled apps go to the Trash. Log: cleanup_log.txt.
#  Only known junk folders and named items in Downloads can be removed: check_path
#  refuses everything else, whatever the plan says.
# ============================================================
[ -n "${ZSH_VERSION:-}" ] || { echo "Start this script with: /bin/zsh -f \"$0\""; exit 1; }
emulate -R zsh
unalias -a
setopt no_aliases extended_glob no_nomatch no_bg_nice typeset_silent
setopt no_multios   # otherwise zsh writes redirected output into the pipe as well
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=en_US.UTF-8
zmodload zsh/datetime zsh/zselect
zmodload -F zsh/stat b:zstat

typeset -g SEP=$'\x1f' LOG_FILE='' SCRIPT_FILE=${${(%):-%x}:A}

# ------------------------------------------------------------
#  Questions, log, small helpers
# ------------------------------------------------------------

# Only a clear yes counts. Empty Enter, anything else and every error mean NO.
is_yes() { [[ "$1" == [[:space:]]#(#i)(y|yes|t|tak)[[:space:]]# ]] }
# Keys pressed before the question was on the screen must not answer it.
drop_typed_keys() {
  local key
  [[ -t 0 ]] || return 0
  while builtin read -t 0 -s -k 1 key 2>/dev/null; do :; done
  return 0
}
ask() {
  local answer=''
  drop_typed_keys
  print -rn -- "$1 (y/n): "
  builtin read -r answer || { print; return 1 }
  is_yes "$answer"
}
# Control and text-direction characters could fake what is on the screen.
plain_text() { REPLY=${1//[[:cntrl:]$'\u202a'-$'\u202e'$'\u2066'-$'\u2069']/?} }
say() { plain_text "$1"; print -r -- "$REPLY" }
title() { plain_text "$1"; print -r -- $'\n\e[36m'"=== $REPLY ==="$'\e[0m' }
hint() { plain_text "$1"; print -r -- $'\e[33m'"  $REPLY"$'\e[0m' }
log() {
  local stamp
  strftime -s stamp '%Y-%m-%d %H:%M:%S' $EPOCHSECONDS
  plain_text "$1"
  print -r -- "$stamp  $REPLY" >> "$LOG_FILE"
  print -r -- "$REPLY"
}
# Sizes are decimal (1 GB = 1000 MB), like in Finder. Input: KB of 1024 bytes.
format_mb() { printf -v REPLY '%.1f' $(( $1 * 1024.0 / 1000000 )) }
format_gb() { printf -v REPLY '%.2f' $(( $1 * 1024.0 / 1000000000 )) }
free_kb() { /bin/df -k -- "$HOME" | /usr/bin/awk 'NR==2 {print $4}' }

# ------------------------------------------------------------
#  Checks before anything is done or written
# ------------------------------------------------------------

# Prints why the script must stop, or nothing. All values come from outside so it can be tested.
# Arguments: uid, stdin is a terminal (1/0), stdout is a terminal (1/0), inside Claude (text), HOME, home of the account, jq path
stop_reason() {
  local home_real='' account_real=''
  if [[ "$1" == 0 ]]; then
    print -r -- 'it runs as root (sudo). Then the home folder and the owner of the files would be wrong. Run it again without sudo, in your own account.'
  elif [[ "$4" != '' ]]; then
    print -r -- 'it was started from inside Claude. This script asks before every step: run it yourself in the Terminal app.'
  elif [[ "$2" != 1 || "$3" != 1 ]]; then
    print -r -- 'the input or the output is not a terminal, so no question can be answered. Run it yourself in the Terminal app.'
  elif [[ ! -x "$7" ]]; then
    print -r -- 'the jq tool is missing. It is built into macOS 15 and newer; on an older Mac use System Settings > General > Storage instead.'
  else
    [[ -d "$5" && "$5" == /?* ]] && home_real=$(/bin/realpath "$5" 2>/dev/null)
    [[ -d "$6" && "$6" == /?* ]] && account_real=$(/bin/realpath "$6" 2>/dev/null)
    [[ -n "$home_real" && "$home_real" == "$account_real" ]] || print -r -- 'HOME is not the home folder of this account. Open a new Terminal window and try again.'
  fi
}
# The same with the real values. Sets REPLY.
check_start() {
  local keyboard=0 screen=0 account_home
  # Looked up here, because inside $(...) the output is never a terminal.
  [[ -t 0 ]] && keyboard=1
  [[ -t 1 ]] && screen=1
  account_home=$(/usr/bin/id -P | /usr/bin/awk -F: '{print $9}')
  REPLY=$(stop_reason "$EUID" $keyboard $screen "${CLAUDECODE:-}" "${HOME:-}" "$account_home" /usr/bin/jq)
}

# ------------------------------------------------------------
#  The list of places that may be cleaned
# ------------------------------------------------------------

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

# ------------------------------------------------------------
#  Reading paths
# ------------------------------------------------------------

# One spelling for comparing: lower case, composed accents (Mac disks ignore both differences).
fold() {
  REPLY=$1
  [[ "$REPLY" == *[^[:ascii:]]* ]] && REPLY=$(print -rn -- "$REPLY" | /usr/bin/iconv -f UTF-8-MAC -t UTF-8 2>/dev/null)
  [[ -n "$REPLY" ]] || REPLY=$1
  REPLY=${(L)REPLY}
}
# True when $1 is $2 or lies inside it. Both must be folded. No disk access.
inside() { [[ -n "$1" && -n "$2" && ( "$1" == "$2" || "$1" == "${2%/}/"* ) ]] }
# Facts about the item itself, never about a link's target. Returns 1 when it does not exist.
typeset -gA ITEM
item_info() {
  ITEM=()
  zstat -L -H ITEM -- "$1" 2>/dev/null || return 1
  ITEM[type]=$(( ITEM[mode] & 8#170000 ))
  ITEM[id]="$ITEM[device]:$ITEM[inode]"
}
readonly T_DIR=$(( 8#040000 )) T_FILE=$(( 8#100000 )) T_LINK=$(( 8#120000 )) T_SOCKET=$(( 8#140000 ))

# Only "~" and $HOME at the start are filled in. Nothing from the plan is ever evaluated.
expand_home() {
  REPLY=$1
  case "$1" in
    '~'|'$HOME'|'${HOME}') REPLY=$HOME ;;
    '~/'*) REPLY=$HOME/${1#'~/'} ;;
    '$HOME/'*) REPLY=$HOME/${1#'$HOME/'} ;;
    '${HOME}/'*) REPLY=$HOME/${1#'${HOME}/'} ;;
  esac
}
# Checks how the path is written and finds its real name on the disk, level by level.
# Refuses when any level is a symbolic link. Sets P_WHY, P_PATH, P_EXISTS, P_TYPE, P_ID, P_DEVICE, P_IDS.
canonical_path() {
  local raw=$1 part current='' folded real
  local -a parts
  typeset -g P_WHY='' P_PATH='' P_EXISTS=0 P_TYPE=0 P_ID='' P_DEVICE=''
  typeset -ga P_IDS=()
  if [[ -z "${raw//[[:space:]]/}" ]]; then P_WHY='empty path'; return 1; fi
  if [[ "$raw" == *[[:cntrl:]]* ]]; then P_WHY='line break or control character in the path'; return 1; fi
  if [[ "$raw" == *'$'* ]]; then P_WHY='unknown $VARIABLE or a $ sign in the path'; return 1; fi
  if [[ "$raw" != /* ]]; then P_WHY='not a full path (it must start with / or ~/)'; return 1; fi
  if [[ "$raw" == *[\*\?\\]* ]]; then P_WHY='wildcard or backslash in the path'; return 1; fi
  parts=(${(s:/:)raw})
  if (( ${parts[(I).]} || ${parts[(I)..]} )); then P_WHY='"." or ".." in the path'; return 1; fi
  # /tmp, /var and /etc are links made by macOS itself. They are the only ones that are followed.
  [[ "${(L)parts[1]}" == (tmp|var|etc) ]] && parts=(private "$parts[@]")
  P_EXISTS=1
  for part in "$parts[@]"; do
    current+="/$part"
    (( P_EXISTS )) || continue
    if item_info "$current"; then
      if (( ITEM[type] == T_LINK )); then P_WHY='the path is, or goes through, a symbolic link'; return 1; fi
      P_IDS+=("$ITEM[id]"); P_TYPE=$ITEM[type]; P_ID=$ITEM[id]; P_DEVICE=$ITEM[device]
    else
      # Missing, below a file, or not readable: only a clearly missing item is harmless.
      if (( P_TYPE && P_TYPE != T_DIR )); then P_WHY='the path goes through a file'; return 1; fi
      if [[ ! -x "${current:h}" ]]; then P_WHY='the path cannot be checked (no access)'; return 1; fi
      P_EXISTS=0
    fi
  done
  P_PATH=${current:-/}
  if (( P_EXISTS )); then
    real=$(/bin/realpath "$P_PATH" 2>/dev/null)
    fold "$real"; folded=$REPLY
    fold "$P_PATH"
    if [[ -z "$real" || "$folded" != "$REPLY" ]]; then P_WHY='the name on the disk is different'; return 1; fi
    P_PATH=$real
  else P_TYPE=0; P_ID=''; fi
  return 0
}

# ------------------------------------------------------------
#  Protected places
# ------------------------------------------------------------

# Everything the guard needs to know about this Mac. Reads only.
# Arguments: home folder, temp folder, folder of this script, folders with apps (one or more)
build_context() {
  local leaf tree real
  local -a trees
  typeset -g G_READY=0 G_HOME='' G_HOME_F='' G_TEMP='' G_TEMP_F='' G_SCRIPT='' G_SCRIPT_F=''
  typeset -ga G_TREES=() G_ANCHORS=() G_DEVICES=() G_MOUNTS=() G_APPS=()
  typeset -gA G_TREE_IDS=()
  canonical_path "$1" && (( P_EXISTS && P_TYPE == T_DIR )) || return 1
  G_HOME=$P_PATH; G_DEVICES+=("$P_DEVICE"); fold "$G_HOME"; G_HOME_F=$REPLY
  canonical_path "$2" && (( P_EXISTS && P_TYPE == T_DIR )) || return 1
  G_TEMP=$P_PATH; G_DEVICES+=("$P_DEVICE"); fold "$G_TEMP"; G_TEMP_F=$REPLY
  real=$(/bin/realpath "$3" 2>/dev/null); [[ -n "$real" ]] || return 1
  G_SCRIPT=$real; fold "$real"; G_SCRIPT_F=$REPLY
  shift 3; G_APPS=("$@")
  [[ "$G_HOME" == /?*/?* && "$G_TEMP" == /?*/?* ]] || return 1

  for leaf in Documents Desktop Pictures Movies Music Public Sites Applications Herd Dropbox OneDrive 'Google Drive' 'iCloud Drive' Nextcloud \
    .Trash .config .ssh .gnupg .claude .local .aws .kube .docker .dropbox .codex .copilot \
    'Library/Mobile Documents' Library/CloudStorage Library/Mail Library/Messages Library/Keychains Library/Photos Library/Safari \
    Library/Calendars Library/Contacts Library/Accounts Library/Cookies Library/Preferences 'Library/Group Containers' Library/LaunchAgents \
    'Library/Application Support/Herd' 'Library/Application Support/Claude' 'Library/Application Support/MobileSync' \
    'Library/Application Support/CloudDocs' 'Library/Application Support/FileProvider' 'Library/Application Support/AddressBook' \
    Library/Caches/claude-cli-nodejs Library/Caches/com.anthropic.claudefordesktop \
    Library/Developer/Xcode/Archives Library/Developer/CoreSimulator/Devices; do trees+=("$G_HOME/$leaf"); done
  # Dropbox writes down where its folder is.
  if [[ -e "$G_HOME/.dropbox/info.json" ]]; then
    real=$(/usr/bin/jq -r '.[]?.path? // empty | strings' "$G_HOME/.dropbox/info.json" 2>/dev/null) || return 1
    trees+=(${(f)real})
  fi
  for tree in "$trees[@]"; do
    [[ "$tree" == /* ]] || continue
    # A tree that is a link protects both the link and the place it points to.
    if real=$(/bin/realpath "$tree" 2>/dev/null) && [[ -n "$real" ]]; then
      fold "$real"; G_TREES+=("$REPLY")
      item_info "$real" && G_TREE_IDS[$ITEM[id]]=$tree
    fi
    fold "${tree%/}"; G_TREES+=("$REPLY")
  done
  for leaf in '' /Library /Library/Caches '/Library/Application Support' /Library/Containers /Library/Developer /Library/Developer/Xcode \
    /Library/Developer/CoreSimulator /Library/Logs /Downloads /.cache /.npm; do fold "$G_HOME$leaf"; G_ANCHORS+=("$REPLY"); done
  G_ANCHORS+=("$G_TEMP_F")
  # The whole list of disks or nothing: a missing one would not be noticed later.
  real=$(/sbin/mount) || return 1
  for real in ${(f)real}; do
    real=${${real#* on }% \(*}
    fold "$real"; G_MOUNTS+=("$REPLY")
  done
  (( ${G_MOUNTS[(Ie)/]} && ${#G_TREES} > 20 )) || return 1
  G_READY=1
}

# Names that are protected wherever they are, also deep inside a folder. Sets REPLY to what it is, or ''.
protected_name() {
  local name kind=$2
  fold "$1"; name=$REPLY; REPLY=''
  case "$name" in
    .git|.ssh|.gnupg) REPLY="a protected folder: $1"; return ;;
    *.photoslibrary|*.photolibrary|*.migratedphotolibrary|*.aplibrary) REPLY='a photo library'; return ;;
    *.fcpbundle|*.imovielibrary|*.tvlibrary|*.musiclibrary|*.logicx|*.band) REPLY='a media library or project'; return ;;
    *.sparsebundle|*.backupbundle|mobilesync) REPLY='a backup'; return ;;
  esac
  [[ "$kind" == file ]] && return
  case "$name" in
    (.|)(claude|anthropic)*|com.anthropic.*) REPLY='a Claude folder' ;;
    onedrive|onedrive[\ -]*|dropbox|dropbox\ \(*|google\ drive|googledrive-*|icloud\ drive*|nextcloud|'mobile documents'|cloudstorage) REPLY='a folder synchronised with a cloud' ;;
    keychains) REPLY='saved passwords' ;;
  esac
}
# The same names for find. Inside node_modules a name like claude-code is a public package, not the user's data.
typeset -ga KEEP_EXPR=(
  -flags +dataless -o -iname .git -o -iname .ssh -o -iname .gnupg
  -o -iname '*.photoslibrary' -o -iname '*.photolibrary' -o -iname '*.migratedphotolibrary' -o -iname '*.aplibrary'
  -o -iname '*.fcpbundle' -o -iname '*.imovielibrary' -o -iname '*.tvlibrary' -o -iname '*.musiclibrary' -o -iname '*.logicx' -o -iname '*.band'
  -o -iname '*.sparsebundle' -o -iname '*.backupbundle' -o -iname mobilesync
  -o -type d ! -ipath '*/node_modules/*' '('
    -iname 'claude*' -o -iname '.claude*' -o -iname 'anthropic*' -o -iname '.anthropic*' -o -iname 'com.anthropic.*'
    -o -iname onedrive -o -iname 'onedrive[ -]*' -o -iname dropbox -o -iname 'dropbox (*' -o -iname 'google drive' -o -iname 'googledrive-*'
    -o -iname 'icloud drive*' -o -iname nextcloud -o -iname 'mobile documents' -o -iname cloudstorage -o -iname keychains ')' )

# Protected places. Sets REPLY to the reason to refuse, or ''.
protected_reason() {
  local full=$1 mode=$2 tree id below part dir stop full_f anchor
  local -a names
  fold "$full"; full_f=$REPLY; REPLY=''
  if [[ "$full" == / ]]; then REPLY='the root of the disk'; return; fi
  for tree in "$G_TREES[@]"; do
    if inside "$full_f" "$tree"; then REPLY="protected folder: $tree"; return; fi
    if inside "$tree" "$full_f"; then REPLY="contains a protected folder: $tree"; return; fi
  done
  for id in "$P_IDS[@]"; do
    if (( ${+G_TREE_IDS[$id]} )); then REPLY="protected folder: $G_TREE_IDS[$id]"; return; fi
  done
  if inside "$full_f" "$G_HOME_F"; then below=${full:${#G_HOME}}
  elif inside "$full_f" "$G_TEMP_F"; then below=${full:${#G_TEMP}}
  else
    if inside "$full_f" /users || inside "$full_f" "${G_HOME_F:h}"; then REPLY='the home folder of another user'; return; fi
    for tree in /system /library /usr /opt /volumes /bin /sbin /applications /private /dev /cores /network; do
      if inside "$full_f" "$tree"; then REPLY="a system folder or another disk: $tree"; return; fi
    done
    if inside "$G_HOME_F" "$full_f"; then REPLY='contains your home folder'; return; fi
    REPLY='outside your home folder'; return
  fi
  for anchor in "$G_ANCHORS[@]"; do
    inside "$anchor" "$full_f" || continue
    [[ "$anchor" == "$full_f" && "$mode" == Contents && ( "$full_f" == "$G_TEMP_F" || "$full_f" == "$G_HOME_F/library/logs" ) ]] && continue
    REPLY="is or contains a main folder: $anchor"; return
  done
  # The user's own folder name does not count (the user may be called Claude).
  names=(${(s:/:)below})
  for part in "$names[@]"; do
    if [[ "$part" == "$names[-1]" && $P_TYPE == $T_FILE ]]; then protected_name "$part" file; else protected_name "$part" folder; fi
    [[ -n "$REPLY" ]] && return
  done
  if inside "$full_f" "$G_SCRIPT_F"; then REPLY='the folder this script runs from'; return; fi
  if inside "$G_SCRIPT_F" "$full_f" && [[ "$full_f" != "$G_TEMP_F" ]]; then REPLY='contains the folder this script runs from'; return; fi
  # Projects: a .git here or in any folder above, up to the home or temp folder.
  dir=$full; stop=$G_HOME
  inside "$full_f" "$G_TEMP_F" && stop=$G_TEMP
  while [[ "$dir" != "$stop" && "$dir" == /?* ]]; do
    if item_info "$dir/.git"; then REPLY="a project with a .git folder: $dir"; return; fi
    dir=${dir:h}
  done
  REPLY=''
}
# The only places that may be cleaned (see references/catalog.md). Sets REPLY to '' or the reason to refuse,
# C_KIND (temp, items, tree) and C_APPS (apps that use this place).
not_allowed_reason() {
  local full=$1 mode=$2 full_f relative line
  local -a field
  typeset -g C_KIND=tree C_FOLDER=''
  typeset -ga C_APPS=()
  fold "$full"; full_f=$REPLY; REPLY=''
  if inside "$full_f" "$G_TEMP_F"; then
    C_KIND=temp
    if [[ "${full_f#$G_TEMP_F}/" == */com.apple.* ]]; then REPLY='belongs to macOS'; return; fi
    [[ "$full_f" == "$G_TEMP_F" && "$mode" != Contents ]] && REPLY='only the contents of this folder may be removed (mode Contents)'
    return
  fi
  if inside "$full_f" "$G_HOME_F/downloads"; then
    [[ "$mode" == Whole ]] || REPLY='in Downloads only single named items may be removed (mode Whole)'
    return
  fi
  relative=${full_f#$G_HOME_F/}
  if [[ "$relative" == library/(application support|caches|logs)/com.apple.* && "$relative" != library/caches/com.apple.dt.xcode(|/*) ]]; then REPLY='belongs to macOS'; return; fi
  for line in ${(f)"$(allow_rules)"}; do
    field=("${(@s:;:)line}")
    [[ "$relative" =~ "^(${field[5]})(/|\$)" ]] || continue
    if [[ "$field[3]" == items && ! "$relative" =~ "^(${field[5]})\$" ]]; then continue; fi
    C_KIND=$field[3]
    if [[ "$field[4]" == '*' ]]; then
      C_APPS=("${${relative#library/application support/}%%/*}")
      # The folder and the app can have different names, so open files in the app's folder count too.
      C_FOLDER=$G_HOME/Library/Application\ Support/${${full:${#G_HOME}+29}%%/*}
    else C_APPS=("${(@s:,:)field[4]}"); fi
    C_APPS=("${(@)C_APPS:#}")
    [[ "$C_KIND" == items && "$mode" != Contents ]] && REPLY='only the contents of this folder may be removed (mode Contents)'
    return
  done
  REPLY='not on the list of places this script may clean'
}
# Looks for something inside that must be kept, or that cannot be read. Sets REPLY to the reason or ''.
inside_reason() {
  local found rc
  local -a except
  # MobileSync is the folder with iPhone backups, but iOS also has a program file with this name. Xcode copies it from the iPhone.
  fold "$1"
  if [[ "$REPLY" == "$G_HOME_F/library/developer/xcode/"(ios|watchos|tvos|visionos)" devicesupport"(|/*) ]]; then
    except=(! '(' -type f -ipath '*/mobilesync.framework/mobilesync' ')')
  fi
  found=$(/usr/bin/find -x "$1" '(' "$KEEP_EXPR[@]" ')' "$except[@]" -print -quit 2>/dev/null); rc=$?
  REPLY=''
  if [[ -n "$found" ]]; then
    found=${found%%$'\n'*}
    protected_name "${found:t}" folder
    [[ -n "$REPLY" ]] || REPLY='files that are kept in a cloud'
    REPLY="contains $REPLY"
  elif (( rc )); then REPLY='a part of it cannot be read, so it cannot be checked (Terminal may need Full Disk Access)'; fi
}
# THE guard. Called for every plan entry before the list is shown and again right before deleting.
# Returns 0 when the path may be cleaned. Sets V_WHY, V_PATH, V_EXISTS, V_KIND, V_ID, V_APPS.
check_path() {
  local mode=$2 mount full_f
  typeset -g V_WHY='the path cannot be checked' V_PATH='' V_EXISTS=0 V_KIND=tree V_ID='' V_FOLDER=''
  typeset -ga V_APPS=()
  if [[ "$mode" != (Contents|Whole) ]]; then V_WHY='unknown mode (use Contents or Whole)'; return 1; fi
  if (( ! G_READY )); then V_WHY='the protected folders are not known'; return 1; fi
  canonical_path "$1" || { V_WHY=${P_WHY:-$V_WHY}; return 1 }
  V_PATH=$P_PATH; V_EXISTS=$P_EXISTS; V_ID=$P_ID
  protected_reason "$V_PATH" "$mode"
  [[ -z "$REPLY" ]] || { V_WHY=$REPLY; return 1 }
  not_allowed_reason "$V_PATH" "$mode"
  [[ -z "$REPLY" ]] || { V_WHY=$REPLY; return 1 }
  V_KIND=$C_KIND; V_FOLDER=$C_FOLDER; V_APPS=("$C_APPS[@]")
  if (( V_EXISTS )); then
    if (( P_TYPE != T_DIR && P_TYPE != T_FILE )); then V_WHY='not a normal file or folder'; return 1; fi
    if [[ "$mode" == Contents ]] && (( P_TYPE != T_DIR )); then V_WHY='mode Contents needs a folder, this is a file'; return 1; fi
    if (( ! ${G_DEVICES[(Ie)$P_DEVICE]} )); then V_WHY='on another disk'; return 1; fi
    fold "$V_PATH"; full_f=$REPLY
    for mount in "$G_MOUNTS[@]"; do
      if inside "$mount" "$full_f"; then V_WHY='another disk is mounted inside it'; return 1; fi
    done
    # Places of the kind temp and items are judged item by item in removable_items instead.
    if [[ "$V_KIND" != tree && "$mode" == Contents ]]; then
      /bin/ls -f -- "$V_PATH" >/dev/null 2>&1 || { V_WHY='it cannot be read (Terminal may need Full Disk Access in System Settings > Privacy & Security)'; return 1 }
    else
      inside_reason "$V_PATH"
      [[ -z "$REPLY" ]] || { V_WHY=$REPLY; return 1 }
    fi
  fi
  V_WHY=''
  return 0
}

# ------------------------------------------------------------
#  What is in use
# ------------------------------------------------------------

# Running programs of this user: lower-case app or program name -> process numbers.
# RUNNING_MAIN: only what the user opened (macOS starts those, so their parent is process 1). These may be closed.
# RUNNING_OTHER: copies of an app started by another program, e.g. Chrome by a render -> the names of those programs.
# PROCESSES: the full names of all programs, of all users.
typeset -gA RUNNING RUNNING_MAIN RUNNING_OTHER
typeset -ga PROCESSES
list_processes() { /bin/ps -axww -o pid=,ppid=,uid=,comm= 2>/dev/null }
load_running() {
  local line pid parent owner exe name main out
  local -A exe_of parent_of copies
  RUNNING=(); RUNNING_MAIN=(); RUNNING_OTHER=(); PROCESSES=()
  out=$(list_processes) || return 1
  for line in ${(f)out}; do
    line=${line##[[:space:]]#}; pid=${line%%[[:space:]]*}
    line=${${line#$pid}##[[:space:]]#}; parent=${line%%[[:space:]]*}
    line=${${line#$parent}##[[:space:]]#}; owner=${line%%[[:space:]]*}
    exe=${${line#$owner}##[[:space:]]#}
    PROCESSES+=("$exe"); [[ "$pid" == <-> ]] && exe_of[$pid]=$exe
    [[ "$owner" == "$UID" && "$pid" == <-> ]] || continue
    if [[ "$exe" == */*.app/* ]]; then
      name=${${exe%%.app/*}:t}
      # The program itself, not its helpers (also not an app inside this app). Only these may be closed, and only from Applications.
      main=${exe#*.app/Contents/MacOS/}
      if [[ "$exe" == (/Applications|$HOME/Applications)/* && "$main" != */* && "$exe" == "${exe%%.app/*}.app/Contents/MacOS/$main" ]]; then copies[$pid]=${(L)name}; parent_of[$pid]=$parent; fi
      RUNNING[${(L)name}]+=" $pid"
    fi
    # Steam starts from its own folder, not from Applications.
    if [[ "$exe" == "$HOME/Library/Application Support/Steam/Steam.AppBundle/"*/steam_osx ]]; then copies[$pid]=steam; parent_of[$pid]=$parent; RUNNING[steam]+=" $pid"; fi
    RUNNING[${(L)exe:t}]+=" $pid"
  done
  for pid name in "${(@kv)copies}"; do
    parent=$parent_of[$pid]
    if [[ "$parent" == 1 ]]; then RUNNING_MAIN[$name]+=" $pid"; continue; fi
    # A second process of the same app goes with its parent.
    [[ "${copies[$parent]:-}" == "$name" ]] && continue
    main=${${exe_of[$parent]:-}:t}; main=${main:-another program}
    [[ ", ${RUNNING_OTHER[$name]:-}, " == *", $main, "* ]] || RUNNING_OTHER[$name]+="${RUNNING_OTHER[$name]:+, }$main"
  done
  (( ${#RUNNING} ))
}
# Sets REPLY to the first of the given apps that runs, or ''. A name may end with *.
running_app() {
  local app start one
  for app in "$@"; do
    REPLY=$app
    (( ${+RUNNING[${(L)app}]} )) && return 0
    [[ "$app" == *'*' ]] || continue
    start=${(L)${app%'*'}}
    for one in "${(@k)RUNNING}"; do [[ "$one" == "$start"* ]] && return 0; done
  done
  REPLY=''
  return 1
}
# The same for the place that check_path has just accepted. Needs load_running and load_open_files.
place_in_use() {
  running_app "$V_APPS[@]" && return 0
  [[ -n "$V_FOLDER" ]] && is_open "$V_FOLDER" || return 1
  REPLY="the app of the folder ${V_FOLDER:t}"
}
# Files that this user's programs have open. macOS would delete them without a word.
typeset -ga OPEN_FILES
list_open_files() { /usr/sbin/lsof -w -n -P -u $UID -F n 2>/dev/null }
# Argument: the function that gives the list (only the user's programs, or all with the password).
load_open_files() {
  local out rc one
  local -a decoded
  OPEN_FILES=()
  out=$(${1:-list_open_files}; print -r -- "rc$?")
  rc=${out##*$'\n'rc}
  # A complete list always has the files of this zsh itself.
  [[ "$rc" == (0|1) && "$out" == *$'\nn/'*/zsh* ]] || return 1
  OPEN_FILES=(${(f)out})
  OPEN_FILES=("${(@)${(@M)OPEN_FILES:#n/*}#n}")
  # lsof writes a backslash as \\, a line break as \n, other odd characters as \x.. or ^X. Both forms are kept.
  for one in "${(@M)OPEN_FILES:#*[\\^]*}"; do decoded+=("${(g::)one}" "${(g:c:)one}"); done
  OPEN_FILES+=("$decoded[@]")
}
# True when the file or folder, or something inside it, is open.
is_open() { (( ${#${(@M)OPEN_FILES:#${1}(|/*)}} )) }
# ------------------------------------------------------------
#  Measuring and deleting. Neither ever goes through a symbolic link or onto another disk.
# ------------------------------------------------------------

# olderThanDays from the plan; REPLY=-1 when it is not a whole number, -2 when it is more than 3650
# (find cannot work with dates before 1970). The temp folder always gets at least 2 days.
min_age_days() {
  REPLY=0
  if [[ -n "$1" ]]; then
    if [[ "$1" == big ]]; then REPLY=-2; return; fi
    if [[ "$1" != <-> ]]; then REPLY=-1; return; fi
    if (( ${#1} > 5 )) || (( 10#$1 > 3650 )); then REPLY=-2; return; fi
    REPLY=$(( 10#$1 ))
  fi
  if [[ "$2" == temp ]] && (( REPLY < 2 )); then REPLY=2; fi
}
# What lies directly in a folder: CHILDREN (full paths). Not with zsh's own *, because on a Mac that turns
# accents into another form than the one find and lsof print, and then "keep this" would not be recognised.
typeset -ga CHILDREN
list_children() {
  local out
  CHILDREN=()
  out=$(/usr/bin/find -x "$1" -mindepth 1 -maxdepth 1 -print0 2>/dev/null) || return 1
  CHILDREN=("${(@0)out}"); CHILDREN=("${(@)CHILDREN:#}")
}
# On its own, so that a test can make it fail.
find_tree() { /usr/bin/find -x "$@" }
# What exactly would be removed for an entry that passed the guard (uses V_PATH, V_KIND). Sets ITEMS (full paths),
# KEPT (how many stay) and KEPT_WHY (when everything stays because the check failed). Arguments: mode, days, now (seconds)
removable_items() {
  local mode=$1 days=$2 now=$3 root=$V_PATH out rc errors one rest cutoff='' item_f
  local -a all found expr
  local -A skip
  typeset -ga ITEMS=()
  typeset -g KEPT=0 KEPT_WHY=''
  if [[ "$mode" == Whole ]]; then all=("$root")
  else
    list_children "$root" || { KEPT_WHY='its contents could not be listed'; return 0 }
    all=("$CHILDREN[@]")
  fi
  (( ${#all} )) || return 0
  # One walk for the whole folder: which items hold something new or something protected?
  if [[ "$V_KIND" != tree ]] || (( days > 0 )); then
    [[ "$V_KIND" != tree ]] && expr=("$KEEP_EXPR[@]")
    [[ "$V_KIND" == temp ]] && expr+=(-o -type s -o -type p -o -iname 'com.apple.*')
    if (( days > 0 )); then
      (( now - days * 86400 > 86400 )) && strftime -s cutoff '%Y-%m-%d %H:%M:%S' $(( now - days * 86400 ))
      if [[ "$cutoff" != [12][0-9](#c3)-[0-9][0-9]-[0-9][0-9]\ * ]]; then KEPT=${#all}; KEPT_WHY='the age limit could not be worked out'; return 0; fi
      (( ${#expr} )) && expr+=(-o)
      # New = written, created, or moved here lately (old files keep their old dates when they are unpacked).
      expr+=(-newermt "$cutoff" -o -newerBt "$cutoff" -o -newerct "$cutoff")
    fi
    [[ "$mode" == Whole ]] && rest=0 || rest=1
    # In out: what find found, then its error messages, then its exit code, each closed by NUL.
    # The messages are held back until find has ended, so they cannot land inside a name.
    out=$( { find_tree "$root" -mindepth $rest '(' "$expr[@]" ')' -print0 -prune 2>&1 >&4 4>&- | /usr/bin/awk '{e = e $0 "\n"} END {printf "%s", e}' >&4
      print -rN -- '' "$pipestatus[1]" >&4 } 4>&1 )
    found=("${(@0)out}")
    KEPT_WHY='it could not be checked completely'
    if (( ${#found} < 3 )); then KEPT=${#all}; return 0; fi
    rc=$found[-2]; errors=$found[-3]; found=("${(@)found[1,-4]}")
    if [[ "$rc" != (0|1) || ( "$rc" == 1 && -z "$errors" ) ]]; then KEPT=${#all}; return 0; fi
    # Something could not be read: leave the items it belongs to. An error that is not understood keeps everything.
    for one in "${(@f)errors}"; do
      [[ -n "$one" ]] || continue
      if [[ "$mode" == Contents && "$one" == "find: $root/"*": "* ]]; then
        one=${${one#find: }%: *}; rest=${one#$root/}
        if (( ${all[(Ie)$root/${rest%%/*}]} )); then found+=("$one"); continue; fi
      fi
      KEPT=${#all}; return 0
    done
    KEPT_WHY=''
    for one in "$found[@]"; do
      [[ -n "$one" ]] || continue
      if [[ "$mode" == Whole ]]; then skip[$root]=1; else rest=${one#$root/}; rest=${rest%%/*}; skip[$root/$rest]=1; fi
    done
  fi
  # Files that are open right now. The names from lsof are the real ones, like ours.
  # $root is compared as plain text here, whatever characters it has.
  for one in "${(@M)OPEN_FILES:#${root}(|/*)}"; do
    if [[ "$mode" == Whole ]]; then skip[$root]=1; else rest=${one#$root/}; skip[$root/${rest%%/*}]=1; fi
  done
  for one in "$all[@]"; do
    if (( ${+skip[$one]} )); then (( KEPT++ )); continue; fi
    if [[ "$V_KIND" != tree ]]; then
      protected_name "${one:t}" folder
      if [[ -n "$REPLY" || "${(L)one:t}" == com.apple.* ]]; then (( KEPT++ )); continue; fi
      fold "$one"; item_f=$REPLY
      if inside "$G_SCRIPT_F" "$item_f" || inside "$item_f" "$G_SCRIPT_F"; then (( KEPT++ )); continue; fi
    fi
    ITEMS+=("$one")
  done
  return 0
}
# Space on the disk used by the given items, in KB. An estimate: clones share their blocks.
# USED_MORE is " or more" when a part could not be measured.
used_kb() {
  local out
  typeset -g USED_MORE=''
  (( $# )) || { REPLY=0; return }
  out=$(print -rNn -- "$@" | /usr/bin/xargs -0 /usr/bin/du -skx -- 2>/dev/null | /usr/bin/awk '{s+=$1} END {printf "%d", s}'; print -r -- " $pipestatus[2]")
  [[ "${out##* }" == 0 ]] || USED_MORE=' or more'
  REPLY=${out%% *}; [[ "$REPLY" == <-> ]] || REPLY=0
}
# The only function that deletes. All items lie directly in the folder $1, whose id (disk:number) was $2.
# It first goes into that folder and checks that it is still the same one. From then on the folder
# cannot be swapped for a link, because rm gets only names inside it. rm never follows links.
# Returns 3 when the folder has changed. Prints what rm complained about.
remove_inside() (
  local parent=$1 id=$2 name
  local -a names
  shift 2
  builtin cd -q -P -- "$parent" 2>/dev/null || exit 3
  item_info . || exit 3
  [[ "$ITEM[id]" == "$id" && "$(/bin/pwd -P)" == "$parent" ]] || exit 3
  for name in "$@"; do
    [[ -n "$name" && "$name" != (.|..) && "$name" != */* ]] || exit 3
    names+=("./$name")
  done
  while (( ${#names} )); do
    /bin/rm -rfx -- "${(@)names[1,200]}" 2>&1
    names=("${(@)names[201,-1]}")
  done
  exit 0
)
# Deletes the items and sets REPLY to the log line. "removed" only when nothing is left.
# Arguments: label, id of the folder that holds the items, items (full paths in one folder)
remove_items() {
  local label=$1 parent_id=$2 parent one errors rc why='in use or no access'
  local -a left
  shift 2
  parent=${1:h}
  errors=$(remove_inside "$parent" "$parent_id" "${(@)@:t}"); rc=$?
  if (( rc == 3 )); then REPLY="  REFUSED: $label - a folder above it was moved or became a link; it was left alone"; return; fi
  for one in "$@"; do item_info "$one" && left+=("$one"); done
  if (( ! ${#left} )); then REPLY="  removed: $label  (items: $#)"; return; fi
  if [[ "$errors" == *'Operation not permitted'* ]]; then why='macOS did not allow it: the item is locked, or Terminal needs Full Disk Access in System Settings > Privacy & Security'
  elif [[ "$errors" == *'Permission denied'* ]]; then why='it belongs to another account'
  elif [[ "$errors" == *'not empty'* ]]; then why='a program is still writing there'; fi
  used_kb "$left[@]"; format_mb $REPLY
  REPLY="  NOT fully removed: $label  (left: $REPLY MB$USED_MORE in ${#left} of $# items - $why)"
}

# ------------------------------------------------------------
#  The plan
# ------------------------------------------------------------

# Turns the plan text into simple lines in PLAN: letter, then fields. Returns 1 when it is not a valid plan.
read_plan() {
  local lines
  typeset -ga PLAN=()
  lines=$(print -r -- "$1" | /usr/bin/jq -r '
    def bad: test("[\\x00-\\x1f\\x7f-\\x9f]");
    def show: if type == "string" then . else tojson end | gsub("[\\x00-\\x1f\\x7f-\\x9f]"; "?");
    def many: if . == null then [] elif type == "array" then . else [.] end;
    def names($letter): many[] | if type == "string" and test("\\S") and (bad | not) then [$letter, "ok", .] else [$letter, "bad", show] end;
    def days: if . == null then "" elif type == "number" and . >= 0 and . == floor then (if . > 3650 then "big" else (floor | tostring) end)
      elif type == "string" and test("^[0-9]+$") then (if length > 5 or tonumber > 3650 then "big" else . end) else "bad" end;
    if type != "object" then error("not an object") else . end
    | (.closeApps | names("C")),
      (.groups | many[] | if type != "object" then ["X", "group", show] else
        ["G", (if (.title // "") == "" then "(no title)" else .title end | show), (.note // "" | show)],
        (.entries | many[] | if type != "object" then ["X", "entry", show]
          elif (.path | type) != "string" then ["E", "the path must be text in quotes", (.path | show), "", ""]
          elif (.path | bad) then ["E", "line break or control character in the path", (.path | show), "", ""]
          else ["E", "", .path, (.mode | if type == "string" then show else "" end), (.olderThanDays | days)] end) end),
      (if .dedupeDownloads == true then ["D"] else empty end),
      (.system | if type == "object" then (if .simctlUnavailable == true then ["S", "simctl"] else empty end),
        (if .adobeLeftovers == true then ["S", "adobe"] else empty end),
        (if .thinLocalSnapshots == true then ["S", "snapshots"] else empty end) else empty end),
      (.uninstallApps | names("U"))
    | join("\u001f")' 2>/dev/null) || return 1
  PLAN=("${(@f)lines}")
  PLAN=("${(@)PLAN:#}")
}

# ------------------------------------------------------------
#  Steps
# ------------------------------------------------------------

# Group: title, note, then entry lines from read_plan
run_group() {
  local group=$1 note=$2 line target mode days parent_id more='' total=0 number=0 extra one kb index
  local -a field shown_path shown_mode shown_days items
  local -A approved
  shift 2
  title "$group"
  [[ -n "$note" ]] && hint "$note"
  load_running && load_open_files || { log "  REFUSED: $group - cannot check which programs and files are in use"; return }
  for line in "$@"; do
    field=("${(@ps:$SEP:)line}")
    if [[ -n "$field[2]" ]]; then log "  REFUSED: $field[3] - $field[2]"; continue; fi
    target=$field[3]; mode=$field[4]
    expand_home "$target"
    if ! check_path "$REPLY" "$mode"; then log "  REFUSED: $target - $V_WHY"; continue; fi
    min_age_days "$field[5]" "$V_KIND"; days=$REPLY
    if (( days == -2 )); then log "  REFUSED: $target - olderThanDays may be at most 3650 (ten years)"; continue; fi
    if (( days < 0 )); then log "  REFUSED: $target - olderThanDays must be a whole number"; continue; fi
    (( V_EXISTS )) || continue
    if place_in_use; then log "  SKIPPED: $V_PATH - $REPLY is running (quit it and run the script again)"; continue; fi
    removable_items "$mode" $days $EPOCHSECONDS
    if [[ -n "$KEPT_WHY" ]]; then log "  kept: $V_PATH - $KEPT_WHY"; continue; fi
    if (( ! ${#ITEMS} )); then (( KEPT )) && say "  nothing to remove now: $V_PATH (new, protected or in use: $KEPT)"; continue; fi
    (( number++ ))
    shown_path+=("$V_PATH"); shown_mode+=("$mode"); shown_days+=($days)
    for one in "$ITEMS[@]"; do item_info "$one" && approved[$number/$one]=$ITEM[id]; done
    used_kb "$ITEMS[@]"; kb=$REPLY; (( total += kb ))
    extra=$USED_MORE; [[ -n "$USED_MORE" ]] && more=$USED_MORE
    [[ "$mode" == Contents ]] && extra+="  (contents, items: ${#ITEMS})"
    (( days > 0 )) && extra+="  (only older than $days days)"
    (( KEPT )) && extra+="  (new, protected or in use, stays: $KEPT)"
    format_mb $kb; printf -v one '  %9s MB  ' "$REPLY"
    say "$one$V_PATH$extra"
  done
  if (( ! number )); then print '  (nothing to remove)'; return; fi
  format_gb $total; hint "TOTAL: about $REPLY GB$more"
  if ! ask '  Delete the above PERMANENTLY?'; then log "SKIPPED: $group"; return; fi
  load_running && load_open_files || { log "  REFUSED: $group - cannot check which programs and files are in use"; return }
  for (( index = 1; index <= number; index++ )); do
    target=$shown_path[index]; mode=$shown_mode[index]; days=$shown_days[index]
    # The same guard again: things may have changed while the question was open.
    if ! check_path "$target" "$mode"; then log "  REFUSED: $target - $V_WHY"; continue; fi
    if place_in_use; then log "  SKIPPED: $target - $REPLY is running"; continue; fi
    items=()
    if (( V_EXISTS )); then
      removable_items "$mode" $days $EPOCHSECONDS
      # Only what was on the list and is still the same file or folder.
      for one in "$ITEMS[@]"; do item_info "$one" && [[ "${approved[$index/$one]:-}" == "$ITEM[id]" ]] && items+=("$one"); done
    fi
    if [[ -n "$KEPT_WHY" ]]; then log "  kept: $target - $KEPT_WHY"; continue; fi
    if (( ! ${#items} )); then log "  nothing left to remove: $target"; continue; fi
    item_info "${items[1]:h}"; parent_id=$ITEM[id]
    remove_items "$target" "$parent_id" "$items[@]"
    log "$REPLY"
  done
}

# Duplicates: "file (1).ext", "file 2.ext", "file-2.ext" or "file copy.ext" next to an identical "file.ext".
# Sets REPLY to the original or ''.
duplicate_original() {
  local copy=$1 name=${1:t} base ext='' original size flags
  local -a match mbegin mend
  REPLY=''
  item_info "$copy" && (( ITEM[type] == T_FILE && ITEM[size] > 0 )) || return
  size=$ITEM[size]
  base=$name
  if [[ "$name" == ?*.* ]]; then ext=.${name##*.}; base=${name%.*}; fi
  # file.tar.gz: the number is before both endings
  if [[ "$base" == ?*.tar ]]; then ext=.tar$ext; base=${base%.tar}; fi
  [[ "$base" =~ '^(.+)( \([0-9]+\)|-[0-9]+| [0-9]+| copy| copy [0-9]+)$' ]] || return
  original=${copy:h}/$match[1]$ext
  item_info "$original" && (( ITEM[type] == T_FILE && ITEM[size] == size )) || return
  # Files that are only in a cloud are left alone (comparing would download them).
  flags=$(/usr/bin/stat -f %Sf -- "$copy" "$original" 2>/dev/null) || return
  [[ "$flags" == *dataless* ]] && return
  /usr/bin/cmp -s -- "$copy" "$original" && REPLY=$original
}
# Identical duplicates in Downloads (compared byte by byte). The originals stay.
run_dedupe() {
  local folder=$G_HOME/Downloads one parent_id problem size total=0
  local -a copies ordered
  local -A ids originals sizes
  title 'Identical duplicates in Downloads'
  # A probe name: Downloads that is a link or lies in a cloud is refused before any file is read.
  if ! check_path "$folder/cleanup probe" Whole; then log "  REFUSED: $folder - $V_WHY"; return; fi
  if ! problem=$(/bin/ls -f -- "$folder" 2>&1 >/dev/null); then
    [[ "$problem" == *'not permitted'* ]] && log "  REFUSED: $folder - Terminal may not read it (System Settings > Privacy & Security > Files and Folders)" || print '  (none)'
    return
  fi
  load_open_files || { log '  REFUSED: duplicates in Downloads - cannot check which files are in use'; return }
  # Longest name first, so "a (1) (1)" goes before "a (1)" and each copy still has its original.
  list_children "$folder" || { log "  REFUSED: $folder - its contents could not be listed"; return }
  for one in "$CHILDREN[@]"; do printf -v size '%05d' ${#one}; ordered+=("$size $one"); done
  for one in "${(@O)ordered}"; do
    one=${one#* }
    duplicate_original "$one"; [[ -n "$REPLY" ]] || continue
    if is_open "$one"; then log "  SKIPPED: $one - it is open in a program"; continue; fi
    problem=$REPLY
    if check_path "$one" Whole && item_info "$V_PATH"; then
      copies+=("$V_PATH"); ids[$V_PATH]=$V_ID; originals[$V_PATH]=${problem:t}; sizes[$V_PATH]=$(( ITEM[blocks] / 2 )); (( total += ITEM[blocks] / 2 ))
    else log "  REFUSED: $one - $V_WHY"; fi
  done
  if (( ! ${#copies} )); then print '  (none)'; return; fi
  for one in "$copies[@]"; do
    format_mb $sizes[$one]; printf -v size '  %9s MB  ' "$REPLY"
    say "$size$one  (same as: $originals[$one])"
  done
  format_gb $total; hint "TOTAL: about $REPLY GB"
  if ! ask "  Delete ${#copies} identical copies PERMANENTLY (the originals stay)?"; then log 'SKIPPED: duplicates in Downloads'; return; fi
  load_open_files || { log '  REFUSED: duplicates in Downloads - cannot check which files are in use'; return }
  item_info "$folder"; parent_id=$ITEM[id]
  for one in "$copies[@]"; do
    if is_open "$one"; then log "  SKIPPED: $one - it is open in a program"; continue; fi
    if check_path "$one" Whole && [[ "$V_ID" == "$ids[$one]" ]]; then duplicate_original "$one"; else REPLY=''; fi
    if [[ -z "$REPLY" ]]; then log "  kept: $one (changed since the list was shown)"; continue; fi
    remove_items "$one" "$parent_id" "$one"
    log "$REPLY"
  done
}

# Closes the apps whose caches are cleaned. Only apps from Applications, never the one this window runs in.
run_close_apps() {
  local name key pid one parent=$$ waited
  local -a pids names still
  local -A mine
  load_running || { log '  REFUSED: closeApps - cannot check which programs are running'; return }
  while (( parent > 1 )); do
    mine[$parent]=1
    parent=$(/bin/ps -o ppid= -p $parent 2>/dev/null); parent=${parent//[^0-9]/}; [[ -n "$parent" ]] || break
  done
  for name in "$@"; do
    key=${(L)${name%.app}}
    if [[ "$key" == claude* ]]; then log "  REFUSED: closeApps - $name is a Claude app"; continue; fi
    if (( ${+RUNNING_OTHER[$key]} )); then
      one=''; (( ${+RUNNING_MAIN[$key]} )) && one=' also'
      log "  closeApps: $name is$one used by another program ($RUNNING_OTHER[$key]); that copy is left running, so the cache of $name stays"
    fi
    if (( ! ${+RUNNING_MAIN[$key]} )); then
      if (( ${+RUNNING_OTHER[$key]} )); then :
      elif (( ${+RUNNING[$key]} )); then log "  closeApps: $name is running, but it is not an app from Applications; quit it yourself"
      else log "  closeApps: $name is not running"; fi
      continue
    fi
    for pid in ${=RUNNING_MAIN[$key]}; do
      if (( ${+mine[$pid]} )); then log "  REFUSED: closeApps - this window runs inside $name"; continue 2; fi
    done
    names+=("$name"); pids+=(${=RUNNING_MAIN[$key]})
  done
  (( ${#pids} )) || return 0
  print
  hint "Running: ${(j:, :)names}. Save your work and close these apps first."
  ask 'Tell them to quit now? They may not ask to save: unsaved work can be LOST.' || { log 'SKIPPED: closing apps (the caches of running apps stay)'; return }
  # Ask again who is running: a process number may belong to another program by now.
  if ! load_running; then log 'FAILED: closing apps - cannot check which programs are running; no app was told to quit'; return; fi
  for name in "$names[@]"; do
    for pid in ${=RUNNING_MAIN[${(L)${name%.app}}]:-}; do (( ${pids[(Ie)$pid]} )) && kill -TERM $pid 2>/dev/null; done
  done
  for (( waited = 0; waited < 10; waited++ )); do
    zselect -t 100; still=()
    if ! load_running; then log 'FAILED: closing apps - they were told to quit, but the result could not be checked'; return; fi
    for name in "$names[@]"; do (( ${+RUNNING_MAIN[${(L)${name%.app}}]} )) && still+=("$name"); done
    (( ${#still} )) || break
  done
  if (( ${#still} )); then log "Still running: ${(j:, :)still} (their caches will stay)"; else log "Closed: ${(j:, :)names}"; fi
}

# Simulators for iOS versions that are no longer installed
unavailable_simulators() { 
  local list
  list=$(/usr/bin/xcrun simctl list -j devices unavailable 2>/dev/null) && [[ -n "$list" ]] || return 1
  print -r -- "$list" | /usr/bin/jq -r '.devices[][] | "\(.name)  \(.udid)"' 2>/dev/null
}
run_simctl() {
  local rc one text
  local -a before after
  title 'Xcode simulators that no longer work'
  # Without this check xcrun would offer to install the developer tools.
  if ! /usr/bin/xcode-select -p >/dev/null 2>&1 || ! /usr/bin/xcrun --find simctl >/dev/null 2>&1; then print '  (Xcode is not installed)'; return; fi
  text=$(unavailable_simulators) || { log 'FAILED: simulators - Xcode did not give the list'; return }
  before=(${(f)text})
  if (( ! ${#before} )); then print '  (none)'; return; fi
  for one in "$before[@]"; do say "  $one"; done
  hint 'Test apps and their data in these simulators are deleted with them.'
  if ! ask "  Delete these ${#before} simulators PERMANENTLY?"; then log 'SKIPPED: simulators'; return; fi
  /usr/bin/xcrun simctl delete unavailable; rc=$?
  text=$(unavailable_simulators) || { log 'FAILED: simulators - the result could not be checked'; return }
  after=(${(f)text})
  if (( rc )); then log "FAILED: simctl delete unavailable - exit code $rc"
  elif (( ${#after} )); then log "NOT fully removed: simulators (left: ${#after} of ${#before})"
  else log "removed: ${#before} simulators that no longer work"; fi
}

# Local Time Machine snapshots: only tmutil may touch them.
list_snapshots() {
  local list
  list=$(/usr/bin/tmutil listlocalsnapshots / 2>/dev/null) || return 1
  print -rl -- ${(M)${(f)list}:#com.apple.TimeMachine.*}
}
run_snapshots() {
  local rc one text
  local -a before after
  title 'Local Time Machine snapshots'
  text=$(list_snapshots) || { log 'FAILED: snapshots - tmutil did not give the list'; return }
  before=(${(f)text})
  if (( ! ${#before} )); then print '  (none)'; return; fi
  for one in "$before[@]"; do say "  ${${one#com.apple.TimeMachine.}%.local}"; done
  hint 'They let you go back to an earlier version of a file without the backup disk.'
  hint 'macOS removes them by itself when space runs out. Backups on the backup disk are not touched.'
  if [[ "$(/usr/bin/tmutil status 2>/dev/null)" != *'Running = 0'* ]]; then log 'SKIPPED: snapshots - a Time Machine backup is running now, or this cannot be checked'; return; fi
  if ! ask "  Remove these ${#before} snapshots PERMANENTLY? (macOS will ask for your password)"; then log 'SKIPPED: snapshots'; return; fi
  /usr/bin/sudo -k -p '  Password of this Mac (it stays invisible): ' /usr/bin/tmutil thinlocalsnapshots / 9999999999999 4; rc=$?
  text=$(list_snapshots) || { log 'FAILED: snapshots - the result could not be checked'; return }
  after=(${(f)text})
  if (( rc )); then log "FAILED: snapshots - tmutil or sudo ended with exit code $rc (left: ${#after} of ${#before})"
  elif (( ${#after} )); then log "NOT fully removed: snapshots (left: ${#after} of ${#before}; macOS keeps the ones it needs)"
  else log "removed: ${#before} local snapshots"; fi
}

# ------------------------------------------------------------
#  Old installation packages of Adobe. They belong to root, so this is the only step that deletes with sudo.
# ------------------------------------------------------------

# The place is fixed here and never comes from the plan. The owner must be root (number 0).
typeset -g ADOBE_DIR=/System/Volumes/Data/.adobeTemp ROOT_UID=0 ADOBE_DAYS=30 PASSWORD_USED=0
# The password: asked once, forgotten before and after. as_root runs one fixed program with a list of arguments.
ask_password() { PASSWORD_USED=1; /usr/bin/sudo -k; /usr/bin/sudo -v -p '  Password of this Mac (it stays invisible): ' }
as_root() { /usr/bin/sudo -n -- "$@" }
drop_password() { /usr/bin/sudo -k; PASSWORD_USED=0 }
list_all_open_files() { as_root /usr/sbin/lsof -w -n -P -F n 2>/dev/null }

owned_by_root() { (( $2 == ROOT_UID )) }   # path, owner
# True for a real folder that nobody but root can change: owner, rights and extra access rules (ACL). Sets ITEM.
only_root_can_change() {
  local rules
  item_info "$1" && (( ITEM[type] == T_DIR )) || return 1
  owned_by_root "$1" $ITEM[uid] && (( ! ( ITEM[mode] & 8#022 ) )) || return 1
  rules=$(/bin/ls -lde -- "$1" 2>/dev/null) && [[ -n "$rules" && "$rules" != *$'\n'* ]]
}
# Is the folder what it should be? Sets REPLY to the reason or '', and A_DIR_ID. When this holds, nobody
# without the password can swap anything between the check and the deletion.
adobe_folder_problem() {
  local dir=$ADOBE_DIR mount full_f
  typeset -g A_DIR_ID=''
  if ! canonical_path "$dir"; then REPLY=$P_WHY; return; fi
  if [[ "$P_PATH" != "$dir" || "$P_TYPE" != "$T_DIR" ]]; then REPLY='it is not a real folder'; return; fi
  A_DIR_ID=$P_ID
  if (( ! G_READY )) || [[ "$P_DEVICE" != "$G_DEVICES[1]" ]]; then REPLY='it is on another disk'; return; fi
  while true; do
    if ! only_root_can_change "$dir"; then REPLY="$dir can be changed by others than root"; return; fi
    [[ "$dir" == / ]] && break
    dir=${dir:h}
  done
  fold "$ADOBE_DIR"; full_f=$REPLY
  for mount in "$G_MOUNTS[@]"; do
    if inside "$mount" "$full_f"; then REPLY='another disk is mounted inside it'; return; fi
  done
  REPLY=''
}
# Which packages may go. Argument: now (seconds). Sets AD_ITEMS (full paths), AD_IDS (path -> disk:number) and
# AD_KEPT (how many stay). Everything that is not surely an old package stays. Returns 1 when the folder cannot be listed.
adobe_packages() {
  local now=$1 limit cutoff one out rc
  typeset -ga AD_ITEMS=()
  typeset -gA AD_IDS=()
  typeset -g AD_KEPT=0
  limit=$(( now - ADOBE_DAYS * 86400 ))
  (( limit > 86400 )) && strftime -s cutoff '%Y-%m-%d %H:%M:%S' $limit && [[ "$cutoff" == [12][0-9](#c3)-* ]] || return 1
  list_children "$ADOBE_DIR" || return 1
  for one in "$CHILDREN[@]"; do
    (( AD_KEPT++ ))
    [[ "${one:t}" == [0-9A-Fa-f](#c8)-[0-9A-Fa-f](#c4)-[0-9A-Fa-f](#c4)-[0-9A-Fa-f](#c4)-[0-9A-Fa-f](#c12) ]] || continue
    only_root_can_change "$one" || continue
    [[ "$ITEM[device]" == "${A_DIR_ID%%:*}" ]] && (( ITEM[mtime] < limit && ITEM[ctime] < limit )) || continue
    AD_IDS[$one]=$ITEM[id]
    # Anything inside that is new, protected, special, not root's or open to changes by others keeps the package. So does any error.
    out=$(find_tree "$one" '(' "$KEEP_EXPR[@]" -o -newermt "$cutoff" -o -newerBt "$cutoff" -o -newerct "$cutoff" \
      -o ! -user $ROOT_UID -o ! -type l -perm +022 -o -acl -o ! -type d ! -type f ! -type l ')' -print -quit 2>&1); rc=$?
    (( rc == 0 )) && [[ -z "$out" ]] || continue
    AD_ITEMS+=("$one"); (( AD_KEPT-- ))
  done
  return 0
}
# An installer or updater of Adobe at work? Sets REPLY to its name or ''. Creative Cloud itself and its helper
# com.adobe.acc.installer.v2 always run, so they do not count. Needs load_running.
adobe_installer() {
  local exe low
  for exe in "$PROCESSES[@]"; do
    low=${(L)exe}; REPLY=${exe:t}
    [[ "${low:t}" == com.adobe.acc.installer* ]] && continue
    [[ "$low" == */"adobe desktop common"/hdbox/* || "$low" == */.adobetemp/* ]] && return 0
    [[ "$low" == *(adobe|creative\ cloud)* && "${low:t}" == *(install|setup|updat|patch)* ]] && return 0
  done
  REPLY=''
  return 1
}
# The name of the product, from the package description, e.g. AdobePhotoshop25-Core. Sets REPLY.
adobe_product() {
  local -a found
  found=("$1"/*.pimx(N:t:r))
  REPLY=${found[1]:-unknown package}
}
run_adobe() {
  local one name day line errors why total=0 gone=0 dir_id
  local -a shown
  local -A ids names
  title 'Old installation packages of Adobe'
  if ! item_info "$ADOBE_DIR"; then print '  (none)'; return; fi
  adobe_folder_problem
  if [[ -n "$REPLY" ]]; then log "  REFUSED: $ADOBE_DIR - $REPLY"; return; fi
  dir_id=$A_DIR_ID
  if ! adobe_packages $EPOCHSECONDS; then log "  REFUSED: $ADOBE_DIR - its contents could not be checked"; return; fi
  if (( ! ${#AD_ITEMS} )); then print -r -- "  (nothing older than $ADOBE_DAYS days; left alone: $AD_KEPT)"; return; fi
  if ! load_running; then log "  REFUSED: $ADOBE_DIR - cannot check which programs are running"; return; fi
  if adobe_installer; then log "SKIPPED: Adobe packages - an Adobe installer or updater is running ($REPLY); let it finish first"; return; fi
  print -r -- "  $ADOBE_DIR"
  for one in "$AD_ITEMS[@]"; do
    ids[$one]=$AD_IDS[$one]
    adobe_product "$one"; names[$one]="$REPLY (${${one:t}%%-*})"
    item_info "$one"; strftime -s day '%Y-%m-%d' $ITEM[mtime]
    used_kb "$one"; (( total += REPLY )); format_mb $REPLY; printf -v line '  %9s MB  %s  ' "$REPLY$USED_MORE" "$day"
    say "$line$names[$one]"
  done
  shown=("$AD_ITEMS[@]")
  format_gb $total; hint "TOTAL: about $REPLY GB in ${#shown} packages. Newer or unclear ones stay: $AD_KEPT"
  hint 'Creative Cloud left these unpacked packages behind. It must not be installing or updating anything now.'
  if ! ask '  Delete them PERMANENTLY? (macOS will ask for your password)'; then log 'SKIPPED: Adobe packages'; return; fi

  # First the password, then all checks again, so that no time passes between the checks and the deletion.
  if ! ask_password; then drop_password; log 'FAILED: Adobe packages - no password or a wrong one; nothing was deleted'; return; fi
  why=''
  if ! load_open_files list_all_open_files; then why='cannot check which files are in use'
  elif ! load_running; then why='cannot check which programs are running'
  elif adobe_installer; then why="an Adobe installer or updater has started ($REPLY)"
  else
    adobe_folder_problem; why=$REPLY
    [[ -z "$why" && "$A_DIR_ID" != "$dir_id" ]] && why='the folder has changed'
    if [[ -z "$why" ]] && ! adobe_packages $EPOCHSECONDS; then why='its contents could not be checked'; fi
  fi
  if [[ -n "$why" ]]; then drop_password; log "FAILED: Adobe packages - $why; nothing was deleted"; return; fi
  for one in "$shown[@]"; do
    if (( ! ${AD_ITEMS[(Ie)$one]} )) || [[ "$AD_IDS[$one]" != "$ids[$one]" ]] || ! only_root_can_change "$one" || [[ "$ITEM[id]" != "$ids[$one]" ]]; then
      log "  kept: $names[$one] (changed since the list was shown)"; continue
    fi
    # The name is unique, so it is enough to look for it, however the path in front of it is written.
    if (( ${#${(@M)OPEN_FILES:#*/${one:t}(|/*)}} )); then log "  SKIPPED: $names[$one] - a program has it open"; continue; fi
    errors=$(as_root /bin/rm -rfx -- "$one" 2>&1)
    if ! item_info "$one"; then (( gone++ )); log "  removed: $names[$one]"; continue; fi
    why='in use or no access'
    [[ "$errors" == *'not permitted'* ]] && why='macOS did not allow it: allow Terminal in System Settings > Privacy & Security > App Management or Full Disk Access'
    [[ "$errors" == *sudo:* ]] && why='the password is no longer valid; run the script again'
    used_kb "$one"; format_mb $REPLY
    log "  NOT fully removed: $names[$one]  (left: $REPLY MB$USED_MORE - $why)"
  done
  drop_password
  log "Adobe packages: removed $gone of ${#shown}"
}

# Finds an app by its exact name. Sets A_PATH, A_ID, A_WHY (reason to refuse) and A_FOUND.
find_app() {
  local name=${1%.app} folder one
  typeset -g A_PATH='' A_ID='' A_WHY='' A_FOUND=0
  if [[ -z "$name" || "$name" == .* || "$name" == */* || "$name" == *[[:cntrl:]]* ]]; then A_WHY='only the exact name of an app is allowed, not a path'; return; fi
  for folder in "$G_APPS[@]"; do
    for one in "$folder"/*.app(ND); do
      [[ "${one:t}" == "$name.app" ]] || continue
      A_FOUND=1; A_PATH=$one
      break 2
    done
  done
  (( A_FOUND )) || return
  if ! canonical_path "$A_PATH"; then A_WHY=$P_WHY; return; fi
  if (( P_TYPE != T_DIR )); then A_WHY='not an app folder'; return; fi
  A_ID=$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - -- "$A_PATH/Contents/Info.plist" 2>/dev/null)
  if [[ "$A_ID" != [A-Za-z0-9]([A-Za-z0-9._-])# ]]; then A_ID=''; A_WHY='it has no readable app identifier'; return; fi
  case "${(L)A_ID}" in
    com.apple.*) A_WHY='an app made by Apple' ;;
    com.anthropic.*) A_WHY='a Claude app' ;;
    *beyondco.herd*) A_WHY='Laravel Herd, which runs your sites' ;;
  esac
  [[ -z "$A_WHY" ]] || return
  if ! load_running; then A_WHY='cannot check whether it is running'; return; fi
  running_app "$name" && A_WHY='it is running; quit it first'
}
move_to_trash() {
  if [[ -x /usr/bin/trash ]]; then /usr/bin/trash -s "$1" 2>&1
  else
    /usr/bin/osascript -e 'on run argv' -e 'tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)' -e 'end run' "$1" 2>&1 >/dev/null
  fi
}
# Folders an app leaves behind. They may hold the user's data, so they are only listed.
leftover_folders() {
  local name=$1 id=$2 place
  typeset -ga LEFTOVERS=()
  for place in "Application Support/$name" "Application Support/$id" "Caches/$name" "Caches/$id" "Logs/$name" "Preferences/$id.plist" "Containers/$id" \
    "HTTPStorages/$id" "WebKit/$id" "Saved Application State/$id.savedState"; do
    item_info "$G_HOME/Library/$place" && LEFTOVERS+=("$G_HOME/Library/$place")
  done
}
run_uninstall() {
  local name=$1 target id app_id problem one
  title "Uninstall: $name"
  find_app "$name"
  if (( ! A_FOUND )) && [[ -z "$A_WHY" ]]; then print '  (not found in Applications)'; return; fi
  if [[ -n "$A_WHY" ]]; then log "SKIPPED uninstall: $name - $A_WHY"; return; fi
  target=$A_PATH; app_id=$A_ID; id=$P_ID
  say "  $target  ($app_id)"
  if ! ask '  Move this app to the Trash?'; then log "SKIPPED uninstall: $name - not confirmed"; return; fi
  find_app "$name"
  if [[ -n "$A_WHY" || "$A_PATH" != "$target" || "$P_ID" != "$id" ]]; then log "SKIPPED uninstall: $name - ${A_WHY:-it changed since the question}"; return; fi
  problem=$(move_to_trash "$target")
  if item_info "$target"; then
    [[ "$problem" == *'not permitted'* || "$problem" == *permission* ]] && problem='macOS did not allow it'
    log "FAILED uninstall: $name - ${problem:-it is still there}; drag it to the Trash in Finder"
    return
  fi
  log "Uninstalled: $name (moved to the Trash; empty the Trash to get the space back)"
  leftover_folders "${name%.app}" "$app_id"
  for one in "$LEFTOVERS[@]"; do log "  left behind (not deleted): $one"; done
}

# ============================================================
#  Main part. It runs only when the script is started, not when its functions are loaded.
# ============================================================
main() {
  local plan_file text temp free_start free_end gb_start gb_end gained line group='' note=''
  local -a field entries closing uninstalls steps
  local dedupe=0
  check_start
  if [[ -n "$REPLY" ]]; then print -r -- "Stopped, nothing was changed: $REPLY"; exit 1; fi
  plan_file=${1:-${SCRIPT_FILE:h}/plan.json}
  LOG_FILE=${SCRIPT_FILE:h}/cleanup_log.txt
  if [[ ! -f "$plan_file" ]]; then print -r -- "Plan not found: $plan_file"; exit 1; fi
  text=$(<"$plan_file")
  if ! read_plan "$text"; then print -r -- "The plan is not valid JSON: $plan_file"; exit 1; fi
  temp=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)
  if ! build_context "$HOME" "$temp" "${SCRIPT_FILE:h}" /Applications "$HOME/Applications"; then
    print 'Stopped, nothing was changed: the protected folders could not be worked out.'; exit 1
  fi
  if [[ -L "$LOG_FILE" ]] || ! : >> "$LOG_FILE"; then print -r -- "Stopped, nothing was changed: cannot write the log $LOG_FILE"; exit 1; fi

  free_start=$(free_kb); format_gb $free_start; gb_start=$REPLY
  log "===== Cleanup start. Free on this Mac: $gb_start GB ====="
  trap 'log "STOPPED by the user (Ctrl+C)"; [[ "$PASSWORD_USED" == 1 ]] && drop_password; exit 130' INT
  trap 'log "STOPPED: the window was closed or the script was ended"; [[ "$PASSWORD_USED" == 1 ]] && drop_password; exit 143' HUP TERM

  for line in "$PLAN[@]"; do
    field=("${(@ps:$SEP:)line}")
    case "$field[1]" in
      C) if [[ "$field[2]" == ok ]]; then closing+=("$field[3]"); else log "  REFUSED: closeApps - must be a list of names in quotes"; fi ;;
      U) if [[ "$field[2]" == ok ]]; then uninstalls+=("$field[3]"); else log "  REFUSED: uninstallApps - must be a list of names in quotes"; fi ;;
      X) log "  REFUSED: $field[2] in the plan has the wrong form: $field[3]" ;;
      D) dedupe=1 ;;
      S) steps+=("$field[2]") ;;
    esac
  done
  # 0. Close the apps whose caches are cleaned
  (( ${#closing} )) && run_close_apps "$closing[@]"
  # 1. File groups
  for line in "$PLAN[@]" "G"; do
    field=("${(@ps:$SEP:)line}")
    if [[ "$field[1]" == E ]]; then entries+=("$line"); fi
    if [[ "$field[1]" == G ]]; then
      [[ -n "$group" ]] && run_group "$group" "$note" "$entries[@]"
      group=${field[2]:-}; note=${field[3]:-}; entries=()
    fi
  done
  # 2. Duplicates in Downloads
  (( dedupe )) && run_dedupe
  # 3. System steps
  (( ${steps[(Ie)simctl]} )) && run_simctl
  (( ${steps[(Ie)adobe]} )) && run_adobe
  (( ${steps[(Ie)snapshots]} )) && run_snapshots
  # 4. Apps
  for line in "$uninstalls[@]"; do run_uninstall "$line"; done

  free_end=$(free_kb); format_gb $free_end; gb_end=$REPLY
  format_gb $(( free_end - free_start )); gained=$REPLY
  log "===== Done. Free on this Mac: $gb_end GB (was $gb_start GB) -> recovered $gained GB ====="
  print
  print 'If this is less than expected: space held by local snapshots, and by apps in the Trash, comes back later.'
  print 'Done. A restart is recommended.'
}
if [[ "$ZSH_EVAL_CONTEXT" == toplevel ]]; then main "$@"; fi
