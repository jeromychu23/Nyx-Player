# Nyx Android Emulator Bridge

This helper connects a macOS AppKit frontend to the local Android Emulator gRPC endpoint. It delivers RGBA8888 screenshots through shared memory or stdout and accepts newline-delimited input commands on stdin.

The helper only connects to `127.0.0.1`. The gRPC bearer token is the first line of stdin, so it is never placed in process arguments or ordinary error output.

## Build and test

```sh
go test ./...
go build -o nyx-android-bridge .
```

Generated Go files are committed. Regenerating them requires `protoc`, `protoc-gen-go`, and `protoc-gen-go-grpc`:

```sh
protoc --go_out=. --go_opt=module=nyx-android-bridge \
  --go-grpc_out=. --go-grpc_opt=module=nyx-android-bridge \
  proto/emulator_controller_min.proto
```

The minimal proto deliberately contains only the wire fields used here. Its field numbers and RPC paths match the local Android SDK's `emulator_controller.proto`. That upstream schema is Copyright The Android Open Source Project and licensed under Apache-2.0.

## Process protocol

Start the bridge with an explicitly discovered local gRPC port:

```sh
./nyx-android-bridge --port 8554 --width 1920 --height 1080 --fps 60
```

Write the raw token followed by a newline to stdin. Send one JSON object per subsequent line:

```json
{"type":"touch","x":123,"y":456,"down":true}
{"type":"touch","x":123,"y":456,"down":false}
{"type":"key","key":"Home","action":"press"}
{"type":"key","key":"Enter","action":"down"}
{"type":"key","key":"Enter","action":"up"}
{"type":"text","text":"hello"}
{"type":"paste","text":"繁體中文🌟"}
{"type":"touch","touches":[{"id":0,"x":500,"y":400,"down":true},{"id":1,"x":800,"y":400,"down":true}]}
{"type":"touch","touches":[{"id":0,"x":500,"y":400,"down":false},{"id":1,"x":800,"y":400,"down":false}]}
{"type":"wheel","x":123,"y":456,"dy":120}
{"type":"video","mode":"background"}
{"type":"video","mode":"paused"}
{"type":"video","mode":"active","fps":60}
{"type":"quit"}
```

`Home` and `Back` are translated to the emulator's Android-specific W3C aliases `GoHome` and `GoBack`. `action` accepts `down`, `up`, or `press`. The v1 emulator wheel API ignores the supplied position, so `x` and `y` are accepted for frontend protocol consistency while `dy` is sent to the guest.

The `video` command switches between foreground `StreamScreenshot` (`active`), `GetScreenshot` polling at 5 FPS (`background`), and no capture (`paused`). Switching modes cancels the previous capture. The legacy `active` boolean selects foreground or background. `--fps` and the optional `fps` field set the foreground limit (1–120), not the game's frame rate.

With `--mmap`, supply a new absolute file path in a private directory. Each stdout frame starts with six little-endian UInt32 fields: magic `0x4E595832`, sequence, width, height, stride in bytes, and flags. Bits 1–2 encode rotation in quarter turns. If bit 0 is set, read the pixels from the mapping; otherwise read `stride × height` bytes immediately after the header. The latter also covers inline fallback and background polling.

Without `--mmap`, the legacy stdout format is:

1. 4-byte little-endian unsigned width
2. 4-byte little-endian unsigned height
3. exactly `width × height × 4` RGBA8888 bytes

The actual dimensions returned by the emulator are used. They may change after guest rotation, subject to the requested maximum area in either orientation. Although the upstream proto comment describes screenshot rows as bottom-up, Emulator 37.3.10 with the local API 37 Google Play image returned 1280×720 RGBA rows that rendered correctly as top-down in AppKit. The tested frontend therefore does not flip the Y axis. Treat the observed byte order as version-dependent if the Emulator package is upgraded.

An idle display or a secure Android window can temporarily produce an empty screenshot payload. The bridge skips that payload and keeps the stream alive. A non-empty payload with inconsistent dimensions remains a fatal protocol error.

EOF, `quit`, SIGINT, and SIGTERM cancel the stream and close the connection. stderr contains short fixed diagnostics and never includes the token or raw gRPC error details.

## Limits

- The Android Emulator gRPC API is experimental and may change in later SDK versions.
- The helper caps requested dimensions at 8192 pixels per side and validates every returned frame length before writing it.
- `text` accepts printable ASCII, newline, and tab. For Unicode, `paste` writes up to 16 KiB to the Android clipboard and sends Ctrl+V. The bridge spaces successive clipboard writes because Android consumes the shortcut asynchronously. Apps can block pasting.
- `copy` sends Ctrl+C within Android. The Mac frontend uses a separate `--port PORT --copy-selection` invocation with the same token protocol to fetch a fresh selection. This mode writes only changed, nonempty UTF-8 text up to 16 KiB to stdout and exits. If there is no change within one second, it returns an error without exposing stale clipboard data.
- Wheel injection is useful only on guest profiles whose virtual input device supports wheel events.

## Verified environment

The complete bridge was exercised against Android Emulator 37.3.10 and an API 37 arm64 Google Play system image. A 1280×720 RGBA stream rendered correctly, touch input opened Google Play, and the sign-in flow was reachable. This verifies local gRPC authentication, screenshot framing, display orientation, and touch delivery for that environment. It does not establish compatibility with every Emulator release or Android secure-window policy.
