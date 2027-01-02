#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_DIR"

PASS_ARGS=("--release")
ARCH="$(uname -m)"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --universal)
      ARCH="universal"
      ;;
    --arm64)
      ARCH="arm64"
      ;;
    --x86_64|--x64)
      ARCH="x86_64"
      ;;
    --arch)
      shift
      ARCH="${1:-}"
      ;;
    --arch=*)
      ARCH="${1#*=}"
      ;;
    --local-tally)
      PASS_ARGS+=("--local-tally")
      ;;
    *)
      echo "Unknown option: $1 (supported: --arch <arm64|x86_64|universal>, --arm64, --x86_64, --universal, --local-tally)" >&2
      exit 1
      ;;
  esac
  shift
done

case "$ARCH" in
  arm64|x86_64|universal) ;;
  x64) ARCH="x86_64" ;;
  *)
    echo "Unsupported architecture: '$ARCH' (expected arm64, x86_64, or universal)" >&2
    exit 1
    ;;
esac
PASS_ARGS+=("--arch" "$ARCH")

"$SCRIPT_DIR/bundle_meeting_app.sh" "${PASS_ARGS[@]}"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PROJECT_DIR/Resources/Info.plist")"
APP_NAME="Tally Meeting"
ARTIFACT="Tally-Meeting"
if [[ "${TALLY_BUILD_FLAVOR-opensource}" == opensource ]]; then
  APP_NAME="Tally Meeting Open Source"
  ARTIFACT="Tally-Meeting-OpenSource"
elif [[ "$TALLY_BUILD_FLAVOR" == dev ]]; then
  APP_NAME="Tally Meeting Dev"
  ARTIFACT="Tally-Meeting-Dev"
fi
APP_DIR="$PROJECT_DIR/build/$APP_NAME.app"
STAGE_DIR="$PROJECT_DIR/build/dmg_stage_$ARTIFACT"
DMG_PATH="$PROJECT_DIR/build/$ARTIFACT-v${VERSION}-macOS-${ARCH}.dmg"

rm -rf "$STAGE_DIR" "$DMG_PATH"
mkdir -p "$STAGE_DIR"
cp -R "$APP_DIR" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"

TMP_DMG="$PROJECT_DIR/build/$ARTIFACT-${VERSION}-rw.dmg"
STAGE_MB="$(du -sm "$STAGE_DIR" | awk '{print $1}')"
VOL_MB=$((STAGE_MB + 48))

echo "[package_meeting_dmg] Creating LZFSE (ULFO) compressed DMG (stage=${STAGE_MB}MB, volume=${VOL_MB}MB)..."
rm -f "$TMP_DMG"
hdiutil create \
  -size "${VOL_MB}m" \
  -fs HFS+ \
  -volname "$APP_NAME" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDRW \
  "$TMP_DMG"

hdiutil convert "$TMP_DMG" -format ULFO -ov -o "$DMG_PATH"
rm -f "$TMP_DMG"
rm -rf "$STAGE_DIR"

if [[ -n "${APPLE_NOTARY_PROFILE:-}" && "${CODESIGN_IDENTITY:--}" != "-" ]]; then
  echo "[package_meeting_dmg] Signing DMG and submitting for Apple notarization..."
  codesign --force --sign "$CODESIGN_IDENTITY" --timestamp "$DMG_PATH"
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$APPLE_NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG_PATH"
elif [[ "${CODESIGN_IDENTITY:--}" != "-" ]]; then
  # Without Apple notarization, leave the DMG container unsigned so macOS 15+
  # Gatekeeper does not block mounting before users drag the fixed-signed .app
  # into /Applications. The inner .app and CLI helper keep the fixed signing identity.
  echo "[package_meeting_dmg] Leaving unnotarized DMG unsigned (inner $APP_NAME.app keeps fixed signing identity)."
fi

APP_SIZE="$(du -sh "$APP_DIR" | awk '{print $1}')"
DMG_SIZE="$(du -sh "$DMG_PATH" | awk '{print $1}')"
echo "[package_meeting_dmg] Created: $DMG_PATH"
echo "[package_meeting_dmg] Sizes -> Tally Meeting.app: $APP_SIZE | ULFO DMG: $DMG_SIZE"
