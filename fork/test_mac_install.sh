#!/usr/bin/env bash
set -uo pipefail

root=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
export PATH="/opt/homebrew/bin:$PATH"
test_root=$(mktemp -d "${TMPDIR:-/tmp}/qa-hex-fork-install.XXXXXX") || exit 1
test_root=$(cd "$test_root" && pwd -P) || exit 1
trap 'rm -rf "$test_root"' EXIT
trap 'exit 1' HUP INT TERM
EXIT_MAC_BUSY=40
EXIT_MAC_IDENTITY=41
EXIT_MAC_INSTALL=42
mac_name='Hex Fork'
mac_id=io.veraze.hex.mac
mac_team_id=67A6AV33K9
release_tag=v3.5.2
candidate=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
previous=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
idle_wait=0
run_id=qa-cutover
. "$root/fork/lib/mac.sh"

fail() { printf 'FAIL %s: %s\n' "$case_name" "$*" >&2; exit 1; }
assert() { "$@" || fail "expected $*"; }
absent() { ! mac_present "$1"; }
log() { printf '%s\n' "$*"; }
short() { printf '%.9s' "$1"; }
read_state() { cat "$state_dir/$1-installed" 2>/dev/null || true; }
event() { printf '%s\n' "$*" >>"$events"; }
sleep() { :; }
tccutil() { event forbidden-tccutil; return 99; }
security() { event forbidden-security; return 99; }
devicectl() { event forbidden-devicectl; return 99; }
launchctl() { event forbidden-launchctl; return 99; }

