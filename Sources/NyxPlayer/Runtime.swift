import Foundation
import CoreGraphics
import CryptoKit

struct GuestReport {
    let os: String
    let model: String
    let renderer: String
    let shortRenderer: String
    let isSoftwareRenderer: Bool
    let displayMode: String
    let transportPort: Int
    var storage: GuestStorage?
    let warnings: [String]
}

enum RuntimeEvent {
    case progress(String, Double)
    case ready(GuestReport)
    case storage(GuestStorage?)
    case notice(String)
    case ended(String?)
}

final class Runtime {
    let files: PlayerFiles
    let plan: RuntimePlan
    var profile: Profile { plan.profile }
    let sdk: AndroidSDK
    private let portLease: PortLease
    var ports: Endpoints { portLease.endpoints }
    private let environment: [String: String]
    private let bridge: URL
    private let launcher: URL
    private let onEvent: (RuntimeEvent) -> Void
    private let onRawFrame: VideoLink.RawFrameHandler
    private let lock = NSLock()
    private let wake = DispatchSemaphore(value: 0)
    private var cancelled = false
    private var shuttingDown = false
    private var actions = [Destination]()
    private var needsStorageReading = false
    private var needsOrientation = true
    private var videoMode: VideoPowerMode = .active
    private var preventAppNap = false
    private var muteRequested = false
    private let silencer = GuestAudioSilencer(enabled: true)
    private let guestPower = GuestPowerController()
    private var video: VideoLink?
    private var server: Process?
    private var emulator: Process?
    private var appGraphics: Process?
    private var verified = false
    private var quickBoot: QuickBootSession?
    private var reachedReady = false
    private var stopping: Bool { lock.withLock { cancelled } }
    private var backgroundQoSLocked: Bool { !cancelled && !shuttingDown && (videoMode != .active) && !preventAppNap }
    var usingMMAP: Bool { lock.withLock { video?.usedMMAP ?? false } }

    init(files: PlayerFiles, plan: RuntimePlan, bridge: URL, launcher: URL,
         onEvent: @escaping (RuntimeEvent) -> Void,
         onRawFrame: @escaping VideoLink.RawFrameHandler) throws {
        self.files = files
        self.plan = plan
        self.bridge = bridge
        self.launcher = launcher
        self.onEvent = onEvent
        self.onRawFrame = onRawFrame
        sdk = try AndroidSDK.locate(files: files)
        portLease = try Endpoints.reserve(preferADB5555: plan.preferADB5555)
        environment = portLease.endpoints.environment(files: files, sdk: sdk,
                                                      cores: plan.profile.cores, fastGPU: plan.guest.fastGPU,
                                                      gpuBackend: plan.guest.gpuBackend)
        guard FileManager.default.isExecutableFile(atPath: bridge.path),
              FileManager.default.isReadableFile(atPath: launcher.path) else {
            throw PlayerError("程式套件缺少影像元件或 Android 桌面，請使用完整的 Nyx Player.app。")
        }
    }

