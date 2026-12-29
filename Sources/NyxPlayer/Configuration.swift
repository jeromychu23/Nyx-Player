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
    static let gpu = "Adreno (TM) 640"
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

    static let imeiHint = "IMEI 需為 15 位數字並通過 Luhn 校驗，或留空。"

    static func hasIMEIDigits(_ value: String) -> Bool {
        value.utf8.count == 15 && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func checkDigit(_ digits: Substring) -> Int {
        var sum = 0
        for (index, byte) in digits.utf8.enumerated() {
            let value = Int(byte - 48) * (index.isMultiple(of: 2) ? 1 : 2)
            sum += value / 10 + value % 10
        }
        return (10 - sum % 10) % 10
    }

    static func validIMEI(_ value: String) -> Bool {
        hasIMEIDigits(value) && value.last?.wholeNumberValue == checkDigit(value.dropLast())
    }

    static func generateIMEI(replacing current: String, confirm: () -> Bool) -> String {
        guard current.isEmpty || confirm() else { return current }
        var digits = "00"
        for _ in 0..<12 { digits += String(Int.random(in: 0...9)) }
        return digits + String(checkDigit(digits[...]))
    }

    static func masked(_ imei: String) -> String {
        validIMEI(imei) ? "•••••••••••" + imei.suffix(4) : "未設定"
    }

    func muMuProfile(imei: String) throws -> Data {
        guard supported, Self.validIMEI(imei) else {
            throw PlayerError("匯出需要通過 Luhn 校驗的 15 位數 IMEI。")
        }
        let fields: [String: Any] = [
            "vmName": "Nyx Android", "vmCpuCount": cores, "vmMemoryOfMB": memoryGB * 1024,
            "framebufferWidth": Self.width, "framebufferHeight": Self.height,
            "framebufferDPI": Self.density, "maxFpsLimit": refreshRate,
            "phonePropBrand": Self.brand, "phonePropModel": Self.model,
            "phonePropMiit": Self.modelNumber, "phonePropIMEI": imei,
            "gpuPropType": 1, "gpuPropModel": Self.gpu
        ]
        return try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
    }
}

enum SystemImageKind: String, Codable, CaseIterable, Equatable {
    case playStore = "google_apis_playstore"
    case developer = "google_apis"

    var tagId: String { rawValue }
    var tagDisplay: String { self == .playStore ? "Google Play" : "Google APIs" }
    var displayName: String { self == .playStore ? "Google Play" : "開發者（Google APIs）" }
    var shortBadge: String { self == .playStore ? "Google Play" : "開發者" }
    var supportsPlayStore: Bool { self == .playStore }
    var allowsDeveloperPrivileges: Bool { self == .developer }
}

struct PlayerFiles {
    let root: URL
    let avdName: String
    let identifierStore: any IdentifierStore

    init(root: URL, avdName: String = Self.avdName, identifierStore: (any IdentifierStore)? = nil) {
        self.root = root
        self.avdName = avdName
        self.identifierStore = identifierStore ?? KeychainIdentifier(account: root.standardizedFileURL.path)
    }

    var profile: URL { root.appendingPathComponent("profile.json") }
    var identifier: URL { root.appendingPathComponent("imei.private") }
    var android: URL { root.appendingPathComponent(".android") }
    var avdHome: URL { android.appendingPathComponent("avd") }
    var avd: URL { avdHome.appendingPathComponent(avdName + ".avd") }
    var discovery: URL { root.appendingPathComponent("Library/Caches/TemporaryItems/avd/running") }
    var imagePin: URL { root.appendingPathComponent("system-image") }
    var imageKindPin: URL { root.appendingPathComponent("system-image-kind") }
    static let avdName = "Nyx_Tablet"

