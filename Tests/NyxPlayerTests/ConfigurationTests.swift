import Foundation
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class ConfigurationTests: XCTestCase {
    func testDefaultProfileMatchesRequestedTablet() {
        let profile = Profile.defaultProfile
        XCTAssertEqual(profile.cores, 4)
        XCTAssertEqual(profile.memoryGB, 6)
        XCTAssertEqual(profile.refreshRate, 60)
        XCTAssertEqual(Profile.width, 2560)
        XCTAssertEqual(Profile.height, 1440)
        XCTAssertEqual(Profile.density, 360)
        XCTAssertEqual(Profile.brand, "OnePlus")
        XCTAssertEqual(Profile.model, "Ace 3")
        XCTAssertTrue(profile.supported)
    }

    func testIMEIValidationAndMasking() {
        XCTAssertTrue(Profile.validIMEI("123456789012347"))
        XCTAssertEqual(Profile.masked("123456789012347"), "•••••••••••2347")

        for invalid in ["123456789012345", "", "12345678901234", "1234567890123456",
                        "12345678901234a", "１２３４５６７８９０１２３４５"] {
            XCTAssertFalse(Profile.validIMEI(invalid), invalid)
            XCTAssertEqual(Profile.masked(invalid), "未設定")
        }
    }

    func testMuMuProfileExportContainsExpectedFields() throws {
        let data = try Profile.defaultProfile.muMuProfile(imei: "123456789012347")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["vmCpuCount"] as? Int, 4)
        XCTAssertEqual(json["vmMemoryOfMB"] as? Int, 6144)
        XCTAssertEqual(json["framebufferWidth"] as? Int, 2560)
        XCTAssertEqual(json["framebufferHeight"] as? Int, 1440)
        XCTAssertEqual(json["framebufferDPI"] as? Int, 360)
        XCTAssertEqual(json["maxFpsLimit"] as? Int, 60)
        XCTAssertEqual(json["phonePropBrand"] as? String, "OnePlus")
        XCTAssertEqual(json["phonePropModel"] as? String, "Ace 3")
        XCTAssertEqual(json["phonePropIMEI"] as? String, "123456789012347")
        XCTAssertEqual(json["gpuPropModel"] as? String, "Adreno (TM) 640")
    }

    func testMuMuProfileRejectsInvalidProfileAndIMEI() {
        var unsupported = Profile.defaultProfile
        unsupported.cores = 3
        XCTAssertThrowsError(try unsupported.muMuProfile(imei: "123456789012347"))
        XCTAssertThrowsError(try Profile.defaultProfile.muMuProfile(imei: "not-an-imei"))
    }

    func testSaveUsesPrivateFilesAndInvalidStoredValuesFallBack() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root, identifierStore: MemoryIdentifierStore())
        try files.save(.defaultProfile, imei: "123456789012347")

        XCTAssertEqual(files.loadProfile(), .defaultProfile)
        XCTAssertTrue(try files.loadIdentifier() == "123456789012347")
        let profileMode = try XCTUnwrap((try FileManager.default.attributesOfItem(
            atPath: files.profile.path)[.posixPermissions] as? NSNumber)?.intValue)
        XCTAssertEqual(profileMode & 0o777, 0o600)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.identifier.path))

        try Data("invalid-json".utf8).write(to: files.profile)
        try Data("123".utf8).write(to: files.identifier)
        XCTAssertEqual(files.loadProfile(), .defaultProfile)
        XCTAssertThrowsError(try files.loadIdentifier())
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.identifier.path))
    }

    func testGeneratedIMEIAndCancellation() throws {
        let original = "123456789012347"
        XCTAssertTrue(Profile.generateIMEI(replacing: original) { false } == original)
        var confirmations = 0
        for i in 0..<1000 {
            let value = Profile.generateIMEI(replacing: i == 0 ? original : "") {
                confirmations += 1
                return true
            }
            XCTAssertTrue(Profile.validIMEI(value) && value.hasPrefix("00"))
            let sum = value.reversed().enumerated().reduce(0) { total, entry in
                let digit = entry.element.wholeNumberValue ?? 0
                return total + (entry.offset % 2 == 0 ? digit : digit * 2 - (digit >= 5 ? 9 : 0))
            }
            XCTAssertTrue(sum % 10 == 0)
            XCTAssertFalse(Profile.masked(value).contains(value))
        }
        XCTAssertEqual(confirmations, 1)
        XCTAssertThrowsError(try PlayerSettings().exportMuMu(imei: "123456789012345"))
    }

    func testIdentifierMigrationAndRollback() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let store = MemoryIdentifierStore()
        let files = PlayerFiles(root: root, identifierStore: store)
        let legacy = "123456789012345" // A v1 value without a valid checksum must not be discarded.
        let next = Profile.generateIMEI(replacing: "") { false }
        try PlayerFiles.privateWrite(Data(legacy.utf8), to: files.identifier)
        store.denyWrite = true
        XCTAssertThrowsError(try files.loadIdentifier())
        XCTAssertTrue(try Data(contentsOf: files.identifier) == Data(legacy.utf8))
        store.denyWrite = false
        XCTAssertTrue(try files.loadIdentifier() == legacy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.identifier.path))
        XCTAssertThrowsError(try files.saveSettings(PlayerSettings(), imei: legacy))
        try files.saveSettings(PlayerSettings(), imei: next)
        XCTAssertTrue(try files.loadIdentifier() == next)
        try PlayerFiles.privateWrite(Data(legacy.utf8), to: files.identifier)
        XCTAssertThrowsError(try files.loadIdentifier())
        XCTAssertTrue(store.read() == next)
        XCTAssertTrue(try Data(contentsOf: files.identifier) == Data(legacy.utf8))
        try PlayerFiles.privateWrite(Data(next.utf8), to: files.identifier)
        XCTAssertTrue(try files.loadIdentifier() == next)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.identifier.path))
        let document = try Data(contentsOf: files.settingsURL)
        XCTAssertFalse(String(decoding: document, as: UTF8.self).contains(next))
        let plan = try files.loadSettings().runtimePlan
        XCTAssertFalse(String(reflecting: plan).contains(next))

        store.denyWrite = true
        var change = PlayerSettings()
        change.device.name = "New"
        XCTAssertThrowsError(try files.saveSettings(change, imei: ""))
        XCTAssertTrue(try Data(contentsOf: files.settingsURL) == document)
        store.denyWrite = false
        let directory = root.appendingPathComponent("not-a-file")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertThrowsError(try files.saveDocument(document, to: directory, imei: ""))
        XCTAssertTrue(try files.loadIdentifier() == next)
        try files.saveSettings(change, imei: "")
        XCTAssertTrue(try files.loadIdentifier().isEmpty)
        XCTAssertEqual(try files.loadSettings(), change)
    }

    func testSDKSelectionRejectsWrongLabelsAndHonorsImagePin() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        try files.prepare()
        let wrongTag = root.appendingPathComponent("wrong-tag")
        let wrongABI = root.appendingPathComponent("wrong-abi")
        let valid = root.appendingPathComponent("valid")
        _ = try TestSupport.makeSDK(at: wrongTag, image: "android-39.0", tag: "google_apis")
        _ = try TestSupport.makeSDK(at: wrongABI, image: "android-38.0", abi: "x86_64")
        _ = try TestSupport.makeSDK(at: valid, image: "android-37.0")

        let selected = try AndroidSDK.locate(files: files, roots: [wrongTag, wrongABI, valid])
        XCTAssertEqual(selected.root, valid)
        XCTAssertEqual(selected.image, "android-37.0")

        try PlayerFiles.privateWrite(Data("android-38.0".utf8), to: files.imagePin)
        XCTAssertThrowsError(try AndroidSDK.locate(files: files, roots: [valid])) { error in
            XCTAssertTrue((error as? PlayerError)?.message.contains("android-38.0") == true)
        }
    }

    func testSDKSelectsNewestValidImageByVersionLabel() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let sdkRoot = root.appendingPathComponent("sdk")
        _ = try TestSupport.makeSDK(at: sdkRoot, image: "android-9")
        _ = try TestSupport.makeSDK(at: sdkRoot, image: "android-37.0")
        let selected = try AndroidSDK.locate(files: files, roots: [sdkRoot])
        XCTAssertEqual(selected.image, "android-37.0")
    }

    func testConfigurePreservesUserDataAcrossRestart() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        try files.configure(.defaultProfile, sdk: sdk)
        let userData = files.avd.appendingPathComponent("userdata-qemu.img")
        let original = Data([0, 1, 2, 3, 255])
        try original.write(to: userData)

        try files.configure(.defaultProfile, sdk: sdk)
        XCTAssertEqual(try Data(contentsOf: userData), original)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: files.avd.appendingPathComponent("config.ini").path))
        let ini = try String(contentsOf: files.avd.appendingPathComponent("config.ini"), encoding: .utf8)
        for sensor in ["hw.sensors.light=no", "hw.sensors.pressure=no", "hw.sensors.humidity=no",
                       "hw.sensors.proximity=no", "hw.sensors.magnetic_field=no",
                       "hw.sensors.magnetic_field_uncalibrated=no", "hw.sensors.gyroscope_uncalibrated=no",
                       "hw.sensors.temperature=no", "hw.gpu.mode=host", "hw.lcd.vsync=60"] {
            XCTAssertTrue(ini.contains(sensor), sensor)
        }
        XCTAssertEqual(try String(contentsOf: files.imagePin, encoding: .utf8), "android-37.0")
    }

    func testConfigureRefusesForeignAVDAndActiveSDKLock() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        try FileManager.default.createDirectory(at: files.avd, withIntermediateDirectories: true)
        try Data("foreign".utf8).write(to: files.avd.appendingPathComponent("foreign.dat"))
        XCTAssertThrowsError(try files.configure(.defaultProfile, sdk: sdk))

        try PlayerFiles.privateWrite(Data(sdk.image.utf8), to: files.imagePin)
        try Data().write(to: files.avd.appendingPathComponent("hardware-qemu.ini.lock"))
        XCTAssertThrowsError(try files.configure(.defaultProfile, sdk: sdk)) { error in
            XCTAssertTrue((error as? PlayerError)?.message.contains("仍在使用中") == true)
        }
    }

    func testPrepareAndConfigureRejectSymlinks() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let external = root.appendingPathComponent("external", isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let linkedRoot = root.appendingPathComponent("linked-player")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: external)
        XCTAssertThrowsError(try PlayerFiles(root: linkedRoot).prepare())

        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        try FileManager.default.createDirectory(at: files.avdHome, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: files.avd, withDestinationURL: external)
        XCTAssertThrowsError(try files.configure(.defaultProfile, sdk: sdk))
    }
}
