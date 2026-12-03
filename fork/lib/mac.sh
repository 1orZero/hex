# shellcheck shell=bash
# Mac step of fork/daily.sh: build Hex with upstream's scripts/build-app.sh as
# a stable-channel release with updates off, sign it with the fork's Apple
# Development identity, and install it while Hex is idle.

mac_old_app=/Applications/Hex.app
mac_app="/Applications/$mac_name.app"
mac_bundle=

# SHA-1 of the Apple Development identity for the Mac fork's team.
mac_identity() {
  local hash name
  security find-identity -v -p codesigning |
    sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "\(Apple Development: .*\)"$/\1 \2/p' |
    while read -r hash name; do
      if security find-certificate -c "$name" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | grep -q "OU *= *$mac_team_id"; then
        printf '%s\n' "$hash"
        break
      fi
    done
}

mac_requirement() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/^#* *designated => //p'; }
mac_team() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
mac_signed_id() { codesign -dv "$1" 2>&1 | sed -n 's/^Identifier=//p'; }
mac_plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null; }

mac_rewrite_identity() {
  local plist=$1 kind=$2
  if [ "$kind" = helper ]; then
    plutil -replace CFBundleIdentifier -string "$mac_id.scrawl-helper" "$plist" &&
      plutil -replace CFBundleName -string "$mac_name" "$plist"
  else
    plutil -replace CFBundleIdentifier -string "$mac_id" "$plist" &&
      plutil -replace CFBundleName -string "$mac_name" "$plist" &&
      plutil -replace CFBundleDisplayName -string "$mac_name" "$plist" &&
      plutil -replace CFBundleURLTypes.0.CFBundleURLName -string "$mac_id" "$plist" &&
      plutil -replace LSEnvironment -json '{"HEX_DISABLE_UPDATES":"1"}' "$plist" &&
      plutil -replace HexForkCommit -string "$candidate" "$plist"
  fi
}

mac_build_bundle() {
  local version=$1 identity=$2 out
  local app_dir=$repo/target/app helper_plist=$repo/target/fork/scrawl-helper-Info.plist
  mac_bundle=$app_dir/$mac_name.app
  if [ -L "$repo/target" ] || [ -L "$repo/target/fork" ] || [ -L "$app_dir" ] ||
     [ -L "$helper_plist" ] || [ -L "$app_dir/Hex.app" ] || [ -L "$mac_bundle" ]; then
    log "ERROR refusing a symlink in the local build output"
    return 1
  fi
  mkdir -p "$repo/target/fork" &&
    cp "$repo/packaging/macos/scrawl-helper-Info.plist" "$helper_plist" &&
    mac_rewrite_identity "$helper_plist" helper || return 1
  out=$(unset CARGO_TARGET_DIR HEX_TEST_BUILD HEX_LOCAL_BUILD HEX_BUILD_NUMBER;
    SCRAWL_HELPER_PLIST="$helper_plist" HEX_FORK_MAC_BUNDLE_ID="$mac_id" HEX_RELEASE_UNSIGNED=1 \
      HEX_BUILD_CHANNEL=stable HEX_VERSION="$version" "$repo/scripts/build-app.sh") || return 1
  if [ "$out" != "$app_dir/Hex.app" ] || [ ! -d "$out" ] || [ -L "$out" ] ||
     [ -L "$out/Contents" ] || [ -L "$out/Contents/Info.plist" ]; then
    log "ERROR unexpected build-app.sh output; expected a bundle at $app_dir/Hex.app"
    return 1
  fi
  rm -rf "$mac_bundle" &&
    mv "$out" "$mac_bundle" &&
    mac_rewrite_identity "$mac_bundle/Contents/Info.plist" main &&
    mac_sign "$mac_bundle" "$identity"
}

