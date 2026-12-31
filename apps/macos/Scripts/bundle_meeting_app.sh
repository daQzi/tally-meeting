#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_DIR"

if [[ -z "${SDKROOT:-}" ]] && [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]]; then
  if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
  fi
fi

CONFIG="debug"
FLAVOR="${TALLY_BUILD_FLAVOR-opensource}"
export TALLY_BUILD_FLAVOR="$FLAVOR"
python3 "$PROJECT_DIR/../../scripts/sync_endpoints.py" --validate-build
APP_NAME="Tally Meeting"
BUNDLE_ID="app.tally.meeting"
if [[ "$FLAVOR" == official ]]; then
  : "${TALLY_SPARKLE_PUBLIC_KEY:?Missing Meeting Sparkle public key}"
elif [[ "$FLAVOR" == opensource ]]; then
  APP_NAME="Tally Meeting Open Source"
  BUNDLE_ID="app.tally.meeting.opensource"
elif [[ "$FLAVOR" == dev ]]; then
  APP_NAME="Tally Meeting Dev"
  BUNDLE_ID="app.tally.meeting.dev"
fi
TARGET_ARCH="$(uname -m)"
LOCAL_TALLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release) CONFIG="release" ;;
    --universal) TARGET_ARCH="universal" ;;
    --arm64) TARGET_ARCH="arm64" ;;
    --x86_64|--x64) TARGET_ARCH="x86_64" ;;
    --arch)
      shift
      TARGET_ARCH="${1:-}"
      ;;
    --arch=*)
      TARGET_ARCH="${1#*=}"
      ;;
    --local-tally) LOCAL_TALLY=1 ;;
    *) echo "Unknown option: $1 (supported: --release, --arch <arm64|x86_64|universal>, --arm64, --x86_64, --universal, --local-tally)" >&2; exit 1 ;;
  esac
  shift
done

case "$TARGET_ARCH" in
  arm64|x86_64|universal) ;;
  x64) TARGET_ARCH="x86_64" ;;
  *) echo "Unsupported architecture: '$TARGET_ARCH' (expected arm64, x86_64, or universal)" >&2; exit 1 ;;
esac

DEFAULT_LOCAL_SIGN_IDENTITY="${TALLY_LOCAL_SIGN_IDENTITY:-Tally Local Dev}"
if [[ "$LOCAL_TALLY" -eq 1 ]]; then
  if ! security find-identity -v -p codesigning | grep -Fq "\"$DEFAULT_LOCAL_SIGN_IDENTITY\""; then
    echo "Missing signing identity '$DEFAULT_LOCAL_SIGN_IDENTITY'. Run Scripts/setup_local_codesign.sh first." >&2
    exit 1
  fi
  CODESIGN_IDENTITY="$DEFAULT_LOCAL_SIGN_IDENTITY"
fi

echo "[bundle_meeting_app] Building TallyMeeting ($CONFIG, arch=$TARGET_ARCH)..."
EXTRA_LINK_FLAGS=()
if [[ "$CONFIG" == "release" ]]; then
  EXTRA_LINK_FLAGS=(-Xlinker -dead_strip)
fi
if [[ "$TARGET_ARCH" == "universal" ]]; then
  swift build -c "$CONFIG" --arch arm64 --arch x86_64 ${EXTRA_LINK_FLAGS[@]+"${EXTRA_LINK_FLAGS[@]}"} --product TallyMeeting
  swift build -c "$CONFIG" --arch arm64 --arch x86_64 ${EXTRA_LINK_FLAGS[@]+"${EXTRA_LINK_FLAGS[@]}"} --product tally-meeting-cli
  BIN_DIR="$(swift build -c "$CONFIG" --arch arm64 --arch x86_64 --show-bin-path)"
else
  swift build -c "$CONFIG" --arch "$TARGET_ARCH" ${EXTRA_LINK_FLAGS[@]+"${EXTRA_LINK_FLAGS[@]}"} --product TallyMeeting
  swift build -c "$CONFIG" --arch "$TARGET_ARCH" ${EXTRA_LINK_FLAGS[@]+"${EXTRA_LINK_FLAGS[@]}"} --product tally-meeting-cli
  BIN_DIR="$(swift build -c "$CONFIG" --arch "$TARGET_ARCH" --show-bin-path)"
fi

