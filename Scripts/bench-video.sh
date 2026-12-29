#!/bin/bash
# Build an instrumented copy; only this QA bundle uses the disposable device.
# --text-direct and --touch-direct test Android delivery without AppKit focus.
# --text-input and --game-input exercise AppKit and require an unlocked Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/nyx-video.XXXXXXXX")
app="$work/VideoBench.app"
cleanup() {
    if [[ -e "$work/QA Device/.android/avd/Nyx_Tablet.avd/hardware-qemu.ini.lock" ]] ||
       compgen -G "$work/QA Device/Library/Caches/TemporaryItems/avd/running/pid_*.ini" >/dev/null; then
        echo "Runtime may still be running; preserved $work" >&2
    else
        rm -rf "$work"
    fi
}
trap cleanup EXIT
cp -R 'dist/Nyx Player.app' "$app"
go -C Bridge build -o "$app/Contents/MacOS/Nyx-Bridge" .
codesign --force --sign - --timestamp=none "$app/Contents/MacOS/Nyx-Bridge"
plutil -replace CFBundleIdentifier -string local.nyx.player.qa "$app/Contents/Info.plist"
# Reuse the launcher packaging tools without modifying the installed APK or source tree.
mkdir -p "$work/Launcher/src/com/nyx/launcher"
cp Launcher/{AndroidManifest.xml,build.sh} "$work/Launcher/"
cp -R Launcher/res "$work/Launcher/"
ln -s "$PWD/Assets" "$work/Assets"
cp Tests/Integration/HomeActivity.java "$work/Launcher/src/com/nyx/launcher/"
NYX_LAUNCHER_SIGNING_DIR="$work/signing" sh "$work/Launcher/build.sh" "$PWD/Assets/MoonlitSanctuary.png" \
    "$app/Contents/Resources/Nyx-Launcher.apk" >/dev/null
sources=()
for file in Sources/NyxPlayer/*.swift; do
    [[ "$file" == */main.swift ]] || sources+=("$file")
done
swiftc -O -parse-as-library -DVIDEO_BENCH "${sources[@]}" Tests/Integration/VideoBench.swift -o "$app/Contents/MacOS/NyxPlayer"
codesign --force --sign - --timestamp=none "$app"
"$app/Contents/MacOS/NyxPlayer" "$@"
