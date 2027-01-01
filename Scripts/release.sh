#!/bin/bash
set -euo pipefail

# Build, sign (ad-hoc or Developer ID with hardened runtime), optionally notarize/staple,
# package an arm64 DMG installer and ZIP archive, and write SHA-256 checksums for Nyx Player.
#
# Usage:
#   Scripts/release.sh [--sign "<Developer ID Application: ...>"] [--notarize] [--profile <notarytool-profile>] [--dry-run]

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

SIGN_IDENTITY="${NYX_SIGN_IDENTITY:--}"
NOTARIZE=0
NOTARY_PROFILE="${NYX_NOTARY_PROFILE:-}"
DRY_RUN=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --sign) SIGN_IDENTITY="${2:-}"; shift 2 ;;
        --notarize) NOTARIZE=1; shift ;;
        --profile) NOTARY_PROFILE="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help)
            cat <<'USAGE'
Usage: Scripts/release.sh [options]
  --sign <identity>      Developer ID Application identity (or set NYX_SIGN_IDENTITY; default: ad-hoc "-")
  --notarize             Submit archive to Apple Notarization service and staple ticket
  --profile <name>       Keychain profile created with `xcrun notarytool store-credentials` (or set NYX_NOTARY_PROFILE)
  --dry-run              Build, verify, package ZIP and checksums locally without submitting to Apple
USAGE
            exit 0
            ;;
        *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [[ "$NOTARIZE" == 1 && "$DRY_RUN" == 0 ]]; then
    if [[ -z "$SIGN_IDENTITY" || "$SIGN_IDENTITY" == "-" ]]; then
        echo "Error: --notarize requires a Developer ID Application signing identity (--sign or NYX_SIGN_IDENTITY)." >&2
        exit 2
    fi
    if [[ -z "$NOTARY_PROFILE" && ( -z "${APPLE_ID:-}" || -z "${APPLE_TEAM_ID:-}" || -z "${APPLE_APP_PASSWORD:-}" ) ]]; then
        cat >&2 <<'MSG'
Error: --notarize requires notarization credentials.
Store a keychain profile first:
  xcrun notarytool store-credentials "nyx-notary" --apple-id "<you@example.com>" --team-id "<TEAMID>" --password "<app-specific-password>"
Then run:
  Scripts/release.sh --sign "Developer ID Application: ..." --notarize --profile "nyx-notary"
MSG
        exit 2
    fi
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Scripts/Info.plist)
OUTPUT="$ROOT/dist"
if [[ "$DRY_RUN" == 1 ]]; then OUTPUT="$OUTPUT/dry-run"; fi
ARCHIVE="$OUTPUT/Nyx-Player-${VERSION}-arm64.zip"
DMG="$OUTPUT/Nyx-Player-${VERSION}-arm64.dmg"
CHECKSUMS="$OUTPUT/Nyx-Player-${VERSION}-arm64.sha256"
APP="$OUTPUT/Nyx Player.app"
FEED="$OUTPUT/appcast.xml"

echo "==> Building Nyx Player ${VERSION} (sign: ${SIGN_IDENTITY})"
NYX_SIGN_IDENTITY="$SIGN_IDENTITY" NYX_BUILD_DIR="$OUTPUT" bash Scripts/build.sh

echo "==> Verifying built bundle"
bash Scripts/verify-release.sh "$APP"

echo "==> Packaging $ARCHIVE"
rm -f "$FEED"
rm -f "$ARCHIVE" "$DMG" "$CHECKSUMS"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"

if [[ "$NOTARIZE" == 1 ]]; then
    if [[ "$DRY_RUN" == 1 ]]; then
        echo "==> Dry-run: skipping xcrun notarytool submit & stapler staple"
    else
        echo "==> Submitting to Apple Notarization service"
        if [[ -n "$NOTARY_PROFILE" ]]; then
            xcrun notarytool submit "$ARCHIVE" --keychain-profile "$NOTARY_PROFILE" --wait
        else
            xcrun notarytool submit "$ARCHIVE" \
                --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD" --wait
        fi
        echo "==> Stapling notarization ticket to $APP"
        xcrun stapler staple "$APP"
        xcrun stapler validate "$APP"
        spctl --assess --type execute --verbose=4 "$APP"
        rm -f "$ARCHIVE"
        ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"
    fi
fi

echo "==> Packaging $DMG"
DMG_STAGE=$(mktemp -d "${TMPDIR:-/tmp}/nyx-dmg.XXXXXXXX")
trap 'rm -rf "$DMG_STAGE"' EXIT
cp -R "$APP" "$DMG_STAGE/Nyx Player.app"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create -volname "Nyx Player ${VERSION}" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG" >/dev/null
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
fi

if [[ "$DRY_RUN" == 0 ]]; then
    echo "==> Signing Sparkle update and feed"
    tools="$ROOT/.build/artifacts/sparkle/Sparkle/bin"
    account=local.nyx.player
    expected=$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$APP/Contents/Info.plist")
    public=$("$tools/generate_keys" --account "$account" -p)
    [[ -n "$public" && "$public" == "$expected" ]] || {
        echo "Sparkle Keychain account $account does not match SUPublicEDKey" >&2
        exit 1
    }
    updates="$DMG_STAGE/updates"
    mkdir "$updates"
    cp "$ARCHIVE" "$updates/"
    prefix="https://github.com/jeromychu23/Nyx-Player/releases/download/v$VERSION/"
    "$tools/generate_appcast" --account "$account" --download-url-prefix "$prefix" --maximum-deltas 0 "$updates"
    xml="$updates/appcast.xml"
    "$tools/sign_update" --account "$account" --verify "$xml"
    enclosure='/rss/channel/item/enclosure'
    [[ "$(xmllint --xpath "string($enclosure/@url)" "$xml")" == "$prefix${ARCHIVE##*/}" ]]
    signature=$(xmllint --xpath "string($enclosure/@*[local-name()='edSignature'])" "$xml")
    "$tools/sign_update" --account "$account" --verify "$ARCHIVE" "$signature"
    mv "$xml" "$FEED"
fi

echo "==> Writing SHA-256 checksums to $CHECKSUMS"
{
    if [[ "$DRY_RUN" == 0 ]]; then
        shasum -a 256 "$FEED" | awk '{print $1 "  appcast.xml"}'
    fi
    shasum -a 256 "$DMG" | awk '{print $1 "  " "Nyx-Player-'"$VERSION"'-arm64.dmg"}'
    shasum -a 256 "$ARCHIVE" | awk '{print $1 "  " "Nyx-Player-'"$VERSION"'-arm64.zip"}'
    shasum -a 256 "$APP/Contents/MacOS/NyxPlayer" | awk '{print $1 "  NyxPlayer"}'
    shasum -a 256 "$APP/Contents/MacOS/Nyx-Bridge" | awk '{print $1 "  Nyx-Bridge"}'
    shasum -a 256 "$APP/Contents/Resources/Nyx-Launcher.apk" | awk '{print $1 "  Nyx-Launcher.apk"}'
} > "$CHECKSUMS"

cat "$CHECKSUMS"
echo "RELEASE_OK: $DMG"
