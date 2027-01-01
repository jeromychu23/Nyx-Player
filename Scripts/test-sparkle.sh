#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
framework=${SPARKLE_FRAMEWORK:-"$PWD/dist/Nyx Player.app/Contents/Frameworks/Sparkle.framework"}
tools="$PWD/.build/artifacts/sparkle/Sparkle/bin"
[[ -x "$tools/generate_appcast" && -x "$framework/Sparkle" ]] || {
    echo "Build Nyx Player and install the Sparkle tools first." >&2
    exit 1
}
umask 077
tmp=$(mktemp -d "${TMPDIR:-/tmp}/nyx-sparkle.XXXXXXXX")
identifier="local.nyx.updatetest.$(uuidgen)"
cleanup() {
    if [[ -n "${server:-}" ]]; then kill "$server" 2>/dev/null || true; fi
    if [[ -n "${child:-}" ]]; then kill "$child" 2>/dev/null || true; fi
    defaults delete "$identifier" 2>/dev/null || true
    rm -rf "$tmp" "$HOME/Library/Caches/$identifier"
}
trap cleanup EXIT
mkdir "$tmp/www"
python3 - "$tmp" <<'PY' &
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from pathlib import Path
import os, sys
root = Path(sys.argv[1])
os.chdir(root / "www")
with ThreadingHTTPServer(("127.0.0.1", 0), SimpleHTTPRequestHandler) as httpd:
    (root / "port").write_text(str(httpd.server_port))
    httpd.serve_forever()
PY
server=$!

cat > "$tmp/key.swift" <<'SWIFT'
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
print(key.publicKey.rawRepresentation.base64EncodedString())
SWIFT
public=$(swift "$tmp/key.swift" "$tmp/key")
url="http://127.0.0.1:$(cat "$tmp/port")"

cat > "$tmp/test.m" <<'OBJC'
#import <Cocoa/Cocoa.h>
#import <Sparkle/Sparkle.h>

@interface Test : NSObject <NSApplicationDelegate, SPUUserDriver>
@property (strong) SPUUpdater *updater;
@end
@implementation Test
- (void)finish:(NSString *)message {
    NSURL *result = [[NSBundle.mainBundle.bundleURL URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"result"];
    [message writeToURL:result atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [NSApp terminate:nil];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSBundle *host = NSBundle.mainBundle;
    if ([[host objectForInfoDictionaryKey:@"CFBundleVersion"] isEqual:@"2"]) {
        [self finish:@"relaunched"];
        return;
    }
    self.updater = [[SPUUpdater alloc] initWithHostBundle:host applicationBundle:host userDriver:self delegate:nil];
    NSError *error = nil;
    if (![self.updater startUpdater:&error]) { [self finish:error.description]; return; }
    [self.updater checkForUpdates];
}
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state reply:(void (^)(SPUUserUpdateChoice))reply { reply(SPUUserUpdateChoiceInstall); }
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply { reply(SPUUserUpdateChoiceInstall); }
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))ack {
    NSLog(@"%@", error);
    ack();
    if ([error.domain isEqual:SUSparkleErrorDomain] && error.code == SUAppcastParseError) {
        [self finish:@"rejected-feed"];
        return;
    }
    for (NSError *cause = error; cause; cause = cause.userInfo[NSUnderlyingErrorKey]) {
        if ([cause.domain isEqual:SUSparkleErrorDomain] && cause.code == SUValidationError) {
            [self finish:@"rejected"];
            return;
        }
    }
    [self finish:error.description];
}
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))ack { ack(); [self finish:error.description]; }
- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request reply:(void (^)(SUUpdatePermissionResponse *))reply { [self finish:@"unexpected permission prompt"]; }
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancel {}
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error {}
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancel {}
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)length {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate {}
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated retryTerminatingApplication:(void (^)(void))retry {}
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))ack { ack(); }
- (void)dismissUpdateInstallation {}
@end
int main(void) {
    @autoreleasepool {
        Test * __attribute__((objc_precise_lifetime)) delegate = [Test new];
        [NSApplication sharedApplication].delegate = delegate;
        [NSApp run];
    }
    return 0;
}
OBJC
app="$tmp/NyxUpdateTest.app"
mkdir -p "$app/Contents/"{MacOS,Frameworks}
ditto "$framework" "$app/Contents/Frameworks/Sparkle.framework"
clang -fobjc-arc -F "$framework/.." -framework Sparkle -framework Cocoa -Wl,-rpath,@executable_path/../Frameworks \
    "$tmp/test.m" -o "$app/Contents/MacOS/NyxUpdateTest"
plist="$app/Contents/Info.plist"
make_app() {
    cat > "$plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$identifier</string>
<key>CFBundleExecutable</key><string>NyxUpdateTest</string>
<key>CFBundleName</key><string>NyxUpdateTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$1</string>
<key>CFBundleShortVersionString</key><string>$1.0</string>
<key>LSUIElement</key><true/>
<key>SUEnableAutomaticChecks</key><false/>
<key>SUPublicEDKey</key><string>$public</string>
<key>SUFeedURL</key><string>$url/appcast.xml</string>
<key>SUVerifyUpdateBeforeExtraction</key><true/>
<key>SURequireSignedFeed</key><true/>
<key>SUAllowsAutomaticUpdates</key><false/>
</dict></plist>
PLIST
    codesign --force --sign - "$app"
}
make_app 2
ditto -c -k --keepParent "$app" "$tmp/www/update.zip"
make_app 1
"$tools/generate_appcast" --ed-key-file "$tmp/key" --download-url-prefix "$url/" --maximum-deltas 0 "$tmp/www"
"$tools/sign_update" --ed-key-file "$tmp/key" --verify "$tmp/www/appcast.xml"
signature=$(xmllint --xpath "string(/rss/channel/item/enclosure/@*[local-name()='edSignature'])" "$tmp/www/appcast.xml")
"$tools/sign_update" --ed-key-file "$tmp/key" --verify "$tmp/www/update.zip" "$signature"
check() {
    rm -f "$tmp/result"
    "$app/Contents/MacOS/NyxUpdateTest" > "$tmp/output" 2>&1 &
    child=$!
    for ((i=0; i<300; i++)); do
        [[ -e "$tmp/result" ]] && break
        sleep 0.1
    done
    if [[ ! -f "$tmp/result" || "$(cat "$tmp/result")" != "$1" || "$(plutil -extract CFBundleVersion raw "$plist")" != "$2" ]]; then
        cat "$tmp/output" "$tmp/result" >&2
        exit 1
    fi
    wait "$child"
    child=
    codesign --verify --deep --strict "$app"
    echo "PASS $1 (build $2)"
}
cp "$tmp/www/appcast.xml" "$tmp/signed.xml"
sed 's/<title>/&Changed /' "$tmp/signed.xml" > "$tmp/www/appcast.xml"
xmllint --noout "$tmp/www/appcast.xml"
check rejected-feed 1
cp "$tmp/signed.xml" "$tmp/www/appcast.xml"
cp "$tmp/www/update.zip" "$tmp/signed.zip"
printf 'X' | dd of="$tmp/www/update.zip" bs=1 count=1 conv=notrunc 2>/dev/null
check rejected 1
cp "$tmp/signed.zip" "$tmp/www/update.zip"
check relaunched 2