BIN_PATH="$BIN_DIR/TallyMeeting"
CLI_BIN_PATH="$BIN_DIR/tally-meeting-cli"
[[ -f "$BIN_PATH" ]] || { echo "ERROR: Built binary not found at $BIN_PATH" >&2; exit 1; }
[[ -f "$CLI_BIN_PATH" ]] || { echo "ERROR: Built CLI binary not found at $CLI_BIN_PATH" >&2; exit 1; }

mkdir -p "$PROJECT_DIR/build"
LOCAL_STAGE="$(mktemp -d "$PROJECT_DIR/build/.tally-meeting.XXXXXX")"
APP_DIR="$LOCAL_STAGE/$APP_NAME.app"
trap 'rm -rf "$LOCAL_STAGE"' EXIT
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/TallyMeeting"
chmod +x "$MACOS_DIR/TallyMeeting"
cp "$CLI_BIN_PATH" "$MACOS_DIR/tally-meeting-cli"
chmod +x "$MACOS_DIR/tally-meeting-cli"

if [[ "$CONFIG" == "release" ]]; then
  strip -x "$MACOS_DIR/TallyMeeting" || true
  strip -x "$MACOS_DIR/tally-meeting-cli" || true
fi

APP_ARCHS="$(lipo -archs "$MACOS_DIR/TallyMeeting")"
if [[ "$TARGET_ARCH" == "universal" ]]; then
  if [[ "$APP_ARCHS" != *"arm64"* || "$APP_ARCHS" != *"x86_64"* ]]; then
    echo "ERROR: Universal binary missing arm64/x86_64 (got: $APP_ARCHS)" >&2
    exit 1
  fi
else
  if [[ "$APP_ARCHS" != "$TARGET_ARCH" ]]; then
    echo "ERROR: Expected single-arch $TARGET_ARCH binary (got: $APP_ARCHS)" >&2
    exit 1
  fi
fi
lipo -info "$MACOS_DIR/TallyMeeting"
CLI_ARCHS="$(lipo -archs "$MACOS_DIR/tally-meeting-cli")"
if [[ "$TARGET_ARCH" == "universal" ]]; then
  if [[ "$CLI_ARCHS" != *"arm64"* || "$CLI_ARCHS" != *"x86_64"* ]]; then
    echo "ERROR: Universal CLI binary missing arm64/x86_64 (got: $CLI_ARCHS)" >&2
    exit 1
  fi
else
  if [[ "$CLI_ARCHS" != "$TARGET_ARCH" ]]; then
    echo "ERROR: Expected single-arch $TARGET_ARCH CLI binary (got: $CLI_ARCHS)" >&2
    exit 1
  fi
fi
lipo -info "$MACOS_DIR/tally-meeting-cli"

# Verify zero openuu linkage in standalone Tally Meeting binaries
if otool -L "$MACOS_DIR/TallyMeeting" "$MACOS_DIR/tally-meeting-cli" | grep -iq "openuu"; then
  echo "ERROR: TallyMeeting binary unexpectedly links openuu!" >&2
  exit 1
fi

