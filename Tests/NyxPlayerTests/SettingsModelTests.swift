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
        XCTAssertEqual(settings.device.gpuLabel, Profile.gpu)
        XCTAssertEqual(settings.display.kind, .tablet)
        XCTAssertEqual(settings.display.selection, .defaultTablet)
        XCTAssertFalse(settings.display.showFPS)
        XCTAssertTrue(settings.display.autoRotate)
        XCTAssertEqual(settings.performance.level, .balanced)
        XCTAssertTrue(settings.performance.fastGPU)
        XCTAssertEqual(settings.performance.gpuBackend, .metalGame)
        XCTAssertTrue(settings.performance.throttleInBackground)
        XCTAssertFalse(settings.performance.quickBoot)
        XCTAssertFalse(settings.developer.requestRoot)
        XCTAssertEqual(settings.developer.systemDisk, .readOnly)
        XCTAssertEqual(settings.global.exitPolicy, .confirm)
    }

    func testComputedSelectionsAndBalancedLevel() {
        var settings = PlayerSettings()
        settings.device.source = .custom
        settings.device.customBrand = "Test Brand"
        settings.device.customModel = "Test Model"
        settings.device.customCode = "TEST100"
        settings.device.gpu = .custom
        settings.device.customGPU = "Test GPU"
        XCTAssertEqual(settings.device.brand, "Test Brand")
        XCTAssertEqual(settings.device.model, "Test Model")
        XCTAssertEqual(settings.device.code, "TEST100")
        XCTAssertEqual(settings.device.gpuLabel, "Test GPU")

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

    func testLegacyProfileMigratesWhenSettingsDocumentIsAbsent() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root, identifierStore: MemoryIdentifierStore())
        var legacy = Profile.defaultProfile
        legacy.cores = 8
        legacy.memoryGB = 8
        legacy.refreshRate = 90
        try files.save(legacy, imei: "123456789012347")

        let migrated = try files.loadSettings()
        XCTAssertEqual(migrated.profile, legacy)
        XCTAssertEqual(migrated.performance.level, .custom)
        XCTAssertEqual(migrated.version, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.settingsURL.path))
    }

    func testCorruptLegacyProfileCannotBeLoadedOrOverwrittenWithDefaults() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root, identifierStore: MemoryIdentifierStore())
        try files.prepare()
        let corruptLegacy = Data(#"{"cores":"broken","unknown":true}"#.utf8)
        try PlayerFiles.privateWrite(corruptLegacy, to: files.profile)
        try PlayerFiles.privateWrite(Data("111111111111111".utf8), to: files.identifier)

        XCTAssertThrowsError(try files.loadSettings())
        XCTAssertThrowsError(
            try files.saveSettings(PlayerSettings(), imei: "222222222222228"))
        XCTAssertEqual(try Data(contentsOf: files.profile), corruptLegacy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.settingsURL.path))
        XCTAssertTrue(try Data(contentsOf: files.identifier) == Data("111111111111111".utf8))
    }

    func testSettingsSaveLoadRoundTripAndPrivatePermissions() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root, identifierStore: MemoryIdentifierStore())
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
        try files.saveSettings(settings, imei: "123456789012347")

        XCTAssertEqual(try files.loadSettings(), settings)
        XCTAssertTrue(try files.loadIdentifier() == "123456789012347")
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.identifier.path))
        let mode = try XCTUnwrap((try FileManager.default.attributesOfItem(
            atPath: files.settingsURL.path)[.posixPermissions] as? NSNumber)?.intValue)
        XCTAssertEqual(mode & 0o777, 0o600)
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
        XCTAssertThrowsError(try files.saveSettings(PlayerSettings(), imei: "123456789012347"))
        XCTAssertEqual(try String(contentsOf: external, encoding: .utf8), "{}")
    }

    func testDanglingSettingsAndIdentifierSymlinksAreRejected() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let missingSettingsTarget = root.appendingPathComponent("missing-settings.json")
        let settingsFiles = PlayerFiles(root: root.appendingPathComponent("settings-player"))
        try settingsFiles.prepare()
        try FileManager.default.createSymbolicLink(
            at: settingsFiles.settingsURL, withDestinationURL: missingSettingsTarget)
        XCTAssertThrowsError(try settingsFiles.loadSettings())
        XCTAssertThrowsError(
            try settingsFiles.saveSettings(PlayerSettings(), imei: "123456789012347"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingSettingsTarget.path))

        let missingIdentifierTarget = root.appendingPathComponent("missing-identifier")
        let identifierFiles = PlayerFiles(root: root.appendingPathComponent("identifier-player"),
                                          identifierStore: MemoryIdentifierStore())
        try identifierFiles.prepare()
        try FileManager.default.createSymbolicLink(
            at: identifierFiles.identifier, withDestinationURL: missingIdentifierTarget)
        XCTAssertThrowsError(
            try identifierFiles.saveSettings(PlayerSettings(), imei: "123456789012347"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingIdentifierTarget.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: identifierFiles.settingsURL.path))
    }

    func testUnreadableOrNewerSettingsArePreservedWithExistingIdentifier() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root, identifierStore: MemoryIdentifierStore())
        try files.prepare()
        let futureDocument = Data(#"{"version":2,"future":"keep-me"}"#.utf8)
        try PlayerFiles.privateWrite(futureDocument, to: files.settingsURL)
        try PlayerFiles.privateWrite(Data("111111111111111".utf8), to: files.identifier)

        XCTAssertThrowsError(
            try files.saveSettings(PlayerSettings(), imei: "222222222222228"))
        XCTAssertEqual(try Data(contentsOf: files.settingsURL), futureDocument)
        XCTAssertTrue(try Data(contentsOf: files.identifier) == Data("111111111111111".utf8))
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
        var highRate = settings
        highRate.profile.refreshRate = 120
        highRate.display.enhancedGraphics = false
        XCTAssertEqual(try highRate.runtimePlan.effectiveRefreshRate, 60)
        highRate.display.enhancedGraphics = true
        XCTAssertEqual(try highRate.runtimePlan.effectiveRefreshRate, 120)
        XCTAssertEqual(plan.screen, settings.display.custom)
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
            let export = try settings.exportMuMu(imei: "123456789012347")
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: export) as? [String: Any])
            XCTAssertEqual(json["phonePropMiit"] as? String, handset.code)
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

    func testGraphicsGuideUsesEffectiveCaptureAndGPU() throws {
        var settings = PlayerSettings()
        settings.profile.refreshRate = 120
        XCTAssertEqual(try settings.runtimePlan.graphicsSummary, "Metal + MoltenVK · 擷取 1600 × 900 · 上限 60 FPS")
        settings.display.enhancedGraphics = true
        settings.performance.fastGPU = false
        XCTAssertEqual(try settings.runtimePlan.graphicsSummary, "軟體相容模式 · 擷取 2560 × 1440 · 上限 120 FPS")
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
        XCTAssertEqual(SettingsFeature.screen.support, .reboot)
        XCTAssertEqual(SettingsFeature.model.support, .reboot)
        XCTAssertEqual(SettingsFeature.allCases.filter { $0.support == .locked }, [.root, .systemDisk])
        XCTAssertEqual(SettingsFeature.allCases.filter { $0.support == .profileOnly }, [.imei, .gpu])
        XCTAssertTrue(SettingsAction.allCases.allSatisfy { $0.feature.support == .live })
        XCTAssertEqual(SettingsFeature.root.support, .locked)
        for feature in [SettingsFeature.phone, .enhancedGraphics, .fastGPU, .cutout, .preferADB5555, .otherScreens] {
            XCTAssertEqual(feature.support, .reboot)
        }
        for feature in [SettingsFeature.showFPS, .autoRotate, .throttleInBackground, .muteWhenMinimized,
                        .customDirectory, .bossKey, .customCursor, .preventAppNap] {
            XCTAssertEqual(feature.support, .live)
        }
        XCTAssertEqual(SettingsFeature.quickBoot.support, .reboot)
        XCTAssertEqual(SettingsFeature.allCases.count, 30)

        XCTAssertEqual(SettingsAction.regenerateIMEI.feature, .generateIMEI)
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
        valid.device.gpu = .custom
        valid.device.customGPU = "GPU"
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
        invalid = valid
        invalid.developer.requestRoot = true
        XCTAssertThrowsError(try invalid.validate())
        invalid = valid
        invalid.developer.systemDisk = .writable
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
        XCTAssertThrowsError(
            try files.saveSettings(settings, imei: "123456789012347"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.settingsURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.identifier.path))
    }

    func testMuMuExportUsesSelectedFieldsWithoutPrivateReservedData() throws {
        var settings = PlayerSettings()
        settings.device.name = "Export Device"
        settings.device.source = .custom
        settings.device.customBrand = "Export Brand"
        settings.device.customModel = "Export Model"
        settings.device.customCode = "EX100"
        settings.device.phone = "+44 1234"
        settings.device.gpu = .custom
        settings.device.customGPU = "Export GPU"
        settings.display.kind = .custom
        settings.display.custom = ScreenSpec(2048, 1536, 320)
        settings.display.showFPS = true
        settings.global.customDirectory = "/private/not-for-export"

        let data = try settings.exportMuMu(imei: "123456789012347")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["vmName"] as? String, "Export Device")
        XCTAssertEqual(json["phonePropBrand"] as? String, "Export Brand")
        XCTAssertEqual(json["phonePropModel"] as? String, "Export Model")
        XCTAssertEqual(json["phonePropMiit"] as? String, "EX100")
        XCTAssertEqual(json["gpuPropModel"] as? String, "Export GPU")
        XCTAssertNil(json["gpuPropType"])
        XCTAssertEqual(json["framebufferWidth"] as? Int, 2048)
        XCTAssertEqual(json["framebufferHeight"] as? Int, 1536)
        XCTAssertEqual(json["framebufferDPI"] as? Int, 320)
        XCTAssertEqual(json["fpsShowEnable"] as? Bool, true)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("+44 1234"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("not-for-export"))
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