mac_build() {
  local identity version build_log=$log_dir/$run_id-mac-build.log
  mac_status=build-failed
  identity=$(mac_identity)
  if [ -z "$identity" ]; then
    log "ERROR no Apple Development signing identity for team $mac_team_id in the keychain"
    return 1
  fi
  if [ "$(git_repo rev-parse HEAD)" != "$candidate" ] || [ -z "$release_tag" ]; then
    log "ERROR $repo is not at a release-tagged $(short "$candidate")"
    return 1
  fi
  version=${release_tag#v}
  # A rustup home of its own keeps stable current, as upstream builds with the
  # newest stable, without moving the toolchains Derek's other projects use.
  if ! RUSTUP_HOME=$home/rustup rustup toolchain install stable --profile minimal --no-self-update >>"$build_log" 2>&1; then
    log "ERROR installing the stable Rust toolchain failed"
    return 1
  fi
  log "Building $(short "$candidate") as $mac_name $version (stable channel); output in $build_log"
  if ! RUSTUP_HOME=$home/rustup RUSTUP_TOOLCHAIN=stable mac_build_bundle "$version" "$identity" >>"$build_log" 2>&1; then
    log "ERROR Mac build or signing failed; last lines:"
    tail -n 40 "$build_log" | sed 's/^/  /'
    return 1
  fi
  mac_verify "$mac_bundle" "$version" || return 1
  mac_status=built
}

mac_sign() {
  local bundle=$1 identity=$2
  local args=(--force --options runtime --timestamp=none --sign "$identity")
  codesign "${args[@]}" --identifier anomaly.hex.microphone.driver "$bundle/Contents/Library/HexMicrophone.driver" &&
    codesign "${args[@]}" --identifier "$mac_id.scrawl-helper" "$bundle/Contents/MacOS/scrawl-helper" &&
    codesign "${args[@]}" --identifier "$mac_id" --entitlements "$repo/.github/release/hex.entitlements" "$bundle"
}

mac_verify() {
  local bundle=$1 version=$2 expected_team=$mac_team_id
  local plist=$1/Contents/Info.plist helper=$1/Contents/MacOS/scrawl-helper
  local driver=$1/Contents/Library/HexMicrophone.driver main=$1/Contents/MacOS/hex
  local version_number key value embedded file file_type files actual_entitlements expected_entitlements
  [ "${3:-}" != ad-hoc ] || expected_team='not set'
  version_number=$(printf '%s\n' "$version" | awk -F. '{print $1 * 10000 + $2 * 100 + $3}') || return 1
  [ "${bundle##*/}" = "$mac_name.app" ] && [ -d "$bundle" ] && [ ! -L "$bundle" ] || return 1
  plutil -lint "$plist" >/dev/null || return 1
  while IFS='=' read -r key value; do
    if [ "$(plutil -extract "$key" raw "$plist" 2>/dev/null)" != "$value" ]; then
      log "ERROR $bundle has an unexpected $key"
      return 1
    fi
  done <<EOF
CFBundleIdentifier=$mac_id
CFBundleName=$mac_name
CFBundleDisplayName=$mac_name
CFBundleExecutable=hex
CFBundleShortVersionString=$version
CFBundleVersion=$version_number
CFBundleURLTypes.0.CFBundleURLName=$mac_id
CFBundleURLTypes.0.CFBundleURLSchemes.0=hex
UTExportedTypeDeclarations.0.UTTypeIdentifier=anomaly.hex.annotation
UTExportedTypeDeclarations.0.UTTypeConformsTo.0=com.apple.package
UTExportedTypeDeclarations.0.UTTypeTagSpecification.public\\.filename-extension.0=hexannotation
LSEnvironment.HEX_DISABLE_UPDATES=1
HexForkCommit=$candidate
EOF
  embedded=$(xcrun otool -XP "$helper") || return 1
  if [ "$(printf '%s\n' "$embedded" | plutil -extract CFBundleIdentifier raw -)" != "$mac_id.scrawl-helper" ] ||
     [ "$(printf '%s\n' "$embedded" | plutil -extract CFBundleName raw -)" != "$mac_name" ] ||
     [ "$(mac_signed_id "$helper")" != "$mac_id.scrawl-helper" ] ||
     [ "$(mac_plist "$driver" CFBundleIdentifier)" != anomaly.hex.microphone.driver ] ||
     [ "$(mac_signed_id "$driver")" != anomaly.hex.microphone.driver ] ||
     [ "$(mac_signed_id "$bundle")" != "$mac_id" ] ||
     [ -z "$(mac_requirement "$bundle")" ]; then
    log "ERROR $bundle has an unexpected signature or nested identity"
    return 1
  fi
  files=$(find "$bundle" -type f) || return 1
  while IFS= read -r file; do
    file_type=$(file -b "$file") || return 1
    case $file_type in Mach-O*) ;; *) continue ;; esac
    if [ "$(mac_team "$file")" != "$expected_team" ]; then
      log "ERROR $file does not have the expected signing team"
      return 1
    fi
  done <<<"$files"
  actual_entitlements=$(codesign -d --entitlements :- "$bundle" 2>/dev/null | plutil -convert json -o - - | jq -cS .) || return 1
  expected_entitlements=$(plutil -convert json -o - "$repo/.github/release/hex.entitlements" | jq -cS .) || return 1
  [ "$actual_entitlements" = "$expected_entitlements" ] || { log "ERROR unexpected app entitlements"; return 1; }
  [ "$("$main" --version)" = "hex $version" ] || { log "ERROR unexpected CLI version"; return 1; }
  codesign --verify --deep --strict "$bundle"
}

