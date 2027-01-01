import Foundation
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class DeviceRegistryTests: XCTestCase {
    func testDeviceRegistryBootstrapCreateRenameCloneAttachAndDelete() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let appRoot = root.appendingPathComponent("Nyx Player", isDirectory: true)
        let registry = DeviceRegistry(root: appRoot)

        // Bootstrapping from an empty root returns #0 without mutating disk.
        let initial = try registry.load()
        XCTAssertEqual(initial.count, 1)
        XCTAssertEqual(initial[0].id, DeviceRegistry.primaryID)
        XCTAssertEqual(initial[0].index, 0)
        XCTAssertEqual(initial[0].avdName, PlayerFiles.avdName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: registry.fileURL.path))

        // Create two secondary devices (#1 and #2).
        var customProfile = Profile.defaultProfile
        customProfile.cores = 2
        customProfile.memoryGB = 4
        let game = try registry.createDevice(name: "64G 遊戲機", profile: customProfile, screen: .defaultTablet)
        let phone = try registry.createDevice(name: "備用手機", profile: .defaultProfile, screen: ScreenSpec.phones[1])
        XCTAssertEqual(game.index, 1)
        XCTAssertEqual(phone.index, 2)
        XCTAssertNotEqual(game.avdName, phone.avdName)
        XCTAssertNotEqual(game.storagePath, phone.storagePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: registry.fileURL.path))
        let mode = try XCTUnwrap((try FileManager.default.attributesOfItem(
            atPath: registry.fileURL.path)[.posixPermissions] as? NSNumber)?.intValue)
        XCTAssertEqual(mode & 0o777, 0o600)

        let phoneFiles = registry.settingsFiles(for: phone)
        let phoneSettings = try phoneFiles.loadSettings()
        XCTAssertEqual(phoneSettings.display.kind, .phone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: phoneFiles.imagePin.path))
        let api35 = try registry.createDevice(name: "Android 15", screen: .android15Phone, image: .android15)
        let files35 = registry.settingsFiles(for: api35)
        let settings35 = try files35.loadSettings()
        XCTAssertEqual(try String(contentsOf: files35.imagePin, encoding: .utf8), "android-35")
        XCTAssertEqual(try settings35.runtimePlan.screen, ScreenSpec(900, 1600, 400))
        XCTAssertEqual(settings35.performance.gpuBackend, .metalMoltenAngle)
        XCTAssertFalse(settings35.performance.quickBoot)
        try registry.deleteDevice(id: api35.id)
        let tablet = try registry.createDevice(name: "Android 15 平板", image: .android15)
        let tabletFiles = registry.settingsFiles(for: tablet)
        XCTAssertEqual(try String(contentsOf: tabletFiles.imagePin, encoding: .utf8), "android-35")
        XCTAssertEqual(try tabletFiles.loadSettings().runtimePlan.screen, ScreenSpec(1600, 900, 225))
        try registry.deleteDevice(id: tablet.id)
        for screen in [ScreenSpec.defaultTablet, ScreenSpec.phones[1]] {
            let api37 = try registry.createDevice(name: "Android 17", screen: screen, image: .android17)
            let files = registry.settingsFiles(for: api37)
            let settings = try files.loadSettings()
            XCTAssertEqual(try String(contentsOf: files.imagePin, encoding: .utf8), "android-37.0")
            XCTAssertEqual(settings.display.selection, screen)
            XCTAssertEqual(try settings.runtimePlan.guest.gpuBackend, .metalKosmicAngle)
            XCTAssertFalse(settings.performance.quickBoot)
            try registry.deleteDevice(id: api37.id)
        }

        // Rename updates both devices.json and settings.
        let renamed = try registry.renameDevice(id: game.id, newName: "主力遊戲機")
        XCTAssertEqual(renamed.name, "主力遊戲機")
        XCTAssertEqual(try registry.settingsFiles(for: renamed).loadSettings().device.name, "主力遊戲機")

        // syncRecord updates devices.json only without rewriting settings-v1.private.json.
        let settingsFile = registry.settingsFiles(for: renamed).settingsURL
        let beforeMtime = try FileManager.default.attributesOfItem(atPath: settingsFile.path)[.modificationDate] as? Date
        try registry.syncRecord(id: renamed.id, name: "同步名稱")
        XCTAssertEqual(try registry.load().first(where: { $0.id == renamed.id })?.name, "同步名稱")
        let afterMtime = try FileManager.default.attributesOfItem(atPath: settingsFile.path)[.modificationDate] as? Date
        XCTAssertEqual(beforeMtime, afterMtime)
        try registry.syncRecord(id: renamed.id, name: "主力遊戲機")

        // Prepare synthetic offline AVD + keymap on the game device, then clone it.
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        let gameFiles = registry.settingsFiles(for: renamed)
        try gameFiles.configure(customProfile, sdk: sdk)
        try Data("user-data-payload".utf8).write(to: gameFiles.avd.appendingPathComponent("userdata-qemu.img"))
        try PlayerFiles.privateWrite(Data("{\"version\":1}".utf8), to: gameFiles.keymapURL)
        // Create session.lock so OfflineLock can verify offline state, then test running rejection.
        do {
            let activeLock = try DeviceLock(gameFiles)
            try withExtendedLifetime(activeLock) {
                XCTAssertThrowsError(try registry.cloneDevice(id: renamed.id, newName: "無法複製"))
                XCTAssertThrowsError(try registry.deleteDevice(id: renamed.id))
            }
        }
        let cloned = try registry.cloneDevice(id: renamed.id, newName: "遊戲機複本")
        XCTAssertNotEqual(cloned.avdName, renamed.avdName)
        XCTAssertNotEqual(cloned.storagePath, renamed.storagePath)
        let cloneFiles = registry.settingsFiles(for: cloned)
        let cloneIni = try String(contentsOf: cloneFiles.avdHome.appendingPathComponent(cloned.avdName + ".ini"),
                                  encoding: .utf8)
        XCTAssertTrue(cloneIni.contains("path=\(cloneFiles.avd.path)"))
        let cloneConfig = try String(contentsOf: cloneFiles.avd.appendingPathComponent("config.ini"), encoding: .utf8)
        XCTAssertTrue(cloneConfig.contains("AvdId=\(cloned.avdName)\n"))
        XCTAssertEqual(try Data(contentsOf: cloneFiles.avd.appendingPathComponent("userdata-qemu.img")),
                       Data("user-data-payload".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloneFiles.keymapURL.path))

        // Attach an external recognized device directory, then delete it: external directory must remain intact.
        let externalDir = root.appendingPathComponent("External 64GiB", isDirectory: true)
        try StorageLocation.createNew(at: externalDir, sourceRoot: appRoot)
        let sentinel = externalDir.appendingPathComponent("keep-me.txt")
        try Data("intact".utf8).write(to: sentinel)
        let attached = try registry.attachExistingDevice(name: "外接 64G", storagePath: externalDir)
        XCTAssertFalse(try registry.deleteDevice(id: attached.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel.path))

        // Deleting a managed device removes its subdirectory; primary cannot be deleted.
        XCTAssertThrowsError(try registry.deleteDevice(id: DeviceRegistry.primaryID))
        XCTAssertTrue(try registry.deleteDevice(id: cloned.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloned.storagePath))
        XCTAssertEqual(try registry.load().count, 3)
    }

    func testDeviceRegistryRejectsSymlinksAndCorruptDocuments() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let appRoot = root.appendingPathComponent("Nyx Player", isDirectory: true)
        try FileManager.default.createDirectory(at: appRoot, withIntermediateDirectories: true)
        let registry = DeviceRegistry(root: appRoot)

        // Future version document must be rejected without overwriting.
        let future = Data(#"{"version":2,"devices":[]}"#.utf8)
        try PlayerFiles.privateWrite(future, to: registry.fileURL)
        XCTAssertThrowsError(try registry.load())
        XCTAssertThrowsError(try registry.createDevice(name: "Blocked"))
        XCTAssertEqual(try Data(contentsOf: registry.fileURL), future)

        // Symlinked devices.json must be rejected.
        let external = root.appendingPathComponent("external.json")
        try Data("{}".utf8).write(to: external)
        try FileManager.default.removeItem(at: registry.fileURL)
        try FileManager.default.createSymbolicLink(at: registry.fileURL, withDestinationURL: external)
        XCTAssertThrowsError(try registry.load())
    }

    func testMultiInstancePortLeasesAndAVDIsolation() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let lease1 = try Endpoints.reserve(preferADB5555: false)
        let lease2 = try Endpoints.reserve(preferADB5555: false)
        let lease3 = try Endpoints.reserve(preferADB5555: false)
        defer { lease1.release(); lease2.release(); lease3.release() }

        let consoles = Set([lease1.endpoints.console, lease2.endpoints.console, lease3.endpoints.console])
        let adbs = Set([lease1.endpoints.adb, lease2.endpoints.adb, lease3.endpoints.adb])
        let grpcs = Set([lease1.endpoints.grpc, lease2.endpoints.grpc, lease3.endpoints.grpc])
        XCTAssertEqual(consoles.count, 3)
        XCTAssertEqual(adbs.count, 3)
        XCTAssertEqual(grpcs.count, 3)

        let filesA = PlayerFiles(root: root.appendingPathComponent("DeviceA"), avdName: "Nyx_Device_A")
        let filesB = PlayerFiles(root: root.appendingPathComponent("DeviceB"), avdName: "Nyx_Device_B")
        try FileManager.default.createDirectory(at: filesA.avd, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: filesB.avd, withIntermediateDirectories: true)
        let lockA = try DeviceLock(filesA)
        let lockB = try DeviceLock(filesB)
        defer { _ = lockA; _ = lockB }
        XCTAssertThrowsError(try DeviceLock(filesA))
        XCTAssertThrowsError(try DeviceLock(filesB))

        let discoveryA = """
        avd.id=\(filesA.avdName)
        avd.dir=\(filesA.avd.path)
        port.serial=\(lease1.endpoints.console)
        port.adb=\(lease1.endpoints.console + 1)
        grpc.port=\(lease1.endpoints.grpc)
        grpc.token=tokA
        """
        XCTAssertNotNil(Connection(discovery: discoveryA, files: filesA,
                                   consolePort: lease1.endpoints.console, grpcPort: lease1.endpoints.grpc))
        XCTAssertNil(Connection(discovery: discoveryA, files: filesB,
                                consolePort: lease1.endpoints.console, grpcPort: lease1.endpoints.grpc))
    }
}
