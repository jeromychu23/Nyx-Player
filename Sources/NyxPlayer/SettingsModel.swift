import Foundation

enum SettingsTab: String, CaseIterable, Codable {
    case device = "裝置", display = "顯示", performance = "效能"
    case data = "數據", developer = "開發者", global = "全域"

    var symbol: String {
        switch self {
        case .device: return "iphone"
        case .display: return "display"
        case .performance: return "cpu"
        case .data: return "server.rack"
        case .developer: return "chevron.left.forwardslash.chevron.right"
        case .global: return "slider.horizontal.3"
        }
    }

    var height: CGFloat {
        switch self {
        case .device: return 472
        case .display: return 505
        case .performance: return 666
        case .data: return 466
        case .developer: return 496
        case .global: return 430
        }
    }
}

struct Handset: Equatable, Hashable {
    let brand: String
    let model: String
    let code: String

    static let standard = Self(brand: "OnePlus", model: "Ace 3", code: "PJE110")
    static let presets = [
        standard, Self(brand: "OnePlus", model: "12", code: "PJD110"),
        Self(brand: "Samsung", model: "Galaxy S24", code: "SM-S9210"),
        Self(brand: "Samsung", model: "Galaxy S24 Ultra", code: "SM-S9280")
    ]
    var name: String { "\(brand) \(model)" }

    func validate() throws {
        // These values enter both config.ini and a single-quoted Android shell argument.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_.+()/"))
        guard [brand, model, code].allSatisfy({ value in
            !value.isEmpty && value.count <= 64 && value == value.trimmingCharacters(in: .whitespaces) &&
                value.unicodeScalars.allSatisfy(allowed.contains)
        }) else { throw PlayerError("品牌、型號與入網型號限 1 至 64 個字母、數字或常用型號符號。") }
        for known in Self.presets {
            let sameModel = brand.caseInsensitiveCompare(known.brand) == .orderedSame &&
                model.caseInsensitiveCompare(known.model) == .orderedSame
            guard sameModel == (code.caseInsensitiveCompare(known.code) == .orderedSame) else {
                throw PlayerError("品牌、型號與入網型號不符。\(known.name) 對應 \(known.code)。")
            }
        }
    }
}

struct DevicePreferences: Codable, Equatable {
    enum ModelSource: String, Codable, CaseIterable { case preset = "預設型號", custom = "自訂型號" }
    enum GPU: String, Codable, CaseIterable { case medium = "中配", custom = "自訂" }
    var name = Profile.name
    var source = ModelSource.preset
    var presetCode: String? // Absent in early v1 documents.
    var customBrand = Profile.brand
    var customModel = Profile.model
    var customCode = Profile.modelNumber
    var phone = ""
    var gpu = GPU.medium
    var customGPU = Profile.gpu
    var handset: Handset {
        if source == .custom { return Handset(brand: customBrand, model: customModel, code: customCode) }
        return Handset.presets.first { $0.code == presetCode } ?? .standard
    }
    var brand: String { handset.brand }
    var model: String { handset.model }
    var code: String { handset.code }
    var gpuLabel: String { gpu == .medium ? Profile.gpu : customGPU }
}

struct ScreenSpec: Codable, Equatable, Hashable {
    var width: Int
    var height: Int
    var dpi: Int
    init(_ width: Int, _ height: Int, _ dpi: Int) {
        self.width = width; self.height = height; self.dpi = dpi
    }
    static let defaultTablet = ScreenSpec(Profile.width, Profile.height, Profile.density)
    static let tablets = [ScreenSpec(3840, 2160, 540), .defaultTablet,
                          ScreenSpec(1920, 1080, 280), ScreenSpec(1600, 900, 240)]
    static let phones = [ScreenSpec(2160, 3840, 720), ScreenSpec(1440, 2560, 480),
                         ScreenSpec(1080, 1920, 360), ScreenSpec(900, 1600, 300)]
    var dimensions: String { "\(width) × \(height)" }
    var valid: Bool { (320...4096).contains(width) && (320...4096).contains(height) && (120...960).contains(dpi) }
}

struct DisplayPreferences: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case tablet = "平板", phone = "智慧型手機", custom = "自訂"
        var symbol: String { self == .tablet ? "ipad.landscape" : self == .phone ? "iphone" : "square.and.pencil" }
    }
    var kind = Kind.tablet
    var tablet: ScreenSpec = .defaultTablet
    var phone = ScreenSpec.phones[1]
    var custom: ScreenSpec = .defaultTablet
    var showFPS = false
    var autoRotate = true
    var enhancedGraphics = false
    var selection: ScreenSpec {
        switch kind {
        case .tablet: return tablet
        case .phone: return phone
        case .custom: return custom
        }
    }
}