mac_present() { [ -e "$1" ] || [ -L "$1" ]; }

mac_installed_identity() {
  local app=$1 id=$2
  [ -d "$app" ] && [ ! -L "$app" ] &&
    [ "$(mac_plist "$app" CFBundleIdentifier)" = "$id" ] &&
    [ "$(mac_plist "$app" CFBundleExecutable)" = hex ] &&
    [ "$(mac_signed_id "$app")" = "$id" ] &&
    [ "$(mac_team "$app")" = "$mac_team_id" ] &&
    [ -n "$(mac_requirement "$app")" ] &&
    codesign --verify --deep --strict "$app"
}

mac_detect_install() {
  local receipt=$state_dir/mac-identity installed=$state_dir/mac-installed path recorded=
  mac_source= mac_source_id= mac_source_commit=
  if mac_present "$state_dir/mac-installing"; then
    log "ERROR previous Mac install is unfinished; inspect $state_dir/mac-installing and its backup"
    return 1
  fi
  if [ -L "$mac_old_app" ] || [ -L "$mac_app" ]; then
    log "ERROR a Mac install path is a symlink"
    return 1
  fi
  if mac_present "$installed"; then
    if [ -L "$installed" ] || [ ! -f "$installed" ] ||
       ! recorded=$(cat "$installed" 2>/dev/null) || ! [[ $recorded =~ ^[0-9a-f]{40}$ ]]; then
      log "ERROR unreadable or unexpected Mac install commit"
      return 1
    fi
  fi
  if [ -L "$receipt" ] ||
     { mac_present "$receipt" && [ "$(cat "$receipt" 2>/dev/null)" != "$mac_id" ]; }; then
    log "ERROR unreadable or unexpected Mac install state"
    return 1
  fi
  for path in "${mac_app%/*}/.Hex.app.installing" "${mac_app%/*}"/.Hex-fork-stage.*; do
    if mac_present "$path"; then
      log "ERROR previous Mac staging directory still exists; inspect it before retrying"
      return 1
    fi
  done
  if mac_present "$mac_old_app"; then
    if mac_present "$mac_app" || mac_present "$receipt"; then
      log "ERROR the old Mac app exists alongside the new app or its install receipt"
      return 1
    fi
    mac_source=$mac_old_app
    mac_source_id=anomaly.hex
  elif mac_present "$mac_app"; then
    mac_source=$mac_app
    mac_source_id=$mac_id
  elif mac_present "$installed" || mac_present "$receipt"; then
    log "ERROR the Mac app is missing but an install receipt exists"
    return 1
  fi
  if [ -z "$mac_source" ]; then
    for path in "$home/backup/Hex.app" "$home"/backup/mac-*; do
      if mac_present "$path"; then
        log "ERROR the Mac app is missing but a previous backup exists"
        return 1
      fi
    done
    return 0
  fi
  mac_source_commit=$(mac_plist "$mac_source" HexForkCommit)
  if ! [[ $mac_source_commit =~ ^[0-9a-f]{40}$ ]] || ! mac_installed_identity "$mac_source" "$mac_source_id"; then
    log "ERROR $mac_source is not an identifiable, signed fork installation"
    return 1
  fi
}

