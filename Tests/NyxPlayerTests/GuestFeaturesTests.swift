import Foundation
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class GuestFeaturesTests: XCTestCase {
    func testPhoneNormalizationAndGPUSelection() throws {
        let plan = try GuestFeaturePlan(phoneNumber: "+44 (7700) 900-123", cutout: .none,
                                        muteWhenMinimized: false, fastGPU: true)
        XCTAssertEqual(plan.phoneNumber, "447700900123")
        XCTAssertEqual(plan.emulatorGPU, "host")
        let software = try GuestFeaturePlan(phoneNumber: "", cutout: .none,
                                            muteWhenMinimized: false, fastGPU: false)
        XCTAssertEqual(software.emulatorGPU, "lavapipe")
        XCTAssertNil(try GuestFeaturePlan.normalizePhoneNumber("  "))
        XCTAssertThrowsError(try GuestFeaturePlan.normalizePhoneNumber("12+34"))
        XCTAssertThrowsError(try GuestFeaturePlan.normalizePhoneNumber("１２３"))
        XCTAssertThrowsError(try GuestFeaturePlan.normalizePhoneNumber(String(repeating: "1", count: 16)))
    }

    func testApplyAfterBootKeepsPhoneOutOfADBArguments() throws {
        let plan = try GuestFeaturePlan(phoneNumber: "+886 912-345-678", cutout: .none,
                                        muteWhenMinimized: false, fastGPU: false)
        var adbCommands = [[String]]()
        var consoleCommand: String?
        try plan.applyAfterBoot(runADB: { command in
            adbCommands.append(command)
            return "com.android.internal.display.cutout.emulation\n[ ] com.android.internal.display.cutout.emulation.corner\n[ ] com.android.internal.display.cutout.emulation.tall"
        }, runConsole: { command in
            consoleCommand = command
            return "OK\r\n"
        })
        XCTAssertEqual(consoleCommand, "phonenumber 886912345678")
        XCTAssertFalse(adbCommands.flatMap { $0 }.contains(where: { $0.contains("886912345678") }))
    }

    func testLoginGraphicsPreservesGuestOverridesAndRestoresOnlyItsOwnChanges() throws {
        let plan = try GuestFeaturePlan(phoneNumber: "", cutout: .none, muteWhenMinimized: false, fastGPU: true)
        var values = [String: String]()
        var forceStopped = [String]()
        func shell(_ args: [String]) -> String {
            if args.first == "am", args.count >= 3, args[1] == "force-stop" {
                forceStopped.append(args[2])
                return ""
            }
            if args[1] == "put" { values[args[3]] = args[4] }
            if args[1] == "delete" { values[args[3]] = nil }
            return values[args[3]] ?? "null"
        }
        let software = try GuestFeaturePlan(phoneNumber: "", cutout: .none, muteWhenMinimized: false, fastGPU: false)
        try GuestLoginGraphics.apply(plan, shell: shell)
        XCTAssertEqual(values["angle_gl_driver_selection_pkgs"], GuestLoginGraphics.targets)
        XCTAssertEqual(values["angle_gl_driver_selection_values"], GuestLoginGraphics.targetValues)
        XCTAssertEqual(forceStopped, ["com.google.android.gms"])

        for (legacyPkgs, legacyVals) in [
            ("com.google.android.gms,com.android.vending,com.android.chrome,com.android.webview", "angle,angle,angle,angle"),
            ("com.google.android.gms,com.android.vending", "angle,angle"),
        ] {
            forceStopped.removeAll()
            values["angle_gl_driver_selection_pkgs"] = legacyPkgs
            values["angle_gl_driver_selection_values"] = legacyVals
            values["nyx_managed_login_angle"] = "1"
            try GuestLoginGraphics.apply(plan, shell: shell)
            XCTAssertEqual(values["angle_gl_driver_selection_pkgs"], GuestLoginGraphics.targets)
            XCTAssertEqual(values["angle_gl_driver_selection_values"], GuestLoginGraphics.targetValues)
            XCTAssertEqual(forceStopped, ["com.google.android.gms", "com.android.vending", "com.android.chrome"])
        }

        try GuestLoginGraphics.apply(software, shell: shell)
        XCTAssertTrue(values.isEmpty)
        values["angle_gl_driver_selection_pkgs"] = "other"
        try GuestLoginGraphics.apply(plan, shell: shell)
        XCTAssertEqual(values, ["angle_gl_driver_selection_pkgs": "other"])
        values.removeAll()
        try GuestLoginGraphics.apply(plan, shell: shell)
        values["angle_gl_driver_selection_values"] = "native,native"
        try GuestLoginGraphics.apply(software, shell: shell)
        XCTAssertEqual(values.count, 2)
    }

    func testAppGraphicsLimitsOverridesToFreshStartsAndRestoresOwnedValues() throws {
        // Exercise the guest script without an SDK, real log buffers or a running emulator.
        let commands = #"""
        dumpsys() { echo 'GLES: ANGLE (gfxstream (MoltenVK))'; }
        date() { echo 1700000000100; }
        logcat() { printf '%s\n' "$EVENT"; }
        getprop() {
            case "$1" in
                debug.angle.feature_overrides_enabled) echo "$ANGLE" ;;
                debug.hwui.renderer) echo "$UI" ;;
                *) exit 1 ;;
            esac
        }
        setprop() {
            case "$1" in
                debug.angle.feature_overrides_enabled) ANGLE=$2 ;;
                debug.hwui.renderer) UI=$2 ;;
                *) exit 1 ;;
            esac
            echo "$ANGLE/$UI"
        }
        sleep() { if [ "$EXTERNAL" = 1 ]; then ANGLE=other; UI=other; fi; }
        """#
        func writes(_ app: String, reason: String = "next-top-activity", user: Int = 0,
                    stamp: String = "1700000000.000", angle: String = "", ui: String = "skiagl",
                    external: Bool = false) throws -> String {
            let event = "\(stamp) 123 456 I am_proc_start: [\(user),234,567,\(app),\(reason),{}]"
            let env = ["PATH": "/usr/bin:/bin", "EVENT": event, "ANGLE": angle, "UI": ui,
                       "EXTERNAL": external ? "1" : "0"]
            return try Child.capture(URL(fileURLWithPath: "/bin/sh"),
                                     ["-c", commands + "\n" + GuestAppGraphics.script], env: env)
        }
        let chrome = "com.android.chrome"
        let flag = "exposeES32ForTesting"
        XCTAssertEqual(try writes(chrome), "\(flag)/skiagl\n\(flag)/skiavk\n/skiavk\n/skiagl")
        XCTAssertEqual(try writes("com.android.vending"), "/skiavk\n/skiagl")
        XCTAssertEqual(try writes(chrome + ":privileged_process0", reason: "bound-service", ui: "skiavk"),
                       "\(flag)/skiavk\n/skiavk")
        XCTAssertEqual(try writes(chrome, external: true), "\(flag)/skiagl\n\(flag)/skiavk")
        XCTAssertEqual(try writes(chrome, angle: "custom"), "")
        XCTAssertEqual(try writes(chrome, ui: "other"), "")
        XCTAssertEqual(try writes(chrome, reason: "broadcast"), "")
        XCTAssertEqual(try writes(chrome, stamp: "1699999999.500"), "")
        XCTAssertEqual(try writes(chrome, user: 10), "")
        XCTAssertEqual(try writes(chrome + ".beta"), "")
        XCTAssertEqual(try writes("com.example.game"), "")
    }

    func testCutoutUsesInstalledOverlayAndVerifiesRestore() throws {
        let fake = OverlayADB()
        try GuestCutoutController.apply(.centered, runADB: fake.run)
        XCTAssertEqual(fake.enabled, "com.android.internal.display.cutout.emulation.tall")
        XCTAssertTrue(fake.commands.contains(where: { $0.contains("enable-exclusive") }))
        let enableCount = fake.commands.filter { $0.contains("enable-exclusive") }.count
        try GuestCutoutController.apply(.centered, runADB: fake.run)
        XCTAssertEqual(fake.commands.filter { $0.contains("enable-exclusive") }.count, enableCount)
        try GuestCutoutController.apply(.none, runADB: fake.run)
        XCTAssertNil(fake.enabled)
        XCTAssertTrue(fake.commands.contains(where: { $0.contains("disable") }))
    }

    func testCutoutRejectsUnavailableStyle() {
        XCTAssertThrowsError(try GuestCutoutController.apply(.corner) { _ in
            "[ ] com.android.internal.display.cutout.emulation.tall"
        })
    }

    func testCutoutRetriesTransientEmptyOverlayList() throws {
        let fake = OverlayADB()
        fake.emptyReads = 2
        try GuestCutoutController.apply(.corner, runADB: fake.run)
        XCTAssertEqual(fake.enabled, "com.android.internal.display.cutout.emulation.corner")
    }

    func testConsoleResponseRequiresTerminalSuccess() {
        XCTAssertTrue(EmulatorConsoleClient.commandSucceeded("Android Console\r\nOK\r\n"))
        XCTAssertFalse(EmulatorConsoleClient.commandSucceeded("KO: invalid command\r\n"))
        XCTAssertFalse(EmulatorConsoleClient.commandSucceeded("no response"))
    }

    func testMinimizedAudioRestoresOnlyUntouchedAutomaticVolume() throws {
        let audio = GuestAudioSilencer(enabled: true)
        let fake = AudioADB(false)
        try audio.setMinimized(true, runADB: fake.run)
        XCTAssertTrue(fake.muted)
        try audio.setMinimized(false, runADB: fake.run)
        XCTAssertFalse(fake.muted)

        try audio.setMinimized(true, runADB: fake.run)
        fake.muted = false
        try audio.setMinimized(false, runADB: fake.run)
        XCTAssertFalse(fake.muted)
    }

    func testManualVolumeRelinquishesAutomaticRestore() throws {
        let audio = GuestAudioSilencer(enabled: true)
        let fake = AudioADB(false)
        try audio.setMinimized(true, runADB: fake.run)
        audio.relinquishAutomaticRestore()
        fake.muted = false
        try audio.setMinimized(false, runADB: fake.run)
        XCTAssertFalse(fake.muted)
        XCTAssertEqual(GuestAudioSilencer.parseMusicMuted(AudioADB.dump(true)), true)
        XCTAssertEqual(GuestAudioSilencer.parseMusicMuted(AudioADB.dump(false)), false)
        XCTAssertNil(GuestAudioSilencer.parseMusicMuted("- STREAM_MUSIC:\n   Max: 15\n- STREAM_RING:\n   Muted: true"))
        XCTAssertEqual(GuestAudioSilencer.parseMusicMuted("- STREAM_MUSIC:\r\n  Min: 0\r\n  Muted: true\r\n"), true)
    }

    func testFailedMuteVerificationRollsBackVolume() {
        let audio = GuestAudioSilencer(enabled: true)
        let fake = AudioADB(false)
        fake.failReadAfterToggle = true
        XCTAssertThrowsError(try audio.setMinimized(true, runADB: fake.run))
        XCTAssertFalse(fake.muted)
    }

    func testAsynchronousVolumeChangeIsPolled() throws {
        let audio = GuestAudioSilencer(enabled: true)
        let fake = AudioADB(false)
        fake.delayedReads = 2
        try audio.setMinimized(true, runADB: fake.run)
        XCTAssertTrue(fake.muted)
        try audio.setMinimized(false, runADB: fake.run)
        XCTAssertFalse(fake.muted)
    }

    func testToggleMuteAndMinimizeFallbackWhenGameSwallowsMuteKey() throws {
        let audio = GuestAudioSilencer(enabled: true)
        let fake = AudioADB(false, volume: 4, swallowMuteKey: true)

        try audio.toggleMute(runADB: fake.run)
        XCTAssertTrue(fake.muted)
        XCTAssertEqual(fake.volume, 0)

        try audio.toggleMute(runADB: fake.run)
        XCTAssertFalse(fake.muted)
        XCTAssertEqual(fake.volume, 4)

        try audio.setMinimized(true, runADB: fake.run)
        XCTAssertTrue(fake.muted)
        XCTAssertEqual(fake.volume, 0)

        try audio.setMinimized(false, runADB: fake.run)
        XCTAssertFalse(fake.muted)
        XCTAssertEqual(fake.volume, 4)

        let fresh = GuestAudioSilencer(enabled: true)
        let zeroed = AudioADB(true, volume: 0, swallowMuteKey: true)
        try fresh.toggleMute(runADB: zeroed.run)
        XCTAssertFalse(zeroed.muted)
        XCTAssertEqual(zeroed.volume, 5)
        XCTAssertEqual(GuestAudioSilencer.parseMusicVolume(AudioADB.dump(false, volume: 7)), 7)
    }

    func testRendererClassificationIdentifiesHardwareAndSoftwareRenderers() {
        let kosmic = RendererClassification.classify(
            glesLine: "GLES: Google Inc. (Apple), ANGLE (Apple, Vulkan 1.3.0 (Goldfish GFXStream (Apple M5 Pro)), gfxstream (KosmicKrisp)-26.1.99), OpenGL ES 3.1",
            gpuMode: "host")
        XCTAssertEqual(kosmic.label, "Apple GPU (Metal / KosmicKrisp)")
        XCTAssertEqual(kosmic.shortLabel, "Apple GPU")
        XCTAssertFalse(kosmic.isSoftware)

        let molten = RendererClassification.classify(
            glesLine: "GLES: Apple MoltenVK Metal", gpuMode: "host")
        XCTAssertEqual(molten.label, "Apple GPU (Metal / MoltenVK)")
        XCTAssertFalse(molten.isSoftware)

        let lavapipeSwift = RendererClassification.classify(
            glesLine: "GLES: Google, ANGLE (SwiftShader Device)", gpuMode: "lavapipe")
        XCTAssertTrue(lavapipeSwift.isSoftware)
        XCTAssertEqual(lavapipeSwift.shortLabel, "CPU 軟體")
        XCTAssertTrue(lavapipeSwift.label.contains("Lavapipe"))

        let swiftOnly = RendererClassification.classify(
            glesLine: "GLES: Google, ANGLE (SwiftShader Device)", gpuMode: "swiftshader")
        XCTAssertTrue(swiftOnly.isSoftware)

        XCTAssertEqual(RendererClassification.parseGPUMode(from: "hw.cpu.ncore = 4\nhw.gpu.mode = lavapipe\n"), "lavapipe")
        XCTAssertEqual(RendererClassification.parseGPUMode(from: "hw.gpu.mode=host\n"), "host")
        XCTAssertNil(RendererClassification.parseGPUMode(from: "hw.cpu.ncore = 4\n"))
    }

    func testDisableUnusedRadiosRunsBestEffortCommands() {
        var commands = [[String]]()
        GuestRadioController.disableUnusedRadios { command in
            commands.append(command)
            if command.contains("ble_scan_always_enabled") {
                throw PlayerError("transient settings error")
            }
            return ""
        }
        XCTAssertEqual(commands, [
            ["settings", "put", "global", "ble_scan_always_enabled", "0"],
            ["settings", "put", "global", "wifi_scan_always_enabled", "0"],
            ["cmd", "bluetooth_manager", "disable"]
        ])
    }

    func testGuestPowerControllerTransitionsIdempotencyAndShutdownRestore() {
        let power = GuestPowerController()
        var commands = [[String]]()
        func record(_ command: [String]) -> String {
            commands.append(command)
            return ""
        }

        XCTAssertFalse(power.isSleeping)
        power.setPaused(false, effectiveRefreshRate: 60, shell: record)
        XCTAssertTrue(commands.isEmpty)

        power.setPaused(true, effectiveRefreshRate: 60, shell: record)
        XCTAssertTrue(power.isSleeping)
        XCTAssertEqual(commands, [
            ["input", "keyevent", "KEYCODE_SLEEP"],
            ["settings", "put", "system", "peak_refresh_rate", "30.0"]
        ])

        commands.removeAll()
        power.setPaused(true, effectiveRefreshRate: 60, shell: record)
        XCTAssertTrue(power.isSleeping)
        XCTAssertTrue(commands.isEmpty)

        power.setPaused(false, effectiveRefreshRate: 60, shell: record)
        XCTAssertFalse(power.isSleeping)
        XCTAssertEqual(commands, [
            ["settings", "put", "system", "peak_refresh_rate", "60.0"],
            ["input", "keyevent", "KEYCODE_WAKEUP"],
            ["wm", "dismiss-keyguard"]
        ])

        commands.removeAll()
        power.setPaused(false, effectiveRefreshRate: 60, shell: record)
        XCTAssertTrue(commands.isEmpty)

        power.setPaused(true, effectiveRefreshRate: 30, shell: record)
        XCTAssertTrue(power.isSleeping)
        XCTAssertEqual(commands, [
            ["input", "keyevent", "KEYCODE_SLEEP"]
        ])

        commands.removeAll()
        power.setPaused(false, effectiveRefreshRate: 30, shell: record)
        XCTAssertFalse(power.isSleeping)
        XCTAssertEqual(commands, [
            ["input", "keyevent", "KEYCODE_WAKEUP"],
            ["wm", "dismiss-keyguard"]
        ])

        commands.removeAll()
        power.setPaused(true, effectiveRefreshRate: 120, shell: record)
        commands.removeAll()
        power.restoreBeforeShutdown(effectiveRefreshRate: 120, shell: record)
        XCTAssertFalse(power.isSleeping)
        XCTAssertEqual(commands, [
            ["settings", "put", "system", "peak_refresh_rate", "120.0"],
            ["input", "keyevent", "KEYCODE_WAKEUP"],
            ["wm", "dismiss-keyguard"]
        ])

        commands.removeAll()
        power.restoreBeforeShutdown(effectiveRefreshRate: 120, shell: record)
        XCTAssertTrue(commands.isEmpty)
        power.setPaused(true, effectiveRefreshRate: 60, shell: record)
        var wakes = 0
        let recovered = power.setPaused(false, effectiveRefreshRate: 60) { command in
            if command.contains("KEYCODE_WAKEUP") {
                wakes += 1
                if wakes == 1 { throw PlayerError("timeout") }
            }
            return ""
        }
        XCTAssertTrue(recovered)
        XCTAssertEqual(wakes, 2)
        XCTAssertFalse(power.isSleeping)
    }

    func testDisplayReconcilerResetsOverridesOnSpecChangeAndPreservesReceiptSafety() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        var commands = [[String]]()
        var failDensityReset = false

        func shell(_ args: [String]) throws -> String {
            commands.append(args)
            if failDensityReset, args == ["wm", "density", "reset"] {
                throw PlayerError("wm density reset failed")
            }
            return ""
        }

        let standardTablet = ScreenSpec(1600, 900, 225)
        try GuestDisplayReconciler.reconcile(screen: standardTablet, files: files, shell: shell)
        XCTAssertEqual(commands, [
            ["wm", "size", "reset"],
            ["wm", "density", "reset"]
        ])
        XCTAssertEqual(try String(contentsOf: files.displaySpec, encoding: .utf8), "1600x900@225")
        let receiptMode = try XCTUnwrap((try FileManager.default.attributesOfItem(
            atPath: files.displaySpec.path)[.posixPermissions] as? NSNumber)?.intValue)
        XCTAssertEqual(receiptMode & 0o777, 0o600)

        commands.removeAll()
        try GuestDisplayReconciler.reconcile(screen: standardTablet, files: files, shell: shell)
        XCTAssertTrue(commands.isEmpty)

        let phone = ScreenSpec(900, 1600, 300)
        try GuestDisplayReconciler.reconcile(screen: phone, files: files, shell: shell)
        XCTAssertEqual(commands, [
            ["wm", "size", "reset"],
            ["wm", "density", "reset"]
        ])
        XCTAssertEqual(try String(contentsOf: files.displaySpec, encoding: .utf8), "900x1600@300")

        commands.removeAll()
        let enhancedTablet = ScreenSpec(2560, 1440, 360)
        failDensityReset = true
        XCTAssertThrowsError(try GuestDisplayReconciler.reconcile(screen: enhancedTablet, files: files, shell: shell))
        XCTAssertEqual(commands, [
            ["wm", "size", "reset"],
            ["wm", "density", "reset"]
        ])
        XCTAssertEqual(try String(contentsOf: files.displaySpec, encoding: .utf8), "900x1600@300")

        commands.removeAll()
        failDensityReset = false
        try GuestDisplayReconciler.reconcile(screen: enhancedTablet, files: files, shell: shell)
        XCTAssertEqual(commands, [
            ["wm", "size", "reset"],
            ["wm", "density", "reset"]
        ])
        XCTAssertEqual(try String(contentsOf: files.displaySpec, encoding: .utf8), "2560x1440@360")

        let externalTarget = root.appendingPathComponent("outside-display-spec")
        try Data("untouched".utf8).write(to: externalTarget)
        try FileManager.default.removeItem(at: files.displaySpec)
        try FileManager.default.createSymbolicLink(at: files.displaySpec, withDestinationURL: externalTarget)

        commands.removeAll()
        XCTAssertThrowsError(try GuestDisplayReconciler.reconcile(screen: standardTablet, files: files, shell: shell))
        XCTAssertTrue(commands.isEmpty)
        XCTAssertEqual(try String(contentsOf: externalTarget, encoding: .utf8), "untouched")
    }
}

private final class OverlayADB {
    var enabled: String?
    var commands = [[String]]()
    var emptyReads = 0
    private let packages = [
        "com.android.internal.display.cutout.emulation.corner",
        "com.android.internal.display.cutout.emulation.tall"
    ]

    func run(_ command: [String]) throws -> String {
        commands.append(command)
        if command.contains("list"), emptyReads > 0 {
            emptyReads -= 1
            return ""
        }
        if command.contains("enable-exclusive"), let package = command.last { enabled = package }
        if command.contains("disable"), command.last == enabled { enabled = nil }
        return packages.map { "[\($0 == enabled ? "x" : " ")] \($0)" }.joined(separator: "\n")
    }
}

private final class AudioADB {
    var muted: Bool
    var volume: Int?
    var swallowMuteKey: Bool
    var failReadAfterToggle = false
    private var didToggle = false
    var delayedReads = 0
    private var pendingMute: Bool?
    init(_ muted: Bool, volume: Int? = nil, swallowMuteKey: Bool = false) {
        self.muted = muted
        self.volume = volume
        self.swallowMuteKey = swallowMuteKey
    }

    func run(_ command: [String]) throws -> String {
        if command.contains("KEYCODE_VOLUME_MUTE") {
            if !swallowMuteKey {
                if delayedReads > 0 { pendingMute = !muted } else { muted.toggle() }
                didToggle = true
            }
            return ""
        }
        if command.contains("KEYCODE_VOLUME_DOWN") {
            let next = max(0, (volume ?? 5) - 1)
            volume = next
            muted = (next == 0)
            return ""
        }
        if command.contains("KEYCODE_VOLUME_UP") {
            let next = min(15, (volume ?? 0) + 1)
            volume = next
            muted = (next == 0)
            return ""
        }
        if failReadAfterToggle, didToggle {
            failReadAfterToggle = false
            return "unexpected output"
        }
        if delayedReads > 0, let pendingMute {
            delayedReads -= 1
            if delayedReads == 0 {
                muted = pendingMute
                self.pendingMute = nil
            }
        }
        return Self.dump(muted, volume: volume)
    }

    static func dump(_ muted: Bool, volume: Int? = nil) -> String {
        let volumeLine = volume.map { "\n   streamVolume:\($0)" } ?? ""
        return """
        - STREAM_RING:
           Muted: false
        - STREAM_MUSIC:
           Muted: \(muted)
           Muted Internally: false\(volumeLine)
           Volume Group: AUDIO_STREAM_MUSIC
        - STREAM_TTS (aliased to: STREAM_MUSIC):
           Muted: false
        """
    }
}
