import AppKit
import Foundation

private func trace(_ text: String) {
    print(text)
    fflush(stdout)
}

private struct OwnedADB {
    let executable: URL
    let hostPort: Int
    let serial: String
    let environment: [String: String]

    func shell(_ command: String, timeout: Double = 8) throws -> String {
        try Child.capture(executable, ["-H", "127.0.0.1", "-P", String(hostPort), "-s", serial,
                                       "shell", command], env: environment, timeout: timeout)
    }

    func wait(_ seconds: Double, message: String, condition: () throws -> Bool) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if try condition() { return }
            Thread.sleep(forTimeInterval: 0.25)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw PlayerError(message)
    }

    func foreground(_ package: String) throws {
        var last = ""
        var stableSamples = 0
        try wait(20, message: "foreground package did not become \(package)") {
            let focus = try shell("dumpsys window | grep -m 1 mCurrentFocus")
            let target = focus.split(separator: "/").first?.split(separator: " ").last.map(String.init) ?? "unknown"
            if target != last {
                let names = ["com.android.vending", "com.nyx.launcher", "com.google.android.apps.nexuslauncher",
                             "com.google.android.gms", "com.android.systemui", "com.google.android.setupwizard"]
                trace("Foreground → " + (names.contains(target) ? target : "other or transitioning"))
                last = target
            }
            stableSamples = focus.contains(" \(package)/") ? stableSamples + 1 : 0
            return stableSamples >= (package == "com.android.vending" ? 12 : 3)
        }
    }
}

@main enum PlaySmoke {
    private static var root: URL!
    private static var app: URL!
    private static var files: PlayerFiles!
    private static var runtime: Runtime?
    private static var pass = 1
    private static var marker = UUID().uuidString
    private static var launcherPath = ""
    private static var watchdog: DispatchSourceTimer?
    private static var signalSources = [DispatchSourceSignal]()
    private static var failed: String?
    private static let frameLock = NSLock()
    private static var frameCounter = 0
    private static var observedNonZeroPixel = false

