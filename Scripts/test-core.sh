#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

# A full Xcode toolchain supplies XCTest. Prefer SwiftPM there so test discovery,
# lifecycle, diagnostics, and IDE integration remain exactly standard.
if swift -e 'import XCTest' >/dev/null 2>&1; then
    exec swift test --package-path "$project_root"
fi

build_root=$(mktemp -d "${TMPDIR:-/tmp}/nyx-player-core-tests.XXXXXX")
trap 'rm -rf "$build_root"' EXIT HUP INT TERM

module_directory=$build_root/module
mkdir -p "$module_directory"

swiftc \
    -parse-as-library \
    -enable-testing \
    -emit-library \
    -emit-module \
    -module-name NyxPlayer \
    -emit-module-path "$module_directory/NyxPlayer.swiftmodule" \
    -o "$module_directory/libNyxPlayer.dylib" \
    "$project_root/Sources/NyxPlayer/Configuration.swift" \
    "$project_root/Sources/NyxPlayer/SettingsModel.swift" \
    "$project_root/Sources/NyxPlayer/GuestFeatures.swift" \
    "$project_root/Sources/NyxPlayer/StorageCapacity.swift" \
    "$project_root/Sources/NyxPlayer/StorageLocation.swift" \
    "$project_root/Sources/NyxPlayer/DiskCompactor.swift" \
    "$project_root/Sources/NyxPlayer/DeviceRegistry.swift" \
    "$project_root/Sources/NyxPlayer/Processes.swift" \
    "$project_root/Sources/NyxPlayer/VideoLink.swift" \
    "$project_root/Sources/NyxPlayer/GameInput.swift" \
    "$project_root/Sources/NyxPlayer/ScrollGesture.swift" \
    "$project_root/Sources/NyxPlayer/ScrollInput.swift" \
    "$project_root/Sources/NyxPlayer/GuestTextInput.swift" \
    "$project_root/Sources/NyxPlayer/Keymap.swift" \
    "$project_root/Sources/NyxPlayer/UpdateChecker.swift"

swiftc \
    -DNYX_CORE_FALLBACK \
    -I "$module_directory" \
    -L "$module_directory" \
    -lNyxPlayer \
    -Xlinker -rpath -Xlinker "$module_directory" \
    -o "$build_root/nyx-player-core-tests" \
    "$project_root/Tests/NyxPlayerTests/TestCompatibility.swift" \
    "$project_root/Tests/NyxPlayerTests/TestSupport.swift" \
    "$project_root/Tests/NyxPlayerTests/ConfigurationTests.swift" \
    "$project_root/Tests/NyxPlayerTests/ProcessesTests.swift" \
    "$project_root/Tests/NyxPlayerTests/VideoAndCommandTests.swift" \
    "$project_root/Tests/NyxPlayerTests/ScrollGestureTests.swift" \
    "$project_root/Tests/NyxPlayerTests/ScrollInputTests.swift" \
    "$project_root/Tests/NyxPlayerTests/GuestTextInputTests.swift" \
    "$project_root/Tests/NyxPlayerTests/SettingsModelTests.swift" \
    "$project_root/Tests/NyxPlayerTests/GuestFeaturesTests.swift" \
    "$project_root/Tests/NyxPlayerTests/StorageLocationTests.swift" \
    "$project_root/Tests/NyxPlayerTests/CapacityTests.swift" \
    "$project_root/Tests/NyxPlayerTests/DeviceRegistryTests.swift" \
    "$project_root/Tests/NyxPlayerTests/UpdateCheckerTests.swift" \
    "$project_root/Tests/NyxPlayerTests/CoreTestMain.swift"

"$build_root/nyx-player-core-tests"