struct PerformancePreferences: Codable, Equatable {
    enum Level: String, CaseIterable, Codable { case balanced = "均衡", custom = "自訂" }
    enum GPUBackend: String, CaseIterable, Codable {
        case metalGame = "Metal + MoltenVK（遊戲穩定）"
        case metalMoltenAngle = "ANGLE + MoltenVK（登入相容）"
        case metalKosmicAngle = "ANGLE + KosmicKrisp（ES 3.1）"

        var shortTitle: String {
            switch self {
            case .metalGame: return "Metal + MoltenVK"
            case .metalMoltenAngle: return "ANGLE + MoltenVK"
            case .metalKosmicAngle: return "ANGLE + KosmicKrisp"
            }
        }
    }
    var level = Level.balanced
    var fastGPU = true
    var gpuBackend = GPUBackend.metalGame
    var throttleInBackground = true
    var muteWhenMinimized = false
    var quickBoot = false

    init(level: Level = .balanced, fastGPU: Bool = true, gpuBackend: GPUBackend = .metalGame,
         throttleInBackground: Bool = true, muteWhenMinimized: Bool = false, quickBoot: Bool = false) {
        self.level = level
        self.fastGPU = fastGPU
        self.gpuBackend = gpuBackend
        self.throttleInBackground = throttleInBackground
        self.muteWhenMinimized = muteWhenMinimized
        self.quickBoot = quickBoot
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = try c.decodeIfPresent(Level.self, forKey: .level) ?? .balanced
        fastGPU = try c.decodeIfPresent(Bool.self, forKey: .fastGPU) ?? true
        gpuBackend = try c.decodeIfPresent(GPUBackend.self, forKey: .gpuBackend) ?? .metalGame
        throttleInBackground = try c.decodeIfPresent(Bool.self, forKey: .throttleInBackground) ?? true
        muteWhenMinimized = try c.decodeIfPresent(Bool.self, forKey: .muteWhenMinimized) ?? false
        quickBoot = try c.decodeIfPresent(Bool.self, forKey: .quickBoot) ?? false
    }
}

struct DeveloperPreferences: Codable, Equatable {
    enum Cutout: String, Codable, CaseIterable {
        case none = "無瀏海", corner = "角落瀏海", centered = "中央瀏海"
    }
    enum SystemDisk: String, Codable { case readOnly, writable }
    var requestRoot = false
    var systemDisk = SystemDisk.readOnly
    var cutout = Cutout.none
    var preferADB5555 = true
}

struct GlobalPreferences: Codable, Equatable {
    enum ExitPolicy: String, Codable, CaseIterable { case direct = "直接退出", confirm = "彈跳窗確認" }
    var customDirectory: String?
    var bossKey = false
    var customCursor = false
    var preventAppNap = false
    var exitPolicy = ExitPolicy.confirm
}

/// The editable document expresses user intent. Only the allowlisted runtimePlan can reach the emulator.
struct PlayerSettings: Codable, Equatable {
    var version = 1
    var imageKind = SystemImageKind.playStore
    var device = DevicePreferences()
    var display = DisplayPreferences()
    var performance = PerformancePreferences()
    var developer = DeveloperPreferences()
    var global = GlobalPreferences()
    var profile = Profile.defaultProfile

    init(profile: Profile = .defaultProfile, imageKind: SystemImageKind = .playStore) {
        self.imageKind = imageKind
        self.profile = profile
        if profile.cores != 4 || profile.memoryGB != 6 { performance.level = .custom }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        imageKind = try c.decodeIfPresent(SystemImageKind.self, forKey: .imageKind) ?? .playStore
        device = try c.decode(DevicePreferences.self, forKey: .device)
        display = try c.decode(DisplayPreferences.self, forKey: .display)
        performance = try c.decode(PerformancePreferences.self, forKey: .performance)
        developer = try c.decode(DeveloperPreferences.self, forKey: .developer)
        global = try c.decode(GlobalPreferences.self, forKey: .global)
        profile = try c.decode(Profile.self, forKey: .profile)
    }

    mutating func selectLevel(_ level: PerformancePreferences.Level) {
        performance.level = level
        if level == .balanced { profile.cores = 4; profile.memoryGB = 6 }
    }

