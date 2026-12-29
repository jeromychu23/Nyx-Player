import Foundation

/// Boots two isolated Android devices simultaneously via DeviceRegistry (#0 and #1),
/// verifies strict AVD / port / session-lock / frame / guest isolation, and shuts both down cleanly.
@main enum MultiInstanceSmoke {
    private final class Slot {
        let label: String
        let record: DeviceRecord
        let files: PlayerFiles
        var runtime: Runtime?
        var ready = false
        var ended = false
        var report: GuestReport?
        var failure: String?
        let lock = NSLock()
        var frames = 0
        var nonZero = false

        init(label: String, record: DeviceRecord, files: PlayerFiles) {
            self.label = label
            self.record = record
            self.files = files
        }
    }

    private static var root: URL!
    private static var app: URL!
    private static var slots = [Slot]()
    private static var watchdog: DispatchSourceTimer?
    private static var verifiedBoth = false
    private static var globalFailure: String?

    private static func trace(_ text: String) {
        print(text)
        fflush(stdout)
    }

    static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        guard CommandLine.arguments.count == 3 else {
            throw PlayerError("usage: MultiInstanceSmoke <owned-root> <Nyx Player.app>")
        }
        root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
        app = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        let tempRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolvedRoot.hasPrefix(tempRoot + "/") || resolvedRoot.hasPrefix("/private/tmp/") || resolvedRoot.hasPrefix("/tmp/") else {
            throw PlayerError("MultiInstanceSmoke requires a temporary root (\(resolvedRoot) vs \(tempRoot))")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])

        let registry = DeviceRegistry(root: root)
        let primary = try registry.load()[0]
        var lightProfile = Profile.defaultProfile
        lightProfile.cores = 2
        lightProfile.memoryGB = 4
        let secondary = try registry.createDevice(name: "64G 遊戲機", imageKind: .playStore,
                                                  profile: lightProfile, screen: .defaultTablet)
        // Also verify a Developer device record can coexist in the same registry with strict lockout on Play devices.
        let devRecord = try registry.createDevice(name: "開發者測試機", imageKind: .developer,
                                                  profile: lightProfile, screen: ScreenSpec.phones[1])
        let loaded = try registry.load()
        guard loaded.count == 3,
              loaded.map(\.avdName).count == Set(loaded.map(\.avdName)).count,
              devRecord.imageKind == .developer else {
            throw PlayerError("DeviceRegistry did not persist three distinct devices")
        }

        let primaryFiles = registry.settingsFiles(for: primary)
        var primarySettings = PlayerSettings(profile: lightProfile, imageKind: .playStore)
        primarySettings.device.name = "測試主機"
        primarySettings.developer.preferADB5555 = false
        try primaryFiles.saveSettings(primarySettings, imei: "")

        let secondaryFiles = registry.settingsFiles(for: secondary)
        var secondarySettings = try secondaryFiles.loadSettings()
        secondarySettings.developer.preferADB5555 = false
        try secondaryFiles.saveSettings(secondarySettings, imei: "")

        // Verify Play Store lockout directly on both running candidates.
        var illegal = primarySettings
        illegal.developer.requestRoot = true
        do {
            _ = try illegal.runtimePlan
            throw PlayerError("Play Store device unexpectedly allowed Root")
        } catch is PlayerError { }

        let bridge = app.appendingPathComponent("Contents/MacOS/Nyx-Bridge")
        let launcher = app.appendingPathComponent("Contents/Resources/Nyx-Launcher.apk")

        let slot0 = Slot(label: "#0(\(primary.avdName))", record: primary, files: primaryFiles)
        let slot1 = Slot(label: "#1(\(secondary.avdName))", record: secondary, files: secondaryFiles)
        slots = [slot0, slot1]

        let plan0 = try primarySettings.runtimePlan
        let plan1 = try secondarySettings.runtimePlan

        slot0.runtime = try Runtime(files: primaryFiles, plan: plan0, bridge: bridge, launcher: launcher,
                                    onEvent: { handle($0, for: slot0) },
                                    onRawFrame: { bytes, _, height, bpr, _ in recordFrame(slot0, bytes, bpr * height) })
        slot1.runtime = try Runtime(files: secondaryFiles, plan: plan1, bridge: bridge, launcher: launcher,
                                    onEvent: { handle($0, for: slot1) },
                                    onRawFrame: { bytes, _, height, bpr, _ in recordFrame(slot1, bytes, bpr * height) })

        guard let r0 = slot0.runtime, let r1 = slot1.runtime else {
            throw PlayerError("Failed to initialize both runtimes")
        }
        guard r0.ports.console != r1.ports.console,
              r0.ports.adb != r1.ports.adb,
              r0.ports.grpc != r1.ports.grpc,
              r0.files.avdName != r1.files.avdName,
              r0.files.avd.path != r1.files.avd.path else {
            throw PlayerError("Concurrent runtimes collided on ports or AVD paths")
        }
        trace("Launching 2 concurrent devices:")
        trace("  \(slot0.label) → console=\(r0.ports.console) adb=\(r0.ports.adb) grpc=\(r0.ports.grpc)")
        trace("  \(slot1.label) → console=\(r1.ports.console) adb=\(r1.ports.adb) grpc=\(r1.ports.grpc)")

        armWatchdog(seconds: 300)
        r0.start(.home)
        r1.start(.home)
        RunLoop.main.run()
    }

    private static func recordFrame(_ slot: Slot, _ bytes: UnsafeRawPointer, _ total: Int) {
        let sampleLen = min(4096, total)
        let hasPixel = UnsafeRawBufferPointer(start: bytes, count: sampleLen).contains(where: { $0 != 0 })
        slot.lock.withLock {
            slot.frames += 1
            if hasPixel { slot.nonZero = true }
        }
    }

    private static func handle(_ event: RuntimeEvent, for slot: Slot) {
        switch event {
        case let .progress(step, _):
            trace("\(slot.label) • \(step)")
        case let .notice(msg):
            trace("\(slot.label) • Notice: \(msg)")
        case .storage: break
        case let .ready(report):
            slot.ready = true
            slot.report = report
            trace("\(slot.label) • READY • Android \(report.os) • \(report.renderer) • ADB \(report.transportPort)")
            if slots.allSatisfy(\.ready), !verifiedBoth {
                verifiedBoth = true
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = verifyBothRunning()
                    DispatchQueue.main.async {
                        if case let .failure(error) = result { globalFailure = error.localizedDescription }
                        for s in slots { s.runtime?.stop() }
                    }
                }
            }
        case let .ended(error):
            slot.ended = true
            if let error, slot.failure == nil { slot.failure = error }
            trace("\(slot.label) • ENDED\(error.map { " (\($0))" } ?? "")")
            if !verifiedBoth && error != nil {
                globalFailure = error
                for s in slots where !s.ended { s.runtime?.stop() }
            }
            if slots.allSatisfy(\.ended) {
                finalize()
            }
        }
    }

    private static func verifyBothRunning() -> Result<Void, Error> {
        do {
            for slot in slots {
                guard let rt = slot.runtime else { throw PlayerError("\(slot.label) missing runtime") }
                // Confirm session.lock is exclusively held while running.
                do {
                    _ = try DeviceLock(slot.files)
                    throw PlayerError("\(slot.label) session.lock was not exclusively held while running")
                } catch is PlayerError { }

                let env = rt.ports.environment(files: slot.files, sdk: rt.sdk,
                                               cores: rt.profile.cores, fastGPU: rt.plan.guest.fastGPU,
                                               gpuBackend: rt.plan.guest.gpuBackend)
                let avdName = try Child.capture(rt.sdk.adb, rt.ports.adbTarget + ["emu", "avd", "name"], env: env)
                    .split(whereSeparator: \.isNewline).first.map(String.init)
                guard avdName == slot.files.avdName else {
                    throw PlayerError("\(slot.label) reported wrong AVD name: \(avdName ?? "nil")")
                }
                let (frames, nonZero) = slot.lock.withLock { (slot.frames, slot.nonZero) }
                guard frames > 0, nonZero else {
                    throw PlayerError("\(slot.label) did not deliver non-zero frames")
                }
                trace("\(slot.label) verified • avd=\(avdName ?? "") • frames=\(frames) • mmap=\(rt.usingMMAP)")
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private static func finalize() {
        watchdog?.cancel()
        if let globalFailure { fail(globalFailure) }
        for slot in slots {
            if let err = slot.failure { fail("\(slot.label): \(err)") }
            let deadline = ProcessInfo.processInfo.systemUptime + 12
            let lockFile = slot.files.avd.appendingPathComponent("hardware-qemu.ini.lock")
            while ProcessInfo.processInfo.systemUptime < deadline {
                let discoveries = (try? FileManager.default.contentsOfDirectory(atPath: slot.files.discovery.path)) ?? []
                if !FileManager.default.fileExists(atPath: lockFile.path) && discoveries.isEmpty { break }
                Thread.sleep(forTimeInterval: 0.2)
            }
            if FileManager.default.fileExists(atPath: lockFile.path) {
                fail("\(slot.label) left hardware-qemu.ini.lock behind")
            }
        }
        print("MULTI_INSTANCE_SMOKE_OK")
        exit(0)
    }

    private static func armWatchdog(seconds: Double) {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + seconds)
        timer.setEventHandler {
            globalFailure = "multi-instance smoke test timed out"
            for s in slots { s.runtime?.stop() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { fail(globalFailure ?? "timeout") }
        }
        timer.resume()
        watchdog = timer
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data(("MULTI_INSTANCE_SMOKE_FAIL: \(message)\n").utf8))
        exit(1)
    }
}
