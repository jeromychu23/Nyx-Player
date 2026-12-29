#!/bin/bash
set -euo pipefail

# Isolated performance benchmark for Nyx Player Android Emulator configurations.
# Runs entirely in a temporary directory and never touches ~/Library/Application Support/Nyx Player*.
#
# Usage:
#   Scripts/bench-perf.sh [--mode host|software|both|matrix] [--samples 5]
#   Scripts/bench-perf.sh --mode matrix --case login
#   Scripts/bench-perf.sh --mode matrix --login-compat

ROOT=$(cd "$(dirname "$0")/.." && pwd)

MODE="host"
LOGIN_COMPAT=0
VARIANTS=(software default vulkan molten native angle checksum async host login kosmic selective)
SAMPLES=5
while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode) MODE="${2:-host}"; shift 2 ;;
        --case) VARIANTS=("$2"); shift 2 ;;
        --login-compat) LOGIN_COMPAT=1; shift ;;
        --samples) SAMPLES="${2:-5}"; shift 2 ;;
        -h|--help)
            echo "Usage: $0 [--mode host|software|both|matrix] [--samples N] [--case <matrix variant>] [--login-compat]"
            echo 'Matrix variants: software default vulkan molten native angle checksum async host login kosmic selective'
            echo '--login-compat: apply Google-only ANGLE to native host matrix cases (same as selective)'
            exit 0
            ;;
        *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

[[ "$SAMPLES" =~ ^[1-9][0-9]*$ ]] || { echo 'Expected a positive sample count' >&2; exit 2; }
[[ "$LOGIN_COMPAT" == 0 || "$MODE" == matrix ]] || { echo '--login-compat requires --mode matrix' >&2; exit 2; }
SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
EMU="$SDK/emulator/emulator"
ADB="$SDK/platform-tools/adb"

if [[ ! -x "$EMU" || ! -x "$ADB" ]]; then
    echo "Android Emulator or ADB not found under $SDK" >&2
    exit 1
fi

IMAGE_DIR=$(find "$SDK/system-images" -maxdepth 3 -path "*/google_apis_playstore/arm64-v8a" -type d | sort -V | tail -n 1)
if [[ -z "$IMAGE_DIR" ]]; then
    echo "No google_apis_playstore/arm64-v8a system image found under $SDK" >&2
    exit 1
fi
IMAGE_REL="${IMAGE_DIR#"$SDK/"}"
IMAGE_API=$(echo "$IMAGE_REL" | cut -d/ -f2)

WORK=$(mktemp -d "${TMPDIR:-/tmp}/nyx-bench-perf.XXXXXXXX")
EMU_PID=""
ADB_PID=""

find_free_port() {
    python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}

ADB_PORT=$(find_free_port)
GRPC_PORT=$(find_free_port)
CONSOLE_PORT=$(python3 - <<'PY'
import socket
for port in range(5556, 5585, 2):
    with socket.socket() as a, socket.socket() as b:
        try:
            a.bind(('127.0.0.1', port))
            b.bind(('127.0.0.1', port + 1))
        except OSError:
            continue
        print(port)
        break
else:
    raise SystemExit('No free emulator port pair')
PY
)

