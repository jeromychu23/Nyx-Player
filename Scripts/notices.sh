#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Use the modules actually selected for the helper binary.
printf '%s\n' 'Nyx Player · Open-source components' \
    'Includes a modified, limited subset of emulator_controller.proto.' \
    'Copyright (C) 2018 The Android Open Source Project. Apache License 2.0.' \
    'For the Apache License text see google.golang.org/grpc below.' \
    'Android SDK, Play Store and Google services are supplied by the local Android SDK installation.' ''

printf 'Sparkle · https://sparkle-project.org/\n\n'
cat .build/artifacts/sparkle/Sparkle/LICENSE
printf '\n\n-----\n'

go_root="$(go env GOROOT)"
printf 'Go standard library · %s\n\n' "$(go version)"
cat "$go_root/LICENSE"

go -C Bridge list -mod=readonly -deps -f \
    '{{if .Module}}{{if not .Module.Main}}{{.Module.Path}}{{"\t"}}{{.Module.Version}}{{"\t"}}{{.Module.Dir}}{{end}}{{end}}' . \
    | LC_ALL=C sort -u | while IFS=$'\t' read -r name version directory; do
    [[ -n "$name" ]] || continue
    printf '\n\n-----\n%s %s\n\n' "$name" "$version"
    cat "$directory/LICENSE"
    for notice in NOTICE NOTICE.txt; do
        if [[ -f "$directory/$notice" ]]; then
            printf '\n'
            cat "$directory/$notice"
        fi
    done
done