python3 "$PROJECT_DIR/../../scripts/package_licenses.py" --output "$RESOURCES_DIR"
cp "$PROJECT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
if [[ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$PROJECT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi
# Keep the edition's display name in Finder and the privacy settings.
for lproj_dir in "$PROJECT_DIR/Resources/"*.lproj; do
  lproj_name="$(basename "$lproj_dir")"
  mkdir -p "$RESOURCES_DIR/$lproj_name"
  if [[ -f "$lproj_dir/Localizable.strings" ]]; then
    cp "$lproj_dir/Localizable.strings" "$RESOURCES_DIR/$lproj_name/Localizable.strings"
  fi
done
# Emit minimal Tally Cloud endpoint bundle (cloud_url + pinned_ca_origins + optional custom-ca.pem)
# and scope macOS ATS exception in the built Info.plist strictly when a custom CA is bundled.
python3 "$PROJECT_DIR/../../scripts/sync_endpoints.py" \
  --emit-meeting-bundle "$RESOURCES_DIR" \
  --macos-info-plist "$CONTENTS_DIR/Info.plist"
[[ -f "$RESOURCES_DIR/cloud_endpoints.json" ]] || { echo "ERROR: Missing cloud_endpoints.json in Meeting bundle" >&2; exit 1; }

if [[ "$FLAVOR" == official ]]; then
  SPARKLE_SRC="$BIN_DIR/Sparkle.framework"
  if [[ ! -d "$SPARKLE_SRC" ]]; then
    SPARKLE_SRC="$(find "$PROJECT_DIR/.build/artifacts" -path '*/Sparkle.xcframework/macos-*/Sparkle.framework' -type d -print -quit)"
  fi
  [[ -d "$SPARKLE_SRC" ]] || { echo "Missing Sparkle.framework" >&2; exit 1; }
  FRAMEWORK="$CONTENTS_DIR/Frameworks/Sparkle.framework"
  mkdir -p "$CONTENTS_DIR/Frameworks"
  ditto "$SPARKLE_SRC" "$FRAMEWORK"
  cp "$PROJECT_DIR/../../THIRD_PARTY_LICENSES/SPARKLE_LICENSE" "$RESOURCES_DIR/"
  otool -L "$MACOS_DIR/TallyMeeting" | grep -F '@rpath/Sparkle.framework/'
  otool -l "$MACOS_DIR/TallyMeeting" | grep -F '@executable_path/../Frameworks'
fi
plutil -lint "$CONTENTS_DIR/Info.plist"

VALID_CODESIGN_IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$CODESIGN_IDENTITY"
elif [[ -z "${CI:-}" ]] && grep -Fq "\"$DEFAULT_LOCAL_SIGN_IDENTITY\"" <<<"$VALID_CODESIGN_IDENTITIES"; then
  SIGN_IDENTITY="$DEFAULT_LOCAL_SIGN_IDENTITY"
else
  SIGN_IDENTITY="-"
fi

if [[ "$FLAVOR" == official ]]; then
  nested_flags=()
  case "$SIGN_IDENTITY" in
    "-") ;;
    "Developer ID Application"*|"Apple Development"*|"Mac Developer"*|"3rd Party Mac Developer"*)
      nested_flags=(--options runtime --timestamp) ;;
    *) nested_flags=(--timestamp=none) ;;
  esac
  version="$FRAMEWORK/Versions/Current"
  for part in "$version/XPCServices/Installer.xpc" "$version/XPCServices/Downloader.xpc" \
              "$version/Autoupdate" "$version/Updater.app" "$FRAMEWORK"; do
    codesign --force --sign "$SIGN_IDENTITY" ${nested_flags[@]+"${nested_flags[@]}"} "$part"
  done
fi

echo "[bundle_meeting_app] Signing $APP_DIR with '$SIGN_IDENTITY' (identifier=$BUNDLE_ID)..."
case "$SIGN_IDENTITY" in
  "-")
    codesign --force --sign - --identifier "$BUNDLE_ID.cli" "$MACOS_DIR/tally-meeting-cli"
    codesign --force --sign - --identifier "$BUNDLE_ID" "$APP_DIR"
    ;;
  "Developer ID Application"*|"Apple Development"*|"Mac Developer"*|"3rd Party Mac Developer"*)
    codesign --force --options runtime --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID.cli" --timestamp "$MACOS_DIR/tally-meeting-cli"
    codesign --force --options runtime --entitlements "$PROJECT_DIR/Resources/TallyMeeting.entitlements" --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" --timestamp "$APP_DIR"
    ;;
  *)
    codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID.cli" --timestamp=none "$MACOS_DIR/tally-meeting-cli"
    codesign --force --entitlements "$PROJECT_DIR/Resources/TallyMeeting.entitlements" --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" --timestamp=none "$APP_DIR"
    ;;
esac

codesign --verify --deep --strict --verbose=2 "$APP_DIR"

if [[ -e "$PROJECT_DIR/build/$APP_NAME.app" ]]; then
  mv "$PROJECT_DIR/build/$APP_NAME.app" "$LOCAL_STAGE/previous.app"
fi
if ! mv "$APP_DIR" "$PROJECT_DIR/build/$APP_NAME.app"; then
  if [[ -e "$LOCAL_STAGE/previous.app" ]]; then
    mv "$LOCAL_STAGE/previous.app" "$PROJECT_DIR/build/$APP_NAME.app" || trap - EXIT
  fi
  exit 1
fi

APP_DIR="$PROJECT_DIR/build/$APP_NAME.app"
APP_SIZE="$(du -sh "$APP_DIR" | awk '{print $1}')"
BIN_SIZE="$(du -sh "$APP_DIR/Contents/MacOS/TallyMeeting" | awk '{print $1}')"
echo "[bundle_meeting_app] Done: $APP_DIR (bundle=$APP_SIZE, binary=$BIN_SIZE)"
