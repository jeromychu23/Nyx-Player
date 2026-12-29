#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
mkdir -p dist .build
STAGE=$(mktemp -d "$ROOT/.build/package.XXXXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Nyx Player.app"
MAC="$APP/Contents/MacOS"
RES="$APP/Contents/Resources"
mkdir -p "$MAC" "$RES"
swift build -c release
BIN=$(swift build -c release --show-bin-path)
cp "$BIN/NyxPlayer" "$MAC/NyxPlayer"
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
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$MAC/Nyx-Bridge"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"
DEST="$ROOT/dist/Nyx Player.app"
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
