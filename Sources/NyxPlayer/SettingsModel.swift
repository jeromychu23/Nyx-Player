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
        case .developer: return 296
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
    var name = Profile.name
    var source = ModelSource.preset
    var presetCode: String?
    var customBrand = Profile.brand
    var customModel = Profile.model
    var customCode = Profile.modelNumber
    var phone = ""
    var handset: Handset {
        if source == .custom { return Handset(brand: customBrand, model: customModel, code: customCode) }
        return Handset.presets.first { $0.code == presetCode } ?? .standard
    }
    var brand: String { handset.brand }
    var model: String { handset.model }
    var code: String { handset.code }
}

struct ScreenSpec: Codable, Equatable, Hashable {
    var width: Int
    var height: Int
    var dpi: Int
    init(_ width: Int, _ height: Int, _ dpi: Int) {
        self.width = width; self.height = height; self.dpi = dpi
    }
    static let defaultTablet = ScreenSpec(Profile.width, Profile.height, Profile.density)
    static let standardMaxLongestEdge = 1600
    static let softwareMaxLongestEdge = 1280
    static let tablets = [ScreenSpec(3840, 2160, 540), .defaultTablet,
                          ScreenSpec(1920, 1080, 280), ScreenSpec(1600, 900, 240)]
    static let android15Phone = ScreenSpec(900, 1600, 400)
    static let phones = [ScreenSpec(2160, 3840, 720), ScreenSpec(1440, 2560, 480),
                         ScreenSpec(1080, 1920, 360), ScreenSpec(900, 1600, 300),
                         android15Phone]
    var dimensions: String { "\(width) × \(height)" }
    var valid: Bool { (320...4096).contains(width) && (320...4096).contains(height) && (120...960).contains(dpi) }

    func scaled(maxLongestEdge: Int, alignment: Int = 16) -> ScreenSpec {
        let longest = max(width, height)
        guard longest > maxLongestEdge else { return self }
        let scale = Double(maxLongestEdge) / Double(longest)
        let step = max(1, alignment)
        func aligned(_ value: Int) -> Int {
            let rounded = Int((Double(value) * scale / Double(step)).rounded()) * step
            return max(320, min(4096, rounded))
        }
        let scaledWidth = width >= height ? maxLongestEdge : aligned(width)
        let scaledHeight = height >= width ? maxLongestEdge : aligned(height)
        let scaledDPI = max(120, min(960, Int((Double(dpi) * scale).rounded())))
        return ScreenSpec(scaledWidth, scaledHeight, scaledDPI)
    }
}

enum DeviceFormFactor: String, CaseIterable, Equatable {
    case tablet = "平板", phone = "手機"

    var symbol: String { self == .tablet ? "ipad.landscape" : "iphone" }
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
    var formFactor: DeviceFormFactor? {
        switch kind {
        case .tablet: return .tablet
        case .phone: return .phone
        case .custom: return nil
        }
    }
    mutating func selectFormFactor(_ mode: DeviceFormFactor) {
        kind = mode == .tablet ? .tablet : .phone
    }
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

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            if value == "Metal + KosmicKrisp（遊戲穩定）" {
                self = .metalGame
            } else if let matched = Self(rawValue: value) {
                self = matched
            } else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "Unknown GPUBackend: \(value)"))
            }
        }
    }
    var level = Level.balanced
    var fastGPU = true
    var gpuBackend = GPUBackend.metalGame
    var moltenAppCompatibility = false
    var throttleInBackground = true
    var muteWhenMinimized = false
    var quickBoot = true

    init(level: Level = .balanced, fastGPU: Bool = true, gpuBackend: GPUBackend = .metalGame,
         moltenAppCompatibility: Bool = false, throttleInBackground: Bool = true,
         muteWhenMinimized: Bool = false, quickBoot: Bool = true) {
        self.level = level
        self.fastGPU = fastGPU
        self.gpuBackend = gpuBackend
        self.moltenAppCompatibility = moltenAppCompatibility
        self.throttleInBackground = throttleInBackground
        self.muteWhenMinimized = muteWhenMinimized
        self.quickBoot = quickBoot
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        level = try c.decodeIfPresent(Level.self, forKey: .level) ?? .balanced
        fastGPU = try c.decodeIfPresent(Bool.self, forKey: .fastGPU) ?? true
        gpuBackend = try c.decodeIfPresent(GPUBackend.self, forKey: .gpuBackend) ?? .metalGame
        moltenAppCompatibility = try c.decodeIfPresent(Bool.self, forKey: .moltenAppCompatibility) ?? false
        throttleInBackground = try c.decodeIfPresent(Bool.self, forKey: .throttleInBackground) ?? true
        muteWhenMinimized = try c.decodeIfPresent(Bool.self, forKey: .muteWhenMinimized) ?? false
        quickBoot = try c.decodeIfPresent(Bool.self, forKey: .quickBoot) ?? false
    }
}

