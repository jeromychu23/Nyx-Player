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
    let imageKind: SystemImageKind
    let rootActive: Bool
    let writableSystem: Bool

    init(os: String, model: String, renderer: String, shortRenderer: String,
         isSoftwareRenderer: Bool, displayMode: String, transportPort: Int,
         storage: GuestStorage?, warnings: [String],
         imageKind: SystemImageKind = .playStore,
         rootActive: Bool = false, writableSystem: Bool = false) {
        self.os = os
        self.model = model
        self.renderer = renderer
        self.shortRenderer = shortRenderer
        self.isSoftwareRenderer = isSoftwareRenderer
        self.displayMode = displayMode
        self.transportPort = transportPort
        self.storage = storage
        self.warnings = warnings
        self.imageKind = imageKind
        self.rootActive = rootActive
        self.writableSystem = writableSystem
    }
}

enum RuntimeEvent {
    case progress(String, Double)
    case ready(GuestReport)
    case storage(GuestStorage?)
    case notice(String)
    case ended(String?)
}

/// A session owns all three child processes. No command discovers or stops other AVDs.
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
    private var actions = [Destination]()
    private var needsStorageReading = false
    private var videoMode: VideoPowerMode = .active
    private var muteRequested = false
    private let silencer = GuestAudioSilencer(enabled: true)
    private var video: VideoLink?
    private var server: Process?
    private var emulator: Process?
    private var verified = false
    private var quickBoot: QuickBootSession?
    private var reachedReady = false
    private var stopping: Bool { lock.withLock { cancelled } }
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
        sdk = try AndroidSDK.locate(files: files, kind: plan.imageKind)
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
                    // The first launch consumed its receipt. Reconfiguring under
                    // the same lease now discards the failed snapshot exactly once.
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

    func setVideoMode(_ mode: VideoPowerMode) {
        let changed = lock.withLock { () -> Bool in
            guard mode != videoMode else { return false }
            videoMode = mode
            video?.setMode(mode)
            return true
        }
        if changed { wake.signal() }
    }

    func setVideoActive(_ active: Bool) {
        setVideoMode(active ? .active : .background)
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
            throw PlayerError("Android 模擬器意外結束。請檢查 \(plan.imageKind.displayName) 系統映像和可用磁碟空間。")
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
        emit(.progress("準備 Android 裝置", 0.08))
        try files.configure(profile, sdk: sdk, screen: plan.screen,
                            fastGPU: plan.guest.fastGPU, refreshRate: plan.effectiveRefreshRate, handset: plan.handset)
        let adbProcess = try Child.launch(sdk.adb, ["-L", "tcp:\(ports.adb)", "server", "nodaemon"],
                                          env: environment)
        server = adbProcess
        try wait(12, failure: "專用 ADB 服務未能啟動。") {
            let args = ["-anP", "-p", String(adbProcess.processIdentifier), "-iTCP:\(ports.adb)", "-sTCP:LISTEN"]
            let bound = try? Child.capture(URL(fileURLWithPath: "/usr/sbin/lsof"), args, env: environment)
            return bound?.contains("127.0.0.1:\(ports.adb) (LISTEN)") == true
        }
        try checkChildren()
        let boot = try QuickBootSession(files: files, sdk: sdk, backend: plan.guest.gpuBackend,
                                        enabled: plan.quickBoot, enableRoot: plan.enableRoot,
                                        writableSystemDisk: plan.writableSystemDisk)
        quickBoot = boot
        switch boot.mode {
        case .disabled: emit(.progress("正在啟動 Android", 0.19))
        case .cold: emit(.progress("正在冷開機並準備快速啟動", 0.19))
        case .restore: emit(.progress("正在載入快速啟動快照", 0.19))
        }
        let allowWritable = plan.imageKind.allowsDeveloperPrivileges && plan.writableSystemDisk
        let vm = try Child.launch(sdk.emulator,
                                  ports.emulatorArguments(profile, avdName: files.avdName,
                                                          fastGPU: plan.guest.fastGPU,
                                                          gpuBackend: plan.guest.gpuBackend,
                                                          refreshRate: plan.effectiveRefreshRate,
                                                          quickBoot: boot.mode,
                                                          writableSystemDisk: allowWritable),
                                  env: environment)
        emulator = vm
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
        if plan.imageKind.supportsPlayStore {
            emit(.progress("檢查 Google Play 服務", 0.62))
            try wait(45, failure: "此映像未啟用 Google Play 商店或 Google Play 服務。請安裝 Google Play ARM 64 映像。") {
                let result = try? shell(["cmd package list packages -e com.android.vending; cmd package list packages -e com.google.android.gms"])
                let packages = Set((result ?? "").split(whereSeparator: \.isNewline).map(String.init))
                return packages.contains("package:com.android.vending") && packages.contains("package:com.google.android.gms")
            }
        } else {
            emit(.progress("檢查開發者映像環境", 0.62))
            try wait(30, failure: "開發者映像未能完成套件服務初始化。") {
                let result = try? shell(["cmd package list packages -e android"])
                return result?.contains("package:android") == true
            }
        }
        try checkChildren()
        emit(.progress("準備平板桌面", 0.76))
        var warnings = [String]()
        if plan.preferADB5555, ports.console != 5554 {
            warnings.append("5554 或 5555 已被使用，ADB 已改用 \(ports.console + 1)。")
        }
        var rootActive = false
        if plan.imageKind.allowsDeveloperPrivileges && plan.enableRoot {
            do {
                _ = try adb(["root"], timeout: 10)
                try wait(15, failure: "ADB Root 重連逾時。") {
                    (try? adb(["get-state"], timeout: 3)) == "device" &&
                        (try? shell(["id", "-u"], timeout: 3)) == "0"
                }
                rootActive = true
            } catch {
                warnings.append("無法啟用 ADB Root，請確認使用非 Play 的 google_apis 開發者映像。")
            }
        }
        do {
            let console = EmulatorConsoleClient(port: ports.console,
                                               tokenFile: files.root.appendingPathComponent(".emulator_console_auth_token"))
            try plan.guest.applyAfterBoot(runADB: { try self.adb($0) }, runConsole: console.send)
        } catch {
            warnings.append(error.localizedDescription)
        }
        if plan.imageKind.supportsPlayStore {
            do { try GuestLoginGraphics.apply(plan.guest, shell: { try self.shell($0) }) }
            catch { warnings.append("無法套用 Google 登入相容設定，請改用 ANGLE + MoltenVK。") }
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
        try confirmForeground("com.nyx.launcher", message: "平板桌面未能啟動。")
        try attach(connection)
        var playNeedsRetry = false
        var playUnsupportedNotice = false
        if destination == .play {
            if plan.imageKind.supportsPlayStore {
                emit(.progress("開啟 Google Play 商店", 0.96))
                do { try startPlay() }
                catch {
                    // A transient Play launch failure should leave a healthy tablet usable.
                    try checkChildren()
                    playNeedsRetry = true
                }
            } else {
                playUnsupportedNotice = true
            }
        } else if destination != .home {
            try open(destination)
        }
        let report = readReport(warnings: warnings, rootActive: rootActive, writableSystem: allowWritable)
        try checkChildren()
        reachedReady = true
        emit(.ready(report))
        if playUnsupportedNotice { emit(.notice("開發者映像不含 Google Play 商店，已開啟 Android 桌面。")) }
        else if playNeedsRetry { emit(.notice("商店未能開啟。請按右上角 Google Play 重試。")) }
        else if let warning = warnings.first { emit(.notice(warning)) }

        var restarts = 0
        var lastMuteRequest = false
        var lastGuestPausedRate = false
        while !stopping {
            try checkChildren()
            if lock.withLock({ video?.running }) != true {
                guard restarts < 2 else { throw PlayerError("Android 畫面連線中斷，請重新啟動裝置。") }
                restarts += 1
                try attach(connection)
            }
            let (command, shouldMute, readSpace, currentMode) = lock.withLock { () -> (Destination?, Bool, Bool, VideoPowerMode) in
                defer { needsStorageReading = false }
                return (actions.isEmpty ? nil : actions.removeFirst(), muteRequested, needsStorageReading, videoMode)
            }
            let wantsPausedRate = (currentMode == .paused) && plan.effectiveRefreshRate > 30
            if lastGuestPausedRate != wantsPausedRate {
                lastGuestPausedRate = wantsPausedRate
                let targetHz = wantsPausedRate ? 30 : plan.effectiveRefreshRate
                _ = try? shell(["settings", "put", "system", "peak_refresh_rate", "\(targetHz).0"])
            }
            if lastMuteRequest != shouldMute {
                lastMuteRequest = shouldMute
                do { try silencer.setMinimized(shouldMute, runADB: { try self.adb($0) }) }
                catch { emit(.notice(error.localizedDescription)) }
            }
            if readSpace { emit(.storage(readStorage())) }
            if let command {
                if [.mute, .louder, .quieter].contains(command) { silencer.relinquishAutomaticRestore() }
                do { try open(command) }
                catch { emit(.notice("無法完成操作，請稍後再試。")) }
            } else {
                // User actions and shutdown wake immediately. Only poll for unexpected child exits.
                _ = wake.wait(timeout: .now() + 0.75)
            }
        }
    }

    private func attach(_ connection: Connection) throws {
        lock.withLock { video }?.close()
        let shmDir = files.root.appendingPathComponent("Library/Caches/TemporaryItems", isDirectory: true)
        let stream = try VideoLink(url: bridge, env: environment, connection: connection,
                                   profile: profile, screen: plan.screen,
                                   enhancedGraphics: plan.enhancedGraphics,
                                   shmDirectory: shmDir, onRawFrame: onRawFrame)
        lock.withLock {
            video = stream
            if videoMode != .active { stream.setMode(videoMode) }
        }
        try wait(15, failure: "無法接收 Android 畫面，請檢查 Emulator 版本。") {
            guard stream.running else { throw PlayerError("影像元件已結束，請檢查 Emulator 與程式套件版本。") }
            // Minimized windows intentionally cancel capture, including during cold boot.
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
            guard result.contains("Success") else { throw PlayerError("無法安裝 Nyx 的平板桌面。") }
            try PlayerFiles.privateWrite(Data(digest.utf8), to: receipt)
        }
        // Android may still be handing off HOME when boot_completed becomes true.
        // Do not request another role change if our launcher is already the default.
        let selected = try? shell(["cmd", "package", "resolve-activity", "--brief", "-a",
                                   "android.intent.action.MAIN", "-c", "android.intent.category.HOME"])
        if selected?.contains("com.nyx.launcher/") == true { return }
        let result = try shell(["cmd", "package", "set-home-activity", "com.nyx.launcher/.HomeActivity"])
        guard result.contains("Success") else { throw PlayerError("無法設定這台平板的 Android 桌面。") }
    }

    private func open(_ destination: Destination) throws {
        if !plan.imageKind.supportsPlayStore {
            switch destination {
            case .play, .search:
                emit(.notice("開發者映像不含 Google Play 商店。"))
                return
            default: break
            }
        }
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

    private func readReport(warnings: [String], rootActive: Bool, writableSystem: Bool) -> GuestReport {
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
                           transportPort: ports.console + 1, storage: readStorage(), warnings: allWarnings,
                           imageKind: plan.imageKind, rootActive: rootActive, writableSystem: writableSystem)
    }

    private func shutdown() {
        defer { portLease.release() }
        let stream = lock.withLock { () -> VideoLink? in
            defer { video = nil }
            return video
        }
        stream?.close()
        if verified, emulator?.isRunning == true, server?.isRunning == true,
           let name = try? adb(["emu", "avd", "name"], timeout: 2),
           name.split(whereSeparator: \.isNewline).first == Substring(files.avdName) {
            _ = try? shell(["settings", "put", "system", "peak_refresh_rate", "\(plan.effectiveRefreshRate).0"], timeout: 2)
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
        emulator = nil
        server = nil
        verified = false
        quickBoot = nil
    }
}
