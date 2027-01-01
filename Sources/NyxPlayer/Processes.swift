import Foundation
import Darwin
import CryptoKit

/// A kernel lock is released even when the manager crashes. The SDK's own lock files are untouched.
final class DeviceLock {
    private let fd: Int32

    init(_ files: PlayerFiles) throws {
        try files.prepare()
        fd = open(files.root.appendingPathComponent("session.lock").path,
                  O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if fd < 0 { throw PlayerError("已有另一個 Nyx Player 正在使用這台裝置。") }
    }

    deinit { close(fd) }
}

/// A receipt authorizes one restore only. A crash, a failed save, or a boot with
/// snapshots disabled must never roll a newer userdata image back to older RAM.
struct QuickBootSession {
    enum Mode { case disabled, cold, restore }
    let mode: Mode
    private let files: PlayerFiles
    private let signature: Data
    private let oldMetadata: String?

    /// Called under DeviceLock, after configure() verified the AVD and SDK lock.
    init(files: PlayerFiles, sdk: AndroidSDK, backend: PerformancePreferences.GPUBackend,
         enabled: Bool) throws {
        self.files = files
        let receipt = files.root.appendingPathComponent("quick-boot.receipt")
        let manager = FileManager.default
        try files.rejectSymlink(receipt)
        let managed = manager.fileExists(atPath: receipt.path)
        if managed {
            var info = stat()
            guard lstat(receipt.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_nlink == 1, info.st_size <= 1024 else {
                throw PlayerError("無法確認快速啟動記錄，已保留原檔。")
            }
        }
        guard enabled || managed else {
            mode = .disabled
            signature = Data()
            oldMetadata = nil
            return
        }
        let snapshots = files.avd.appendingPathComponent("snapshots")
        let snapshot = snapshots.appendingPathComponent("default_boot")
        try files.rejectSymlink(snapshots)
        try files.rejectSymlink(snapshot)
        var config = try Data(contentsOf: files.avd.appendingPathComponent("config.ini"))
        config.append(contentsOf: backend.rawValue.utf8)
        for folder in ["emulator", sdk.imagePath] {
            let properties = sdk.root.appendingPathComponent(folder + "/source.properties")
            if let version = try? Data(contentsOf: properties) { config.append(version) }
        }
        signature = Data(SHA256.hash(data: config))
        oldMetadata = Self.stamp(snapshot.appendingPathComponent("snapshot.pb"))
        let expected = Self.receipt(files, signature: signature)
        let previous = managed ? try? Data(contentsOf: receipt) : nil
        if enabled {
            // Invalidate before the process can write to disk, including during restore.
            try PlayerFiles.privateWrite(Data(), to: receipt)
        } else {
            try manager.removeItem(at: receipt)
        }
        if enabled, let expected, expected == previous {
            mode = .restore
        } else {
            // Keep named snapshots, all base images and every userdata overlay intact.
            if manager.fileExists(atPath: snapshot.path) { try manager.removeItem(at: snapshot) }
            mode = enabled ? .cold : .disabled
        }
    }

    /// Never read gigabytes of VM memory just to test for a new autosave.
    private static func stamp(_ url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0 else { return nil }
        return "\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
    }

    private static func receipt(_ files: PlayerFiles, signature: Data) -> Data? {
        let snapshot = files.avd.appendingPathComponent("snapshots/default_boot")
        guard let meta = stamp(snapshot.appendingPathComponent("snapshot.pb")),
              let ram = stamp(snapshot.appendingPathComponent("ram.bin")) ?? stamp(snapshot.appendingPathComponent("ram.img")),
              let disk = stamp(files.userdataOverlay) else { return nil }
        return signature + Data("\(meta)|\(ram)|\(disk)".utf8)
    }

    /// Only a requested, clean exit after Android was ready can issue a fresh receipt.
    func recordCleanExit() throws -> Bool {
        guard mode != .disabled,
              Self.stamp(files.avd.appendingPathComponent("snapshots/default_boot/snapshot.pb")) != oldMetadata,
              let data = Self.receipt(files, signature: signature) else { return false }
        try PlayerFiles.privateWrite(data, to: files.root.appendingPathComponent("quick-boot.receipt"))
        return true
    }
}

/// Process-wide reservation token preventing concurrent Runtime instances in the same app
/// from picking the same console, ADB, or gRPC ports before child processes bind them.
final class PortLease {
    let endpoints: Endpoints
    private var released = false