    static func validAVDName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#, options: .regularExpression) != nil
    }

    func pinnedImageKind() throws -> SystemImageKind? {
        try rejectSymlink(imageKindPin)
        try rejectSymlink(imagePin)
        let manager = FileManager.default
        if manager.fileExists(atPath: imageKindPin.path) {
            let raw = try String(contentsOf: imageKindPin, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let kind = SystemImageKind(rawValue: raw) else {
                throw PlayerError("無法識別裝置的系統映像類型，已保留原檔。")
            }
            return kind
        }
        // Legacy devices without system-image-kind are unconditionally Google Play.
        if manager.fileExists(atPath: imagePin.path) { return .playStore }
        return nil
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

    func save(_ newProfile: Profile, imei: String) throws {
        guard newProfile.supported else { throw PlayerError("請檢查裝置規格。") }
        try prepare()
        try rejectSymlink(profile)
        try saveDocument(JSONEncoder().encode(newProfile), to: profile, imei: imei)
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
                   fastGPU: Bool = true, refreshRate: Int? = nil, handset: Handset = .standard) throws {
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
        if let pinnedKind = try pinnedImageKind(), pinnedKind != sdk.kind {
            throw PlayerError("此裝置已綁定「\(pinnedKind.displayName)」映像，不可切換為「\(sdk.kind.displayName)」。請另行建立新裝置。")
        }
        let pin = try? String(contentsOf: imagePin, encoding: .utf8)
        if let pin, pin != sdk.image {
            throw PlayerError("找不到此裝置原來使用的 \(sdk.kind.displayName) 映像 \(pin)。")
        }
        let contents = try manager.contentsOfDirectory(atPath: avd.path)
        if pin == nil && !contents.isEmpty {
            throw PlayerError("這個位置已有其他裝置資料，已保留原檔並停止啟動。")
        }
        // The SDK deliberately keeps an empty multiinstance.lock after shutdown.
        if contents.contains("hardware-qemu.ini.lock") && !recoverAbandonedEmulator() {
            throw PlayerError("Android 裝置仍在使用中。請等它完全關機後再試。")
        }
        let diskGiB = try diskSizeGiB()
        try Self.privateWrite(Data(sdk.image.utf8), to: imagePin)
        try Self.privateWrite(Data(sdk.kind.rawValue.utf8), to: imageKindPin)
        let descriptor = "avd.ini.encoding=UTF-8\npath=\(avd.path)\ntarget=\(sdk.image)\n"
        try Self.privateWrite(Data(descriptor.utf8), to: avdHome.appendingPathComponent(avdName + ".ini"))
        let ini = """
        AvdId=\(avdName)
        PlayStore.enabled=\(sdk.kind.supportsPlayStore ? "true" : "false")
        abi.type=arm64-v8a
        avd.ini.displayname=\(avdName == Self.avdName ? "Nyx Tablet" : avdName)
        avd.ini.encoding=UTF-8
        disk.dataPartition.size=\(diskGiB)G
        hw.cpu.arch=arm64
        hw.cpu.ncore=\(profile.cores)
        hw.device.manufacturer=\(handset.brand)
        hw.device.name=\(handset.model)
        hw.gpu.enabled=yes
        hw.gpu.mode=\(fastGPU ? "host" : "auto")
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
        image.sysdir.1=\(sdk.imagePath)/
        showDeviceFrame=no
        skin.dynamic=yes
        skin.name=\(screen.width)x\(screen.height)
        skin.path=_no_skin
        tag.display=\(sdk.kind.tagDisplay)
        tag.id=\(sdk.kind.tagId)
        tag.ids=\(sdk.kind.tagId)
        vm.heapSize=512

        """
        try Self.privateWrite(Data(ini.utf8), to: config)
    }
}

struct AndroidSDK: Equatable {
    let root: URL
    let image: String
    let kind: SystemImageKind

    init(root: URL, image: String, kind: SystemImageKind = .playStore) {
        self.root = root
        self.image = image
        self.kind = kind
    }

    var imagePath: String { "system-images/\(image)/\(kind.tagId)/arm64-v8a" }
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

    private static func matchesProperties(_ properties: String, kind: SystemImageKind) -> Bool {
        let lines = Set(properties.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) })
        return lines.contains("SystemImage.TagId=\(kind.tagId)") &&
            lines.contains("SystemImage.Abi=arm64-v8a")
    }

    static func availableKinds(roots: [URL]? = nil) -> Set<SystemImageKind> {
        let manager = FileManager.default
        var found = Set<SystemImageKind>()
        for root in candidateRoots(roots) {
            let images = root.appendingPathComponent("system-images")
            let names = (try? manager.contentsOfDirectory(atPath: images.path)) ?? []
            for kind in SystemImageKind.allCases where !found.contains(kind) {
                for image in names {
                    guard image.range(of: #"^android-[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil else { continue }
                    let sdk = Self(root: root, image: image, kind: kind)
                    let folder = root.appendingPathComponent(sdk.imagePath)
                    guard manager.isExecutableFile(atPath: sdk.emulator.path),
                          manager.isExecutableFile(atPath: sdk.adb.path),
                          ["system.img", "vendor.img", "ramdisk.img", "kernel-ranchu"].allSatisfy({
                              manager.isReadableFile(atPath: folder.appendingPathComponent($0).path)
                          }),
                          let properties = try? String(contentsOf: folder.appendingPathComponent("source.properties"),
                                                       encoding: .utf8),
                          matchesProperties(properties, kind: kind) else { continue }
                    found.insert(kind)
                    break
                }
            }
        }
        return found
    }

    static func locate(files: PlayerFiles, kind: SystemImageKind = .playStore, roots: [URL]? = nil) throws -> Self {
        let manager = FileManager.default
        if let pinnedKind = try files.pinnedImageKind(), pinnedKind != kind {
            throw PlayerError("此裝置已綁定「\(pinnedKind.displayName)」映像，不可改用「\(kind.displayName)」啟動。")
        }
        let pinned = try? String(contentsOf: files.imagePin, encoding: .utf8)
        for root in candidateRoots(roots) {
            let images = root.appendingPathComponent("system-images")
            let names = (try? manager.contentsOfDirectory(atPath: images.path)) ?? []
            for image in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) {
                guard image.range(of: #"^android-[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
                      pinned == nil || pinned == image else { continue }
                let sdk = Self(root: root, image: image, kind: kind)
                let folder = root.appendingPathComponent(sdk.imagePath)
                guard manager.isExecutableFile(atPath: sdk.emulator.path),
                      manager.isExecutableFile(atPath: sdk.adb.path),
                      ["system.img", "vendor.img", "ramdisk.img", "kernel-ranchu"].allSatisfy({
                          manager.isReadableFile(atPath: folder.appendingPathComponent($0).path)
                      }),
                      let properties = try? String(contentsOf: folder.appendingPathComponent("source.properties"),
                                                   encoding: .utf8),
                      matchesProperties(properties, kind: kind) else { continue }
                return sdk
            }
        }
        let imageLabel = kind == .playStore ? "Google Play ARM 64 v8a" : "Google APIs ARM 64 v8a（非 Play 開發者映像）"
        throw PlayerError("請用 Android Studio 的 SDK Manager 安裝 Android Emulator、Platform-Tools 與 \(pinned ?? "Android 37") \(imageLabel) 系統映像。")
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
