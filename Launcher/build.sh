#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 <path-to-wallpaper.png> <absolute-output.apk>" >&2
    exit 64
fi

wallpaper_path=$1
output_apk=$2

case "$output_apk" in
    /*) ;;
    *)
        echo "Output APK path must be absolute: $output_apk" >&2
        exit 64
        ;;
esac

if [ ! -f "$wallpaper_path" ]; then
    echo "Wallpaper does not exist: $wallpaper_path" >&2
    exit 66
fi

case "$wallpaper_path" in
    *.png|*.PNG) ;;
    *)
        echo "Wallpaper must be a PNG file: $wallpaper_path" >&2
        exit 65
        ;;
esac

script_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
android_sdk_root=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}
if [ -n "${ANDROID_BUILD_TOOLS:-}" ]; then
    build_tools_directory=$ANDROID_BUILD_TOOLS
else
    build_tools_directory=$(find "$android_sdk_root/build-tools" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -n 1 || true)
    build_tools_directory=${build_tools_directory:-$android_sdk_root/build-tools/36.0.0}
fi
if [ -n "${ANDROID_PLATFORM:-}" ]; then
    android_platform_directory=$ANDROID_PLATFORM
else
    android_platform_directory=$(find "$android_sdk_root/platforms" -mindepth 1 -maxdepth 1 -type d -name 'android-*' 2>/dev/null | sort -V | tail -n 1 || true)
    android_platform_directory=${android_platform_directory:-$android_sdk_root/platforms/android-37.0}
fi
java_home_directory=${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}
android_jar=$android_platform_directory/android.jar
JAVA_HOME=$java_home_directory
PATH=$java_home_directory/bin:$PATH
export JAVA_HOME PATH

aapt2_tool=$build_tools_directory/aapt2
d8_tool=$build_tools_directory/d8
zipalign_tool=$build_tools_directory/zipalign
apksigner_tool=$build_tools_directory/apksigner
javac_tool=$java_home_directory/bin/javac
keytool_tool=$java_home_directory/bin/keytool
jar_tool=$java_home_directory/bin/jar

for required_tool in "$aapt2_tool" "$d8_tool" "$zipalign_tool" "$apksigner_tool" "$javac_tool" "$keytool_tool" "$jar_tool"; do
    if [ ! -x "$required_tool" ]; then
        echo "Required tool is missing or not executable: $required_tool" >&2
        exit 69
    fi
done

if [ ! -f "$android_jar" ]; then
    echo "Android API jar is missing: $android_jar" >&2
    exit 69
fi

build_directory=$(mktemp -d "${TMPDIR:-/tmp}/nyx-launcher.XXXXXXXX")
trap 'rm -rf "$build_directory"' EXIT
generated_directory=$build_directory/generated
classes_directory=$build_directory/classes
compiled_resources_directory=$build_directory/compiled-resources
staged_resources_directory=$build_directory/res
packaged_resources_apk=$build_directory/resources.apk
unsigned_apk=$build_directory/launcher-unsigned.apk
aligned_apk=$build_directory/launcher-aligned.apk
resource_wallpaper=$staged_resources_directory/drawable-nodpi/wallpaper.png

mkdir -p "$generated_directory" "$classes_directory" "$compiled_resources_directory" "$staged_resources_directory/values" "$(dirname -- "$resource_wallpaper")" "$(dirname -- "$output_apk")"
cp "$script_directory/res/values/styles.xml" "$staged_resources_directory/values/styles.xml"
cp "$wallpaper_path" "$resource_wallpaper"

"$aapt2_tool" compile --dir "$staged_resources_directory" -o "$compiled_resources_directory"
"$aapt2_tool" link \
    -I "$android_jar" \
    --manifest "$script_directory/AndroidManifest.xml" \
    --java "$generated_directory" \
    --min-sdk-version 30 \
    --target-sdk-version 37 \
    --version-code 1 \
    --version-name 1.0 \
    -o "$packaged_resources_apk" \
    "$compiled_resources_directory"/*.flat

"$javac_tool" --release 11 \
    -classpath "$android_jar" \
    -d "$classes_directory" \
    "$script_directory/src/com/nyx/launcher/"*.java "$generated_directory/com/nyx/launcher/R.java"

"$jar_tool" cf "$build_directory/classes.jar" -C "$classes_directory" .
"$d8_tool" \
    --lib "$android_jar" \
    --min-api 30 \
    --output "$build_directory" \
    "$build_directory/classes.jar"

cp "$packaged_resources_apk" "$unsigned_apk"
cd "$build_directory"
"$jar_tool" uf "$unsigned_apk" classes.dex
"$zipalign_tool" -f 4 "$unsigned_apk" "$aligned_apk"

signing_directory=${NYX_LAUNCHER_SIGNING_DIR:-$HOME/Library/Application Support/com.nyx.launcher}
signing_key=$signing_directory/debug.keystore
if [ ! -f "$signing_key" ]; then
    umask 077
    mkdir -p "$signing_directory"
    "$keytool_tool" -genkeypair \
        -keystore "$signing_key" \
        -storepass android \
        -keypass android \
        -alias nyx-launcher-debug \
        -keyalg RSA \
        -keysize 2048 \
        -validity 10000 \
        -dname "CN=Nyx Launcher Debug,O=Local Development,C=GB"
fi

"$apksigner_tool" sign \
    --v4-signing-enabled false \
    --ks "$signing_key" \
    --ks-key-alias nyx-launcher-debug \
    --ks-pass pass:android \
    --key-pass pass:android \
    --out "$output_apk" \
    "$aligned_apk"

"$apksigner_tool" verify --verbose --print-certs "$output_apk"
echo "Built $output_apk"
