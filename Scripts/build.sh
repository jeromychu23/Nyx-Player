#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
OUTPUT="${NYX_BUILD_DIR:-$ROOT/dist}"
mkdir -p "$OUTPUT" .build
STAGE=$(mktemp -d "$ROOT/.build/package.XXXXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Nyx Player.app"
MAC="$APP/Contents/MacOS"
RES="$APP/Contents/Resources"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$MAC" "$RES" "$APP/Contents/Frameworks"
swift build -c release
BIN=$(swift build -c release --show-bin-path)
cp "$BIN/NyxPlayer" "$MAC/NyxPlayer"
ditto "$BIN/Sparkle.framework" "$SPARKLE"
go -C Bridge build -trimpath -ldflags="-s -w" -o "$MAC/Nyx-Bridge" .
bash Scripts/notices.sh > "$RES/ThirdPartyNotices.txt"
sh Launcher/build.sh "$ROOT/Assets/MoonlitSanctuary.png" "$RES/Nyx-Launcher.apk"
swift Scripts/Artwork.swift "$STAGE"
iconutil --convert icns "$STAGE/Nyx.iconset" --output "$RES/AppIcon.icns"
cp Assets/Mark.png Assets/Preview.png Assets/MoonlitSanctuary.png "$RES"
cp Scripts/Info.plist "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
SIGN_IDENTITY="${NYX_SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - --timestamp=none "$MAC/Nyx-Bridge"
    codesign --force --sign - --timestamp=none "$APP"
else
    for component in Autoupdate Updater.app XPCServices/Downloader.xpc XPCServices/Installer.xpc; do
        codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" \
            "$SPARKLE/Versions/Current/$component"
    done
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$SPARKLE"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$MAC/Nyx-Bridge"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"
DEST="$OUTPUT/Nyx Player.app"
if [[ -e "$DEST" ]]; then
    if [[ -L "$DEST" || $(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$DEST/Contents/Info.plist") != local.nyx.player ]]; then
        echo "Unexpected bundle at $DEST. No replacement made." >&2
        exit 1
    fi
    mv "$DEST" "$STAGE/previous.app"
fi
if ! mv "$APP" "$DEST"; then
    if [[ -d "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$DEST"; fi
    exit 1
fi
echo "Built $DEST"