    fileprivate init(_ endpoints: Endpoints) { self.endpoints = endpoints }

    func release() {
        Endpoints.release(self)
    }

    fileprivate func markReleased() -> Bool {
        if released { return false }
        released = true
        return true
    }

    deinit { release() }
}

struct Endpoints: Equatable {
    let console: Int
    let adb: Int
    let grpc: Int
    var serial: String { "emulator-\(console)" }

    private static let portLock = NSLock()
    private static var inUseConsoles = Set<Int>()
    private static var inUseEphemeral = Set<Int>()

    fileprivate static func release(_ lease: PortLease) {
        portLock.withLock {
            guard lease.markReleased() else { return }
            inUseConsoles.remove(lease.endpoints.console)
            inUseEphemeral.remove(lease.endpoints.adb)
            inUseEphemeral.remove(lease.endpoints.grpc)
        }
    }

    static func reserve(preferADB5555: Bool = false) throws -> PortLease {
        try portLock.withLock {
            let endpoints = try allocate(preferADB5555: preferADB5555,
                                         excludingConsoles: inUseConsoles,
                                         excludingEphemeral: inUseEphemeral)
            inUseConsoles.insert(endpoints.console)
            inUseEphemeral.insert(endpoints.adb)
            inUseEphemeral.insert(endpoints.grpc)
            return PortLease(endpoints)
        }
    }

    static func available(preferADB5555: Bool = false) throws -> Self {
        try portLock.withLock {
            try allocate(preferADB5555: preferADB5555,
                         excludingConsoles: inUseConsoles,
                         excludingEphemeral: inUseEphemeral)
        }
    }

    private static func allocate(preferADB5555: Bool,
                                 excludingConsoles: Set<Int>,
                                 excludingEphemeral: Set<Int>) throws -> Self {
        var sockets = [Int32]()
        defer { sockets.forEach { close($0) } }
        func reserveSocket(_ port: Int) -> Int? {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            sockets.append(fd)
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            address.sin_port = UInt16(port).bigEndian
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let ok = withUnsafeMutablePointer(to: &address) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
                }
            }
            return ok ? Int(UInt16(bigEndian: address.sin_port)) : nil
        }
        func reserveDistinctEphemeral(notIn taken: Set<Int>) -> Int? {
            for _ in 0..<24 {
                guard let port = reserveSocket(0) else { return nil }
                if !taken.contains(port) { return port }
            }
            return nil
        }
        // 5555 is the emulator transport paired with console 5554. The server stays private.
        let candidates = (preferADB5555 ? [5554] : []) + Array(stride(from: 5584, through: 5556, by: -2))
        for base in candidates where !excludingConsoles.contains(base) {
            if reserveSocket(base) != nil, reserveSocket(base + 1) != nil,
               let adb = reserveDistinctEphemeral(notIn: excludingEphemeral),
               let grpc = reserveDistinctEphemeral(notIn: excludingEphemeral.union([adb])) {
                return Self(console: base, adb: adb, grpc: grpc)
            }
        }
        throw PlayerError("找不到可用的 Android 連線埠，請先關閉未使用的模擬器。")
    }

    static func softwareRenderThreads(guestCores: Int, fastGPU: Bool,
                                      hostCPUs: Int = ProcessInfo.processInfo.activeProcessorCount) -> Int {
        if fastGPU { return max(1, min(guestCores, 4)) }
        let hostBudget = max(1, hostCPUs - 2)
        let target = max(guestCores, hostCPUs / 2)
        return max(1, min(hostBudget, target, 8))
    }