mac_needs_install() {
  [ "$mac_source" != "$mac_app" ] ||
    [ "$candidate" != "$mac_source_commit" ] ||
    [ "$candidate" != "$(read_state mac)" ] ||
    [ "$(cat "$state_dir/mac-identity" 2>/dev/null)" != "$mac_id" ]
}

mac_process_snapshot() {
  python3 - "$1" "$2" <<'PY'
import ctypes
import os
import sys

expected = os.fsencode(sys.argv[1])
discovery = int(sys.argv[2] or 0)
proc = ctypes.CDLL("/usr/lib/libproc.dylib")
uid_only = 4
uid = os.geteuid()
size = proc.proc_listpids(uid_only, uid, None, 0)
if size <= 0:
    sys.exit(1)
pids = (ctypes.c_int * (size // ctypes.sizeof(ctypes.c_int) + 64))()
size = proc.proc_listpids(uid_only, uid, pids, ctypes.sizeof(pids))
if size <= 0 or size >= ctypes.sizeof(pids):
    sys.exit(1)

path = ctypes.create_string_buffer(4096)
found = []
for pid in pids[:size // ctypes.sizeof(ctypes.c_int)]:
    if pid <= 0:
        continue
    if proc.proc_pidpath(pid, path, len(path)) > 0 and os.path.basename(path.value) == b"hex":
        if path.value != expected:
            sys.exit(1)
        found.append(pid)
if discovery and discovery not in found:
    try:
        os.kill(discovery, 0)
    except ProcessLookupError:
        pass
    else:
        sys.exit(1)
if len(found) > 1:
    sys.exit(1)
if found:
    print(found[0])
PY
}

mac_process() {
  local app=$1 discovery_path pid=
  discovery_path=${HEX_APPLICATION_SUPPORT_DIR:-$HOME/Library/Application Support/hex}/local-api.json
  if mac_present "$discovery_path"; then
    [ -f "$discovery_path" ] && [ ! -L "$discovery_path" ] || return 1
    pid=$(jq -er '.pid | select(type == "number" and . > 0 and . <= 2147483647 and . == floor)' \
      "$discovery_path" 2>/dev/null) || return 1
  fi
  mac_process_snapshot "${app:+$app/Contents/MacOS/hex}" "$pid"
}

mac_running() {
  local pid
  pid=$(mac_process "${1:-$mac_app}") && [ -n "$pid" ]
}

mac_connected() {
  local app=$1 pid=$2 discovery_path
  discovery_path=${HEX_APPLICATION_SUPPORT_DIR:-$HOME/Library/Application Support/hex}/local-api.json
  [ -n "$pid" ] && [ "$(mac_process "$app")" = "$pid" ] &&
    [ "$(jq -er '.pid' "$discovery_path" 2>/dev/null)" = "$pid" ]
}

mac_status_json() {
  local app=$1 pid=$2 json
  mac_connected "$app" "$pid" || return 1
  json=$("$app/Contents/MacOS/hex" status --json 2>/dev/null) || return 1
  [ "$(jq -er '.pid' <<<"$json" 2>/dev/null)" = "$pid" ] || return 1
  printf '%s\n' "$json"
}

mac_busy_reason() {
  local json
  json=$(mac_status_json "$1" "$2") || { echo "status unavailable"; return; }
  jq -r '
    if (.meeting.state | type) != "string" then "unknown meeting state"
    elif .meeting.state != "idle" then "meeting active"
    elif .capture.state == "recording" or .capture.state == "transcribing" then "dictation active"
    elif (.capture.pending_jobs | type) != "number" then "unknown pending jobs"
    elif .capture.pending_jobs > 0 then "pending dictation jobs"
    elif .capture.pending_jobs != 0 or .capture.state != "idle" then "unknown dictation state"
    elif .listener.running == false then "disabled listener cannot confirm an empty dictation queue"
    elif .listener.running != true then "unknown listener state"
    else empty end' <<<"$json" 2>/dev/null || echo "unreadable status"
}

mac_login() {
  local app=$1 pid=$2 message
  mac_connected "$app" "$pid" || return 1
  message=$("$app/Contents/MacOS/hex" launch-at-login --json 2>/dev/null | jq -er '.message') || return 1
  case $message in
    'Launch at login is on') echo on ;;
    'Launch at login is off') echo off ;;
    'Launch at login is waiting for approval in System Settings › General › Login Items') echo waiting ;;
    *) return 1 ;;
  esac
}

