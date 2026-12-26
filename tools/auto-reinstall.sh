#!/bin/zsh
# auto-reinstall.sh: keeps the free-account iPhone and Apple Watch apps from
# expiring.
#
# With a free Apple ID (Personal Team) an app stops opening 7 days after its
# provisioning profile was created. Rebuilding doesn't help: Xcode keeps
# reusing the cached profile until it runs out. So when a profile has less
# than 3 days left, this moves Instinct's cached profiles aside (it never
# deletes them), rebuilds with -allowProvisioningUpdates so Xcode makes fresh
# 7-day ones, and installs the app over Wi-Fi with devicectl.
#
# A LaunchAgent runs it every 4 hours (see tools/install-auto-reinstall.sh).
# Most runs find nothing to do and log a single line.
#
# Usage: auto-reinstall.sh [--dry-run] [--force] [--only iphone|watch]
#   --dry-run   print every decision; move, build, install and notify nothing
#   --force     renew and reinstall now, whatever the dates say
#   --only X    just the iPhone app (iphone) or just the watch app (watch)
#
# Log:   ~/Library/Logs/InstinctAutoReinstall.log
# State: ~/Library/Application Support/InstinctAutoReinstall
#        (install records, build output, derived data, old profiles)

emulate -R zsh
setopt nounset pipefail
zmodload zsh/datetime

export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/Applications/Xcode.app/Contents/Developer/usr/bin"
export LANG="${LANG:-en_US.UTF-8}"
# Dates use the Mac's time zone, or America/Chicago if none is set.
[[ -n "${TZ:-}" || -e /etc/localtime ]] || export TZ="America/Chicago"

# ---- Settings ----------------------------------------------------------------

SCRIPT_PATH="${0:A}"
PROJECT="${SCRIPT_PATH:h:h}"
STATE="$HOME/Library/Application Support/InstinctAutoReinstall"
LOG="$HOME/Library/Logs/InstinctAutoReinstall.log"
LOCK="$STATE/lock"
ARCHIVE="$STATE/old-profiles"
PROFILE_DIRS=(
  "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
  "$HOME/Library/MobileDevice/Provisioning Profiles"
)

RENEW_BEFORE=$(( 3 * 86400 ))   # renew once a profile has less than 3 days left
WARN_BEFORE=$(( 24 * 3600 ))    # only warn in the app's last 24 hours...
WARN_EVERY=$(( 12 * 3600 ))     # ...and at most once every 12 hours per device
KEEP_TRYING=600                 # locked device, or just warned: retry for 10 minutes
RETRY_EVERY=30
LOCK_STALE=$(( 2 * 3600 ))
LOG_LINES=2000

# Only profiles for these app IDs are ever moved; every other app's are left alone.
typeset -A G_NAME G_IDS G_DIR G_PROJECT G_SCHEME G_UDID G_DD G_APP
G_NAME=(iphone "iPhone" watch "Apple Watch")
G_IDS=(
  iphone "YOURTEAMID.com.benschwartz.instinct.widgets YOURTEAMID.com.benschwartz.instinct.widgets.extension"
  watch "YOURTEAMID.com.benschwartz.instinct.watchapp YOURTEAMID.com.benschwartz.instinct.watchapp.widgets"
)
G_DIR=(iphone "$PROJECT/widgets" watch "$PROJECT/watch")
G_PROJECT=(iphone "InstinctWidgets.xcodeproj" watch "InstinctWatch.xcodeproj")
G_SCHEME=(iphone "InstinctWidgets" watch "InstinctWatch")
G_UDID=(iphone "YOUR-DEVICE-UDID" watch "YOUR-DEVICE-UDID")
G_DD=(iphone "$STATE/dd-ios.noindex" watch "$STATE/dd-watch.noindex")  # .noindex: keeps these builds out of Spotlight
G_APP=(iphone "Release-iphoneos/InstinctWidgets.app" watch "Release-watchos/InstinctWatch.app")

# ---- Arguments ---------------------------------------------------------------

DRY_RUN=0 FORCE=0 ONLY=""

usage() { print -r -- "Usage: ${SCRIPT_PATH:t} [--dry-run] [--force] [--only iphone|watch]" }