    func validate() throws {
        func checked(_ value: String, max: Int = 64) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            value.count <= max && value.rangeOfCharacter(from: .controlCharacters) == nil
        }
        guard version == 1, profile.supported,
              performance.level != .balanced || (profile.cores == 4 && profile.memoryGB == 6) else {
            throw PlayerError("請檢查效能設定與版本。均衡配置需要 4 核與 6 GB。")
        }
        guard checked(device.name, max: 32) else { throw PlayerError("裝置名稱需為 1 至 32 個字元。") }
        if let code = device.presetCode, !Handset.presets.contains(where: { $0.code == code }) {
            throw PlayerError("找不到預設手機型號，請檢查設定檔版本。")
        }
        try device.handset.validate()
        guard checked(device.gpuLabel) else { throw PlayerError("GPU 名稱不可空白或超過 64 個字元。") }
        guard device.phone.count <= 32, device.phone.allSatisfy({ "0123456789+ -()".contains($0) }) else {
            throw PlayerError("請檢查手機號碼的格式。")
        }
        guard ScreenSpec.tablets.contains(display.tablet), ScreenSpec.phones.contains(display.phone),
              display.custom.valid else {
            throw PlayerError("自訂寬高需介於 320 到 4096，DPI 需介於 120 到 960。")
        }
        if let path = global.customDirectory, !path.hasPrefix("/") || !checked(path, max: 4096) {
            throw PlayerError("請選擇有效的本機目錄。")
        }
        if !imageKind.allowsDeveloperPrivileges {
            guard !developer.requestRoot, developer.systemDisk == .readOnly else {
                throw PlayerError("Google Play 映像僅支援未取得 Root 的唯讀系統磁碟。")
            }
        }
    }

    var runtimePlan: RuntimePlan {
        get throws {
            try validate()
            let guest = try GuestFeaturePlan(phoneNumber: device.phone, cutout: developer.cutout,
                                             muteWhenMinimized: performance.muteWhenMinimized,
                                             fastGPU: performance.fastGPU,
                                             gpuBackend: performance.gpuBackend)
            let enableRoot = imageKind.allowsDeveloperPrivileges && developer.requestRoot
            let writableSystem = imageKind.allowsDeveloperPrivileges && developer.systemDisk == .writable
            return try RuntimePlan(profile: profile, handset: device.handset, screen: display.selection, guest: guest,
                                   preferADB5555: developer.preferADB5555,
                                   enhancedGraphics: display.enhancedGraphics, quickBoot: performance.quickBoot,
                                   imageKind: imageKind, enableRoot: enableRoot,
                                   writableSystemDisk: writableSystem)
        }
    }

    func exportMuMu(imei: String) throws -> Data {
        try validate()
        let base = try profile.muMuProfile(imei: imei)
        var fields = try JSONSerialization.jsonObject(with: base) as? [String: Any] ?? [:]
        let screen = display.selection
        fields["vmName"] = device.name
        fields["phonePropBrand"] = device.brand
        fields["phonePropModel"] = device.model
        fields["phonePropMiit"] = device.code
        fields["gpuPropModel"] = device.gpuLabel
        if device.gpu == .custom { fields.removeValue(forKey: "gpuPropType") }
        fields["framebufferWidth"] = screen.width
        fields["framebufferHeight"] = screen.height
        fields["framebufferDPI"] = screen.dpi
        fields["fpsShowEnable"] = display.showFPS
        return try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
    }
}

struct RuntimePlan: Equatable, CustomStringConvertible {
    let profile: Profile
    let handset: Handset
    let screen: ScreenSpec
    let guest: GuestFeaturePlan
    let preferADB5555: Bool
    let enhancedGraphics: Bool
    let quickBoot: Bool
    let imageKind: SystemImageKind
    let enableRoot: Bool
    let writableSystemDisk: Bool

    init(profile: Profile, handset: Handset, screen: ScreenSpec, guest: GuestFeaturePlan,
         preferADB5555: Bool, enhancedGraphics: Bool, quickBoot: Bool,
         imageKind: SystemImageKind = .playStore,
         enableRoot: Bool = false, writableSystemDisk: Bool = false) throws {
        if !imageKind.allowsDeveloperPrivileges && (enableRoot || writableSystemDisk) {
            throw PlayerError("Google Play 映像嚴格禁止 Root 權限或可寫系統磁碟。")
        }
        self.profile = profile
        self.handset = handset
        self.screen = screen
        self.guest = guest
        self.preferADB5555 = preferADB5555
        self.enhancedGraphics = enhancedGraphics
        self.quickBoot = quickBoot
        self.imageKind = imageKind
        self.enableRoot = imageKind.allowsDeveloperPrivileges && enableRoot
        self.writableSystemDisk = imageKind.allowsDeveloperPrivileges && writableSystemDisk
    }