    static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        guard CommandLine.arguments.count == 3 else {
            throw PlayerError("usage: PlaySmoke <owned-root> <Nyx Player.app>")
        }
        root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
        app = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        guard root.path.hasPrefix(NSTemporaryDirectory()),
              FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/Nyx-Bridge").path),
              FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Resources/Nyx-Launcher.apk").path) else {
            throw PlayerError("smoke test requires an owned temporary root and packaged app")
        }
        files = PlayerFiles(root: root)
        armSignals()
        armWatchdog(seconds: 420)
        startPass()
        RunLoop.main.run()
    }

    private static func startPass() {
        do {
            let bridge = app.appendingPathComponent("Contents/MacOS/Nyx-Bridge")
            let launcher = app.appendingPathComponent("Contents/Resources/Nyx-Launcher.apk")
            var options = PlayerSettings()
            options.developer.preferADB5555 = false
            if pass == 2 { options.device.presetCode = "SM-S9280" }
            // Pass 1 validates default hardware GPU (Metal + MoltenVK) + 60 Hz + MMAP.
            // Pass 2 validates software fallback (fastGPU = false) + userdata persistence + software warning.
            options.performance.fastGPU = pass == 1
            frameLock.withLock {
                frameCounter = 0
                observedNonZeroPixel = false
            }
            runtime = try Runtime(files: files, plan: options.runtimePlan, bridge: bridge, launcher: launcher,
                                  onEvent: handle, onRawFrame: { bytes, width, height, bytesPerRow, _ in
                                      let sampleLen = min(4096, bytesPerRow * height)
                                      let buf = UnsafeRawBufferPointer(start: bytes, count: sampleLen)
                                      let nonZero = buf.contains(where: { $0 != 0 })
                                      frameLock.withLock {
                                          frameCounter += 1
                                          if nonZero { observedNonZeroPixel = true }
                                      }
                                  })
            // A window can be minimized before Runtime attaches the frame stream.
            if pass == 2 { runtime?.setVideoMode(.paused) }
            runtime?.start(.play)
        } catch {
            finish(error.localizedDescription)
        }
    }

    private static func handle(_ event: RuntimeEvent) {
        switch event {
        case let .progress(label, _):
            trace("Boot \(pass) • \(label)")
        case let .notice(message):
            trace("Notice • \(message)")
        case .storage: break
        case let .ready(report):
            trace("Ready \(pass) • Android \(report.os) • \(report.renderer) • \(report.displayMode)")
            guard let activeRuntime = runtime else { finish("runtime ended before verification") }
            let activePass = pass
            DispatchQueue.global(qos: .userInitiated).async {
                let result = verifyReady(activeRuntime, pass: activePass, report: report)
                DispatchQueue.main.async {
                    guard runtime === activeRuntime, pass == activePass else { return }
                    if case let .failure(error) = result { failed = error.localizedDescription }
                    activeRuntime.stop()
                }
            }
        case let .ended(error):
            runtime = nil
            if let error { finish(error) }
            if let failed { finish(failed) }
            if let cleanupError = cleanShutdownError() { finish(cleanupError) }
            if pass == 1 {
                do {
                    let sdk = try AndroidSDK.locate(files: files)
                    let before = try files.allocatedDeviceBytes()
                    let saved = try DiskCompactor.compact(files, sdk: sdk)
                    let after = try files.allocatedDeviceBytes()
                    trace("Offline QCOW2 • allocated \(before) → \(after) bytes • reclaimed \(saved) bytes")
                    guard saved > 0, after < before else { finish("compaction did not reclaim storage") }
                } catch { finish(error.localizedDescription) }
                pass = 2
                startPass()
            } else {
                print("PLAY_SMOKE_OK")
                finish(nil)
            }
        }
    }

    private static func verifyReady(_ activeRuntime: Runtime, pass activePass: Int,
                                    report: GuestReport) -> Result<Void, Error> {
        do {
            let adb = try ownedADB(activeRuntime)
            try adb.foreground("com.android.vending")
            guard let storage = report.storage, storage.availableKiB >= 48 * 1_048_576 else {
                throw PlayerError("guest does not have the expected free space for download and unpacking")
            }
            trace("Android storage • \(storage.summary) • transport \(report.transportPort) • mmap=\(activeRuntime.usingMMAP)")
            if activePass == 1 {
                guard report.warnings.isEmpty else { throw PlayerError("unexpected warning on hardware GPU pass: \(report.warnings)") }
                guard !report.isSoftwareRenderer else { throw PlayerError("default pass fell back to software renderer: \(report.renderer)") }
                try verifyHardware(adb, report: report)
                let audio = GuestAudioSilencer(enabled: true)
                for minimized in [true, false] {
                    let start = ProcessInfo.processInfo.systemUptime
                    try audio.setMinimized(minimized) { arguments in
                        try adb.shell(arguments.dropFirst().joined(separator: " "))
                    }
                    let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    guard try GuestAudioSilencer.parseMusicMuted(adb.shell("dumpsys audio")) == minimized else {
                        throw PlayerError("Media mute was not applied or restored")
                    }
                    trace("Android media mute \(minimized) verified in \(Int(elapsed)) ms")
                }
                for expectedMuted in [true, false] {
                    try audio.toggleMute { arguments in
                        try adb.shell(arguments.dropFirst().joined(separator: " "))
                    }
                    guard try GuestAudioSilencer.parseMusicMuted(adb.shell("dumpsys audio")) == expectedMuted else {
                        throw PlayerError("Manual toggle mute did not reach \(expectedMuted)")
                    }
                }
                guard try adb.shell("settings get global angle_gl_driver_selection_pkgs") == GuestLoginGraphics.targets,
                      try adb.shell("settings get global angle_gl_driver_selection_values") == GuestLoginGraphics.targetValues else {
                    throw PlayerError("Google WebView ANGLE selection not installed")
                }
                trace("Hardware verified • 4 CPU • 6144 MB • 2560 × 1440 • 360 DPI • \(report.displayMode) • \(report.renderer)")
                let (framesBefore, nonZero) = frameLock.withLock { (frameCounter, observedNonZeroPixel) }
                guard framesBefore > 0, nonZero else {
                    throw PlayerError("video pipeline did not deliver non-zero RGBA frames")
                }
                // Verify 3-stage sleep: paused (0 FPS) -> background (5 FPS) -> active (resume).
                activeRuntime.setVideoMode(.paused)
                Thread.sleep(forTimeInterval: 0.6)
                let pausedMark = frameLock.withLock { frameCounter }
                Thread.sleep(forTimeInterval: 1.0)
                let pausedAfter = frameLock.withLock { frameCounter }
                guard pausedAfter == pausedMark else {
                    throw PlayerError("paused mode did not stop screenshot stream (\(pausedMark) -> \(pausedAfter))")
                }
                activeRuntime.setVideoMode(.background)
                Thread.sleep(forTimeInterval: 0.9)
                let bgAfter = frameLock.withLock { frameCounter }
                guard bgAfter > pausedAfter else {
                    throw PlayerError("background GetScreenshot mode did not deliver frames")
                }
                activeRuntime.setVideoMode(.active)
                Thread.sleep(forTimeInterval: 0.6)
                trace("3-stage video sleep verified • paused=0 FPS • background=GetScreenshot • mmap=\(activeRuntime.usingMMAP)")

                launcherPath = try adb.shell("pm path com.nyx.launcher")
                guard launcherPath.hasPrefix("package:") else { throw PlayerError("missing installed launcher") }
                _ = try adb.shell("settings put global nyx_play_smoke_marker '\(marker)'")
                _ = try adb.shell("echo '\(marker)' > /sdcard/Download/nyx-smoke.txt && sync")
                activeRuntime.navigate(.home)
                try adb.foreground("com.nyx.launcher")
                activeRuntime.navigate(.play)
                try adb.foreground("com.android.vending")
            } else {
                guard report.isSoftwareRenderer, !report.warnings.isEmpty else {
                    throw PlayerError("software fallback pass did not report software renderer warning")
                }
                activeRuntime.setVideoMode(.active)
                try adb.wait(5, message: "restoring a minimized boot did not deliver video") {
                    frameLock.withLock { frameCounter > 0 }
                }
                guard try adb.shell("settings get global angle_gl_driver_selection_pkgs") == "null",
                      try adb.shell("settings get global angle_gl_driver_selection_values") == "null" else {
                    throw PlayerError("Google WebView override leaked into software boot")
                }
                let stored = try adb.shell("settings get global nyx_play_smoke_marker")
                guard stored == marker else { throw PlayerError("Guest setting did not survive compaction") }
                guard try adb.shell("cat /sdcard/Download/nyx-smoke.txt") == marker else {
                    throw PlayerError("Guest file did not survive compaction")
                }
                guard try adb.shell("pm path com.nyx.launcher") == launcherPath else {
                    throw PlayerError("Launcher installation path changed after compaction")
                }
                guard try adb.shell("settings get global device_name") == "Samsung Galaxy S24 Ultra" else {
                    throw PlayerError("selected model not applied")
                }
                trace("Installed APK, user file and setting survived compaction • model and software fallback verified")
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private static func ownedADB(_ activeRuntime: Runtime) throws -> OwnedADB {
        let sdk = activeRuntime.sdk
        let endpoints = activeRuntime.ports
        let entries = (try? FileManager.default.contentsOfDirectory(at: files.discovery,
                                                                     includingPropertiesForKeys: nil)) ?? []
        guard entries.count == 1,
              let text = try? String(contentsOf: entries[0], encoding: .utf8) else {
            throw PlayerError("owned emulator discovery record is unavailable")
        }
        var fields: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { fields[String(pair[0])] = String(pair[1]) }
        }
        guard fields["avd.id"] == PlayerFiles.avdName,
              fields["avd.dir"].map({ URL(fileURLWithPath: $0).resolvingSymlinksInPath() }) == files.avd.resolvingSymlinksInPath(),
              let console = Int(fields["port.serial"] ?? ""),
              let adbPort = Int(fields["port.adb"] ?? ""), adbPort == console + 1,
              console == endpoints.console,
              Connection(discovery: text, files: files, consolePort: endpoints.console,
                         grpcPort: endpoints.grpc) != nil,
              endpoints.adb != 5037 else {
            throw PlayerError("discovery record does not belong to the owned emulator")
        }
        let env = endpoints.environment(files: files, sdk: sdk)
        return OwnedADB(executable: sdk.adb, hostPort: endpoints.adb,
                        serial: "emulator-\(console)", environment: env)
    }

    private static func verifyHardware(_ adb: OwnedADB, report: GuestReport) throws {
        let config = try String(contentsOf: files.avd.appendingPathComponent("config.ini"), encoding: .utf8)
        let required = ["hw.cpu.ncore=4", "hw.ramSize=6144", "hw.lcd.width=2560",
                        "hw.lcd.height=1440", "hw.lcd.density=360", "hw.lcd.vsync=60",
                        "hw.gpu.mode=host", "hw.sensors.light=no", "hw.sensors.pressure=no",
                        "PlayStore.enabled=true", "tag.id=google_apis_playstore", "disk.dataPartition.size=64G"]
        guard required.allSatisfy(config.contains) else { throw PlayerError("AVD hardware configuration mismatch") }
        let guest = try adb.shell("printf '%s\\n' \"$(cat /sys/devices/system/cpu/online)\" \"$(grep MemTotal /proc/meminfo | tr -s ' ')\" \"$(wm size)\" \"$(wm density)\" \"$(settings get system peak_refresh_rate)\"")
        let lines = guest.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 5, lines[0] == "0-3",
              lines[1].contains("MemTotal:"), lines[1].contains("kB"),
              lines[2].contains("2560x1440"), lines[3].contains("360"), lines[4] == "60.0" else {
            throw PlayerError("guest hardware report mismatch")
        }
        let memoryKB = lines[1].split(separator: " ").compactMap { Int($0) }.first ?? 0
        guard (5_500_000...6_500_000).contains(memoryKB) else { throw PlayerError("guest memory is outside 6 GB tolerance") }
        let rate = report.displayMode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let observedHz = Double(rate.prefix(while: { $0.isNumber || $0 == "." })),
              (59.9...60.1).contains(observedHz) else {
            throw PlayerError("SurfaceFlinger did not report an actual 60 Hz display mode")
        }
    }

    private static func cleanShutdownError() -> String? {
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        while ProcessInfo.processInfo.systemUptime < deadline {
            let lock = files.avd.appendingPathComponent("hardware-qemu.ini.lock")
            let discoveries = (try? FileManager.default.contentsOfDirectory(atPath: files.discovery.path)) ?? []
            if !FileManager.default.fileExists(atPath: lock.path) && discoveries.isEmpty { return nil }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return "owned emulator did not shut down cleanly; temporary device was preserved"
    }

    private static func armWatchdog(seconds: Double) {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + seconds)
        timer.setEventHandler {
            failed = "smoke test timed out"
            runtime?.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { finish(failed) }
        }
        timer.resume()
        watchdog = timer
    }

    private static func armSignals() {
        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                failed = "smoke test interrupted"
                runtime?.stop()
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { finish(failed) }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private static func finish(_ error: String?) -> Never {
        watchdog?.cancel()
        signalSources.forEach { $0.cancel() }
        if let error { FileHandle.standardError.write(Data(("PLAY_SMOKE_FAIL: \(error)\n").utf8)) }
        exit(error == nil ? 0 : 1)
    }
}