mac_set_login() {
  local app=$1 pid=$2 desired=$3
  mac_connected "$app" "$pid" &&
    "$app/Contents/MacOS/hex" launch-at-login "$desired" --json >/dev/null 2>&1
}

mac_phase() {
  printf '%s\n' "$1" >>"$backup/phase" && phase=$1
}

mac_quit_when_idle() {
  local app=$1 pid=$2 disable_login=${3:-0} old=${4:-0} deadline reason waited=0 current
  deadline=$(($(date +%s) + idle_wait))
  while :; do
    current=$(mac_process "$app") && [ "$current" = "$pid" ] || return "$EXIT_MAC_INSTALL"
    reason=$(mac_busy_reason "$app" "$pid")
    if [ -z "$reason" ]; then
      if [ "$disable_login" = 1 ]; then
        changing_old_login=1
        mac_phase changing-old-login &&
          mac_set_login "$app" "$pid" off &&
          [ "$(mac_login "$app" "$pid")" = off ] &&
          mac_phase old-login-off || return "$EXIT_MAC_INSTALL"
      fi
      mac_connected "$app" "$pid" || return "$EXIT_MAC_INSTALL"
      [ "$old" != 1 ] || old_quit_requested=1
      "$app/Contents/MacOS/hex" quit >/dev/null 2>&1 && break
      log "Hex refused to quit without --force"
      return "$EXIT_MAC_BUSY"
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      log "Hex stayed busy ($reason) for ${idle_wait}s"
      return "$EXIT_MAC_BUSY"
    fi
    log "Hex is busy ($reason); checking again in 15s"
    sleep 15
  done
  while [ "$waited" -lt 60 ]; do
    current=$(mac_process "$app") || return "$EXIT_MAC_INSTALL"
    [ -n "$current" ] || return 0
    [ "$current" = "$pid" ] || return "$EXIT_MAC_INSTALL"
    sleep 1
    waited=$((waited + 1))
  done
  log "ERROR Hex did not quit within 60s"
  return "$EXIT_MAC_INSTALL"
}

mac_open_and_wait() {
  local app=$1 pid json waited=0
  pid=$(mac_process "$app") || return 1
  [ -n "$pid" ] || open "$app" || return 1
  while [ "$waited" -lt 60 ]; do
    pid=$(mac_process "$app") || return 1
    if [ -n "$pid" ] && json=$(mac_status_json "$app" "$pid"); then
      if [ "$app" = "$mac_app" ] && [ "${2:-}" = new ] &&
         ! jq -e --arg version "${release_tag#v}" '.update == "unavailable" and .app_version == $version' <<<"$json" >/dev/null; then
        return 1
      fi
      printf '%s\n' "$pid"
      return 0
    fi
    sleep 2
    waited=$((waited + 2))
  done
  return 1
}