while (( $# )); do
  case $1 in
    --dry-run) DRY_RUN=1 ;;
    --force) FORCE=1 ;;
    --only)
      if (( $# < 2 )); then usage >&2; exit 2; fi
      ONLY=$2
      shift ;;
    --only=*) ONLY=${1#--only=} ;;
    -h|--help) usage; exit 0 ;;
    *) print -u2 -r -- "Unknown option: $1"; usage >&2; exit 2 ;;
  esac
  shift
done

case $ONLY in
  "") TARGETS=(iphone watch) ;;
  iphone|watch) TARGETS=($ONLY) ;;
  *) print -u2 -r -- "--only takes iphone or watch, not \"$ONLY\"."; exit 2 ;;
esac

# ---- Run state -----------------------------------------------------------------

HAVE_LOCK=0 RUN_TMP="" RENEWING_DIR="" MOVED_TO="" DEVICE_STATE=""
P_APPID="" P_CREATED=0 P_EXPIRES=0       # read_profile
G_EXPIRES=0 G_CREATED=0                  # evaluate_group
typeset -a G_MISSING G_DETAILS
typeset -a PF_FILE PF_APPID PF_CREATED PF_EXPIRES   # scan_profiles
typeset -A D_RENEW D_INSTALL D_RENEW_WHY D_INSTALL_WHY D_EXPIRES D_DETAILS D_SKIP

# ---- Output --------------------------------------------------------------------

