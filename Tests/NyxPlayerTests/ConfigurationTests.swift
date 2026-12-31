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

    func testSaveUsesPrivateFilesAndInvalidStoredValuesFallBack() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root)
        try files.save(.defaultProfile)

        XCTAssertEqual(files.loadProfile(), .defaultProfile)
        let profileMode = try XCTUnwrap((try FileManager.default.attributesOfItem(
            atPath: files.profile.path)[.posixPermissions] as? NSNumber)?.intValue)
        XCTAssertEqual(profileMode & 0o777, 0o600)

        try Data("invalid-json".utf8).write(to: files.profile)
        XCTAssertEqual(files.loadProfile(), .defaultProfile)

        let directory = root.appendingPathComponent("not-a-file")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertThrowsError(try files.saveDocument(Data("{}".utf8), to: directory))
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

    func testSDKReadinessReportsMissingPartialAndReadyStates() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        try files.prepare()

        // Completely missing SDK directory.
        let missingRoot = root.appendingPathComponent("no-sdk")
        let empty = AndroidSDK.readiness(files: files, roots: [missingRoot])
        XCTAssertFalse(empty.isReady)
        XCTAssertNil(empty.sdkRoot)
        XCTAssertFalse(empty.hasADB)
        XCTAssertFalse(empty.hasEmulator)
        XCTAssertNil(empty.systemImage)
        XCTAssertTrue(empty.installCommand.contains("google_apis_playstore;arm64-v8a"))

        // Partial SDK with only adb installed.
        let partialRoot = root.appendingPathComponent("partial-sdk")
        let adbURL = partialRoot.appendingPathComponent("platform-tools/adb")
        try FileManager.default.createDirectory(at: adbURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: adbURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adbURL.path)
        let partial = AndroidSDK.readiness(files: files, roots: [partialRoot])
        XCTAssertFalse(partial.isReady)
        XCTAssertEqual(partial.sdkRoot, partialRoot)
        XCTAssertTrue(partial.hasADB)
        XCTAssertFalse(partial.hasEmulator)
        XCTAssertNil(partial.systemImage)

        // Complete valid SDK reports ready; pinning a missing version reports not ready.
        let validRoot = root.appendingPathComponent("valid-sdk")
        _ = try TestSupport.makeSDK(at: validRoot, image: "android-37.0")
        let ready = AndroidSDK.readiness(files: files, roots: [missingRoot, partialRoot, validRoot])
        XCTAssertTrue(ready.isReady)
        XCTAssertEqual(ready.sdkRoot, validRoot)
        XCTAssertTrue(ready.hasADB)
        XCTAssertTrue(ready.hasEmulator)
        XCTAssertEqual(ready.systemImage, "android-37.0")

        try PlayerFiles.privateWrite(Data("android-38.0".utf8), to: files.imagePin)
        let mismatch = AndroidSDK.readiness(files: files, roots: [validRoot])
        XCTAssertFalse(mismatch.isReady)
        XCTAssertEqual(mismatch.pinnedImage, "android-38.0")
        XCTAssertNil(mismatch.systemImage)
        XCTAssertTrue(mismatch.installCommand.contains("system-images;android-38.0;google_apis_playstore;arm64-v8a"))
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
                       "hw.sensors.temperature=no", "hw.gps=no", "hw.gsmModem=no",
                       "hw.gpu.mode=host", "hw.lcd.vsync=60"] {
            XCTAssertTrue(ini.contains(sensor), sensor)
        }
        XCTAssertEqual(try String(contentsOf: files.imagePin, encoding: .utf8), "android-37.0")
        #if !canImport(XCTest)
        try testConfigurePrunesRadiosAndTogglesCellularModem()
        #endif
    }

    func testConfigurePrunesRadiosAndTogglesCellularModem() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        let configURL = files.avd.appendingPathComponent("config.ini")

        try files.configure(.defaultProfile, sdk: sdk)
        let defaultINI = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(defaultINI.contains("hw.gps=no\n"))
        XCTAssertTrue(defaultINI.contains("hw.gsmModem=no\n"))
        XCTAssertFalse(defaultINI.contains("hw.gsmModem=yes\n"))

        try files.configure(.defaultProfile, sdk: sdk, enableCellular: true)
        let cellularINI = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(cellularINI.contains("hw.gps=no\n"))
        XCTAssertTrue(cellularINI.contains("hw.gsmModem=yes\n"))
        XCTAssertFalse(cellularINI.contains("hw.gsmModem=no\n"))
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

    func testConfigureSoftwareModeWritesLavapipeAndPreparesPrivateShaderCache() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let manager = FileManager.default
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))

        let hwFiles = PlayerFiles(root: root.appendingPathComponent("hw-player"))
        try hwFiles.configure(.defaultProfile, sdk: sdk, fastGPU: true)
        XCTAssertFalse(manager.fileExists(atPath: hwFiles.mesaShaderCache.path))

        let swFiles = PlayerFiles(root: root.appendingPathComponent("sw-player"))
        try swFiles.configure(.defaultProfile, sdk: sdk, fastGPU: false)
        let ini = try String(contentsOf: swFiles.avd.appendingPathComponent("config.ini"), encoding: .utf8)
        XCTAssertTrue(ini.contains("hw.gpu.mode=lavapipe\n"))
        XCTAssertFalse(ini.contains("hw.gpu.mode=host"))
        XCTAssertFalse(ini.contains("hw.gpu.mode=auto"))

        var isDir: ObjCBool = false
        XCTAssertTrue(manager.fileExists(atPath: swFiles.mesaShaderCache.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
        let mode = try XCTUnwrap((try manager.attributesOfItem(
            atPath: swFiles.mesaShaderCache.path)[.posixPermissions] as? NSNumber)?.intValue)
        XCTAssertEqual(mode & 0o777, 0o700)
        XCTAssertNoThrow(try swFiles.configure(.defaultProfile, sdk: sdk, fastGPU: false))

        let external = root.appendingPathComponent("external-cache", isDirectory: true)
        try manager.createDirectory(at: external, withIntermediateDirectories: true)

        let linkedLeaf = PlayerFiles(root: root.appendingPathComponent("linked-leaf"))
        try manager.createDirectory(at: linkedLeaf.mesaShaderCache.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: linkedLeaf.mesaShaderCache, withDestinationURL: external)
        XCTAssertThrowsError(try linkedLeaf.configure(.defaultProfile, sdk: sdk, fastGPU: false))

        let linkedCaches = PlayerFiles(root: root.appendingPathComponent("linked-caches"))
        let cachesParent = linkedCaches.root.appendingPathComponent("Library", isDirectory: true)
        try manager.createDirectory(at: cachesParent, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: cachesParent.appendingPathComponent("Caches"),
                                       withDestinationURL: external)
        XCTAssertThrowsError(try linkedCaches.configure(.defaultProfile, sdk: sdk, fastGPU: false))

        let linkedLibrary = PlayerFiles(root: root.appendingPathComponent("linked-library"))
        try linkedLibrary.prepare()
        try manager.createSymbolicLink(at: linkedLibrary.root.appendingPathComponent("Library"),
                                       withDestinationURL: external)
        XCTAssertThrowsError(try linkedLibrary.configure(.defaultProfile, sdk: sdk, fastGPU: false))
    }
}
