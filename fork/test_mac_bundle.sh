#!/usr/bin/env bash
set -euo pipefail

repo=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$repo"
unset CARGO_TARGET_DIR
export PATH="/opt/homebrew/bin:$PATH"
mac_id=io.veraze.hex.mac
mac_name='Hex Fork'
mac_team_id=67A6AV33K9
candidate=$(git rev-parse HEAD)
log() { printf '%s\n' "$*"; }
. "$repo/fork/lib/sync.sh"
. "$repo/fork/lib/mac.sh"
release_tag=$(release_of "$candidate") || { echo 'No local release tag is an ancestor of HEAD' >&2; exit 1; }
version=${release_tag#v}

app="$repo/target/app/Hex Fork.app"
official="$repo/target/app/Hex.app"
for path in "$repo/target" "$repo/target/app" "$app" "$official"; do
  if [ -L "$path" ] || { { [ "$path" = "$app" ] || [ "$path" = "$official" ]; } && [ -e "$path" ]; }; then
    echo "Refusing pre-existing or symlinked bundle output: $path" >&2
    exit 1
  fi
done
mkdir -p "$repo/target/fork"
fixture=$(mktemp -d "$repo/target/fork/qa-bundle.XXXXXX")
cleanup() {
  local rc=$? path result register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  for path in "$app" "$official"; do
    [ -d "$path" ] || continue
    if result=$("$register" -u "$path" 2>&1); then
      printf 'Unregistered %s\n' "${path##*/}"
    elif [[ $result == *": -10814"* ]]; then
      printf '%s already absent from LaunchServices (-10814)\n' "${path##*/}"
    else
      printf '%s\n' "$result" >&2
      printf 'Could not unregister %s\n' "${path##*/}" >&2
      rc=1
    fi
    rm -rf "$path" && [ ! -e "$path" ] || rc=1
    [ -e "$path" ] || printf 'Removed %s\n' "${path##*/}"
  done
  rm -rf "$fixture"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir "$fixture/bin" "$fixture/home" "$fixture/support" "$fixture/config"
for tool in open tccutil security devicectl launchctl; do
  cat >"$fixture/bin/$tool" <<'EOF'
#!/bin/sh
printf 'Forbidden in this test: %s\n' "${0##*/}" >&2
exit 99
EOF
  chmod +x "$fixture/bin/$tool"
done
export QA_REAL_CARGO
QA_REAL_CARGO=$(command -v cargo)
cat >"$fixture/bin/cargo" <<'EOF'
#!/bin/sh
unset HEX_FORK_MAC_BUNDLE_ID SCRAWL_HELPER_PLIST
exec "$QA_REAL_CARGO" "$@"
EOF
chmod +x "$fixture/bin/cargo"
export PATH="$fixture/bin:$PATH"
export HEX_APPLICATION_SUPPORT_DIR="$fixture/support" XDG_CONFIG_HOME="$fixture/config"
export RUSTUP_HOME=${RUSTUP_HOME:-$HOME/.rustup}
export CARGO_HOME=${CARGO_HOME:-$repo/target/fork/cargo-home}
export HOME="$fixture/home"

rustc --version
xcrun --sdk macosx --show-sdk-version
mac_build_bundle "$version" -
mac_verify "$app" "$version" ad-hoc
strings -a "$repo/target/release/hex" | awk -v id="$mac_id" '
  index($0, id) { found = 1 }
  END { if (!found) exit 1; print "Compiled fork ID: " id }
'
plutil -lint "$app/Contents/Info.plist"
for key in CFBundleIdentifier CFBundleName CFBundleDisplayName CFBundleExecutable \
  CFBundleShortVersionString CFBundleVersion CFBundleURLTypes.0.CFBundleURLName \
  CFBundleURLTypes.0.CFBundleURLSchemes.0 UTExportedTypeDeclarations.0.UTTypeIdentifier \
  LSEnvironment.HEX_DISABLE_UPDATES HexForkCommit; do
  printf '%s: ' "$key"
  plutil -extract "$key" raw "$app/Contents/Info.plist"
done
codesign --verify --deep --strict "$app"
codesign -dv "$app" 2>&1
codesign -dv "$app/Contents/MacOS/scrawl-helper" 2>&1
xcrun otool -XP "$app/Contents/MacOS/scrawl-helper" | plutil -p -
codesign -d --entitlements :- "$app"
driver="$app/Contents/Library/HexMicrophone.driver"
mac_plist "$driver" CFBundleIdentifier
mac_signed_id "$driver"
"$app/Contents/MacOS/hex" --version
if mac_verify "$app" "$version"; then
  echo 'The production verifier accepted an ad-hoc bundle' >&2
  exit 1
fi
git diff --exit-code HEAD -- app/Info.plist app/ServiceInfo.plist app/driver-requirement.txt \
  app/update-requirement.txt packaging/macos/scrawl-helper-Info.plist macos/HexMicrophoneDriver/Info.plist \
  scripts/install-app.sh scripts/validate-app.sh .github/release/hex.entitlements
echo 'Mac fork bundle checks passed; production verification rejected the ad-hoc signature.'