cleanup() {
    if [[ -n "$EMU_PID" ]] && kill -0 "$EMU_PID" 2>/dev/null; then
        kill "$EMU_PID" 2>/dev/null || true
        sleep 2
        kill -9 "$EMU_PID" 2>/dev/null || true
    fi
    if [[ -n "$ADB_PID" ]] && kill -0 "$ADB_PID" 2>/dev/null; then
        kill "$ADB_PID" 2>/dev/null || true
        wait "$ADB_PID" 2>/dev/null || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

export HOME="$WORK"
export ANDROID_SDK_ROOT="$SDK"
export ANDROID_HOME="$SDK"
export ANDROID_USER_HOME="$WORK/.android"
export ANDROID_EMULATOR_HOME="$WORK/.android"
export ANDROID_AVD_HOME="$WORK/.android/avd"
export ANDROID_ADB_SERVER_PORT="$ADB_PORT"
export ADB_SERVER_SOCKET="tcp:$ADB_PORT"
export ADB_MDNS=0
export ADB_MDNS_AUTO_CONNECT=0
export ADB_USB=0
export ADB_LOCAL_TRANSPORT_MAX_PORT=5553
export LP_NUM_THREADS=4

AVD_NAME="Nyx_Bench"
AVD_DIR="$ANDROID_AVD_HOME/$AVD_NAME.avd"
mkdir -p "$AVD_DIR"
cat > "$ANDROID_AVD_HOME/$AVD_NAME.ini" <<EOF
avd.ini.encoding=UTF-8
path=$AVD_DIR
target=$IMAGE_API
EOF

"$ADB" -L "tcp:$ADB_PORT" server nodaemon >/dev/null 2>&1 &
ADB_PID=$!
sleep 1
lsof -anP -p "$ADB_PID" -iTCP:"$ADB_PORT" -sTCP:LISTEN | grep -q "127.0.0.1:$ADB_PORT (LISTEN)"

adb_cmd() {
    "$ADB" -H 127.0.0.1 -P "$ADB_PORT" -s "emulator-$CONSOLE_PORT" "$@"
}

write_config() {
    local gpu_mode="$1"
    cat > "$AVD_DIR/config.ini" <<EOF
AvdId=$AVD_NAME
PlayStore.enabled=true
abi.type=arm64-v8a
avd.ini.displayname=Nyx Bench
avd.ini.encoding=UTF-8
disk.dataPartition.size=8G
hw.cpu.arch=arm64
hw.cpu.ncore=4
hw.device.manufacturer=OnePlus
hw.device.name=Ace 3
hw.gpu.enabled=yes
hw.gpu.mode=$gpu_mode
hw.initialOrientation=landscape
hw.keyboard=yes
hw.lcd.density=360
hw.lcd.height=1440
hw.lcd.width=2560
hw.lcd.vsync=60
hw.ramSize=6144
hw.sensors.orientation=no
hw.sensors.light=no
hw.sensors.pressure=no
hw.sensors.humidity=no
hw.sensors.proximity=no
hw.sensors.magnetic_field=no
hw.sensors.magnetic_field_uncalibrated=no
hw.sensors.gyroscope_uncalibrated=no
hw.sensors.temperature=no
hw.camera.back=none
hw.camera.front=none
hw.audioInput=no
image.sysdir.1=$IMAGE_REL/
showDeviceFrame=no
skin.dynamic=yes
skin.name=2560x1440
skin.path=_no_skin
tag.display=Google Play
tag.id=google_apis_playstore
tag.ids=google_apis_playstore
vm.heapSize=512
EOF
}

avg_cpu() {
    local pid="$1"
    local count="$2"
    local total=0
    local i val
    for i in $(seq 1 "$count"); do
        val=$(ps -o %cpu= -p "$pid" | tr -d ' ')
        [[ "$val" =~ ^[0-9]+([.][0-9]+)?$ ]] || return 1
        total=$(awk -v a="$total" -v b="$val" 'BEGIN { printf "%.2f", a + b }')
        sleep 1
    done
    awk -v t="$total" -v n="$count" 'BEGIN { printf "%.1f", t / n }'
}

bench_mode() {
    local mode="$1"
    local gpu_args=(-gpu host)
    unset ANDROID_EMU_VK_SELECT_ICD
    case "$mode" in
        software) gpu_args=(-gpu auto) ;;
        default) ;;
        vulkan) gpu_args+=(-feature Vulkan) ;;
        molten) export ANDROID_EMU_VK_SELECT_ICD=moltenvk; gpu_args+=(-feature Vulkan) ;;
        native) gpu_args+=(-feature -GuestAngle) ;;
        angle) gpu_args+=(-feature ForceANGLE) ;;
        checksum) gpu_args+=(-feature -GLPipeChecksum) ;;
        async) gpu_args+=(-feature AsyncComposeSupport) ;;
        host|selective) gpu_args+=(-feature -GuestAngle -feature Vulkan) ;;
        login) export ANDROID_EMU_VK_SELECT_ICD=moltenvk; gpu_args+=(-feature GuestAngle -feature Vulkan) ;;
        kosmic) gpu_args+=(-feature GuestAngle -feature Vulkan -feature -GLPipeChecksum) ;;
        *) echo "Unknown matrix variant: $mode" >&2; exit 2 ;;
    esac
    write_config "${gpu_args[1]}"

    local t0 t1
    t0=$(date +%s)
    "$EMU" -avd "$AVD_NAME" -no-window -no-snapshot -wipe-data -no-boot-anim -no-metrics \
        -port "$CONSOLE_PORT" -grpc "$GRPC_PORT" -grpc-use-token \
        -cores 4 -memory 6144 "${gpu_args[@]}" -vsync-rate 60 \
        >"$WORK/emu_${mode}.log" 2>&1 &
    EMU_PID=$!

    local booted=0 listening=0
    for _ in $(seq 1 180); do
        if ! kill -0 "$EMU_PID" 2>/dev/null; then
            echo "ERROR: emulator exited early in mode=$mode" >&2
            return 1
        fi
        if [[ "$listening" == 0 ]]; then
            if ! lsof -anP -p "$EMU_PID" -iTCP:"$CONSOLE_PORT" -sTCP:LISTEN >/dev/null ||
               ! lsof -anP -p "$EMU_PID" -iTCP:"$((CONSOLE_PORT + 1))" -sTCP:LISTEN >/dev/null; then
                sleep 0.5
                continue
            fi
            listening=1
        fi
        if [[ "$(adb_cmd get-state 2>/dev/null || true)" == "device" ]] && \
           [[ "$(adb_cmd shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)" == "1" ]]; then
            booted=1
            break
        fi
        sleep 0.5
    done
    t1=$(date +%s)
    if [[ "$booted" != "1" ]]; then
        echo "ERROR: boot timeout in mode=$mode" >&2
        return 1
    fi

    local qemu_pid="$EMU_PID"
    local discovery="$WORK/Library/Caches/TemporaryItems/avd/running/pid_$EMU_PID.ini"
    local discovered_dir
    discovered_dir=$(awk '/^avd.dir=/{print substr($0,9)}' "$discovery")
    [[ "$discovered_dir" -ef "$AVD_DIR" ]] || { echo 'AVD directory mismatch' >&2; exit 1; }
    grep -Fxq "port.serial=$CONSOLE_PORT" "$discovery"
    grep -Fxq "port.adb=$((CONSOLE_PORT + 1))" "$discovery"
    grep -Fxq "grpc.port=$GRPC_PORT" "$discovery"
    [[ "$(adb_cmd emu avd name | tr -d '\r' | head -n 1)" == "$AVD_NAME" ]] || {
        echo 'AVD name mismatch' >&2; exit 1;
    }
    adb_cmd shell 'wm dismiss-keyguard; settings put system peak_refresh_rate 60.0; settings put system screen_off_timeout 2147483647'
    if [[ "$MODE" == matrix ]]; then
        # Preserve boot errors before the guest's log buffer wraps during warm-up.
        adb_cmd logcat -d -b main -b crash '*:E' >"$WORK/boot.log"
        if [[ "$mode" == selective || ( "$LOGIN_COMPAT" == 1 && "$mode" != software && "$mode" != login && "$mode" != kosmic ) ]]; then
            echo "Google-only ANGLE: $mode"
            adb_cmd shell 'settings put global angle_gl_driver_selection_pkgs com.google.android.gms,com.android.vending,com.android.chrome,com.android.webview && settings put global angle_gl_driver_selection_values angle,angle,angle,angle && am force-stop com.google.android.gms'
            [[ $(adb_cmd shell settings get global angle_gl_driver_selection_pkgs) == com.google.android.gms,com.android.vending,com.android.chrome,com.android.webview ]]
            [[ $(adb_cmd shell settings get global angle_gl_driver_selection_values) == angle,angle,angle,angle ]]
        fi
        adb_cmd install -r "$ROOT/dist/Nyx Player.app/Contents/Resources/Nyx-Launcher.apk"
        adb_cmd shell cmd package set-home-activity com.nyx.launcher/.HomeActivity
        adb_cmd shell am start -W -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null
    fi
    # Keep boot services and initial package indexing out of idle samples.
    sleep 60

    local hw_gpu_mode gles_line active_mode threads idle_cpu active_cpu llvmpipe
    ps -p "$qemu_pid" -o comm= | grep -q 'qemu-system' || { echo 'Not measuring QEMU' >&2; exit 1; }
    hw_gpu_mode=$(grep -E '^hw\.gpu\.mode' "$AVD_DIR/hardware-qemu.ini" 2>/dev/null | awk -F= '{gsub(/ /,"",$2); print $2}')
    gles_line=$(adb_cmd shell "dumpsys SurfaceFlinger | grep -m 1 'GLES:'" 2>/dev/null | tr -d '\r' || echo "N/A")
    active_mode=$(adb_cmd shell "dumpsys SurfaceFlinger | grep -m 1 'activeMode='" 2>/dev/null | tr -d '\r' || echo "N/A")
    threads=$(ps -M -p "$qemu_pid" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')
    llvmpipe=$(sample "$qemu_pid" 1 2>/dev/null | grep -c "llvmpipe" || true)

    idle_cpu=$(avg_cpu "$qemu_pid" "$SAMPLES")
    if [[ "$MODE" == matrix ]]; then
        echo "Matrix probe: $mode"
        python3 "$ROOT/Tests/Integration/MatrixProbe.py" "$ADB" "$ADB_PORT" "$CONSOLE_PORT" "$SAMPLES" "$WORK/boot.log" || failures=$((failures + 1))
        if grep -Eiq 'unsupported feature|unknown feature|invalid feature|EGL_BAD' "$WORK/emu_${mode}.log"; then
            failures=$((failures + 1))
        fi
        grep -Ei 'unsupported feature|unknown feature|invalid feature|MoltenVK|KosmicKrisp|EGL_BAD' "$WORK/emu_${mode}.log" | sort -u | head -n 8 || true
    fi
    adb_cmd shell 'input keyevent KEYCODE_HOME' >/dev/null
    adb_cmd shell 'am start -W -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p com.android.vending' >/dev/null
    sleep 4

    # Light interactive swipe load
    (
        for _ in $(seq 1 "$SAMPLES"); do
            adb_cmd shell "input swipe 1200 1100 1200 300 180" >/dev/null 2>&1 || true
            sleep 0.6
        done
    ) &
    local swipe_pid=$!
    active_cpu=$(avg_cpu "$qemu_pid" "$SAMPLES")
    wait "$swipe_pid" 2>/dev/null || true

    echo "------------------------------------------------------------"
    echo "Mode:            $mode (args: ${gpu_args[*]})"
    echo "Image:           $IMAGE_API (google_apis_playstore/arm64-v8a)"
    echo "Cold Boot:       $((t1 - t0))s"
    echo "hw.gpu.mode:     ${hw_gpu_mode:-unknown}"
    echo "SurfaceFlinger:  $gles_line"
    echo "Display Mode:    $active_mode"
    echo "QEMU Threads:    $threads (llvmpipe samples: $llvmpipe)"
    echo "Idle CPU avg:    ${idle_cpu}% (${SAMPLES}s)"
    echo "Active CPU avg:  ${active_cpu}% (${SAMPLES}s)"
    echo "------------------------------------------------------------"

    adb_cmd emu kill >/dev/null 2>&1 || true
    for _ in $(seq 1 30); do kill -0 "$EMU_PID" 2>/dev/null || break; sleep 0.5; done
    kill -9 "$EMU_PID" 2>/dev/null || true
    wait "$EMU_PID" 2>/dev/null || true
    EMU_PID=""
    sleep 1
}

case "$MODE" in
    host) bench_mode host ;;
    software) bench_mode software ;;
    both) bench_mode host; bench_mode software ;;
    matrix)
        failures=0
        for variant in "${VARIANTS[@]}"; do
            bench_mode "$variant"
        done
        [[ $failures == 0 ]] || { echo "$failures matrix probes failed" >&2; exit 1; }
        ;;
    *) echo "Invalid --mode: $MODE (use host|software|both|matrix)" >&2; exit 2 ;;
esac