    func environment(files: PlayerFiles, sdk: AndroidSDK,
                     cores: Int = Profile.defaultProfile.cores, fastGPU: Bool = true,
                     gpuBackend: PerformancePreferences.GPUBackend = .metalGame,
                     hostCPUs: Int = ProcessInfo.processInfo.activeProcessorCount) -> [String: String] {
        var env = [
            "HOME": files.root.path, "LANG": "en_US.UTF-8",
            "PATH": sdk.adb.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": NSTemporaryDirectory(),
            "ANDROID_SDK_ROOT": sdk.root.path, "ANDROID_HOME": sdk.root.path,
            "ANDROID_USER_HOME": files.android.path, "ANDROID_EMULATOR_HOME": files.android.path,
            "ANDROID_AVD_HOME": files.avdHome.path, "ANDROID_ADB_SERVER_PORT": String(adb),
            "ADB_SERVER_SOCKET": "tcp:\(adb)", "ADB_MDNS": "0", "ADB_MDNS_AUTO_CONNECT": "0",
            "ADB_USB": "0", "ADB_LOCAL_TRANSPORT_MAX_PORT": "5553",
            "LP_NUM_THREADS": String(Self.softwareRenderThreads(guestCores: cores, fastGPU: fastGPU, hostCPUs: hostCPUs))
        ]
        if fastGPU {
            switch gpuBackend {
            case .metalGame, .metalMoltenAngle:
                // Use MoltenVK by default: KosmicKrisp causes magenta texture corruption and
                // VK_ERROR_DEVICE_LOST host aborts under Chromium Vulkan workloads.
                env["ANDROID_EMU_VK_SELECT_ICD"] = "moltenvk"
            case .metalKosmicAngle:
                break
            }
        } else {
            env["GALLIVM_PERF"] = "brilinear,rho_approx"
            env["MESA_SHADER_CACHE_DIR"] = files.mesaShaderCache.path
        }
        return env
    }

    func emulatorArguments(_ profile: Profile, avdName: String = PlayerFiles.avdName,
                           fastGPU: Bool = true,
                           gpuBackend: PerformancePreferences.GPUBackend = .metalGame,
                           refreshRate: Int? = nil, quickBoot: QuickBootSession.Mode = .disabled) -> [String] {
        let vsync = refreshRate ?? profile.refreshRate
        var args = [
            "-avd", avdName, "-no-window", "-no-boot-anim", "-no-metrics",
            "-port", String(console), "-grpc", String(grpc), "-grpc-use-token",
            "-cores", String(profile.cores), "-memory", String(profile.memoryGB * 1024),
            "-gpu", fastGPU ? "host" : "lavapipe"
        ]
        switch quickBoot {
        case .disabled: args.append("-no-snapshot")
        case .cold: args.append("-no-snapshot-load")
        case .restore: args.append("-force-snapshot-load")
        }
        // SDK 37 disables Vulkan snapshots by default, including on Metal hosts.
        if quickBoot != .disabled { args += ["-feature", "VulkanSnapshots"] }
        if fastGPU {
            switch gpuBackend {
            case .metalGame:
                // Native Apple Metal OpenGL ES 3.0 for games/apps + MoltenVK Vulkan (avoiding KosmicKrisp device-lost crashes).
                args += ["-feature", "-GuestAngle", "-feature", "Vulkan"]
            case .metalMoltenAngle:
                // ANGLE over MoltenVK: supports Google Sign-In WebView without experimental KosmicKrisp.
                args += ["-feature", "GuestAngle", "-feature", "Vulkan"]
            case .metalKosmicAngle:
                args += ["-feature", "GuestAngle", "-feature", "Vulkan", "-feature", "-GLPipeChecksum"]
            }
        } else {
            args += ["-feature", "GuestAngle", "-feature", "Vulkan"]
        }
        args += ["-vsync-rate", String(vsync)]
        return args
    }

    var adbTarget: [String] {
        ["-H", "127.0.0.1", "-P", String(adb), "-s", serial]
    }
}

enum Child {
    static func launch(_ url: URL, _ args: [String], env: [String: String],
                       input: Pipe? = nil, output: Pipe? = nil) throws -> Process {
        let child = Process()
        child.executableURL = url
        child.arguments = args
        child.environment = env
        child.standardInput = input ?? FileHandle.nullDevice
        child.standardOutput = output ?? FileHandle.nullDevice
        // Emulator logs contain device identifiers. Do not persist or forward them.
        child.standardError = FileHandle.nullDevice
        try child.run()
        return child
    }

