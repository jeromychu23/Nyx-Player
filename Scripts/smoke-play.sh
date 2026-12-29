#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
SMOKE=PlaySmoke
if [[ "${1:-}" == --quick-boot ]]; then
    SMOKE=QuickBootSmoke
    shift
elif [[ "${1:-}" == --multi-instance ]]; then
    SMOKE=MultiInstanceSmoke
    shift
fi
APP="${1:-$ROOT/dist/Nyx Player.app}"

if [[ ! -d "$APP" || ! -x "$APP/Contents/MacOS/NyxPlayer" || ! -x "$APP/Contents/MacOS/Nyx-Bridge" || ! -r "$APP/Contents/Resources/Nyx-Launcher.apk" ]]; then
    echo "Build the packaged app first with Scripts/build.sh, or pass its path." >&2
    exit 2
fi

OWNED=$(mktemp -d "${TMPDIR:-/tmp}/nyx-play-smoke.XXXXXXXX")
BIN="$OWNED/$SMOKE"
cleanup() {
    local status=$?
    local active_lock
    active_lock=$(find "$OWNED" -name "hardware-qemu.ini.lock" -print -quit 2>/dev/null || true)
    if [[ -n "$active_lock" ]]; then
        echo "Owned Android runtime may still be active; preserved smoke root: $OWNED" >&2
    elif [[ "$OWNED" == "${TMPDIR:-/tmp}/nyx-play-smoke."* && -d "$OWNED" ]]; then
        rm -rf "$OWNED"
    fi
    exit "$status"
}
trap cleanup EXIT

# Keep the exact same bridge and launcher across reboots, even if a parallel
# build replaces dist. A new launcher digest would intentionally reinstall it.
cp -R "$APP" "$OWNED/Test.app"
APP="$OWNED/Test.app"

swiftc -parse-as-library -O -o "$BIN" \
    Sources/NyxPlayer/Configuration.swift \
    Sources/NyxPlayer/IdentifierStore.swift \
    Sources/NyxPlayer/SettingsModel.swift \
    Sources/NyxPlayer/GuestFeatures.swift \
    Sources/NyxPlayer/StorageCapacity.swift \
    Sources/NyxPlayer/StorageLocation.swift \
    Sources/NyxPlayer/DiskCompactor.swift \
    Sources/NyxPlayer/SystemDiskOverlay.swift \
    Sources/NyxPlayer/DeviceRegistry.swift \
    Sources/NyxPlayer/Processes.swift \
    Sources/NyxPlayer/VideoLink.swift \
    Sources/NyxPlayer/Runtime.swift \
    "Tests/Integration/$SMOKE.swift"

if [[ "$SMOKE" == QuickBootSmoke ]]; then
    "$BIN" "$APP"
else
    "$BIN" "$OWNED/Device" "$APP"
fi