struct DeveloperPreferences: Codable, Equatable {
    enum Cutout: String, Codable, CaseIterable {
        case none = "無瀏海", corner = "角落瀏海", centered = "中央瀏海"
    }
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

struct PlayerSettings: Codable, Equatable {
    var version = 1
    var device = DevicePreferences()
    var display = DisplayPreferences()
    var performance = PerformancePreferences()
    var developer = DeveloperPreferences()
    var global = GlobalPreferences()
    var profile = Profile.defaultProfile

    init(profile: Profile = .defaultProfile) {
        self.profile = profile
        if profile.cores != 4 || profile.memoryGB != 6 { performance.level = .custom }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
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
    }

    var runtimePlan: RuntimePlan {
        get throws {
            try validate()
            let guest = try GuestFeaturePlan(phoneNumber: device.phone, cutout: developer.cutout,
                                             muteWhenMinimized: performance.muteWhenMinimized,
                                             fastGPU: performance.fastGPU,
                                             gpuBackend: performance.gpuBackend, moltenAppCompatibility: performance.moltenAppCompatibility)
            let effectiveScreen: ScreenSpec
            if display.enhancedGraphics {
                effectiveScreen = display.selection
            } else if guest.fastGPU {
                effectiveScreen = display.selection.scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge,
                                                           alignment: 4)
            } else {
                effectiveScreen = display.selection.scaled(maxLongestEdge: ScreenSpec.softwareMaxLongestEdge)
            }
            return RuntimePlan(profile: profile, handset: device.handset, screen: effectiveScreen, guest: guest,
                               preferADB5555: developer.preferADB5555,
                               enhancedGraphics: display.enhancedGraphics, quickBoot: performance.quickBoot)
        }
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

    var effectiveRefreshRate: Int {
        guest.fastGPU && enhancedGraphics ? profile.refreshRate : min(profile.refreshRate, 60)
    }

    var graphicsSummary: String {
        let capture = VideoLink.captureSize(screen: screen, enhancedGraphics: enhancedGraphics)
        let renderer = guest.fastGPU ? guest.gpuBackend.shortTitle : "Lavapipe（CPU 軟體）"
        return "\(renderer) · 擷取 \(capture.width) × \(capture.height) · 上限 \(effectiveRefreshRate) FPS"
    }

    var description: String {
        "\(profile.cores) vCPU, \(screen.dimensions)@\(effectiveRefreshRate)Hz, \(guest.emulatorGPU)"
    }
}

enum SettingsFeature: String, CaseIterable {
    enum Support: String, Codable {
        case live = "已接上", reboot = "下次開機"
    }

    case name, formFactor, model, phone
    case screen, otherScreens, showFPS, autoRotate, enhancedGraphics, graphicsGuide
    case resources, fastGPU, moltenAppCompatibility, refreshRate, throttleInBackground, muteWhenMinimized, quickBoot
    case diskUsage, compactDisk, revealStorage
    case cutout, preferADB5555
    case customDirectory, bossKey, customCursor, preventAppNap, exitPolicy

    var support: Support {
        switch self {
        case .name, .diskUsage, .revealStorage, .exitPolicy, .showFPS, .autoRotate, .throttleInBackground,
             .muteWhenMinimized, .bossKey, .customCursor, .preventAppNap, .customDirectory,
             .compactDisk, .graphicsGuide: return .live
        case .formFactor, .resources, .refreshRate, .screen, .otherScreens, .enhancedGraphics, .fastGPU, .phone,
             .cutout, .preferADB5555, .model, .quickBoot, .moltenAppCompatibility: return .reboot
        }
    }
}

enum SettingsAction: String, CaseIterable {
    case showGraphicsGuide, compactDisk, revealStorage, chooseDirectory

    var feature: SettingsFeature {
        switch self {
        case .showGraphicsGuide: return .graphicsGuide
        case .compactDisk: return .compactDisk
        case .revealStorage: return .revealStorage
        case .chooseDirectory: return .customDirectory
        }
    }
}

protocol SettingsBackend {
    func loadSettings() throws -> PlayerSettings
    func saveSettings(_ settings: PlayerSettings) throws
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

    private func verifyExistingSettingsReadable() throws {
        _ = try loadSettings()
    }

    func saveSettings(_ settings: PlayerSettings) throws {
        try settings.validate()
        try prepare()
        try verifyExistingSettingsReadable()
        try saveDocument(JSONEncoder().encode(settings), to: settingsURL)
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