    /// Align guest VSync with the host capture budget to avoid redundant guest rendering.
    var effectiveRefreshRate: Int {
        enhancedGraphics ? profile.refreshRate : min(profile.refreshRate, 60)
    }

    var graphicsSummary: String {
        let capture = VideoLink.captureSize(screen: screen, enhancedGraphics: enhancedGraphics)
        let renderer = guest.fastGPU ? guest.gpuBackend.shortTitle : "軟體相容模式"
        return "\(renderer) · 擷取 \(capture.width) × \(capture.height) · 上限 \(effectiveRefreshRate) FPS"
    }

    var description: String {
        "\(profile.cores) vCPU, \(screen.dimensions)@\(effectiveRefreshRate)Hz, \(guest.emulatorGPU), \(imageKind.rawValue)"
    }
}

enum SettingsFeature: String, CaseIterable {
    enum Support: String, Codable {
        case live = "已接上", reboot = "下次開機", profileOnly = "僅設定檔"
        case locked = "未開放"
    }

    case name, model, imei, generateIMEI, phone, gpu
    case screen, otherScreens, showFPS, autoRotate, enhancedGraphics, graphicsGuide
    case resources, fastGPU, refreshRate, throttleInBackground, muteWhenMinimized, quickBoot
    case diskUsage, compactDisk, revealStorage
    case root, systemDisk, cutout, preferADB5555
    case customDirectory, bossKey, customCursor, preventAppNap, exitPolicy

    var support: Support { support(for: .playStore) }

    func support(for imageKind: SystemImageKind) -> Support {
        switch self {
        case .name, .diskUsage, .revealStorage, .exitPolicy, .showFPS, .autoRotate, .throttleInBackground,
             .muteWhenMinimized, .bossKey, .customCursor, .preventAppNap, .customDirectory,
             .compactDisk, .generateIMEI, .graphicsGuide: return .live
        case .resources, .refreshRate, .screen, .otherScreens, .enhancedGraphics, .fastGPU, .phone,
             .cutout, .preferADB5555, .model, .quickBoot: return .reboot
        case .imei, .gpu: return .profileOnly
        case .root, .systemDisk: return imageKind.allowsDeveloperPrivileges ? .reboot : .locked
        }
    }
}

enum SettingsAction: String, CaseIterable {
    case regenerateIMEI, showGraphicsGuide, compactDisk, revealStorage, chooseDirectory

    var feature: SettingsFeature {
        switch self {
        case .regenerateIMEI: return .generateIMEI
        case .showGraphicsGuide: return .graphicsGuide
        case .compactDisk: return .compactDisk
        case .revealStorage: return .revealStorage
        case .chooseDirectory: return .customDirectory
        }
    }
}

protocol SettingsBackend {
    func loadSettings() throws -> PlayerSettings
    func saveSettings(_ settings: PlayerSettings, imei: String) throws
    func allocatedDeviceBytes() throws -> Int64
}

extension PlayerFiles: SettingsBackend {
    var settingsURL: URL { root.appendingPathComponent("settings-v1.private.json") }

    func loadSettings() throws -> PlayerSettings {
        try rejectSymlink(root)
        try rejectSymlink(settingsURL)
        guard FileManager.default.fileExists(atPath: settingsURL.path) else {
            try rejectSymlink(profile)
            guard FileManager.default.fileExists(atPath: profile.path) else { return PlayerSettings() }
            let legacy = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: profile))
            let migrated = PlayerSettings(profile: legacy)
            try migrated.validate()
            return migrated
        }
        let settings = try JSONDecoder().decode(PlayerSettings.self, from: Data(contentsOf: settingsURL))
        try settings.validate()
        return settings
    }

    func saveSettings(_ settings: PlayerSettings, imei: String) throws {
        try settings.validate()
        try prepare()
        _ = try loadSettings() // Never replace an unreadable or newer schema with defaults.
        try saveDocument(JSONEncoder().encode(settings), to: settingsURL, imei: imei)
    }

    func allocatedDeviceBytes() throws -> Int64 {
        let manager = FileManager.default
        for directory in [root, android, avdHome, avd] { try rejectSymlink(directory) }
        guard manager.fileExists(atPath: avd.path) else { return 0 }
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .totalFileAllocatedSizeKey,
                                         .fileAllocatedSizeKey]
        guard let iterator = manager.enumerator(at: avd, includingPropertiesForKeys: Array(keys)) else {
            throw PlayerError("無法讀取裝置磁碟資訊。")
        }
        var bytes: Int64 = 0
        for case let file as URL in iterator {
            let values = try file.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true { iterator.skipDescendants(); continue }
            if values.isRegularFile == true {
                bytes += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
            }
        }
        return bytes
    }
}
