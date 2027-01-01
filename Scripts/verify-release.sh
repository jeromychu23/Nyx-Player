#!/bin/bash
set -euo pipefail

# Cross-machine verification script for a Nyx Player .app bundle or release .zip archive.
# Never touches ~/Library/Application Support/Nyx Player*.
#
# Usage:
#   Scripts/verify-release.sh [<path-to-.app-or-.zip>] [--require-notarized]

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TARGET="${ROOT}/dist/Nyx Player.app"
REQUIRE_NOTARIZED=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --require-notarized) REQUIRE_NOTARIZED=1; shift ;;
        -h|--help)
            echo "Usage: $0 [<path-to-.app-or-.zip>] [--require-notarized]"
            exit 0
            ;;
        *) TARGET="$1"; shift ;;
    esac
done

TMP_DIR=""
cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then rm -rf "$TMP_DIR"; fi
}
trap cleanup EXIT

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "FAIL: macOS is required" >&2
    exit 1
fi
ARCH=$(uname -m)
OS_VER=$(sw_vers -productVersion)
OS_MAJOR=${OS_VER%%.*}
echo "Host: macOS $OS_VER ($ARCH)"
if [[ "$ARCH" != "arm64" ]]; then
    echo "FAIL: Apple Silicon (arm64) is required, found $ARCH" >&2
    exit 1
fi
if (( OS_MAJOR < 14 )); then
    echo "FAIL: macOS 14.0+ is required, found $OS_VER" >&2
    exit 1
fi

APP="$TARGET"
if [[ -f "$TARGET" && "$TARGET" == *.zip ]]; then
    TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/nyx-verify.XXXXXXXX")
    ditto -x -k "$TARGET" "$TMP_DIR"
    APP="$TMP_DIR/Nyx Player.app"
fi

if [[ ! -d "$APP" ]]; then
    echo "FAIL: App bundle not found at $APP" >&2
    exit 1
fi

echo "==> Checking bundle layout and Info.plist"
PLIST="$APP/Contents/Info.plist"
plutil -lint "$PLIST" >/dev/null
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$PLIST")
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$PLIST")
[[ "$BUNDLE_ID" == "local.nyx.player" ]] || { echo "FAIL: Unexpected bundle ID $BUNDLE_ID" >&2; exit 1; }
echo "Bundle: $BUNDLE_ID v$VERSION"

for required in \
    "Contents/MacOS/NyxPlayer" \
    "Contents/MacOS/Nyx-Bridge" \
    "Contents/Resources/Nyx-Launcher.apk" \
    "Contents/Resources/AppIcon.icns" \
    "Contents/Resources/ThirdPartyNotices.txt" \
    "Contents/Resources/Mark.png" \
    "Contents/Resources/Preview.png" \
    "Contents/Resources/MoonlitSanctuary.png"; do
    [[ -e "$APP/$required" ]] || { echo "FAIL: Missing bundle component $required" >&2; exit 1; }
done

echo "==> Checking binary architectures"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
for bin in "$APP/Contents/MacOS/NyxPlayer" "$APP/Contents/MacOS/Nyx-Bridge" \
    "$SPARKLE/Sparkle" "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app/Contents/MacOS/Updater" \
    "$SPARKLE/XPCServices/Installer.xpc/Contents/MacOS/Installer" \
    "$SPARKLE/XPCServices/Downloader.xpc/Contents/MacOS/Downloader"; do
    [[ -x "$bin" ]] || { echo "FAIL: Not executable: $bin" >&2; exit 1; }
    BIN_ARCHS=$(lipo -archs "$bin")
    [[ "$BIN_ARCHS" == *arm64* ]] || { echo "FAIL: $bin missing arm64 ($BIN_ARCHS)" >&2; exit 1; }
    echo "  $(basename "$bin"): $BIN_ARCHS"
done

echo "==> Checking Sparkle linkage and license"
otool -L "$APP/Contents/MacOS/NyxPlayer" | grep -F '@rpath/Sparkle.framework/' >/dev/null
otool -l "$APP/Contents/MacOS/NyxPlayer" | grep -F 'path @executable_path/../Frameworks (offset' >/dev/null
grep -F 'https://sparkle-project.org/' "$APP/Contents/Resources/ThirdPartyNotices.txt" >/dev/null
codesign --verify --deep --strict "$SPARKLE"

echo "==> Checking bundle hygiene (no private/AVD leaks)"
LEAKS=$(find "$APP" \( -name "*.private" -o -name "*.private.json" -o -name "*.avd" -o -name "*.keystore" -o -name "devices.json" -o -name "imei*" \) 2>/dev/null || true)
if [[ -n "$LEAKS" ]]; then
    echo "FAIL: Sensitive files leaked inside bundle:" >&2
    echo "$LEAKS" >&2
    exit 1
fi

echo "==> Verifying code signature"
codesign --verify --deep --strict --verbose=2 "$APP" 2>&1
SIG_INFO=$(codesign -dvvv "$APP" 2>&1 || true)
if echo "$SIG_INFO" | grep -q "Signature=adhoc"; then
    echo "Signature mode: Ad-hoc (local development build)"
    if [[ "$REQUIRE_NOTARIZED" == 1 ]]; then
        echo "FAIL: --require-notarized specified, but bundle is ad-hoc signed" >&2
        exit 1
    fi
else
    echo "Signature mode: Developer ID"
    if ! echo "$SIG_INFO" | grep -q "flags=.*runtime"; then
        echo "FAIL: Developer ID build is missing hardened runtime" >&2
        exit 1
    fi
    if [[ "$REQUIRE_NOTARIZED" == 1 ]]; then
        xcrun stapler validate "$APP"
        spctl --assess --type execute --verbose=4 "$APP"
    fi
fi

echo "==> Checking Android SDK readiness"
SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
for tool in "platform-tools/adb" "emulator/emulator"; do
    if [[ -x "$SDK/$tool" ]]; then
        echo "  OK: $SDK/$tool"
    else
        echo "  WARN: Missing $SDK/$tool"
    fi
done
PLAY_IMAGES=$(find "$SDK/system-images" -maxdepth 3 -path "*/google_apis_playstore/arm64-v8a" -type d 2>/dev/null | sort -V || true)
if [[ -n "$PLAY_IMAGES" ]]; then
    echo "  OK: Google Play arm64-v8a image(s): $(echo "$PLAY_IMAGES" | tr '\n' ' ')"
else
    echo "  WARN: No google_apis_playstore arm64-v8a image found under $SDK"
fi

echo "VERIFY_RELEASE_OK"