# ISO 8601 with UTC offset, e.g. 2026-10-24T13:44:39-05:00.
iso_at() {
  local t
  strftime -s t '%Y-%m-%dT%H:%M:%S%z' $1
  print -r -- "${t[1,-3]}:${t[-2,-1]}"
}
day_time() { date -r $1 '+%a %b %-d, %-I:%M %p' }   # Sat Oct 24, 1:44 PM
weekday_date() { date -r $1 '+%A, %b %-d' }          # Saturday, Oct 24
time_left() {
  local s=$(( $1 - EPOCHSECONDS ))
  if (( s <= 0 )); then
    print -r -- "expired"
  else
    print -r -- "$(( s / 86400 ))d $(( s % 86400 / 3600 ))h left"
  fi
}
when() { print -r -- "$(iso_at $1) ($(day_time $1), $(time_left $1))" }
pretty() {
  if [[ $1 == "$HOME"/* ]]; then print -r -- "~/${1#$HOME/}"; else print -r -- "$1"; fi
}

# One timestamped line in the log. When run by hand it's printed too (under
# launchd, stdout already is the log). A dry run only prints.
note() {
  if (( DRY_RUN )); then print -r -- "$*"; return 0; fi
  local line="$(iso_at $EPOCHSECONDS) $*"
  { print -r -- "$line" >> "$LOG" } 2>/dev/null
  [[ /dev/fd/1 -ef $LOG ]] || print -r -- "$line"
}

note_tail() {   # text, lines: the last few non-empty lines, indented
  local l
  print -r -- "$1" | grep -v '^[[:space:]]*$' | tail -n $2 | while IFS= read -r l; do note "  $l"; done
}

# Mac notification. The text goes in as an argument, so quotes in it can't
# break the AppleScript.
notify() {
  if (( DRY_RUN )); then note "  Would notify: \"$1\""; return 0; fi
  if osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "Instinct"' -e 'end run' "$1" >/dev/null 2>&1; then
    note "Notified: $1"
  else
    note "Couldn't show the notification: $1"
  fi
}

# ---- State files ---------------------------------------------------------------

state_get() {   # name -> the number stored in it
  local f="$STATE/$1" v
  [[ -r $f ]] || return 1
  v=$(<"$f")
  [[ $v == <-> ]] || return 1
  print -r -- $v
}

state_set() {   # name, number
  (( DRY_RUN )) && return 0
  print -r -- "$2" > "$STATE/$1.tmp" && mv -f "$STATE/$1.tmp" "$STATE/$1"
}

take_lock() {
  local mtime pid="" age
  if mkdir "$LOCK" 2>/dev/null; then
    HAVE_LOCK=1
    print -r -- $$ > "$LOCK/pid"
    return 0
  fi
  mtime=$(stat -f %m "$LOCK" 2>/dev/null) || mtime=$EPOCHSECONDS
  [[ -r "$LOCK/pid" ]] && pid=$(<"$LOCK/pid")
  age=$(( EPOCHSECONDS - mtime ))
  # Older than 2 hours, or the run that made it is gone (crashed or killed).
  if (( age > LOCK_STALE )) || { [[ $pid == <-> ]] && ! kill -0 $pid 2>/dev/null }; then
    note "Clearing a leftover lock ($(( age / 60 )) minutes old)."
    rm -rf "$LOCK"
    if mkdir "$LOCK" 2>/dev/null; then
      HAVE_LOCK=1
      print -r -- $$ > "$LOCK/pid"
      return 0
    fi
  fi
  note "Another run is still going; skipping this one."
  return 1
}

trim_log() {
  local n
  [[ -f $LOG ]] || return 0
  n=$(wc -l < "$LOG")
  (( n > LOG_LINES )) || return 0
  # Truncate in place (not mv) so launchd's open handle keeps pointing at it.
  tail -n $LOG_LINES "$LOG" > "$RUN_TMP/log" && cat "$RUN_TMP/log" > "$LOG"
}

cleanup() {
  if [[ -n $RENEWING_DIR ]]; then
    note "Stopped in the middle of a renewal; putting the old profiles back."
    restore_profiles "$RENEWING_DIR"
    RENEWING_DIR=""
  fi
  [[ -n $RUN_TMP && -d $RUN_TMP ]] && rm -rf "$RUN_TMP"
  (( HAVE_LOCK )) && rm -rf "$LOCK"
}

# ---- Provisioning profiles -------------------------------------------------------

iso_to_epoch() { date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null }

# Reads one .mobileprovision into P_APPID, P_CREATED and P_EXPIRES (epochs).
read_profile() {
  local plist="$RUN_TMP/profile.plist" created expires
  P_APPID="" P_CREATED=0 P_EXPIRES=0
  security cms -D -i "$1" > "$plist" 2>/dev/null || return 1
  P_APPID=$(plutil -extract Entitlements.application-identifier raw -o - "$plist" 2>/dev/null) || return 1
  created=$(plutil -extract CreationDate raw -o - "$plist" 2>/dev/null) || return 1
  expires=$(plutil -extract ExpirationDate raw -o - "$plist" 2>/dev/null) || return 1
  rm -f "$plist"
  P_CREATED=$(iso_to_epoch "$created") || return 1
  P_EXPIRES=$(iso_to_epoch "$expires") || return 1
}

# Reads every cached profile (all apps; only Instinct's are ever touched).
scan_profiles() {
  local dir f
  PF_FILE=() PF_APPID=() PF_CREATED=() PF_EXPIRES=()
  for dir in "${PROFILE_DIRS[@]}"; do
    for f in "$dir"/*.mobileprovision(N); do
      read_profile "$f" || continue
      PF_FILE+=("$f")
      PF_APPID+=("$P_APPID")
      PF_CREATED+=($P_CREATED)
      PF_EXPIRES+=($P_EXPIRES)
    done
  done
}

in_group() {   # group, app ID
  local -a ids
  ids=(${=G_IDS[$1]})
  (( ${ids[(Ie)$2]} ))
}

# For each app ID in the group, takes its longest-lasting cached profile.
# G_EXPIRES is the soonest of those expiry dates (when the app stops opening),
# G_CREATED the newest creation date, G_MISSING the app IDs with no profile.
evaluate_group() {
  local group=$1 id i best_expires best_created
  G_EXPIRES=0 G_CREATED=0 G_MISSING=() G_DETAILS=()
  for id in ${=G_IDS[$group]}; do
    best_expires=0 best_created=0
    for (( i = 1; i <= $#PF_FILE; i++ )); do
      [[ ${PF_APPID[i]} == "$id" ]] || continue
      if (( PF_EXPIRES[i] > best_expires )); then
        best_expires=${PF_EXPIRES[i]}
        best_created=${PF_CREATED[i]}
      fi
    done
    if (( best_expires == 0 )); then
      G_MISSING+=("${id#*.}")
      G_DETAILS+=("${id#*.}: no cached profile")
      continue
    fi
    G_DETAILS+=("${id#*.}: created $(iso_at $best_created), expires $(when $best_expires)")
    if (( G_EXPIRES == 0 || best_expires < G_EXPIRES )); then G_EXPIRES=$best_expires; fi
    if (( best_created > G_CREATED )); then G_CREATED=$best_created; fi
  done
}

# Should this group be renewed and/or reinstalled? Fills the D_* tables.
decide() {
  local group=$1 installed
  evaluate_group $group
  D_EXPIRES[$group]=$G_EXPIRES
  D_DETAILS[$group]=${(F)G_DETAILS}
  D_RENEW[$group]=0 D_INSTALL[$group]=0 D_RENEW_WHY[$group]="" D_INSTALL_WHY[$group]=""

  if (( FORCE )); then
    D_RENEW[$group]=1 D_RENEW_WHY[$group]="--force"
  elif (( $#G_MISSING )); then
    D_RENEW[$group]=1 D_RENEW_WHY[$group]="no cached profile for ${(j:, :)G_MISSING}"
  elif (( G_EXPIRES - EPOCHSECONDS <= RENEW_BEFORE )); then
    D_RENEW[$group]=1 D_RENEW_WHY[$group]="expires within 3 days"
  else
    D_RENEW_WHY[$group]="not yet; renews from $(iso_at $(( G_EXPIRES - RENEW_BEFORE ))) (3 days before it expires)"
  fi

  if (( D_RENEW[$group] )); then
    D_INSTALL[$group]=1 D_INSTALL_WHY[$group]="after renewing"
  elif ! installed=$(state_get "$group.installed"); then
    D_INSTALL[$group]=1 D_INSTALL_WHY[$group]="no install recorded yet, so this makes sure the ${G_NAME[$group]} has the current build"
  elif (( G_CREATED > installed )); then
    D_INSTALL[$group]=1 D_INSTALL_WHY[$group]="a profile created $(iso_at $G_CREATED) is newer than the installed one ($(iso_at $installed))"
  else
    D_INSTALL_WHY[$group]="not needed; the ${G_NAME[$group]} already has these profiles (installed $(iso_at $installed))"
  fi

  D_SKIP[$group]=""
  if [[ ! -d "${G_DIR[$group]}/${G_PROJECT[$group]}" ]]; then
    D_RENEW[$group]=0 D_INSTALL[$group]=0
    D_SKIP[$group]="can't find ${G_DIR[$group]}/${G_PROJECT[$group]}"
    D_RENEW_WHY[$group]="skipped" D_INSTALL_WHY[$group]="skipped: ${D_SKIP[$group]}"
  fi
}

describe_group() {
  local group=$1 line
  note "${G_NAME[$group]} app:"
  for line in "${(@f)D_DETAILS[$group]}"; do note "  $line"; done
  note "  Renew: $( (( D_RENEW[$group] )) && print yes || print no ), ${D_RENEW_WHY[$group]}."
  note "  Install: $( (( D_INSTALL[$group] )) && print yes || print no ), ${D_INSTALL_WHY[$group]}."
}

# When the app on the device stops opening: recorded at the last install, or
# else the cached profiles' date (the device most likely has those).
app_expiry() {
  local v
  if v=$(state_get "$1.app-expires"); then print -r -- $v; else print -r -- ${D_EXPIRES[$1]:-0}; fi
}

archive_sub() { if [[ $1 == "${PROFILE_DIRS[1]}" ]]; then print UserData; else print MobileDevice; fi }
source_dir() { if [[ $1 == UserData ]]; then print -r -- "${PROFILE_DIRS[1]}"; else print -r -- "${PROFILE_DIRS[2]}"; fi }

# Moves the group's cached profiles into old-profiles/<time>-<group>/ so the
# next build has to make new ones. Sets MOVED_TO.
move_profiles_aside() {
  local group=$1 i src sub
  MOVED_TO="$ARCHIVE/$(date +%Y%m%d-%H%M%S)-$group"
  (( DRY_RUN )) || RENEWING_DIR=$MOVED_TO   # cleanup puts them back if we're stopped
  for (( i = 1; i <= $#PF_FILE; i++ )); do
    in_group $group "${PF_APPID[i]}" || continue
    src=${PF_FILE[i]}
    sub=$(archive_sub "${src:h}")
    if (( DRY_RUN )); then
      note "  Would move ${src:t} (${PF_APPID[i]#*.}) to $(pretty "$MOVED_TO/$sub")/"
      continue
    fi
    if mkdir -p "$MOVED_TO/$sub" && mv -n "$src" "$MOVED_TO/$sub/" && [[ ! -e $src ]]; then
      note "Moved ${src:t} (${PF_APPID[i]#*.}, expires $(iso_at ${PF_EXPIRES[i]})) to $(pretty "$MOVED_TO/$sub")."
    else
      note "Couldn't move ${src:t} aside."
      return 1
    fi
  done
}

# After a failed build: puts moved profiles back for any app ID that didn't get
# a newer profile, so Xcode is left where it was.
restore_profiles() {
  local dir=$1 sub dest f i newer
  [[ -d $dir ]] || return 0
  scan_profiles
  for sub in UserData MobileDevice; do
    dest=$(source_dir $sub)
    for f in "$dir/$sub"/*.mobileprovision(N); do
      read_profile "$f" || continue
      newer=0
      for (( i = 1; i <= $#PF_FILE; i++ )); do
        if [[ ${PF_APPID[i]} == "$P_APPID" ]] && (( PF_EXPIRES[i] > P_EXPIRES )); then newer=1; break; fi
      done
      if (( newer )); then
        note "Keeping ${f:t} in old-profiles: Xcode already made a newer profile for ${P_APPID#*.}."
      elif mkdir -p "$dest" && mv -n "$f" "$dest/" && [[ ! -e $f ]]; then
        note "Put ${f:t} (${P_APPID#*.}) back."
      else
        note "Couldn't put ${f:t} back; it's still in $(pretty "$dir/$sub")."
      fi
    done
  done
  rmdir "$dir"/*(N/) "$dir" 2>/dev/null
  return 0
}

prune_archive() {
  local d
  [[ -d $ARCHIVE ]] || return 0
  for d in "$ARCHIVE"/*(N/m+30); do
    if (( DRY_RUN )); then note "Would remove old-profiles/${d:t} (older than 30 days)."; continue; fi
    rm -rf "$d" && note "Removed old-profiles/${d:t} (older than 30 days)."
  done
}

# ---- Device, build, install ------------------------------------------------------

# Can devicectl reach the device right now (USB or Wi-Fi)? Sets DEVICE_STATE.
device_reachable() {
  local udid=$1 out line rest
  DEVICE_STATE="not found by devicectl"
  out=$(xcrun devicectl list devices --timeout 60 2>&1)
  if (( $? != 0 )); then
    DEVICE_STATE="devicectl failed: $(print -r -- "$out" | grep -v '^[[:space:]]*$' | tail -n 1)"
    return 1
  fi
  for line in "${(@f)out}"; do
    [[ $line == *"$udid"* ]] || continue
    # The state column comes after the UDID: "connected", "available (paired)",
    # "unavailable", "connecting"...
    rest=${line#*"$udid"}
    rest=${rest#*"(UDID)"}
    rest=${rest#"${rest%%[^[:space:]]*}"}
    DEVICE_STATE=${rest%%  *}
    [[ $DEVICE_STATE == connected* || $DEVICE_STATE == available* ]]
    return
  done
  return 1
}

wait_until_reachable() {
  local udid=$1 deadline=$(( EPOCHSECONDS + KEEP_TRYING ))
  note "Checking again every $RETRY_EVERY seconds for $(( KEEP_TRYING / 60 )) minutes."
  while (( EPOCHSECONDS < deadline )); do
    sleep $RETRY_EVERY
    device_reachable $udid && return 0
  done
  return 1
}

# Warns (Mac notification) when the app on the device has less than a day left,
# at most once every 12 hours per device. Returns 0 if it warned.
warn_if_expiring() {
  local group=$1 kind=$2 name=${G_NAME[$1]} expires last msg ends
  expires=$(app_expiry $group)
  if (( expires == 0 || expires - EPOCHSECONDS > WARN_BEFORE )); then
    (( DRY_RUN )) && note "  No reminder: the app on the $name has more than 24 hours left."
    return 1
  fi
  last=$(state_get "$group.last-warned") || last=0
  if (( EPOCHSECONDS - last < WARN_EVERY )); then
    note "Already reminded about the $name at $(iso_at $last); not again yet."
    return 1
  fi
  if (( expires > EPOCHSECONDS )); then ends="expires $(day_time $expires)"; else ends="has expired"; fi
  if [[ $kind == reach && $group == watch ]]; then
    msg="Instinct on your Apple Watch $ends. Keep your Apple Watch unlocked, with your iPhone near this Mac (same Wi-Fi), so it can renew."
  elif [[ $kind == reach ]]; then
    msg="Instinct on your iPhone $ends. Keep your iPhone unlocked near this Mac (same Wi-Fi) so it can renew."
  elif [[ $kind == renew ]]; then
    msg="Instinct on your $name $ends, and the automatic renewal couldn't build it. Check Xcode → Settings → Accounts, then run tools/auto-reinstall.sh --force. Build log: $(pretty "$STATE/build-$group.log")"
  else
    msg="Instinct on your $name $ends, and the automatic renewal didn't work. Open the project in Xcode and press Run to renew it."
  fi
  notify "$msg"
  state_set "$group.last-warned" $EPOCHSECONDS
  return 0
}

build_app() {
  local group=$1 blog="$STATE/build-$1.log" rc
  local -a cmd
  cmd=(xcodebuild -project "${G_PROJECT[$group]}" -scheme "${G_SCHEME[$group]}" -configuration Release
       -destination "id=${G_UDID[$group]}" -derivedDataPath "${G_DD[$group]}" -allowProvisioningUpdates build)
  if (( DRY_RUN )); then
    note "  Would build: cd ${(q-)G_DIR[$group]} && ${(j: :)${(@q-)cmd}}"
    return 0
  fi
  note "Building the ${G_NAME[$group]} app (full output in $(pretty "$blog"))..."
  ( cd "${G_DIR[$group]}" && "${cmd[@]}" ) > "$blog" 2>&1
  rc=$?
  if (( rc != 0 )); then
    note "Build failed (exit $rc). Last errors:"
    if grep -qE 'error:|BUILD FAILED' "$blog"; then
      note_tail "$(grep -E 'error:|BUILD FAILED' "$blog")" 15
    else
      note_tail "$(<"$blog")" 15
    fi
    return 1
  fi
  if [[ ! -d "${G_DD[$group]}/Build/Products/${G_APP[$group]}" ]]; then
    note "Build finished but ${G_APP[$group]} isn't there."
    return 1
  fi
  note "Build succeeded."
}

# Installs the built app. A locked device gets retried for 10 minutes (after a
# reminder, if the app is in its last day).
install_app() {
  local group=$1 name=${G_NAME[$1]} out rc deadline=0
  local app="${G_DD[$1]}/Build/Products/${G_APP[$1]}"
  if (( DRY_RUN )); then
    note "  Would install: xcrun devicectl device install app --device ${G_UDID[$group]} ${(q-)app}"
    return 0
  fi
  while true; do
    note "Installing on the $name..."
    out=$(xcrun devicectl device install app --device "${G_UDID[$group]}" "$app" --timeout 900 2>&1)
    rc=$?
    if (( rc == 0 )); then
      note "Installed on the $name."
      return 0
    fi
    if [[ ${out:l} != *locked* ]]; then
      note "Install on the $name failed (exit $rc):"
      note_tail "$out" 10
      warn_if_expiring $group install
      return 1
    fi
    if (( deadline == 0 )); then
      note "The $name is locked. Trying again every $RETRY_EVERY seconds for $(( KEEP_TRYING / 60 )) minutes."
      warn_if_expiring $group reach
      deadline=$(( EPOCHSECONDS + KEEP_TRYING ))
    fi
    if (( EPOCHSECONDS >= deadline )); then
      note "The $name is still locked; trying again on the next run."
      return 1
    fi
    sleep $RETRY_EVERY
  done
}

# Moves the old profiles aside and builds, which makes Xcode create new ones.
renew() {
  local group=$1 old_expires=${D_EXPIRES[$1]} line
  # Nothing recorded yet: assume the device has the profiles being replaced.
  if (( old_expires > 0 )) && ! state_get "$group.app-expires" >/dev/null; then
    state_set "$group.app-expires" $old_expires
  fi
  scan_profiles
  if ! move_profiles_aside $group; then
    restore_profiles "$MOVED_TO"
    RENEWING_DIR=""
    return 1
  fi
  if ! build_app $group; then
    (( DRY_RUN )) || restore_profiles "$MOVED_TO"
    RENEWING_DIR=""
    warn_if_expiring $group renew
    return 1
  fi
  RENEWING_DIR=""
  (( DRY_RUN )) && return 0
  scan_profiles
  evaluate_group $group
  for line in "${G_DETAILS[@]}"; do note "New profile: $line"; done
  if (( G_EXPIRES <= old_expires )); then
    note "Xcode didn't make newer profiles (they still expire $(iso_at $G_EXPIRES)). Installing anyway."
  fi
  return 0
}

# Records what's now on the device and says so.
record_install() {
  local group=$1 name=${G_NAME[$1]} f verb=reinstalled created=0 expires=0
  local app="${G_DD[$1]}/Build/Products/${G_APP[$1]}"
  (( D_RENEW[$group] )) && verb=renewed
  if (( DRY_RUN )); then
    if (( D_RENEW[$group] )); then expires=$(( EPOCHSECONDS + 7 * 86400 )); else expires=${D_EXPIRES[$group]}; fi
    note "  Would record the installed profile dates in $(pretty "$STATE")."
    notify "Instinct $verb on your $name — works until $(weekday_date $expires)."
    return 0
  fi
  # The profiles embedded in the app (and its widget extension) are exactly
  # what the device got.
  for f in "$app"/**/embedded.mobileprovision(N); do
    read_profile "$f" || continue
    if (( P_CREATED > created )); then created=$P_CREATED; fi
    if (( expires == 0 || P_EXPIRES < expires )); then expires=$P_EXPIRES; fi
  done
  if (( expires == 0 )); then
    scan_profiles
    evaluate_group $group
    created=$G_CREATED expires=$G_EXPIRES
  fi
  state_set "$group.installed" $created
  state_set "$group.app-expires" $expires
  rm -f "$STATE/$group.last-warned"
  note "The $name app now works until $(when $expires)."
  notify "Instinct $verb on your $name — works until $(weekday_date $expires)."
}

process_group() {
  local group=$1 name=${G_NAME[$1]} udid=${G_UDID[$1]}
  if (( DRY_RUN )); then
    note "What a real run would do now for the $name app:"
  else
    describe_group $group
  fi
  if device_reachable $udid; then
    note "  The $name is reachable ($DEVICE_STATE)."
  else
    note "  The $name isn't reachable right now ($DEVICE_STATE)."
    if (( DRY_RUN )); then
      warn_if_expiring $group reach
      note "  A real run would stop here and try again in 4 hours. Once the $name is reachable, it would:"
    elif warn_if_expiring $group reach && wait_until_reachable $udid; then
      note "The $name is reachable now ($DEVICE_STATE)."
    else
      note "Trying the $name again on the next run."
      (( FORCE )) && return 1
      return 0
    fi
  fi

  if (( D_RENEW[$group] )); then
    renew $group || return 1
  elif ! build_app $group; then
    warn_if_expiring $group build
    return 1
  fi
  install_app $group || return 1
  record_install $group
}

# ---- Main --------------------------------------------------------------------------

if (( DRY_RUN )); then
  print -r -- "Dry run: nothing will be moved, built, installed or notified."
  print -r -- "Project: $PROJECT"
  print -r -- "State:   $(pretty "$STATE")$([[ -d $STATE ]] || print ' (not created yet)')"
  print -r -- "Log:     $(pretty "$LOG")"
  print -r -- "Now:     $(iso_at $EPOCHSECONDS)"
  if [[ -d $LOCK ]]; then
    print -r -- "Note: another run seems to be going (lock from $(iso_at $(stat -f %m "$LOCK")))."
  fi
  print
else
  if ! mkdir -p "$STATE" "${LOG:h}"; then
    print -u2 -r -- "Couldn't create $STATE."
    exit 1
  fi
fi

RUN_TMP=$(mktemp -d "${TMPDIR:-/tmp}/instinct-reinstall.XXXXXX") || { print -u2 "Couldn't make a temp folder."; exit 1 }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

if (( ! DRY_RUN )); then
  take_lock || exit 0
  trim_log
fi

prune_archive
scan_profiles

needed=() summary=()
for group in "${TARGETS[@]}"; do
  decide $group
  (( DRY_RUN )) && describe_group $group
  if (( D_RENEW[$group] || D_INSTALL[$group] )); then
    needed+=($group)
  elif [[ -n ${D_SKIP[$group]} ]]; then
    summary+=("${G_NAME[$group]} app skipped: ${D_SKIP[$group]}.")
  else
    summary+=("${G_NAME[$group]} app works until $(iso_at ${D_EXPIRES[$group]}), renews from $(iso_at $(( D_EXPIRES[$group] - RENEW_BEFORE ))).")
  fi
done
(( DRY_RUN )) && print

if (( ! $#needed )); then
  note "Nothing to do. ${(j: :)summary}"
  exit 0
fi
(( $#summary )) && note "Nothing to do for the rest. ${(j: :)summary}"

result=0
for group in "${needed[@]}"; do
  process_group $group || result=1
  (( DRY_RUN )) && print
done
exit $result
