#!/usr/bin/env bash
# Build and export a signed MiniPlayer .ipa for side-loading (macOS + Xcode only).
#
#   APPLE_TEAM_ID=ABCDE12345 ios/scripts/build-ipa.sh [development|ad-hoc]
#
# Output: ios/output/
set -euo pipefail

IOS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
METHOD="${1:-development}"
case "$METHOD" in
  development|ad-hoc) ;;
  *) echo "usage: APPLE_TEAM_ID=<team id> $0 [development|ad-hoc]" >&2; exit 2 ;;
esac

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "[build-ipa] iOS builds require macOS with Xcode 16+; skipping on $(uname -s)." >&2
  echo "[build-ipa] The Xcode project lives in ios/ (open ios/MiniPlayer.xcodeproj on a Mac)." >&2
  exit 1
fi
command -v xcodebuild >/dev/null 2>&1 || { echo "[build-ipa] xcodebuild not found (install Xcode)" >&2; exit 1; }

TEAM="${APPLE_TEAM_ID:-}"
if [[ ! "$TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "[build-ipa] set APPLE_TEAM_ID to your 10-character Apple Developer Team ID" >&2
  exit 1
fi

log() { printf '\033[1;34m[build-ipa]\033[0m %s\n' "$*"; }

if [[ ! -d "$IOS/Vendor/dav1d.xcframework" || ! -d "$IOS/Vendor/libvpx.xcframework" ]]; then
  log "Vendor xcframeworks missing; running build-deps.sh"
  bash "$IOS/scripts/build-deps.sh"
fi

BUILD_DIR="$IOS/build"
OUT_DIR="$IOS/output"
ARCHIVE="$BUILD_DIR/MiniPlayer.xcarchive"

mkdir -p "$BUILD_DIR" "$OUT_DIR"
EXPORT_PLIST="$BUILD_DIR/ExportOptions.$METHOD.plist"
sed -e "s/&lt;APPLE_TEAM_ID&gt;/$TEAM/" \
    -e "s#<string>development</string>#<string>$METHOD</string>#" \
    "$IOS/ExportOptions.plist" > "$EXPORT_PLIST"

log "xcodebuild archive"
rm -rf "$ARCHIVE"
xcodebuild \
  -project "$IOS/MiniPlayer.xcodeproj" \
  -scheme MiniPlayer \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" \
  CODE_SIGN_STYLE=Automatic \
  archive

log "xcodebuild -exportArchive ($METHOD)"
xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist "$EXPORT_PLIST" \
  -exportPath "$OUT_DIR" \
  -allowProvisioningUpdates

IPA="$(ls -1 "$OUT_DIR"/*.ipa 2>/dev/null | head -n 1 || true)"
[[ -n "$IPA" ]] || { echo "[build-ipa] export finished but no .ipa found in $OUT_DIR" >&2; exit 1; }
log "Done: $IPA"
