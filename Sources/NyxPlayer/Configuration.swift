import Foundation
import Darwin

struct PlayerError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Profile: Codable, Equatable {
    static let name = "我的安卓"
    static let brand = Handset.standard.brand
    static let model = Handset.standard.model
    static let modelNumber = Handset.standard.code
    static let width = 2560
    static let height = 1440
    static let density = 360
    static let defaultProfile = Profile()
    var cores = 4
    var memoryGB = 6
    var refreshRate = 60

    var supported: Bool {
        [2, 4, 6, 8].contains(cores) && [4, 6, 8].contains(memoryGB) &&
            [30, 60, 90, 120].contains(refreshRate)
    }
}

struct PlayerFiles {
    let root: URL
    let avdName: String

    init(root: URL, avdName: String = Self.avdName) {
        self.root = root
        self.avdName = avdName
    }

    var profile: URL { root.appendingPathComponent("profile.json") }
    var android: URL { root.appendingPathComponent(".android") }
    var avdHome: URL { android.appendingPathComponent("avd") }
    var avd: URL { avdHome.appendingPathComponent(avdName + ".avd") }
    var discovery: URL { root.appendingPathComponent("Library/Caches/TemporaryItems/avd/running") }
    var mesaShaderCache: URL { root.appendingPathComponent("Library/Caches/mesa-shader-cache", isDirectory: true) }
    var imagePin: URL { root.appendingPathComponent("system-image") }
    static let avdName = "Nyx_Tablet"