mac_same_source() {
  local path=$1
  mac_installed_identity "$path" "$mac_source_id" &&
    [ "$(mac_plist "$path" HexForkCommit)" = "$mac_source_commit" ] &&
    [ "$(mac_plist "$path" CFBundleShortVersionString)" = "$source_version" ] &&
    [ "$(mac_requirement "$path")" = "$source_dr" ]
}

mac_rename() {
  local from=$1 to=$2 device
  device=$(stat -f %d "$from") &&
    [ "$device" = "$(stat -f %d "${to%/*}")" ] &&
    ! mac_present "$to" &&
    mv -n "$from" "$to" &&
    ! mac_present "$from" && [ -d "$to" ] && [ ! -L "$to" ]
}

mac_rollback() {
  local pid login
  if [ -n "$mac_source" ]; then
    if mac_present "$backup/Hex.app.backup"; then
      mac_same_source "$backup/Hex.app.backup" || return 1
      if [ "$mac_source" != "$mac_app" ] && mac_present "$mac_source"; then
        return 1
      fi
    else
      mac_same_source "$mac_source" || return 1
    fi
  fi
  if [ "$placing_new" = 1 ] && mac_present "$mac_app"; then
    mac_installed_identity "$mac_app" "$mac_id" &&
      [ "$(mac_plist "$mac_app" HexForkCommit)" = "$candidate" ] &&
      [ "$(mac_requirement "$mac_app")" = "$new_dr" ] || return 1
    pid=$(mac_process "$mac_app") || return 1
    if [ -n "$pid" ]; then
      if [ "$changing_identity" = 1 ]; then
        login=$(mac_login "$mac_app" "$pid") || return 1
        if [ "$login" != off ]; then
          mac_set_login "$mac_app" "$pid" off &&
            [ "$(mac_login "$mac_app" "$pid")" = off ] || return 1
        fi
      fi
      mac_quit_when_idle "$mac_app" "$pid" || return 1
    elif [ "$registering_new" = 1 ]; then
      pid=$(mac_open_and_wait "$mac_app") &&
        mac_set_login "$mac_app" "$pid" off &&
        [ "$(mac_login "$mac_app" "$pid")" = off ] &&
        mac_quit_when_idle "$mac_app" "$pid" || return 1
    fi
    mac_rename "$mac_app" "$backup/Hex Fork.app.failed" || return 1
  fi
  if [ -n "$mac_source" ]; then
    if mac_present "$backup/Hex.app.backup"; then
      mac_same_source "$backup/Hex.app.backup" &&
        mac_rename "$backup/Hex.app.backup" "$mac_source" || return 1
    fi
    mac_same_source "$mac_source" || return 1
    if [ "$changing_old_login" = 1 ] || [ "$old_quit_requested" = 1 ]; then
      pid=$(mac_open_and_wait "$mac_source") || return 1
      if [ "$changing_old_login" = 1 ]; then
        mac_set_login "$mac_source" "$pid" on &&
          login=$(mac_login "$mac_source" "$pid") && [ "$login" != off ] || return 1
        if [ "$login" = waiting ]; then
          log "Restored the old login registration; macOS still needs Derek's approval"
          [ "$old_login" != on ] || return 1
        fi
      fi
    fi
    if [ "$was_running" = 0 ] && [ "$opened_old" = 1 ]; then
      pid=$(mac_process "$mac_source") || return 1
      if [ -n "$pid" ]; then
        mac_quit_when_idle "$mac_source" "$pid" || return 1
      fi
    fi
  fi
  mac_phase restored
}

mac_commit_install() {
  local identity=$state_dir/mac-identity installed=$state_dir/mac-installed added_identity=0
  printf '%s\n' "$candidate" >"$journal/installed" || return 1
  if ! mac_present "$identity"; then
    printf '%s\n' "$mac_id" >"$journal/identity" &&
      mv "$journal/identity" "$identity" || return 1
    added_identity=1
  fi
  if ! mv "$journal/installed" "$installed"; then
    if [ "$added_identity" = 1 ]; then
      rm "$identity" || return 1
    fi
    return 1
  fi
}

mac_replace() {
  local pid=$old_pid disable_login=0 login waited=0 version=${release_tag#v}
  if [ "$changing_identity" = 1 ]; then
    if [ "$was_running" = 0 ]; then
      opened_old=1
      mac_phase opening-old &&
        pid=$(mac_open_and_wait "$mac_source") || return "$EXIT_MAC_INSTALL"
    fi
    old_login=$(mac_login "$mac_source" "$pid") &&
      printf '%s\n' "$old_login" >"$backup/original-login" || return "$EXIT_MAC_INSTALL"
    [ "$old_login" = off ] || disable_login=1
  fi
  if [ -n "$pid" ]; then
    mac_quit_when_idle "$mac_source" "$pid" "$disable_login" 1 || return "$?"
    mac_phase old-quit || return "$EXIT_MAC_INSTALL"
  fi
  if [ -n "$mac_source" ]; then
    mac_same_source "$mac_source" &&
      mac_phase backing-up &&
      mac_rename "$mac_source" "$backup/Hex.app.backup" &&
      mac_same_source "$backup/Hex.app.backup" &&
      mac_phase backed-up || return "$EXIT_MAC_INSTALL"
  fi
  mac_phase placing-new || return "$EXIT_MAC_INSTALL"
  placing_new=1
  mac_rename "$stage/$mac_name.app" "$mac_app" &&
    mac_verify "$mac_app" "$version" &&
    [ "$(mac_requirement "$mac_app")" = "$new_dr" ] &&
    mac_phase placed-new || return "$EXIT_MAC_INSTALL"
  if [ "$was_running" = 1 ] || [ "$changing_identity" = 1 ]; then
    if ! pid=$(mac_open_and_wait "$mac_app" new); then
      log "ERROR the new app did not answer from the expected path with updates unavailable"
      return "$EXIT_MAC_INSTALL"
    fi
    mac_phase new-started || return "$EXIT_MAC_INSTALL"
  fi
  if [ "$changing_identity" = 1 ]; then
    if [ "$old_login" = off ]; then
      [ "$(mac_login "$mac_app" "$pid")" = off ] || return "$EXIT_MAC_INSTALL"
    else
      mac_phase registering-new || return "$EXIT_MAC_INSTALL"
      registering_new=1
      mac_set_login "$mac_app" "$pid" on || return "$EXIT_MAC_INSTALL"
      login=$(mac_login "$mac_app" "$pid") || return "$EXIT_MAC_INSTALL"
      if [ "$login" = waiting ]; then
        log "Approve Hex Fork in System Settings → General → Login Items; checking again for 60s"
        while [ "$login" = waiting ] && [ "$waited" -lt 60 ]; do
          sleep 2
          waited=$((waited + 2))
          login=$(mac_login "$mac_app" "$pid") || return "$EXIT_MAC_INSTALL"
        done
      fi
      [ "$login" = on ] || return "$EXIT_MAC_INSTALL"
    fi
    if [ "$was_running" = 0 ]; then
      mac_quit_when_idle "$mac_app" "$pid" || return "$?"
    fi
  fi
  mac_phase verified && mac_commit_install || return "$EXIT_MAC_INSTALL"
}

mac_install() {
  local version=${release_tag#v} old_pid source_version= source_dr= new_dr old_login= phase=staging
  local changing_identity=0 was_running=0 opened_old=0 changing_old_login=0 old_quit_requested=0 placing_new=0 registering_new=0
  local journal=$state_dir/mac-installing backup=$home/backup/mac-$run_id stage device rc=0
  mac_status=install-failed
  mac_detect_install || return "$EXIT_MAC_INSTALL"
  if [ -n "$mac_source" ]; then
    source_dr=$(mac_requirement "$mac_source")
    source_version=$(mac_plist "$mac_source" CFBundleShortVersionString)
    [ -n "$source_dr" ] && [ -n "$source_version" ] || return "$EXIT_MAC_INSTALL"
  fi
  mac_verify "$mac_bundle" "$version" || return "$EXIT_MAC_INSTALL"
  new_dr=$(mac_requirement "$mac_bundle")
  if [ -n "$mac_source" ] && { [ "$mac_source" = "$mac_old_app" ] || [ "$source_dr" != "$new_dr" ]; }; then
    changing_identity=1
    if [ "$allow_identity_change" != 1 ]; then
      log "Mac identity change needs Derek present. Run --install-mac-current --allow-identity-change only with his approval."
      mac_status=needs-derek
      return "$EXIT_MAC_IDENTITY"
    fi
  fi
  old_pid=$(mac_process "$mac_source") || {
    log "ERROR cannot identify the Hex service or another instance is running"
    return "$EXIT_MAC_INSTALL"
  }
  [ -z "$old_pid" ] || was_running=1
  if [ "$was_running" = 1 ] && ! mac_connected "$mac_source" "$old_pid"; then
    log "ERROR the running Hex is not the identified control service"
    return "$EXIT_MAC_INSTALL"
  fi
  if ! (umask 077 && mkdir "$journal" && printf '%s\n' "$backup" >"$journal/backup"); then
    log "ERROR could not create the Mac install journal"
    return "$EXIT_MAC_INSTALL"
  fi
  if ! stage=$(mktemp -d "${mac_app%/*}/.Hex-fork-stage.$run_id.XXXXXX") ||
     ! printf '%s\n' "$stage" >"$journal/stage" ||
     ! ditto "$mac_bundle" "$stage/$mac_name.app" ||
     ! mac_verify "$stage/$mac_name.app" "$version" ||
     [ "$(mac_requirement "$stage/$mac_name.app")" != "$new_dr" ] ||
     [ -L "$home/backup" ] ||
     ! (umask 077 && mkdir -p "$home/backup" && mkdir "$backup") ||
     ! device=$(stat -f %d "$stage") || [ "$device" != "$(stat -f %d "$backup")" ] ||
     { [ -n "$mac_source" ] && [ "$device" != "$(stat -f %d "$mac_source")" ]; }; then
    log "ERROR staging or preparing a same-filesystem backup failed; inspect $journal"
    return "$EXIT_MAC_INSTALL"
  fi
  if ! printf 'source=%s\nversion=%s\ncommit=%s\nrequirement=%s\nrunning=%s\nnew_commit=%s\nnew_requirement=%s\n' \
    "$mac_source" "$source_version" "$mac_source_commit" "$source_dr" "$was_running" "$candidate" "$new_dr" \
    >"$backup/original" || ! mac_phase staged; then
    log "ERROR could not record the original installation; inspect $journal"
    return "$EXIT_MAC_INSTALL"
  fi
  mac_replace || rc=$?
  if [ "$rc" -ne 0 ]; then
    log "ERROR Mac install stopped at $phase; restoring the previous installation"
    if ! mac_rollback; then
      log "ERROR automatic restore stopped; preserve both paths and inspect $journal and $backup"
      return "$EXIT_MAC_INSTALL"
    fi
  fi
  if ! rm -rf "$stage" || ! rm -rf "$journal"; then
    log "ERROR could not clear staging and the Mac install journal"
    return "$EXIT_MAC_INSTALL"
  fi
  if [ "$rc" -eq 0 ]; then
    mac_status=installed
    log "Installed $mac_app at $(short "$candidate")"
  elif [ "$rc" -eq "$EXIT_MAC_BUSY" ]; then
    mac_status=busy
  fi
  return "$rc"
}