    static func stop(_ child: Process?, grace: TimeInterval = 3) {
        guard let child, child.isRunning else { return }
        child.terminate()
        let deadline = ProcessInfo.processInfo.systemUptime + grace
        while child.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.06)
        }
        if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        child.waitUntilExit()
    }

    static func capture(_ url: URL, _ args: [String], env: [String: String], timeout: Double = 6) throws -> String {
        let pipe = Pipe()
        let child = try launch(url, args, env: env, output: pipe)
        let watchdog = DispatchWorkItem { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw PlayerError("Android 指令沒有完成，請稍後重試。") }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Used only during cold start, while manual navigation is still disabled.
struct PlayLaunchMonitor {
    enum Decision: Equatable { case waiting, retry, ready }
    private var storeSamples = 0
    private var storeBecameActive: TimeInterval?
    private var homeSamples = 0
    private var retried = false

    mutating func observe(_ focus: String?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Decision {
        let focus = focus ?? ""
        let isHome = focus.contains(" com.nyx.launcher/") ||
            focus.contains(" com.google.android.apps.nexuslauncher/")
        if focus.contains(" com.android.vending/") {
            storeSamples += 1
            if storeBecameActive == nil { storeBecameActive = now }
        } else {
            storeSamples = 0
            storeBecameActive = nil
        }
        homeSamples = isHome ? homeSamples + 1 : 0
        // On cold boot Android can briefly focus Play before completing a pending HOME transition.
        if let start = storeBecameActive, storeSamples >= 3, now - start >= 2.0 { return .ready }
        // Never bring Play over a sign-in screen, consent dialog or other app.
        if homeSamples >= 4 && !retried {
            retried = true
            return .retry
        }
        return .waiting
    }
}

enum Destination: Equatable {
    case play, home, accounts, search(String), recent, mute, louder, quieter, back, keyboard

    // Only forward the package ID. Never hand a pasted URL or referrer to the guest shell.
    private static func playURI(_ query: String) -> String {
        if query.utf8.count <= 4096, let url = URLComponents(string: query),
           url.scheme?.lowercased() == "https", url.host?.lowercased() == "play.google.com",
           url.user == nil, url.password == nil, url.port == nil, url.path == "/store/apps/details",
           let ids = url.queryItems?.filter({ $0.name == "id" }), ids.count == 1,
           let id = ids.first?.value, id.utf8.count <= 255,
           id.wholeMatch(of: #/[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+/#) != nil {
            return "market://details?id=\(id)"
        }
        let encoded = String(query.prefix(180)).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return "market://search?q=\(encoded)"
    }

    var command: [String] {
        switch self {
        case .play:
            return ["am", "start", "-W", "-a", "android.intent.action.MAIN",
                    "-c", "android.intent.category.LAUNCHER", "-p", "com.android.vending"]
        case .home: return ["input", "keyevent", "KEYCODE_HOME"]
        case .accounts: return ["am", "start", "-a", "android.settings.SYNC_SETTINGS"]
        case .recent: return ["input", "keyevent", "KEYCODE_APP_SWITCH"]
        case .back: return ["input", "keyevent", "KEYCODE_BACK"]
        case .mute: return ["input", "keyevent", "KEYCODE_VOLUME_MUTE"]
        case .louder: return ["input", "keyevent", "KEYCODE_VOLUME_UP"]
        case .quieter: return ["input", "keyevent", "KEYCODE_VOLUME_DOWN"]
        case .keyboard:
            return ["if [ \"$(settings get secure show_ime_with_hard_keyboard)\" = 1 ]; then v=0; else v=1; fi; settings put secure show_ime_with_hard_keyboard $v; echo $v"]
        case let .search(query):
            return ["am", "start", "-a", "android.intent.action.VIEW", "-d",
                    "'\(Self.playURI(query))'", "-p", "com.android.vending"]
        }
    }
}
