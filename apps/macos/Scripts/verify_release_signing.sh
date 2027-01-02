#!/usr/bin/env bash
set -euo pipefail

PREFIX="${1:?Pass the release path without .dmg or .zip}"
APP="Tally Meeting.app"
BUNDLE_ID="app.tally.meeting"
EXPECTED="$(printf '%s' "${MACOS_SIGN_CERT_SHA256:?Missing release certificate SHA-256}" | tr 'A-F' 'a-f')"
[[ "$EXPECTED" =~ ^[a-f0-9]{64}$ ]] || { echo "Invalid certificate SHA-256" >&2; exit 1; }

WORK="$(mktemp -d)"
MOUNTED=0
cleanup() {
  if [[ "$MOUNTED" == 1 ]]; then
    hdiutil detach "$WORK/image" >/dev/null || return 1
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

# A successful --verify alone also accepts ad-hoc signatures. Pin the actual leaf.
verify_signer() {
  local target="$1" cert_dir
  cert_dir="$(mktemp -d "$WORK/certs.XXXXXX")"
  codesign --verify --strict "$target"
  codesign --display --extract-certificates="$cert_dir/leaf" "$target"
  if [[ ! -s "$cert_dir/leaf0" || "$(shasum -a 256 "$cert_dir/leaf0" | awk '{print $1}')" != "$EXPECTED" ]]; then
    echo "Missing or unexpected signing certificate on $target" >&2
    exit 1
  fi
}

verify_app() {
  local app="$1" requirement
  codesign --verify --deep --strict -R="identifier \"$BUNDLE_ID\"" "$app"
  verify_signer "$app"
  verify_signer "$app/Contents/MacOS/tally-meeting-cli"
  requirement="$(codesign -dr - "$app" 2>&1)"
  if [[ "$requirement" == *cdhash* || "$requirement" != *"identifier \"$BUNDLE_ID\""* ]]; then
    echo "The app needs a stable designated requirement across updates." >&2
    exit 1
  fi
}

if [[ -n "${APPLE_NOTARY_PROFILE:-}" ]]; then
  verify_signer "$PREFIX.dmg"
elif codesign --verify "$PREFIX.dmg" 2>/dev/null; then
  echo "Unnotarized DMG should remain unsigned to avoid blocking disk image mount on macOS." >&2
  exit 1
fi
ditto -x -k "$PREFIX.zip" "$WORK/update"
verify_app "$WORK/update/$APP"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$WORK/image" "$PREFIX.dmg" >/dev/null
MOUNTED=1
verify_app "$WORK/image/$APP"
cmp "$WORK/update/$APP/Contents/MacOS/TallyMeeting" "$WORK/image/$APP/Contents/MacOS/TallyMeeting"
echo "Verified the release identity and matching apps in the disk image and update."
