import Foundation
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class SettingsModelTests: XCTestCase {
    func testSettingsTypesAndDefaultsMatchSixPanels() {
        XCTAssertEqual(SettingsTab.allCases,
                       [.device, .display, .performance, .data, .developer, .global])
        XCTAssertTrue(SettingsTab.allCases.allSatisfy { !$0.symbol.isEmpty && $0.height > 0 })

        let settings = PlayerSettings()
        XCTAssertEqual(settings.version, 1)
        XCTAssertEqual(settings.device.name, Profile.name)
        XCTAssertEqual(settings.device.source, .preset)
        XCTAssertEqual(settings.device.brand, Profile.brand)
        XCTAssertEqual(settings.device.model, Profile.model)
        XCTAssertEqual(settings.device.code, Profile.modelNumber)
        XCTAssertEqual(settings.display.kind, .tablet)
        XCTAssertEqual(settings.display.selection, .defaultTablet)
        XCTAssertFalse(settings.display.showFPS)
        XCTAssertTrue(settings.display.autoRotate)
        XCTAssertEqual(settings.performance.level, .balanced)
        XCTAssertTrue(settings.performance.fastGPU)
        XCTAssertEqual(settings.performance.gpuBackend, .metalGame)
        XCTAssertTrue(settings.performance.throttleInBackground)
        XCTAssertTrue(settings.performance.quickBoot)
        XCTAssertTrue(PerformancePreferences().quickBoot)
        XCTAssertEqual(settings.developer.cutout, .none)
        XCTAssertTrue(settings.developer.preferADB5555)
        XCTAssertEqual(settings.global.exitPolicy, .confirm)
    }

    func testComputedSelectionsAndBalancedLevel() {
        var settings = PlayerSettings()
        settings.device.source = .custom
        settings.device.customBrand = "Test Brand"
        settings.device.customModel = "Test Model"
        settings.device.customCode = "TEST100"
        XCTAssertEqual(settings.device.brand, "Test Brand")
        XCTAssertEqual(settings.device.model, "Test Model")
        XCTAssertEqual(settings.device.code, "TEST100")

        settings.display.kind = .phone
        XCTAssertEqual(settings.display.selection, settings.display.phone)
        settings.display.kind = .custom
        settings.display.custom = ScreenSpec(2048, 1536, 320)
        XCTAssertEqual(settings.display.selection, ScreenSpec(2048, 1536, 320))

        settings.profile.cores = 8
        settings.profile.memoryGB = 8
        settings.selectLevel(.balanced)
        XCTAssertEqual(settings.profile.cores, 4)
        XCTAssertEqual(settings.profile.memoryGB, 6)
        settings.selectLevel(.custom)
        XCTAssertEqual(settings.performance.level, .custom)
    }

    func testDeviceFormFactorProjectionSyncsDisplayKindAndDecodesLegacyV1JSON() throws {
        var settings = PlayerSettings()
        XCTAssertEqual(DeviceFormFactor.allCases, [.tablet, .phone])
        XCTAssertEqual(DeviceFormFactor.tablet.symbol, "ipad.landscape")
        XCTAssertEqual(DeviceFormFactor.phone.symbol, "iphone")
        XCTAssertEqual(settings.display.kind, .tablet)
        XCTAssertEqual(settings.display.formFactor, .tablet)
        let defaultScreen = try settings.runtimePlan.screen
        XCTAssertTrue(defaultScreen.width > defaultScreen.height)

        settings.display.selectFormFactor(.phone)
        XCTAssertEqual(settings.display.kind, .phone)
        XCTAssertEqual(settings.display.formFactor, .phone)
        let phoneScreen = try settings.runtimePlan.screen
        XCTAssertTrue(phoneScreen.height > phoneScreen.width)
        XCTAssertEqual(phoneScreen, ScreenSpec(900, 1600, 300))

        settings.display.kind = .custom
        XCTAssertNil(settings.display.formFactor)
        settings.display.selectFormFactor(.tablet)
        XCTAssertEqual(settings.display.kind, .tablet)
        XCTAssertEqual(settings.display.formFactor, .tablet)
        let tabletScreen = try settings.runtimePlan.screen
        XCTAssertTrue(tabletScreen.width > tabletScreen.height)
        XCTAssertEqual(tabletScreen, ScreenSpec(1600, 900, 225))

        let encoded = try JSONEncoder().encode(settings)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil((json["device"] as? [String: Any])?["formFactor"])
        if var display = json["display"] as? [String: Any] {
            XCTAssertNil(display["formFactor"])
            display["kind"] = DisplayPreferences.Kind.phone.rawValue
            json["display"] = display
        }
        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(PlayerSettings.self, from: legacyData)
        XCTAssertEqual(decoded.display.kind, .phone)
        XCTAssertEqual(decoded.display.formFactor, .phone)
        let decodedScreen = try decoded.runtimePlan.screen
        XCTAssertTrue(decodedScreen.height > decodedScreen.width)
    }

    func testLegacyProfileMigratesWhenSettingsDocumentIsAbsent() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root)
        var legacy = Profile.defaultProfile
        legacy.cores = 8
        legacy.memoryGB = 8
        legacy.refreshRate = 90
        try files.save(legacy)

        let migrated = try files.loadSettings()
        XCTAssertEqual(migrated.profile, legacy)
        XCTAssertEqual(migrated.performance.level, .custom)
        XCTAssertEqual(migrated.version, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.settingsURL.path))
    }

    func testCorruptLegacyProfileCannotBeLoadedOrOverwrittenWithDefaults() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root)
        try files.prepare()
        let corruptLegacy = Data(#"{"cores":"broken","unknown":true}"#.utf8)
        try PlayerFiles.privateWrite(corruptLegacy, to: files.profile)

        XCTAssertThrowsError(try files.loadSettings())
        XCTAssertThrowsError(try files.saveSettings(PlayerSettings()))
        XCTAssertEqual(try Data(contentsOf: files.profile), corruptLegacy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.settingsURL.path))
    }

    func testSettingsSaveLoadRoundTripAndPrivatePermissions() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root)
        var settings = PlayerSettings()
        settings.device.name = "測試安卓"
        settings.device.phone = "+44 20 1234 5678"
        settings.display.showFPS = true
        settings.performance.fastGPU = true
        settings.performance.quickBoot = true
        XCTAssertTrue(try settings.runtimePlan.quickBoot)
        let legacy = try JSONDecoder().decode(PerformancePreferences.self, from: Data("{}".utf8))
        XCTAssertFalse(legacy.quickBoot)
        settings.developer.cutout = .centered
        settings.global.bossKey = true
        settings.global.exitPolicy = .direct
        try files.saveSettings(settings)

        XCTAssertEqual(try files.loadSettings(), settings)
        let mode = try XCTUnwrap((try FileManager.default.attributesOfItem(
            atPath: files.settingsURL.path)[.posixPermissions] as? NSNumber)?.intValue)
        XCTAssertEqual(mode & 0o777, 0o600)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: files.settingsURL)) as? [String: Any])
        json["imageKind"] = "google_apis_playstore"
        if var dev = json["developer"] as? [String: Any] {
            dev["requestRoot"] = true
            dev["systemDisk"] = "writable"
            json["developer"] = dev
        }
        if var device = json["device"] as? [String: Any] {
            device["gpu"] = "中配"
            device["customGPU"] = "Adreno (TM) 640"
            json["device"] = device
        }
        try PlayerFiles.privateWrite(JSONSerialization.data(withJSONObject: json), to: files.settingsURL)
        XCTAssertEqual(try files.loadSettings(), settings)
    }

    func testSettingsRejectSymlinkAndDoNotReplaceUnreadableSchema() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        try files.prepare()
        let external = root.appendingPathComponent("external.json")
        try Data("{}".utf8).write(to: external)
        try FileManager.default.createSymbolicLink(at: files.settingsURL,
                                                    withDestinationURL: external)
        XCTAssertThrowsError(try files.loadSettings())
        XCTAssertThrowsError(try files.saveSettings(PlayerSettings()))
        XCTAssertEqual(try String(contentsOf: external, encoding: .utf8), "{}")
    }

    func testDanglingSettingsSymlinkIsRejected() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let missingSettingsTarget = root.appendingPathComponent("missing-settings.json")
        let settingsFiles = PlayerFiles(root: root.appendingPathComponent("settings-player"))
        try settingsFiles.prepare()
        try FileManager.default.createSymbolicLink(
            at: settingsFiles.settingsURL, withDestinationURL: missingSettingsTarget)
        XCTAssertThrowsError(try settingsFiles.loadSettings())
        XCTAssertThrowsError(try settingsFiles.saveSettings(PlayerSettings()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingSettingsTarget.path))
    }

    func testUnreadableOrNewerSettingsArePreserved() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root)
        try files.prepare()
        let futureDocument = Data(#"{"version":2,"future":"keep-me"}"#.utf8)
        try PlayerFiles.privateWrite(futureDocument, to: files.settingsURL)

        XCTAssertThrowsError(try files.saveSettings(PlayerSettings()))
        XCTAssertEqual(try Data(contentsOf: files.settingsURL), futureDocument)
    }

    func testRuntimePlanExcludesReservedPreferences() throws {
        var settings = PlayerSettings()
        settings.device.name = "Runtime Name"
        settings.device.phone = "+44 1234"
        settings.device.source = .custom
        settings.device.customBrand = "Reserved Brand"
        settings.device.customModel = "Reserved Model"
        settings.device.customCode = "TEST123"
        settings.display.kind = .custom
        settings.display.custom = ScreenSpec(1920, 1200, 240)
        settings.display.showFPS = true
        settings.developer.cutout = .corner
        settings.developer.preferADB5555 = false
        settings.global.customDirectory = "/private/reserved"
        settings.global.exitPolicy = .direct

        let plan = try settings.runtimePlan
        XCTAssertEqual(plan.profile, settings.profile)
        XCTAssertEqual(plan.effectiveRefreshRate, 60)
        XCTAssertEqual(plan.screen, ScreenSpec(1600, 1000, 200))
        var highRate = settings
        highRate.profile.refreshRate = 120
        highRate.display.enhancedGraphics = false
        XCTAssertEqual(try highRate.runtimePlan.effectiveRefreshRate, 60)
        XCTAssertEqual(try highRate.runtimePlan.screen, ScreenSpec(1600, 1000, 200))
        highRate.display.enhancedGraphics = true
        XCTAssertEqual(try highRate.runtimePlan.effectiveRefreshRate, 120)
        XCTAssertEqual(try highRate.runtimePlan.screen, ScreenSpec(1920, 1200, 240))
        XCTAssertEqual(plan.guest.cutout, .corner)
        XCTAssertFalse(plan.preferADB5555)
        XCTAssertEqual(plan.guest.phoneNumber, "441234")
        XCTAssertEqual(plan.handset.name, "Reserved Brand Reserved Model")
        XCTAssertFalse(String(describing: plan).contains("Reserved Brand"))
        XCTAssertFalse(String(describing: plan).contains("+44 1234"))
        XCTAssertFalse(String(describing: plan).contains("/private/reserved"))
    }

    func testHandsetPresetsCustomValidationAndAVD() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        let files = PlayerFiles(root: root.appendingPathComponent("Device"))
        var settings = PlayerSettings()
        XCTAssertTrue(Handset.presets.count >= 4)
        XCTAssertEqual(Set(Handset.presets.map(\.code)).count, Handset.presets.count)
        for handset in Handset.presets {
            settings.device.presetCode = handset.code
            let plan = try settings.runtimePlan
            XCTAssertEqual(plan.handset, handset)
            try files.configure(plan.profile, sdk: sdk, handset: plan.handset)
            let config = try String(contentsOf: files.avd.appendingPathComponent("config.ini"), encoding: .utf8)
            XCTAssertTrue(config.contains("hw.device.manufacturer=\(handset.brand)\n"))
            XCTAssertTrue(config.contains("hw.device.name=\(handset.model)\n"))
        }
        settings.device.presetCode = "unknown"
        XCTAssertThrowsError(try settings.validate())
        settings.device.presetCode = nil
        settings.device.source = .custom
        settings.device.customCode = "SM-S9280"
        XCTAssertThrowsError(try settings.validate())
        settings.device.customCode = "other"
        XCTAssertThrowsError(try settings.validate())
        settings.device.customBrand = "Example"
        settings.device.customModel = "Alpha 2"
        XCTAssertEqual(try settings.runtimePlan.handset.name, "Example Alpha 2")
        for invalid in ["\n", "A'B", "$model", "name=value", "A;B"] {
            settings.device.customModel = invalid
            XCTAssertThrowsError(try settings.validate())
        }
    }

    func testMoltenAppCompatibilityRequiresOptInAndTheMatchingBackend() throws {
        let legacy = try JSONDecoder().decode(PerformancePreferences.self, from: Data("{}".utf8))
        XCTAssertFalse(legacy.moltenAppCompatibility)
        var settings = PlayerSettings()
        settings.performance.gpuBackend = .metalMoltenAngle
        XCTAssertFalse(try settings.runtimePlan.guest.moltenAppCompatibility)
        settings.performance.moltenAppCompatibility = true
        let saved = try JSONEncoder().encode(settings.performance)
        XCTAssertEqual(try JSONDecoder().decode(PerformancePreferences.self, from: saved), settings.performance)
        for backend in PerformancePreferences.GPUBackend.allCases {
            settings.performance.gpuBackend = backend
            for fast in [true, false] {
                settings.performance.fastGPU = fast
                XCTAssertEqual(try settings.runtimePlan.guest.moltenAppCompatibility,
                               fast && backend == .metalMoltenAngle)
            }
        }
    }

    func testGraphicsGuideUsesEffectiveCaptureAndGPU() throws {
        var settings = PlayerSettings()
        settings.profile.refreshRate = 120
        let standardTablet = try settings.runtimePlan
        XCTAssertEqual(standardTablet.screen, ScreenSpec(1600, 900, 225))
        XCTAssertEqual(standardTablet.graphicsSummary, "Metal + MoltenVK · 擷取 1600 × 900 · 上限 60 FPS")

        settings.display.kind = .phone
        settings.display.phone = ScreenSpec(1440, 2560, 480)
        XCTAssertEqual(try settings.runtimePlan.screen, ScreenSpec(900, 1600, 300))

        settings.display.kind = .tablet
        settings.display.tablet = ScreenSpec(1600, 900, 240)
        XCTAssertEqual(try settings.runtimePlan.screen, ScreenSpec(1600, 900, 240))

        settings.display.tablet = .defaultTablet
        settings.display.enhancedGraphics = true
        let enhancedTablet = try settings.runtimePlan
        XCTAssertEqual(enhancedTablet.screen, ScreenSpec(2560, 1440, 360))
        XCTAssertEqual(enhancedTablet.graphicsSummary, "Metal + MoltenVK · 擷取 2560 × 1440 · 上限 120 FPS")

        let legacyJSON = Data(#""Metal + KosmicKrisp（遊戲穩定）""#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(PerformancePreferences.GPUBackend.self, from: legacyJSON), .metalGame)
        settings.display.enhancedGraphics = false
        settings.performance.fastGPU = false
        XCTAssertEqual(try settings.runtimePlan.graphicsSummary, "Lavapipe（CPU 軟體） · 擷取 1280 × 720 · 上限 60 FPS")
        settings.display.enhancedGraphics = true
        XCTAssertEqual(try settings.runtimePlan.graphicsSummary, "Lavapipe（CPU 軟體） · 擷取 2560 × 1440 · 上限 60 FPS")
    }

    func testScreenSpecScalingForSoftwareMode() {
        XCTAssertEqual(ScreenSpec(3840, 2160, 540).scaled(maxLongestEdge: 1280), ScreenSpec(1280, 720, 180))
        XCTAssertEqual(ScreenSpec(2560, 1440, 360).scaled(maxLongestEdge: 1280), ScreenSpec(1280, 720, 180))
        XCTAssertEqual(ScreenSpec(1920, 1080, 280).scaled(maxLongestEdge: 1280), ScreenSpec(1280, 720, 187))
        XCTAssertEqual(ScreenSpec(1600, 900, 240).scaled(maxLongestEdge: 1280), ScreenSpec(1280, 720, 192))

        XCTAssertEqual(ScreenSpec(2160, 3840, 720).scaled(maxLongestEdge: 1280), ScreenSpec(720, 1280, 240))
        XCTAssertEqual(ScreenSpec(1440, 2560, 480).scaled(maxLongestEdge: 1280), ScreenSpec(720, 1280, 240))
        XCTAssertEqual(ScreenSpec(1080, 1920, 360).scaled(maxLongestEdge: 1280), ScreenSpec(720, 1280, 240))
        XCTAssertEqual(ScreenSpec(900, 1600, 300).scaled(maxLongestEdge: 1280), ScreenSpec(720, 1280, 240))

        XCTAssertEqual(ScreenSpec(2000, 2000, 400).scaled(maxLongestEdge: 1280), ScreenSpec(1280, 1280, 256))
        XCTAssertEqual(ScreenSpec(1280, 720, 240).scaled(maxLongestEdge: 1280), ScreenSpec(1280, 720, 240))
        XCTAssertEqual(ScreenSpec(800, 600, 160).scaled(maxLongestEdge: 1280), ScreenSpec(800, 600, 160))

        XCTAssertEqual(ScreenSpec(4096, 320, 120).scaled(maxLongestEdge: 1280), ScreenSpec(1280, 320, 120))
        XCTAssertEqual(ScreenSpec(320, 4096, 960).scaled(maxLongestEdge: 1280), ScreenSpec(320, 1280, 300))
        XCTAssertEqual(ScreenSpec(2000, 1001, 300).scaled(maxLongestEdge: 1280), ScreenSpec(1280, 640, 192))
        XCTAssertEqual(ScreenSpec(2000, 1013, 300).scaled(maxLongestEdge: 1280), ScreenSpec(1280, 656, 192))

        XCTAssertEqual(ScreenSpec(3840, 2160, 540).scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 4),
                       ScreenSpec(1600, 900, 225))
        XCTAssertEqual(ScreenSpec(2560, 1440, 360).scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 4),
                       ScreenSpec(1600, 900, 225))
        XCTAssertEqual(ScreenSpec(1920, 1080, 280).scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 4),
                       ScreenSpec(1600, 900, 233))
        XCTAssertEqual(ScreenSpec(1600, 900, 240).scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 4),
                       ScreenSpec(1600, 900, 240))
        XCTAssertEqual(ScreenSpec(2160, 3840, 720).scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 4),
                       ScreenSpec(900, 1600, 300))
        XCTAssertEqual(ScreenSpec(1440, 2560, 480).scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 4),
                       ScreenSpec(900, 1600, 300))
        XCTAssertEqual(ScreenSpec(1080, 1920, 360).scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 4),
                       ScreenSpec(900, 1600, 300))
        XCTAssertEqual(ScreenSpec(900, 1600, 300).scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 4),
                       ScreenSpec(900, 1600, 300))
        XCTAssertEqual(ScreenSpec(2000, 1003, 300).scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 4),
                       ScreenSpec(1600, 804, 240))
        XCTAssertEqual(ScreenSpec(2000, 1003, 300).scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 0),
                       ScreenSpec(1600, 802, 240))

        let scaledCandidates = ScreenSpec.tablets + ScreenSpec.phones + [
            ScreenSpec(2000, 2000, 400),
            ScreenSpec(4096, 320, 120),
            ScreenSpec(320, 4096, 960),
            ScreenSpec(2000, 1001, 300),
            ScreenSpec(2000, 1013, 300)
        ]
        for candidate in scaledCandidates {
            let scaled = candidate.scaled(maxLongestEdge: ScreenSpec.softwareMaxLongestEdge)
            XCTAssertTrue(scaled.valid)
            XCTAssertEqual(scaled.width % 16, 0)
            XCTAssertEqual(scaled.height % 16, 0)
            XCTAssertTrue(max(scaled.width, scaled.height) <= ScreenSpec.softwareMaxLongestEdge)

            let standard = candidate.scaled(maxLongestEdge: ScreenSpec.standardMaxLongestEdge, alignment: 4)
            XCTAssertTrue(standard.valid)
            XCTAssertEqual(standard.width % 4, 0)
            XCTAssertEqual(standard.height % 4, 0)
            XCTAssertTrue(max(standard.width, standard.height) <= ScreenSpec.standardMaxLongestEdge)
        }
    }

    func testSoftwareModeRuntimePlanScreenRefreshAndSummary() throws {
        var settings = PlayerSettings()
        settings.performance.fastGPU = false
        settings.profile.refreshRate = 120
        settings.display.enhancedGraphics = false

        let standard = try settings.runtimePlan
        XCTAssertEqual(standard.screen, ScreenSpec(1280, 720, 180))
        XCTAssertEqual(standard.effectiveRefreshRate, 60)
        XCTAssertEqual(standard.guest.emulatorGPU, "lavapipe")
        XCTAssertEqual(standard.graphicsSummary, "Lavapipe（CPU 軟體） · 擷取 1280 × 720 · 上限 60 FPS")

        settings.display.enhancedGraphics = true
        let enhanced = try settings.runtimePlan
        XCTAssertEqual(enhanced.screen, ScreenSpec(2560, 1440, 360))
        XCTAssertEqual(enhanced.effectiveRefreshRate, 60)
        XCTAssertEqual(enhanced.graphicsSummary, "Lavapipe（CPU 軟體） · 擷取 2560 × 1440 · 上限 60 FPS")

        settings.display.enhancedGraphics = false
        settings.profile.refreshRate = 30
        XCTAssertEqual(try settings.runtimePlan.effectiveRefreshRate, 30)

        settings.display.kind = .phone
        settings.display.phone = ScreenSpec(1440, 2560, 480)
        XCTAssertEqual(try settings.runtimePlan.screen, ScreenSpec(720, 1280, 240))
    }

    func testDocumentedFeatureSupportMatchesAllPanels() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let document = try String(contentsOf: root.appendingPathComponent("Docs/Settings-Status.md"), encoding: .utf8)
        let rows = document.components(separatedBy: .newlines).filter { $0.hasPrefix("| `") }
        XCTAssertEqual(rows.count, SettingsFeature.allCases.count)
        for feature in SettingsFeature.allCases {
            let prefix = "| `\(feature.rawValue)` | \(feature.support.rawValue) |"
            XCTAssertTrue(rows.contains { $0.hasPrefix(prefix) }, "Missing or outdated setting: \(feature.rawValue)")
        }
    }

    func testFeatureSupportAndActionRoutingAreExplicit() {
        XCTAssertEqual(SettingsFeature.name.support, .live)
        XCTAssertEqual(SettingsFeature.formFactor.support, .reboot)
        XCTAssertEqual(SettingsFeature.screen.support, .reboot)
        XCTAssertEqual(SettingsFeature.model.support, .reboot)
        XCTAssertTrue(SettingsAction.allCases.allSatisfy { $0.feature.support == .live })
        for feature in [SettingsFeature.phone, .enhancedGraphics, .fastGPU, .cutout, .preferADB5555, .otherScreens] {
            XCTAssertEqual(feature.support, .reboot)
        }
        for feature in [SettingsFeature.showFPS, .autoRotate, .throttleInBackground, .muteWhenMinimized,
                        .customDirectory, .bossKey, .customCursor, .preventAppNap] {
            XCTAssertEqual(feature.support, .live)
        }
        XCTAssertEqual(SettingsFeature.quickBoot.support, .reboot)
        XCTAssertEqual(SettingsFeature.moltenAppCompatibility.support, .reboot)
        XCTAssertEqual(SettingsFeature.allCases.count, 27)

        XCTAssertEqual(SettingsAction.showGraphicsGuide.feature, .graphicsGuide)
        XCTAssertEqual(SettingsAction.compactDisk.feature, .compactDisk)
        XCTAssertEqual(SettingsAction.revealStorage.feature, .revealStorage)
        XCTAssertEqual(SettingsAction.chooseDirectory.feature, .customDirectory)
        XCTAssertTrue(SettingsAction.allCases.allSatisfy { SettingsFeature.allCases.contains($0.feature) })
    }

    func testValidationAcceptsSafeCustomizationAndRejectsInvalidInputs() throws {
        var valid = PlayerSettings()
        valid.device.name = "  Nyx Tablet  "
        valid.device.phone = "+44 (20) 1234-5678"
        valid.device.source = .custom
        valid.device.customBrand = "Brand"
        valid.device.customModel = "Model"
        valid.device.customCode = "Code"
        valid.display.kind = .custom
        valid.display.custom = ScreenSpec(4096, 320, 960)
        valid.global.customDirectory = "/tmp/Nyx Data"
        XCTAssertNoThrow(try valid.validate())

        var invalid = valid
        invalid.version = 2
        XCTAssertThrowsError(try invalid.validate())
        invalid = valid
        invalid.device.name = String(repeating: "a", count: 33)
        XCTAssertThrowsError(try invalid.validate())
        invalid = valid
        invalid.device.customBrand = "\n"
        XCTAssertThrowsError(try invalid.validate())
        invalid = valid
        invalid.device.phone = "123; rm"
        XCTAssertThrowsError(try invalid.validate())
        invalid = valid
        invalid.display.custom = ScreenSpec(319, 5000, 119)
        XCTAssertThrowsError(try invalid.validate())
        invalid = valid
        invalid.global.customDirectory = "relative/path"
        XCTAssertThrowsError(try invalid.validate())
    }

    func testBalancedLevelMismatchCannotBeValidatedOrSaved() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root)
        var settings = PlayerSettings()
        settings.profile.cores = 8
        settings.profile.memoryGB = 8
        XCTAssertEqual(settings.performance.level, .balanced)

        XCTAssertThrowsError(try settings.validate()) { error in
            XCTAssertTrue((error as? PlayerError)?.message.contains("4 核與 6 GB") == true)
        }
        XCTAssertThrowsError(try files.saveSettings(settings))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.settingsURL.path))
    }

    func testAllocatedBytesIgnoresSymlinkTargets() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        XCTAssertEqual(try files.allocatedDeviceBytes(), 0)
        try FileManager.default.createDirectory(at: files.avd, withIntermediateDirectories: true)
        let local = files.avd.appendingPathComponent("local.img")
        try Data(repeating: 1, count: 4096).write(to: local)
        let external = root.appendingPathComponent("external.img")
        try Data(repeating: 2, count: 1_048_576).write(to: external)
        try FileManager.default.createSymbolicLink(
            at: files.avd.appendingPathComponent("external-link.img"), withDestinationURL: external)

        let bytes = try files.allocatedDeviceBytes()
        XCTAssertTrue(bytes > 0)
        XCTAssertTrue(bytes < 1_048_576)
    }

    func testAllocatedBytesRejectsAVDRootSymlinkWithoutCountingExternalData() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let externalAVD = root.appendingPathComponent("external-avd")
        try FileManager.default.createDirectory(at: externalAVD, withIntermediateDirectories: true)
        let externalData = externalAVD.appendingPathComponent("userdata-qemu.img")
        try Data(repeating: 7, count: 1_048_576).write(to: externalData)
        try FileManager.default.createDirectory(at: files.avdHome, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: files.avd, withDestinationURL: externalAVD)

        XCTAssertThrowsError(try files.allocatedDeviceBytes())
        XCTAssertEqual(try Data(contentsOf: externalData).count, 1_048_576)
    }
}
