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
        let store = MemoryIdentifierStore()

        // Bootstrapping from an empty root returns #0 without mutating disk.
        let initial = try registry.load()
        XCTAssertEqual(initial.count, 1)
        XCTAssertEqual(initial[0].id, DeviceRegistry.primaryID)
        XCTAssertEqual(initial[0].index, 0)
        XCTAssertEqual(initial[0].avdName, PlayerFiles.avdName)
        XCTAssertEqual(initial[0].imageKind, .playStore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: registry.fileURL.path))

        // Create a Play Store secondary device (#1) and a Developer device (#2).
        var customProfile = Profile.defaultProfile
        customProfile.cores = 2
        customProfile.memoryGB = 4
        let game = try registry.createDevice(name: "64G 遊戲機", imageKind: .playStore,
                                             profile: customProfile, screen: .defaultTablet,
                                             identifierStore: store)
        let dev = try registry.createDevice(name: "開發者測試機", imageKind: .developer,
                                            profile: .defaultProfile, screen: ScreenSpec.phones[1],
                                            identifierStore: store)
        XCTAssertEqual(game.index, 1)
        XCTAssertEqual(dev.index, 2)
        XCTAssertEqual(game.imageKind, .playStore)
        XCTAssertEqual(dev.imageKind, .developer)
        XCTAssertNotEqual(game.avdName, dev.avdName)
        XCTAssertNotEqual(game.storagePath, dev.storagePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: registry.fileURL.path))
        let mode = try XCTUnwrap((try FileManager.default.attributesOfItem(
            atPath: registry.fileURL.path)[.posixPermissions] as? NSNumber)?.intValue)
        XCTAssertEqual(mode & 0o777, 0o600)

        let devFiles = registry.settingsFiles(for: dev, identifierStore: store)
        XCTAssertEqual(try devFiles.pinnedImageKind(), .developer)
        let devSettings = try devFiles.loadSettings()
        XCTAssertEqual(devSettings.imageKind, .developer)
        XCTAssertEqual(devSettings.display.kind, .phone)

        // Rename updates both devices.json and settings.
        let renamed = try registry.renameDevice(id: game.id, newName: "主力遊戲機", identifierStore: store)
        XCTAssertEqual(renamed.name, "主力遊戲機")
        XCTAssertEqual(try registry.settingsFiles(for: renamed, identifierStore: store).loadSettings().device.name,
                       "主力遊戲機")

        // syncRecord updates devices.json only without rewriting settings-v1.private.json.
        let settingsFile = registry.settingsFiles(for: renamed, identifierStore: store).settingsURL
        let beforeMtime = try FileManager.default.attributesOfItem(atPath: settingsFile.path)[.modificationDate] as? Date
        try registry.syncRecord(id: renamed.id, name: "同步名稱")
        XCTAssertEqual(try registry.load().first(where: { $0.id == renamed.id })?.name, "同步名稱")
        let afterMtime = try FileManager.default.attributesOfItem(atPath: settingsFile.path)[.modificationDate] as? Date
        XCTAssertEqual(beforeMtime, afterMtime)
        try registry.syncRecord(id: renamed.id, name: "主力遊戲機")

        // Prepare synthetic offline AVD + keymap on the game device, then clone it.
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        let gameFiles = registry.settingsFiles(for: renamed, identifierStore: store)
        try gameFiles.configure(customProfile, sdk: sdk)
        try Data("user-data-payload".utf8).write(to: gameFiles.avd.appendingPathComponent("userdata-qemu.img"))
        try PlayerFiles.privateWrite(Data("{\"version\":1}".utf8), to: gameFiles.keymapURL)
        // Create session.lock so OfflineLock can verify offline state, then test running rejection.
        do {
            let activeLock = try DeviceLock(gameFiles)
            try withExtendedLifetime(activeLock) {
                XCTAssertThrowsError(try registry.cloneDevice(id: renamed.id, newName: "無法複製", identifierStore: store))
                XCTAssertThrowsError(try registry.deleteDevice(id: renamed.id))
            }
        }
        let cloned = try registry.cloneDevice(id: renamed.id, newName: "遊戲機複本", identifierStore: store)
        XCTAssertEqual(cloned.imageKind, .playStore)
        XCTAssertNotEqual(cloned.avdName, renamed.avdName)
        XCTAssertNotEqual(cloned.storagePath, renamed.storagePath)
        let cloneFiles = registry.settingsFiles(for: cloned, identifierStore: store)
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
        let attached = try registry.attachExistingDevice(name: "外接 64G", storagePath: externalDir,
                                                         identifierStore: store)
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

    func testDeveloperImageBoundaryAndPlayStoreLockout() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let playOnlySDK = root.appendingPathComponent("sdk-play")
        let devOnlySDK = root.appendingPathComponent("sdk-dev")
        let bothSDK = root.appendingPathComponent("sdk-both")

        _ = try TestSupport.makeSDK(at: playOnlySDK, image: "android-37.0", tag: "google_apis_playstore")
        _ = try TestSupport.makeSDK(at: devOnlySDK, image: "android-37.0", tag: "google_apis")
        _ = try TestSupport.makeSDK(at: bothSDK, image: "android-37.0", tag: "google_apis_playstore")
        _ = try TestSupport.makeSDK(at: bothSDK, image: "android-37.0", tag: "google_apis")

        let playFiles = PlayerFiles(root: root.appendingPathComponent("PlayDevice"), avdName: "Nyx_Play")
        let devFiles = PlayerFiles(root: root.appendingPathComponent("DevDevice"), avdName: "Nyx_Dev")

        // SDK discovery strictly separates google_apis_playstore and google_apis.
        XCTAssertEqual(AndroidSDK.availableKinds(roots: [playOnlySDK]), [.playStore])
        XCTAssertEqual(AndroidSDK.availableKinds(roots: [devOnlySDK]), [.developer])
        XCTAssertEqual(AndroidSDK.availableKinds(roots: [bothSDK]), [.playStore, .developer])

        XCTAssertThrowsError(try AndroidSDK.locate(files: devFiles, kind: .developer, roots: [playOnlySDK]))
        XCTAssertThrowsError(try AndroidSDK.locate(files: playFiles, kind: .playStore, roots: [devOnlySDK]))
        let locatedDev = try AndroidSDK.locate(files: devFiles, kind: .developer, roots: [bothSDK])
        let locatedPlay = try AndroidSDK.locate(files: playFiles, kind: .playStore, roots: [bothSDK])
        XCTAssertEqual(locatedDev.kind, .developer)
        XCTAssertEqual(locatedPlay.kind, .playStore)

        // Configure both and ensure cross-kind reconfiguration is permanently blocked.
        try playFiles.configure(.defaultProfile, sdk: locatedPlay)
        try devFiles.configure(.defaultProfile, sdk: locatedDev)
        XCTAssertThrowsError(try playFiles.configure(.defaultProfile, sdk: locatedDev))
        XCTAssertThrowsError(try devFiles.configure(.defaultProfile, sdk: locatedPlay))
        XCTAssertThrowsError(try AndroidSDK.locate(files: playFiles, kind: .developer, roots: [bothSDK]))
        XCTAssertThrowsError(try AndroidSDK.locate(files: devFiles, kind: .playStore, roots: [bothSDK]))

        let devINI = try String(contentsOf: devFiles.avd.appendingPathComponent("config.ini"), encoding: .utf8)
        XCTAssertTrue(devINI.contains("PlayStore.enabled=false\n"))
        XCTAssertTrue(devINI.contains("tag.id=google_apis\n"))
        XCTAssertTrue(devINI.contains("AvdId=Nyx_Dev\n"))

        // Play Store settings strictly reject root and writable system disk.
        var playSettings = PlayerSettings(imageKind: .playStore)
        playSettings.developer.requestRoot = true
        XCTAssertThrowsError(try playSettings.validate())
        XCTAssertThrowsError(try playSettings.runtimePlan)
        playSettings.developer.requestRoot = false
        playSettings.developer.systemDisk = .writable
        XCTAssertThrowsError(try playSettings.validate())
        XCTAssertThrowsError(try playSettings.runtimePlan)

        // RuntimePlan itself enforces the invariant even if called directly.
        let guest = try GuestFeaturePlan(phoneNumber: "", cutout: .none, muteWhenMinimized: false, fastGPU: true)
        XCTAssertThrowsError(try RuntimePlan(profile: .defaultProfile, handset: .standard, screen: .defaultTablet,
                                             guest: guest, preferADB5555: false, enhancedGraphics: false,
                                             quickBoot: false, imageKind: .playStore, enableRoot: true))
        XCTAssertThrowsError(try RuntimePlan(profile: .defaultProfile, handset: .standard, screen: .defaultTablet,
                                             guest: guest, preferADB5555: false, enhancedGraphics: false,
                                             quickBoot: false, imageKind: .playStore, writableSystemDisk: true))

        // Developer settings allow root and writable system disk, and pass -writable-system.
        var devSettings = PlayerSettings(imageKind: .developer)
        devSettings.developer.requestRoot = true
        devSettings.developer.systemDisk = .writable
        let devPlan = try devSettings.runtimePlan
        XCTAssertTrue(devPlan.enableRoot)
        XCTAssertTrue(devPlan.writableSystemDisk)
        let endpoints = Endpoints(console: 5580, adb: 49160, grpc: 49161)
        let devArgs = endpoints.emulatorArguments(devPlan.profile, avdName: devFiles.avdName,
                                                  writableSystemDisk: devPlan.writableSystemDisk)
        XCTAssertTrue(devArgs.contains("-writable-system"))
        XCTAssertTrue(devArgs.contains("Nyx_Dev"))
        let playArgs = endpoints.emulatorArguments(.defaultProfile, avdName: playFiles.avdName,
                                                   writableSystemDisk: false)
        XCTAssertFalse(playArgs.contains("-writable-system"))

        // Feature support reflects the strict per-kind boundary.
        XCTAssertEqual(SettingsFeature.root.support(for: .playStore), .locked)
        XCTAssertEqual(SettingsFeature.systemDisk.support(for: .playStore), .locked)
        XCTAssertEqual(SettingsFeature.root.support(for: .developer), .reboot)
        XCTAssertEqual(SettingsFeature.systemDisk.support(for: .developer), .reboot)
    }

    func testSystemDiskOverlayInspectionResetAndQuickBootInvalidation() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"),
                                          image: "android-37.0", tag: "google_apis")
        let devFiles = PlayerFiles(root: root.appendingPathComponent("DevDevice"), avdName: "Nyx_Dev_Overlay")
        try devFiles.configure(.defaultProfile, sdk: sdk)

        let manager = FileManager.default
        let systemOverlay = devFiles.avd.appendingPathComponent("system.img.qcow2")
        let vendorOverlay = devFiles.avd.appendingPathComponent("vendor.img.qcow2")
        let userdata = devFiles.userdataOverlay
        let snapshotDir = devFiles.avd.appendingPathComponent("snapshots/default_boot")
        let snapshotMeta = snapshotDir.appendingPathComponent("snapshot.pb")
        let snapshotRam = snapshotDir.appendingPathComponent("ram.img")
        let receipt = devFiles.root.appendingPathComponent("quick-boot.receipt")

        try Data(repeating: 0xAA, count: 65_536).write(to: systemOverlay)
        try Data(repeating: 0xBB, count: 32_768).write(to: vendorOverlay)
        try Data("precious-userdata".utf8).write(to: userdata)
        // Verify QuickBootSession invalidates snapshot if root or writableSystemDisk changes.
        let qb1 = try QuickBootSession(files: devFiles, sdk: sdk, backend: .metalGame,
                                       enabled: true, enableRoot: false, writableSystemDisk: false)
        try manager.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        try Data("meta".utf8).write(to: snapshotMeta)
        try Data("ram".utf8).write(to: snapshotRam)
        XCTAssertTrue(try qb1.recordCleanExit())
        let qbChanged = try QuickBootSession(files: devFiles, sdk: sdk, backend: .metalGame,
                                             enabled: true, enableRoot: true, writableSystemDisk: true)
        XCTAssertEqual(qbChanged.mode, .cold)

        // Recreate snapshot + receipt to verify SystemDiskOverlay.reset invalidates them too.
        try manager.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        try Data("meta2".utf8).write(to: snapshotMeta)
        try Data("ram2".utf8).write(to: snapshotRam)
        XCTAssertTrue(try qbChanged.recordCleanExit())

        XCTAssertTrue(try SystemDiskOverlay.diffLayerBytes(in: devFiles) > 0)

        // Refuses Play Store imageKind.
        XCTAssertThrowsError(try SystemDiskOverlay.reset(devFiles, imageKind: .playStore))
        XCTAssertTrue(manager.fileExists(atPath: systemOverlay.path))

        // Refuses while DeviceLock is held (running).
        do {
            let active = try DeviceLock(devFiles)
            try withExtendedLifetime(active) {
                XCTAssertThrowsError(try SystemDiskOverlay.reset(devFiles, imageKind: .developer))
            }
        }
        XCTAssertTrue(manager.fileExists(atPath: systemOverlay.path))

        // Succeeds offline on Developer device, preserves userdata, clears system overlays & snapshot.
        let freed = try SystemDiskOverlay.reset(devFiles, imageKind: .developer)
        XCTAssertTrue(freed > 0)
        XCTAssertFalse(manager.fileExists(atPath: systemOverlay.path))
        XCTAssertFalse(manager.fileExists(atPath: vendorOverlay.path))
        XCTAssertFalse(manager.fileExists(atPath: snapshotDir.path))
        XCTAssertFalse(manager.fileExists(atPath: receipt.path))
        XCTAssertEqual(try Data(contentsOf: userdata), Data("precious-userdata".utf8))
        XCTAssertEqual(try SystemDiskOverlay.diffLayerBytes(in: devFiles), 0)
    }
}