    static func validAVDName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#, options: .regularExpression) != nil
    }

    static var local: Self {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // A separately signed integration build must never attach to the regular profile.
        if Bundle.main.bundleIdentifier == "local.nyx.player.qa" {
            return Self(root: Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("QA Device"))
        }
        return Self(root: dir.appendingPathComponent("Nyx Player", isDirectory: true))
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try rejectSymlink(root)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    }

    func loadProfile() -> Profile {
        guard let data = try? Data(contentsOf: profile),
              let stored = try? JSONDecoder().decode(Profile.self, from: data), stored.supported else {
            return .defaultProfile
        }
        return stored
    }

    func save(_ newProfile: Profile) throws {
        guard newProfile.supported else { throw PlayerError("請檢查裝置規格。") }
        try prepare()
        try rejectSymlink(profile)
        try saveDocument(JSONEncoder().encode(newProfile), to: profile)
    }

    func saveDocument(_ data: Data, to destination: URL) throws {
        try prepare()
        let fd = open(root.appendingPathComponent("settings.lock").path,
                      O_RDWR | O_CREAT | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PlayerError("無法鎖定設定，請檢查權限或稍後再試。") }
        defer { close(fd) }
        let staged = root.appendingPathComponent(".settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staged) }
        try Self.privateWrite(data, to: staged)
        guard rename(staged.path, destination.path) == 0 else {
            throw PlayerError("無法儲存設定。請檢查磁碟空間與檔案權限。")
        }
    }

    static func privateWrite(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func rejectSymlink(_ url: URL) throws {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw PlayerError("無法使用指向其他位置的裝置資料夾。")
        }
    }

    /// Emulator 37 leaves a NUL-terminated PID and a discovery record on SIGKILL.
    /// Recover only an unambiguously dead owner of this AVD. A malformed, live,
    /// foreign or inaccessible lock remains authoritative.
    @discardableResult
    func recoverAbandonedEmulator(exitedChild: Process? = nil) -> Bool {
        let lock = avd.appendingPathComponent("hardware-qemu.ini.lock")
        func ownedFile(_ url: URL, limit: Int64) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG &&
                info.st_nlink == 1 && info.st_uid == getuid() && (1...limit).contains(info.st_size)
        }
        guard ownedFile(lock, limit: 12), let bytes = try? Data(contentsOf: lock),
              bytes.last == 0, let pid = Int32(String(decoding: bytes.dropLast(), as: UTF8.self)),
              pid > 1, bytes == Data("\(pid)\0".utf8), kill(pid, 0) == -1, errno == ESRCH else { return false }
        let record = discovery.appendingPathComponent("pid_\(pid).ini")
        var folder = discovery
        while folder.path != root.path {
            guard folder.path != "/", (try? rejectSymlink(folder)) != nil else { return false }
            folder.deleteLastPathComponent()
        }
        var info = stat()
        let hasRecord = lstat(record.path, &info) == 0
        if hasRecord {
            guard ownedFile(record, limit: 65536), let ini = try? String(contentsOf: record, encoding: .utf8),
                  Connection.matchesDevice(discovery: ini, files: self) else { return false }
        } else {
            // QEMU can crash in GPU teardown after removing discovery but before
            // releasing its locks. Only the session that launched it can attest ownership.
            guard errno == ENOENT, let exitedChild, !exitedChild.isRunning,
                  exitedChild.processIdentifier == pid else { return false }
        }
        guard (try? Data(contentsOf: lock)) == bytes, kill(pid, 0) == -1, errno == ESRCH,
              unlink(lock.path) == 0 else { return false }
        if hasRecord { _ = unlink(record.path) }
        let snapshotLock = avd.appendingPathComponent("snapshot.lock.lock")
        if ownedFile(snapshotLock, limit: 12), (try? Data(contentsOf: snapshotLock)) == bytes {
            _ = unlink(snapshotLock.path)
        }
        return true
    }

    /// Called only while this app holds the exclusive lock for its own VM.
    func configure(_ profile: Profile, sdk: AndroidSDK, screen: ScreenSpec = .defaultTablet,
                   fastGPU: Bool = true, refreshRate: Int? = nil, handset: Handset = .standard,
                   enableCellular: Bool = false) throws {
        try handset.validate()
        let effectiveRefreshRate = refreshRate ?? profile.refreshRate
        guard Self.validAVDName(avdName), profile.supported, screen.valid,
              [30, 60, 90, 120].contains(effectiveRefreshRate) else {
            throw PlayerError("裝置規格無效。")
        }
        try prepare()
        for dir in [android, avdHome, avd] {
            try rejectSymlink(dir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        let manager = FileManager.default
        let config = avd.appendingPathComponent("config.ini")
        let pin = try? String(contentsOf: imagePin, encoding: .utf8)
        if let pin, pin != sdk.image {
            throw PlayerError("找不到此裝置原來使用的 Google Play 映像 \(pin)。")
        }
        let contents = try manager.contentsOfDirectory(atPath: avd.path)
        if pin == nil && !contents.isEmpty {
            throw PlayerError("這個位置已有其他裝置資料，已保留原檔並停止啟動。")
        }
        // The SDK deliberately keeps an empty multiinstance.lock after shutdown.
        if contents.contains("hardware-qemu.ini.lock") && !recoverAbandonedEmulator() {
            throw PlayerError("Android 裝置仍在使用中。請等它完全關機後再試。")
        }
        if !fastGPU {
            let library = root.appendingPathComponent("Library", isDirectory: true)
            let caches = library.appendingPathComponent("Caches", isDirectory: true)
            for dir in [library, caches, mesaShaderCache] {
                try rejectSymlink(dir)
                try manager.createDirectory(at: dir, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            }
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mesaShaderCache.path)
        }
        let diskGiB = try diskSizeGiB()
        try Self.privateWrite(Data(sdk.image.utf8), to: imagePin)
        let descriptor = "avd.ini.encoding=UTF-8\npath=\(avd.path)\ntarget=\(sdk.image)\n"
        try Self.privateWrite(Data(descriptor.utf8), to: avdHome.appendingPathComponent(avdName + ".ini"))
        let ini = """
        AvdId=\(avdName)
        PlayStore.enabled=true
        abi.type=arm64-v8a
        avd.ini.displayname=\(avdName == Self.avdName ? "Nyx Tablet" : avdName)
        avd.ini.encoding=UTF-8
        disk.dataPartition.size=\(diskGiB)G
        hw.cpu.arch=arm64
        hw.cpu.ncore=\(profile.cores)
        hw.device.manufacturer=\(handset.brand)
        hw.device.name=\(handset.model)
        hw.gpu.enabled=yes
        hw.gpu.mode=\(fastGPU ? "host" : "lavapipe")
        hw.initialOrientation=\(screen.width >= screen.height ? "landscape" : "portrait")
        hw.keyboard=yes
        hw.lcd.density=\(screen.dpi)
        hw.lcd.height=\(screen.height)
        hw.lcd.width=\(screen.width)
        hw.lcd.vsync=\(effectiveRefreshRate)
        hw.ramSize=\(profile.memoryGB * 1024)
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
        hw.gps=no
        hw.gsmModem=\(enableCellular ? "yes" : "no")
        image.sysdir.1=\(sdk.imagePath)/
        showDeviceFrame=no
        skin.dynamic=yes
        skin.name=\(screen.width)x\(screen.height)
        skin.path=_no_skin
        tag.display=Google Play
        tag.id=google_apis_playstore
        tag.ids=google_apis_playstore
        vm.heapSize=512

        """
        try Self.privateWrite(Data(ini.utf8), to: config)
    }
}

struct SDKReadiness: Equatable {
    let sdkRoot: URL?
    let hasEmulator: Bool
    let hasADB: Bool
    let systemImage: String?
    let pinnedImage: String?

    var isReady: Bool {
        sdkRoot != nil && hasEmulator && hasADB && systemImage != nil &&
            (pinnedImage == nil || pinnedImage == systemImage)
    }

    var displayPath: String {
        let path = (sdkRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Android/sdk")).path
        return path.replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
    }

    var targetImageID: String { pinnedImage ?? "android-37.0" }

    var installCommand: String {
        """
        brew install --cask android-commandlinetools
        export ANDROID_HOME="$HOME/Library/Android/sdk"
        mkdir -p "$ANDROID_HOME"
        sdkmanager --sdk_root="$ANDROID_HOME" \\
          "platform-tools" \\
          "emulator" \\
          "system-images;\(targetImageID);google_apis_playstore;arm64-v8a"
        """
    }
}

struct AndroidSDK: Equatable {
    let root: URL
    let image: String

    var imagePath: String { "system-images/\(image)/google_apis_playstore/arm64-v8a" }
    var adb: URL { root.appendingPathComponent("platform-tools/adb") }
    var emulator: URL { root.appendingPathComponent("emulator/emulator") }

    private static func candidateRoots(_ explicit: [URL]?) -> [URL] {
        if let explicit { return explicit }
        let env = ProcessInfo.processInfo.environment
        let homeSDK = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Android/sdk")
        return [homeSDK] + ["ANDROID_HOME", "ANDROID_SDK_ROOT"].compactMap { key in
            guard let path = env[key], path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    private static func matchesProperties(_ properties: String) -> Bool {
        let lines = Set(properties.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) })
        return lines.contains("SystemImage.TagId=google_apis_playstore") &&
            lines.contains("SystemImage.Abi=arm64-v8a")
    }

    private static func findValidImage(in root: URL, pinned: String?) -> String? {
        let manager = FileManager.default
        let images = root.appendingPathComponent("system-images")
        let names = (try? manager.contentsOfDirectory(atPath: images.path)) ?? []
        for image in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) {
            guard image.range(of: #"^android-[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
                  pinned == nil || pinned == image else { continue }
            let sdk = Self(root: root, image: image)
            let folder = root.appendingPathComponent(sdk.imagePath)
            guard ["system.img", "vendor.img", "ramdisk.img", "kernel-ranchu"].allSatisfy({
                manager.isReadableFile(atPath: folder.appendingPathComponent($0).path)
            }),
            let properties = try? String(contentsOf: folder.appendingPathComponent("source.properties"),
                                         encoding: .utf8),
            matchesProperties(properties) else { continue }
            return image
        }
        return nil
    }

    static func readiness(files: PlayerFiles, roots: [URL]? = nil) -> SDKReadiness {
        let manager = FileManager.default
        let pinned = try? String(contentsOf: files.imagePin, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPin = (pinned?.isEmpty == false) ? pinned : nil
        let candidates = candidateRoots(roots)
        var best: SDKReadiness?
        var bestScore = -1
        for root in candidates {
            var isDir: ObjCBool = false
            let exists = manager.fileExists(atPath: root.path, isDirectory: &isDir) && isDir.boolValue
            let hasADB = manager.isExecutableFile(atPath: root.appendingPathComponent("platform-tools/adb").path)
            let hasEmulator = manager.isExecutableFile(atPath: root.appendingPathComponent("emulator/emulator").path)
            let image = findValidImage(in: root, pinned: normalizedPin)
            let state = SDKReadiness(sdkRoot: exists ? root : nil, hasEmulator: hasEmulator,
                                     hasADB: hasADB, systemImage: image, pinnedImage: normalizedPin)
            if state.isReady { return state }
            let score = (exists ? 1 : 0) + (hasADB ? 2 : 0) + (hasEmulator ? 2 : 0) + (image != nil ? 4 : 0)
            if score > bestScore {
                bestScore = score
                best = state
            }
        }
        return best ?? SDKReadiness(sdkRoot: nil, hasEmulator: false, hasADB: false,
                                    systemImage: nil, pinnedImage: normalizedPin)
    }

    static func locate(files: PlayerFiles, roots: [URL]? = nil) throws -> Self {
        let state = readiness(files: files, roots: roots)
        if state.isReady, let root = state.sdkRoot, let image = state.systemImage {
            return Self(root: root, image: image)
        }
        throw PlayerError("請用 Android Studio 的 SDK Manager 安裝 Android Emulator、Platform-Tools 與 \(state.pinnedImage ?? "Android 37") Google Play ARM 64 v8a 系統映像。")
    }
}

struct Connection {
    let token: String
    let port: Int

    private static func fields(_ discovery: String) -> [String: String] {
        var fields: [String: String] = [:]
        for line in discovery.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { fields[String(pair[0])] = String(pair[1]) }
        }
        return fields
    }

    static func matchesDevice(discovery: String, files: PlayerFiles) -> Bool {
        let fields = fields(discovery)
        guard fields["avd.id"] == files.avdName, let path = fields["avd.dir"] else { return false }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path == files.avd.resolvingSymlinksInPath().path
    }

    init?(discovery: String, files: PlayerFiles, consolePort: Int, grpcPort: Int) {
        let fields = Self.fields(discovery)
        guard Self.matchesDevice(discovery: discovery, files: files),
              fields["port.serial"] == String(consolePort),
              fields["port.adb"] == String(consolePort + 1),
              fields["grpc.port"] == String(grpcPort),
              let secret = fields["grpc.token"], !secret.isEmpty, secret.utf8.count < 16384 else { return nil }
        self.token = secret
        self.port = grpcPort
    }
}
