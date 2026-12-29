#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
temp=$(mktemp -d "$PWD/.build/previews.XXXXXXXX")
trap 'rm -rf "$temp"' EXIT
sources=()
for file in Sources/NyxPlayer/*.swift; do
    [[ "$file" = */main.swift ]] || sources+=("$file")
done
swiftc -parse-as-library -o "$temp/SettingsPreviews" "${sources[@]}" \
    Tests/NyxPlayerTests/MemoryIdentifierStore.swift Tests/Integration/SettingsPreviews.swift
"$temp/SettingsPreviews" "${1:-$PWD/.build/previews}"