    func start(_ destination: Destination) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var errorMessage: String?
            do {
                let lease = try DeviceLock(files)
                defer { withExtendedLifetime(lease) { shutdown() } }
                do {
                    try run(destination)
                } catch where quickBoot?.mode == .restore && !reachedReady && !stopping {
                    shutdown()
                    guard !stopping else { throw CancellationError() }
                    emit(.notice("快照無法啟動，改用冷開機。"))
                    try run(destination)
                }
            } catch {
                if !stopping { errorMessage = error.localizedDescription }
            }
            emit(.ended(errorMessage))
        }
    }

    func stop() {
        lock.withLock { cancelled = true }
        wake.signal()
    }

    func setVideoMode(_ mode: VideoPowerMode, preventAppNap: Bool = false) {
        let changed = lock.withLock { () -> Bool in
            let modeChanged = mode != videoMode
            let napChanged = preventAppNap != self.preventAppNap
            guard modeChanged || napChanged else { return false }
            videoMode = mode
            self.preventAppNap = preventAppNap
            if modeChanged { video?.setMode(mode) }
            let backgroundQoS = backgroundQoSLocked
            Child.setBackgroundQoS(emulator, enabled: backgroundQoS)
            Child.setBackgroundQoS(server, enabled: backgroundQoS)
            _ = video?.setBackgroundQoS(backgroundQoS)
            return true
        }
        if changed { wake.signal() }
    }

    func setMinimized(_ minimized: Bool, mute: Bool) {
        lock.withLock { muteRequested = minimized && mute }
        wake.signal()
    }

    func refreshStorage() {
        lock.withLock { needsStorageReading = true }
        wake.signal()
    }

    func navigate(_ destination: Destination) {
        lock.withLock {
            if !cancelled, actions.count < 20 { actions.append(destination) }
        }
        wake.signal()
    }

    func input(_ data: [String: Any]) {
        lock.withLock { video }?.send(data)
    }

    func copySelection(_ completion: @escaping (String?) -> Void) {
        let link = lock.withLock { video }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = try? link?.copySelection()
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func emit(_ event: RuntimeEvent) {
        DispatchQueue.main.async { [onEvent] in onEvent(event) }
    }

    private func checkChildren() throws {
        if stopping { throw CancellationError() }
        if server?.isRunning == false {
            throw PlayerError("專用 ADB 服務已停止。請檢查 Android SDK 的 Platform-Tools。")
        }
        if emulator?.isRunning == false {
            throw PlayerError("Android 模擬器意外結束。請檢查 Google Play 系統映像和可用磁碟空間。")
        }
    }

    private func wait(_ seconds: Double, failure: String, condition: () throws -> Bool) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            try checkChildren()
            if try condition() { return }
            Thread.sleep(forTimeInterval: 0.25)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw PlayerError(failure)
    }

    private func adb(_ arguments: [String], timeout: Double = 6) throws -> String {
        guard server?.isRunning == true, emulator?.isRunning == true else {
            throw PlayerError("Android 裝置未連線。")
        }
        return try Child.capture(sdk.adb, ports.adbTarget + arguments, env: environment, timeout: timeout)
    }

    private func shell(_ args: [String], timeout: Double = 6) throws -> String {
        try adb(["shell"] + args, timeout: timeout)
    }

    private func run(_ destination: Destination) throws {
        lock.withLock { shuttingDown = false }
        emit(.progress("準備 Android 裝置", 0.08))
        let firstBoot = !FileManager.default.fileExists(atPath: files.avd.path)
        try files.configure(profile, sdk: sdk, screen: plan.screen,
                            fastGPU: plan.guest.fastGPU, refreshRate: plan.effectiveRefreshRate,
                            handset: plan.handset, enableCellular: plan.guest.phoneNumber != nil)
        let adbProcess = try Child.launch(sdk.adb, ["-L", "tcp:\(ports.adb)", "server", "nodaemon"],
                                          env: environment)
        adbProcess.terminationHandler = { [weak self] _ in self?.wake.signal() }
        lock.withLock {
            server = adbProcess
            Child.setBackgroundQoS(adbProcess, enabled: backgroundQoSLocked)
        }
        try wait(12, failure: "專用 ADB 服務未能啟動。") {
            let args = ["-anP", "-p", String(adbProcess.processIdentifier), "-iTCP:\(ports.adb)", "-sTCP:LISTEN"]
            let bound = try? Child.capture(URL(fileURLWithPath: "/usr/sbin/lsof"), args, env: environment)
            return bound?.contains("127.0.0.1:\(ports.adb) (LISTEN)") == true
        }
        try checkChildren()
        let boot = try QuickBootSession(files: files, sdk: sdk, backend: plan.guest.gpuBackend,
                                        enabled: plan.quickBoot)
        quickBoot = boot
        switch boot.mode {
        case .disabled: emit(.progress("正在啟動 Android", 0.19))
        case .cold: emit(.progress("正在冷開機並準備快速啟動", 0.19))
        case .restore: emit(.progress("正在載入快速啟動快照", 0.19))
        }
        let vm = try Child.launch(sdk.emulator,
                                  ports.emulatorArguments(profile, avdName: files.avdName,
                                                          fastGPU: plan.guest.fastGPU,
                                                          gpuBackend: plan.guest.gpuBackend,
                                                          refreshRate: plan.effectiveRefreshRate,
                                                          quickBoot: boot.mode),
                                  env: environment)
        vm.terminationHandler = { [weak self] _ in self?.wake.signal() }
        lock.withLock {
            emulator = vm
            Child.setBackgroundQoS(vm, enabled: backgroundQoSLocked)
        }
        let path = files.discovery.appendingPathComponent("pid_\(vm.processIdentifier).ini")
        var link: Connection?
        try wait(boot.mode == .restore ? 20 : 55, failure: "找不到這台裝置的本機影像連線，已停止啟動。") {
            guard let ini = try? String(contentsOf: path, encoding: .utf8) else { return false }
            link = Connection(discovery: ini, files: files, consolePort: ports.console, grpcPort: ports.grpc)
            return link != nil
        }
        guard let connection = link else { throw PlayerError("無法確認裝置身分。") }

        emit(.progress("等待系統開機", 0.36))
        try wait(boot.mode == .restore ? 30 : 120, failure: "Android 開機逾時，請檢查系統映像和可用磁碟空間。") {
            if !verified {
                guard (try? adb(["get-state"], timeout: 3)) == "device",
                      let name = try? adb(["emu", "avd", "name"], timeout: 3),
                      name.split(whereSeparator: \.isNewline).first == Substring(files.avdName) else { return false }
                verified = true
            }
            return (try? shell(["getprop", "sys.boot_completed"])) == "1"
        }
        emit(.progress("檢查 Google Play 服務", 0.62))
        try wait(45, failure: "此映像未啟用 Google Play 商店或 Google Play 服務。請安裝 Google Play ARM 64 映像。") {
            let result = try? shell(["cmd package list packages -e com.android.vending; cmd package list packages -e com.google.android.gms"])
            let packages = Set((result ?? "").split(whereSeparator: \.isNewline).map(String.init))
            return packages.contains("package:com.android.vending") && packages.contains("package:com.google.android.gms")
        }
        try checkChildren()
        emit(.progress("準備 Android 桌面", 0.76))
        var warnings = [String]()
        if plan.preferADB5555, ports.console != 5554 {
            warnings.append("5554 或 5555 已被使用，ADB 已改用 \(ports.console + 1)。")
        }
        do {
            let console = EmulatorConsoleClient(port: ports.console,
                                               tokenFile: files.root.appendingPathComponent(".emulator_console_auth_token"))
            try plan.guest.applyAfterBoot(runADB: { try self.adb($0) }, runConsole: console.send)
        } catch {
            warnings.append(error.localizedDescription)
        }
        do { try GuestLoginGraphics.apply(plan.guest, shell: { try self.shell($0) }) }
        catch { warnings.append("無法套用 Google 登入相容設定，請改用 ANGLE + MoltenVK。") }
        do { try GuestDisplayReconciler.reconcile(screen: plan.screen, files: files, shell: { try self.shell($0) }) }
        catch { warnings.append("無法重設 Android 顯示尺寸覆寫。") }
        if firstBoot { GuestRadioController.disableUnusedRadios(shell: { try self.shell($0) }) }
        if plan.guest.moltenAppCompatibility {
            do {
                appGraphics = try Child.launch(sdk.adb, ports.adbTarget + ["shell", "-tt", GuestAppGraphics.script],
                                               env: environment)
                appGraphics?.terminationHandler = { [weak self] _ in self?.wake.signal() }
            } catch {
                warnings.append("無法啟用 Chrome 與 Play 商店啟動相容設定。")
            }
        }
        try installHome()
        do { _ = try shell(["settings", "put", "global", "device_name", "'\(plan.handset.name)'"]) }
        catch { warnings.append("無法更新 Android 裝置名稱。") }
        _ = try? shell(["settings", "put", "system", "peak_refresh_rate", "\(plan.effectiveRefreshRate).0"])
        _ = try? shell(["settings", "put", "system", "screen_off_timeout", "2147483647"])
        _ = try? shell(["wm", "dismiss-keyguard"])
        try checkChildren()
        emit(.progress("連接 Android 畫面", 0.91))
        _ = try shell(["am", "start", "-W", "-a", "android.intent.action.MAIN", "-c", "android.intent.category.HOME"])
        try confirmForeground("com.nyx.launcher", message: "Android 桌面未能啟動。")
        try attach(connection)
        var playNeedsRetry = false
        if destination == .play {
            emit(.progress("開啟 Google Play 商店", 0.96))
            do { try startPlay() }
            catch {
                try checkChildren()
                playNeedsRetry = true
            }
        } else if destination != .home {
            try open(destination)
        }
        let report = readReport(warnings: warnings)
        try checkChildren()
        reachedReady = true
        emit(.ready(report))
        if playNeedsRetry { emit(.notice("商店未能開啟。請按右上角 Google Play 重試。")) }
        else if let warning = warnings.first { emit(.notice(warning)) }

        let events = Pipe()
        let observer = try? Child.launch(sdk.adb, ports.adbTarget + [
            "shell", "logcat", "-b", "events", "-T", "1", "-s",
            "configuration_changed:I", "wm_on_resume_called:I"
        ], env: environment, output: events)
        events.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard !handle.availableData.isEmpty, let self else {
                handle.readabilityHandler = nil
                return
            }
            self.lock.withLock { self.needsOrientation = true }
            self.wake.signal()
        }
        defer {
            events.fileHandleForReading.readabilityHandler = nil
            Child.stop(observer)
        }
        var lastAcceleration: String?
        var restarts = 0
        var appliedMute = false
        var appliedMode: VideoPowerMode = .active
        while !stopping {
            try checkChildren()
            if appGraphics?.isRunning == false {
                appGraphics = nil
                emit(.notice("Chrome 與 Play 商店啟動相容功能已停止。"))
            }
            if lock.withLock({ video?.running }) != true {
                guard restarts < 2 else { throw PlayerError("Android 畫面連線中斷，請重新啟動裝置。") }
                restarts += 1
                try attach(connection)
            }
            let (command, shouldMute, readSpace, currentMode) = lock.withLock { () -> (Destination?, Bool, Bool, VideoPowerMode) in
                defer { needsStorageReading = false }
                return (actions.isEmpty ? nil : actions.removeFirst(), muteRequested, needsStorageReading, videoMode)
            }
            if appliedMode != currentMode {
                if guestPower.setPaused(currentMode == .paused, effectiveRefreshRate: plan.effectiveRefreshRate,
                                        shell: { try self.shell($0) }) {
                    appliedMode = currentMode
                } else {
                    emit(.notice("無法切換 Android 休眠狀態，請還原視窗或重新啟動裝置。"))
                }
            }
            if appliedMute != shouldMute {
                appliedMute = shouldMute
                do { try silencer.setMinimized(shouldMute, runADB: { try self.adb($0) }) }
                catch { emit(.notice(error.localizedDescription)) }
            }
            if readSpace { emit(.storage(readStorage())) }
            let syncOrientation = lock.withLock {
                defer { needsOrientation = false }
                return needsOrientation
            }
            if syncOrientation,
               let state = try? shell(["dumpsys window displays | grep -E 'mCurrentAppOrientation=|mCurrentRotation='"], timeout: 2),
               let acceleration = DisplayGeometry.panelAcceleration(state), acceleration != lastAcceleration,
               let response = try? adb(["emu", "sensor", "set", "acceleration", acceleration], timeout: 2),
               response.contains("OK") {
                lastAcceleration = acceleration
            }
            if let command {
                if command == .mute {
                    do { try silencer.toggleMute(runADB: { try self.adb($0) }) }
                    catch { emit(.notice(error.localizedDescription)) }
                } else {
                    if [.louder, .quieter].contains(command) { silencer.relinquishAutomaticRestore() }
                    do { try open(command) }
                    catch { emit(.notice("無法完成操作，請稍後再試。")) }
                }
            }
            let shouldWait = lock.withLock {
                !cancelled &&
                actions.isEmpty &&
                !needsStorageReading &&
                muteRequested == appliedMute &&
                videoMode == currentMode &&
                server?.isRunning == true &&
                emulator?.isRunning == true &&
                video?.running == true
            }
            if shouldWait {
                wake.wait()
            }
        }
    }

    private func attach(_ connection: Connection) throws {
        lock.withLock { video }?.close()
        let shmDir = files.root.appendingPathComponent("Library/Caches/TemporaryItems", isDirectory: true)
        let stream = try VideoLink(url: bridge, env: environment, connection: connection,
                                   profile: profile, screen: plan.screen,
                                   enhancedGraphics: plan.enhancedGraphics,
                                   shmDirectory: shmDir,
                                   onClose: { [weak self] in self?.wake.signal() },
                                   onRawFrame: onRawFrame)
        lock.withLock {
            video = stream
            if videoMode != .active { stream.setMode(videoMode) }
            _ = stream.setBackgroundQoS(backgroundQoSLocked)
        }
        try wait(15, failure: "無法接收 Android 畫面，請檢查 Emulator 版本。") {
            guard stream.running else { throw PlayerError("影像元件已結束，請檢查 Emulator 與程式套件版本。") }
            return stream.hasFrame || lock.withLock { videoMode == .paused }
        }
    }

    private func installHome() throws {
        let digest = SHA256.hash(data: try Data(contentsOf: launcher)).map { String(format: "%02x", $0) }.joined()
        let receipt = files.root.appendingPathComponent("launcher.sha256")
        let current = try? String(contentsOf: receipt, encoding: .utf8)
        let installed = (try? shell(["pm", "path", "com.nyx.launcher"]))?.hasPrefix("package:") == true
        if current != digest || !installed {
            let result = try adb(["install", "-r", launcher.path], timeout: 50)
            guard result.contains("Success") else { throw PlayerError("無法安裝 Nyx 的 Android 桌面。") }
            try PlayerFiles.privateWrite(Data(digest.utf8), to: receipt)
        }
        // Android may still be handing off HOME when boot_completed becomes true.
        // Do not request another role change if our launcher is already the default.
        let selected = try? shell(["cmd", "package", "resolve-activity", "--brief", "-a",
                                   "android.intent.action.MAIN", "-c", "android.intent.category.HOME"])
        if selected?.contains("com.nyx.launcher/") == true { return }
        let result = try shell(["cmd", "package", "set-home-activity", "com.nyx.launcher/.HomeActivity"])
        guard result.contains("Success") else { throw PlayerError("無法設定這台裝置的 Android 桌面。") }
    }

    private func open(_ destination: Destination) throws {
        let result = try shell(destination.command, timeout: 25)
        if destination == .keyboard {
            emit(.notice(result == "1" ? "已開啟螢幕鍵盤，點一下輸入欄位即可使用" : "已關閉螢幕鍵盤"))
        }
        if result.contains("Error:") || result.contains("Exception") ||
            (destination == .play && !result.contains("Status: ok") && !result.contains("Warning: Activity not started")) {
            throw PlayerError("無法開啟 Android 應用程式。")
        }
    }

    private func confirmForeground(_ package: String, message: String) throws {
        // Android can report a successful launch even when the activity dies during onCreate.
        var observed = false
        try wait(15, failure: message) {
            let focus = try? shell(["dumpsys window | grep -m 1 mCurrentFocus"])
            let active = focus?.contains(" " + package + "/") == true
            defer { observed = active }
            return observed && active
        }
    }

    private func startPlay() throws {
        try open(.play)
        var monitor = PlayLaunchMonitor()
        try wait(15, failure: "Google Play 商店沒有開啟。") {
            let focus = try? shell(["dumpsys window | grep -m 1 mCurrentFocus"])
            switch monitor.observe(focus) {
            case .ready: return true
            case .retry:
                try checkChildren()
                try open(.play)
                return false
            case .waiting: return false
            }
        }
    }

    private func readStorage() -> GuestStorage? {
        guard let output = try? shell(["df", "-k", "/sdcard"]) else { return nil }
        return GuestStorage(df: output)
    }

    private func readReport(warnings: [String]) -> GuestReport {
        let info = (try? shell(["getprop ro.build.version.release; getprop ro.product.model"]))?
            .split(whereSeparator: \.isNewline).map(String.init) ?? []
        let sf = (try? shell(["dumpsys SurfaceFlinger | grep -E 'GLES:|activeMode=' | head -4"])) ?? ""
        let lines = sf.components(separatedBy: .newlines)
        let gpu = lines.first { $0.contains("GLES:") } ?? ""
        let display = lines.first { $0.contains("activeMode=") } ?? ""
        let rate = display.components(separatedBy: "vsyncRate=").dropFirst().first?.components(separatedBy: ",").first
        let hwINI = (try? String(contentsOf: files.avd.appendingPathComponent("hardware-qemu.ini"), encoding: .utf8)) ?? ""
        let gpuMode = RendererClassification.parseGPUMode(from: hwINI)
        let classification = RendererClassification.classify(glesLine: gpu, gpuMode: gpuMode)
        var allWarnings = warnings
        if classification.isSoftware {
            allWarnings.append("目前使用 CPU 軟體渲染，CPU 負載與耗電會明顯升高。建議於「效能」開啟 GPU 快速運算並重新開機。")
        }
        return GuestReport(os: info.first ?? "—", model: info.count > 1 ? info[1] : "—",
                           renderer: classification.label, shortRenderer: classification.shortLabel,
                           isSoftwareRenderer: classification.isSoftware,
                           displayMode: rate ?? "—",
                           transportPort: ports.console + 1, storage: readStorage(), warnings: allWarnings)
    }

    private func shutdown() {
        defer { portLease.release() }
        Child.stop(appGraphics)
        appGraphics = nil
        let stream = lock.withLock { () -> VideoLink? in
            shuttingDown = true
            Child.setBackgroundQoS(emulator, enabled: false)
            Child.setBackgroundQoS(server, enabled: false)
            defer { video = nil }
            return video
        }
        _ = stream?.setBackgroundQoS(false)
        stream?.close()
        if verified, emulator?.isRunning == true, server?.isRunning == true,
           let name = try? adb(["emu", "avd", "name"], timeout: 2),
           name.split(whereSeparator: \.isNewline).first == Substring(files.avdName) {
            guestPower.restoreBeforeShutdown(effectiveRefreshRate: plan.effectiveRefreshRate,
                                             shell: { try self.shell($0, timeout: 2) })
            try? silencer.setMinimized(false, runADB: { try self.adb($0) })
            _ = try? adb(["emu", "kill"], timeout: 3)
            let saving = plan.quickBoot && reachedReady && stopping
            let end = ProcessInfo.processInfo.systemUptime + (saving ? 45 : 6)
            while emulator?.isRunning == true, ProcessInfo.processInfo.systemUptime < end {
                Thread.sleep(forTimeInterval: 0.1)
            }
            if saving {
                if let vm = emulator, !vm.isRunning, vm.terminationReason == .exit, vm.terminationStatus == 0,
                   (try? quickBoot?.recordCleanExit()) == true {
                    emit(.notice("快速啟動快照已儲存。"))
                } else {
                    emit(.notice("未能儲存快速啟動快照，下次將冷開機。"))
                }
            }
        }
        Child.stop(emulator, grace: 6)
        if let emulator, !emulator.isRunning, emulator.terminationReason != .exit || emulator.terminationStatus != 0 {
            files.recoverAbandonedEmulator(exitedChild: emulator)
        }
        Child.stop(server)
        lock.withLock {
            emulator = nil
            server = nil
        }
        verified = false
        quickBoot = nil
    }
}