mac_plist() { cat "$1/identity/$2" 2>/dev/null; }
mac_signed_id() { mac_plist "$1" signed; }
mac_team() { mac_plist "$1" team; }
mac_requirement() { mac_plist "$1" requirement; }
codesign() { [ "$*" = "--verify --deep --strict ${*: -1}" ] && [ -f "${*: -1}/identity/signed" ]; }
mac_verify() {
  event "verify ${1##*/}"
  [ "$(mac_plist "$1" HexForkCommit)" = "$candidate" ] &&
    [ "$(mac_plist "$1" CFBundleShortVersionString)" = "$2" ] &&
    mac_installed_identity "$1" "$mac_id"
}
mac_process_snapshot() {
  local path=$1 pid=$2 existing=
  [ ! -e "$process" ] || existing=$(cat "$process")
  [ -n "$existing" ] || return 0
  [ "$existing" = "$path" ] && [ -z "${pid#73}" ] || return 1
  printf '73\n'
}
start_fake() {
  printf '%s\n' "$1/Contents/MacOS/hex" >"$process"
  printf '%s\n' '{"pid":73,"token":"qa-discovery-fixture"}' >"$HEX_APPLICATION_SUPPORT_DIR/local-api.json"
}
open() {
  local app=$1
  event "open ${app##*/}"
  [ "$app" = "$mac_old_app" ] || [ "$app" = "$mac_app" ] || return 99
  [ -d "$app" ] || return 99
  if [ "$fault" = open ] && [ "$app" = "$mac_app" ]; then return 1; fi
  start_fake "$app"
}
ditto() {
  event 'stage copy'
  [ "$fault" != ditto ] && cp -R "$1" "$2"
}
mv() {
  if [ "$1" = -n ]; then
    event "rename ${2##*/} -> ${3##*/}"
    if [ "$fault" = backup ] && [[ $3 == *.app.backup ]]; then return 1; fi
    if [ "$fault" = place ] && [[ $2 == */.Hex-fork-stage.*/* ]]; then return 1; fi
    if [ "$fault" = interrupt ] && [[ $3 == *.app.backup ]]; then
      command mv "$@" || return 1
      exit 98
    fi
  fi
  command mv "$@"
}

make_app() {
  local app=$1 id=$2 commit=$3 dr=$4 kind=$5
  mkdir -p "$app/Contents/MacOS" "$app/identity" || fail 'creating fixture bundle'
  printf '%s\n' "$id" >"$app/identity/CFBundleIdentifier"
  printf '%s\n' "$id" >"$app/identity/signed"
  printf '%s\n' "$mac_team_id" >"$app/identity/team"
  printf '%s\n' "$dr" >"$app/identity/requirement"
  printf '%s\n' "$commit" >"$app/identity/HexForkCommit"
  printf 'hex\n' >"$app/identity/CFBundleExecutable"
  printf '3.5.2\n' >"$app/identity/CFBundleShortVersionString"
  printf 'off\n' >"$data/login-$kind"
  cat >"$app/Contents/MacOS/hex" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
app=${0%/Contents/MacOS/hex}
kind=old
[[ $(cat "$app/identity/HexForkCommit") == "$MOCK_PREVIOUS" ]] || kind=new
[ "$(cat "$MOCK_DATA/process")" = "$0" ] || exit 97
printf '%s\n' "$kind $*" >>"$MOCK_DATA/events"
login="$MOCK_DATA/login-$kind"
fault=$(cat "$MOCK_DATA/fault")
case "$*" in
  'status --json')
    if [ "$fault" = timeout ] && [ "$kind" = new ]; then exit 1; fi
    pending=0 capture=idle meeting=idle listener=true update=unavailable
    case $fault in
      busy) meeting=recording ;;
      pending) pending=3; listener=false ;;
      dictating) capture=transcribing; listener=false ;;
      listener-off) listener=false ;;
      updater) [ "$kind" = old ] || update=current ;;
    esac
    printf '{"pid":73,"app_version":"3.5.2","update":"%s","capture":{"state":"%s","pending_jobs":%s},"listener":{"running":%s},"meeting":{"state":"%s"}}\n' \
      "$update" "$capture" "$pending" "$listener" "$meeting"
    ;;
  'launch-at-login --json')
    value=$(cat "$login")
    if [ "$value" = approving ]; then
      printf 'on\n' >"$login"
      value=waiting
    fi
    if [ "$value" = waiting ]; then value='waiting for approval in System Settings › General › Login Items'; fi
    printf '{"message":"Launch at login is %s"}\n' "$value"
    ;;
  'launch-at-login on --json')
    if [ "$kind" = new ] && [ "$fault" = login ]; then exit 1; fi
    if [ "$kind" = new ] && [ "$fault" = approval ]; then
      printf 'approving\n' >"$login"
    else
      printf 'on\n' >"$login"
    fi
    ;;
  'launch-at-login off --json') printf 'off\n' >"$login" ;;
  quit)
    if [ "$kind" = old ] && [ "$fault" = refused ]; then exit 1; fi
    rm "$MOCK_DATA/process" "$HEX_APPLICATION_SUPPORT_DIR/local-api.json"
    ;;
  *) exit 99 ;;
esac
EOF
  chmod +x "$app/Contents/MacOS/hex"
}

prepare() {
  case_name=$1
  work="$test_root/$case_name"
  data="$work/qa data"
  events="$data/events"
  process="$data/process"
  home="$work/qa home"
  state_dir="$home/state"
  mac_old_app="$work/qa Applications/Hex.app"
  mac_app="$work/qa Applications/Hex Fork.app"
  mac_bundle="$work/qa build/Hex Fork.app"
  backup_dir="$home/backup/mac-$run_id"
  export MOCK_DATA="$data" MOCK_PREVIOUS="$previous" HEX_APPLICATION_SUPPORT_DIR="$data/support"
  mkdir -p "$HEX_APPLICATION_SUPPORT_DIR" "$state_dir" "${mac_app%/*}" || fail 'creating case'
  >"$events"
  fault=${2:-none}
  printf '%s\n' "$fault" >"$data/fault"
  allow_identity_change=0
  make_app "$mac_bundle" "$mac_id" "$candidate" 'qa new requirement' new
}

old_app() {
  make_app "$mac_old_app" anomaly.hex "$previous" 'qa old requirement' old
  printf '%s\n' "$previous" >"$state_dir/mac-installed"
  printf '%s\n' "$1" >"$data/login-old"
  if [ "${2:-running}" = running ]; then start_fake "$mac_old_app"; fi
}
run_install() {
  local rc=0
  (mac_install) || rc=$?
  [ "$rc" = "$1" ] || { cat "$events" >&2; fail "exit $rc, expected $1"; }
  ! grep -qE 'forbidden-|quit --force' "$events" || fail 'called a forbidden tool or forced quit'
  printf 'PASS %s (exit %s)\n' "$case_name" "$rc"
}
unchanged() {
  assert test "$(read_state mac)" = "$previous"
  assert absent "$state_dir/mac-identity"
  assert test -d "$mac_old_app"
  assert absent "$mac_app"
}
installed() {
  assert test "$(read_state mac)" = "$candidate"
  assert test "$(cat "$state_dir/mac-identity")" = "$mac_id"
  assert test -d "$mac_app"
  assert absent "$mac_old_app"
  assert absent "$state_dir/mac-installing"
}
before() {
  local first second
  first=$(grep -nFx "$1" "$events" | head -1 | cut -d: -f1)
  second=$(grep -nFx "$2" "$events" | head -1 | cut -d: -f1)
  [ -n "$first" ] && [ -n "$second" ] && [ "$first" -lt "$second" ] || fail "expected '$1' before '$2'"
}

prepare unauthorised
old_app on
run_install 41
unchanged
assert test "$(cat "$data/login-old")" = on
assert absent "$home/backup"
assert test "$(cat "$events")" = 'verify Hex Fork.app'

for login in on off waiting; do
  prepare "cutover-$login" approval
  old_app "$login"
  allow_identity_change=1
  run_install 0
  installed
  assert test "$(cat "$backup_dir/original-login")" = "$login"
  assert test "$(stat -f %Lp "$backup_dir")" = 700
  assert test -d "$backup_dir/Hex.app.backup"
  assert test "$(cat "$data/login-old")" = off
  assert test "$(cat "$data/login-new")" = "${login/waiting/on}"
  before 'stage copy' 'old launch-at-login --json'
  if [ "$login" != off ]; then before 'old launch-at-login off --json' 'old quit'; fi
  before 'old quit' 'rename Hex.app -> Hex.app.backup'
  before 'rename Hex.app -> Hex.app.backup' 'open Hex Fork.app'
done

prepare closed
old_app on closed
allow_identity_change=1
run_install 0
installed
assert absent "$process"
before 'open Hex.app' 'old launch-at-login --json'
before 'new launch-at-login on --json' 'new quit'

for fault_case in busy pending dictating listener-off refused; do
  prepare "$fault_case" "$fault_case"
  old_app on
  allow_identity_change=1
  run_install 40
  unchanged
  assert test "$(cat "$data/login-old")" = on
  assert test -f "$process"
  assert absent "$backup_dir/Hex.app.backup"
done

for bad in stranger symlink both no-dr wrong-team wrong-service old-after-receipt missing; do
  prepare "$bad"
  old_app off
  case $bad in
    stranger) printf 'qa.unrelated\n' >"$mac_old_app/identity/CFBundleIdentifier" ;;
    symlink) command mv "$mac_old_app" "$work/symlink-target"; ln -s "$work/symlink-target" "$mac_old_app" ;;
    both) cp -R "$mac_bundle" "$mac_app" ;;
    no-dr) >"$mac_old_app/identity/requirement" ;;
    wrong-team) printf 'qa-wrong-team\n' >"$mac_old_app/identity/team" ;;
    wrong-service) printf 'qa-unrelated-process\n' >"$process" ;;
    old-after-receipt) printf '%s\n' "$mac_id" >"$state_dir/mac-identity" ;;
    missing) command mv "$mac_old_app" "$work/removed-app" ;;
  esac
  allow_identity_change=1
  run_install 42
  assert test "$(read_state mac)" = "$previous"
  assert absent "$home/backup"
done

for leftover in backup staging; do
  prepare "$leftover-without-app"
  case $leftover in
    backup) mkdir -p "$home/backup/Hex.app" ;;
    staging) mkdir "${mac_app%/*}/.Hex-fork-stage.old-run" ;;
  esac
  run_install 42
  assert absent "$mac_app"
  assert absent "$state_dir/mac-installed"
done

for fault_case in ditto backup place open login updater; do
  prepare "$fault_case" "$fault_case"
  old_app on
  allow_identity_change=1
  run_install 42
  unchanged
  assert test "$(cat "$data/login-old")" = on
  assert test "$(cat "$process")" = "$mac_old_app/Contents/MacOS/hex"
done

prepare backup-collision
old_app on
allow_identity_change=1
mkdir -p "$backup_dir"
printf 'qa-original\n' >"$backup_dir/keep"
run_install 42
unchanged
assert test "$(cat "$backup_dir/keep")" = qa-original

prepare interrupt interrupt
old_app on
allow_identity_change=1
run_install 98
assert absent "$mac_old_app"
assert absent "$mac_app"
assert test -d "$backup_dir/Hex.app.backup"
assert test -d "$state_dir/mac-installing"
run_install 42
assert test "$(read_state mac)" = "$previous"
command mv "$backup_dir/Hex.app.backup" "$mac_old_app" || fail 'restore fixture backup'
run_install 42
assert test -d "$mac_old_app"
assert test -d "$state_dir/mac-installing"

prepare same-sha
old_app on
printf '%s\n' "$candidate" >"$mac_old_app/identity/HexForkCommit"
printf '%s\n' "$candidate" >"$state_dir/mac-installed"
mac_detect_install && mac_needs_install || fail 'same SHA skipped the old App'
run_install 41

prepare same-dr
make_app "$mac_app" "$mac_id" "$previous" 'qa new requirement' old
printf '%s\n' "$previous" >"$state_dir/mac-installed"
printf '%s\n' "$mac_id" >"$state_dir/mac-identity"
start_fake "$mac_app"
run_install 0
installed
assert absent "$mac_old_app"
! grep -q 'launch-at-login' "$events" || fail 'ordinary update touched login items'
mac_detect_install && ! mac_needs_install || fail 'unchanged installation was not skipped'

prepare fresh
run_install 0
installed
assert absent "$process"

prepare manual-mode
mkdir -p "$work/nightly/lib" "$home/repo"
cp "$root/fork/daily.sh" "$work/nightly/daily.sh"
cat >"$work/nightly/lib/sync.sh" <<'EOF'
git_repo() {
  case "$*" in
    'rev-parse --show-toplevel') printf '%s\n' "$repo" ;;
    'rev-parse -q --verify MERGE_HEAD') return 1 ;;
    'status --porcelain') printf '%s' "${MOCK_DIRTY:-}" ;;
    'fetch --quiet --no-tags origin refs/heads/stable:refs/remotes/origin/stable') ;;
    'rev-parse HEAD'|'rev-parse refs/remotes/origin/stable') printf '%s\n' "$MOCK_HEAD" ;;
    *) return 99 ;;
  esac
}
release_of() { [ "$1" = "$MOCK_HEAD" ] && printf 'v3.5.2\n'; }
sync_upstream() { printf 'forbidden sync\n' >>"$MOCK_DATA/events"; return 99; }
EOF
cat >"$work/nightly/lib/mac.sh" <<'EOF'
mac_old_app="$HEX_FORK_HOME/qa Applications/Hex.app"
mac_detect_install() { mac_source=; }
mac_build() { printf 'build %s %s\n' "$candidate" "$release_tag" >>"$MOCK_DATA/events"; }
mac_install() { printf 'install allowed=%s\n' "$allow_identity_change" >>"$MOCK_DATA/events"; }
EOF
for op in sync build install vocabulary; do
  printf 'ios_%s() { printf "forbidden iOS %s\\n" >>"$MOCK_DATA/events"; return 99; }\n' "$op" "$op" \
    >>"$work/nightly/lib/ios.sh"
done
export HEX_FORK_HOME="$home" MOCK_HEAD="$candidate"
for flag in --continue --continue-ios --no-push --force; do
  rc=0
  bash "$work/nightly/daily.sh" --install-mac-current "$flag" >/dev/null || rc=$?
  assert test "$rc" = 2
done
assert test ! -s "$events"
rc=0
MOCK_DIRTY=' M fixture' bash "$work/nightly/daily.sh" --install-mac-current --allow-identity-change || rc=$?
assert test "$rc" = 2
assert test ! -s "$events"
assert bash "$work/nightly/daily.sh" --install-mac-current --allow-identity-change
assert test "$(cat "$events")" = "$(printf 'build %s v3.5.2\ninstall allowed=1\n' "$candidate")"
printf 'PASS manual-mode (clean origin/stable, no sync/push/iOS)\n'
printf 'Mac installer isolation and rollback checks passed.\n'
