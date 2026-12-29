import Darwin
import Foundation
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class StorageLocationTests: XCTestCase {
    func testCreateAndResolveNewStorageRoot() throws {
        let base = try TestSupport.temporaryDirectory(self)
        let old = base.appendingPathComponent("old")
        let fresh = base.appendingPathComponent("Nyx Player 64GB")

        try StorageLocation.createNew(at: fresh, sourceRoot: old)

        XCTAssertEqual(
            try StorageLocation.resolve(configuredPath: fresh.path, fallbackRoot: old),
            fresh.standardizedFileURL)
        let mode = try XCTUnwrap((try FileManager.default.attributesOfItem(
            atPath: fresh.path)[.posixPermissions] as? NSNumber)?.intValue)
        XCTAssertEqual(mode & 0o777, 0o700)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    func testResolveFallsBackAndRejectsUnknownOrMissingRoots() throws {
        let base = try TestSupport.temporaryDirectory(self)
        let fallback = base.appendingPathComponent("default")
        XCTAssertEqual(
            try StorageLocation.resolve(configuredPath: nil, fallbackRoot: fallback),
            fallback.standardizedFileURL)
        XCTAssertEqual(
            try StorageLocation.resolve(configuredPath: "  ", fallbackRoot: fallback),
            fallback.standardizedFileURL)

        let unknown = base.appendingPathComponent("unknown")
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: false)
        XCTAssertThrowsError(
            try StorageLocation.resolve(configuredPath: unknown.path, fallbackRoot: fallback))
        XCTAssertThrowsError(
            try StorageLocation.resolve(
                configuredPath: base.appendingPathComponent("missing").path,
                fallbackRoot: fallback))
    }

    func testMigrationCopiesOnlyVMDataAndRewritesDescriptor() throws {
        let base = try TestSupport.temporaryDirectory(self)
        let source = base.appendingPathComponent("source")
        let destination = base.appendingPathComponent("migrated")
        try makeLegacyDevice(at: source)
        try Data("private-setting".utf8).write(
            to: source.appendingPathComponent("settings-v1.private.json"))
        try Data("private-imei".utf8).write(to: source.appendingPathComponent("imei.private"))
        try Data("private-adb-key".utf8).write(to: source.appendingPathComponent(".android/adbkey"))
        try Data("public-adb-key".utf8).write(to: source.appendingPathComponent(".android/adbkey.pub"))
        let otherAVD = source.appendingPathComponent(".android/avd/Other.avd")
        try FileManager.default.createDirectory(at: otherAVD, withIntermediateDirectories: false)
        try Data("other-device".utf8).write(to: otherAVD.appendingPathComponent("userdata.img"))
        let avd = source.appendingPathComponent(
            ".android/avd/\(PlayerFiles.avdName).avd")
        try Data("base".utf8).write(to: avd.appendingPathComponent("base.img"))
        try qcowHeader(backing: "base.img").write(to: avd.appendingPathComponent("overlay.qcow2"))

        try StorageLocation.migrate(from: source, to: destination)

        let copiedData = destination.appendingPathComponent(
            ".android/avd/\(PlayerFiles.avdName).avd/userdata-qemu.img")
        XCTAssertEqual(try Data(contentsOf: copiedData), Data("guest-data".utf8))
        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent("system-image"), encoding: .utf8),
            "android-37.0")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("settings-v1.private.json").path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("imei.private").path))
        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent(".android/adbkey"), encoding: .utf8),
            "private-adb-key")
        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent(".android/adbkey.pub"), encoding: .utf8),
            "public-adb-key")
        for name in ["adbkey", "adbkey.pub"] {
            let mode = try XCTUnwrap((try FileManager.default.attributesOfItem(
                atPath: destination.appendingPathComponent(".android/\(name)").path
            )[.posixPermissions] as? NSNumber)?.intValue)
            XCTAssertEqual(mode & 0o777, 0o600)
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent(".android/avd/Other.avd").path))
        let descriptor = try String(contentsOf: destination.appendingPathComponent(
            ".android/avd/\(PlayerFiles.avdName).ini"), encoding: .utf8)
        XCTAssertTrue(descriptor.contains(destination.path))
        XCTAssertFalse(descriptor.contains(source.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: source.appendingPathComponent("settings-v1.private.json").path))
    }

    func testMigrationRequiresOfflineLockAndVacantNonNestedDestination() throws {
        let base = try TestSupport.temporaryDirectory(self)
        let source = base.appendingPathComponent("source")
        try makeLegacyDevice(at: source)
        let lockPath = source.appendingPathComponent("session.lock").path
        let descriptor = Darwin.open(lockPath, O_RDWR | O_CLOEXEC)
        XCTAssertTrue(descriptor >= 0)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        defer {
            flock(descriptor, LOCK_UN)
            Darwin.close(descriptor)
        }
        XCTAssertThrowsError(
            try StorageLocation.migrate(from: source, to: base.appendingPathComponent("busy-copy")))

        XCTAssertThrowsError(
            try StorageLocation.createNew(
                at: source.appendingPathComponent("nested"), sourceRoot: source))
        let occupied = base.appendingPathComponent("occupied")
        try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: false)
        try Data("keep".utf8).write(to: occupied.appendingPathComponent("unknown"))
        XCTAssertThrowsError(try StorageLocation.createNew(at: occupied, sourceRoot: source))
        XCTAssertEqual(
            try String(contentsOf: occupied.appendingPathComponent("unknown"), encoding: .utf8),
            "keep")
    }

    func testMigrationRejectsSymlinksAndQCOWBackingFilesWithoutChangingSource() throws {
        let base = try TestSupport.temporaryDirectory(self)
        let source = base.appendingPathComponent("source")
        try makeLegacyDevice(at: source)
        let sourceAlias = base.appendingPathComponent("source-alias")
        try FileManager.default.createSymbolicLink(at: sourceAlias, withDestinationURL: source)
        XCTAssertThrowsError(
            try StorageLocation.migrate(
                from: sourceAlias, to: base.appendingPathComponent("alias-source-copy")))
        let destinationAlias = base.appendingPathComponent("destination-alias")
        try FileManager.default.createSymbolicLink(
            at: destinationAlias, withDestinationURL: base.appendingPathComponent("future"))
        XCTAssertThrowsError(
            try StorageLocation.createNew(at: destinationAlias, sourceRoot: source))
        let outside = base.appendingPathComponent("outside")
        try Data("outside".utf8).write(to: outside)
        let link = source.appendingPathComponent(
            ".android/avd/\(PlayerFiles.avdName).avd/external")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(
            try StorageLocation.migrate(from: source, to: base.appendingPathComponent("linked-copy")))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: base.appendingPathComponent("linked-copy").path))
        try FileManager.default.removeItem(at: link)

        var qcowHeader = Data([0x51, 0x46, 0x49, 0xfb])
        qcowHeader.append(contentsOf: [0, 0, 0, 3])
        qcowHeader.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 24])
        qcowHeader.append(contentsOf: [0, 0, 0, 8])
        qcowHeader.append(contentsOf: [0, 0, 0, 0])
        try qcowHeader.write(to: source.appendingPathComponent(
            ".android/avd/\(PlayerFiles.avdName).avd/backed.qcow2"))
        XCTAssertThrowsError(
            try StorageLocation.migrate(from: source, to: base.appendingPathComponent("qcow-copy")))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: base.appendingPathComponent("qcow-copy").path))
    }

    private func makeLegacyDevice(at root: URL) throws {
        let avdHome = root.appendingPathComponent(".android/avd", isDirectory: true)
        let avd = avdHome.appendingPathComponent("\(PlayerFiles.avdName).avd", isDirectory: true)
        try FileManager.default.createDirectory(
            at: avd, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try Data().write(to: root.appendingPathComponent("session.lock"))
        try Data("android-37.0".utf8).write(to: root.appendingPathComponent("system-image"))
        try Data("guest-data".utf8).write(to: avd.appendingPathComponent("userdata-qemu.img"))
        let ini = "avd.ini.encoding=UTF-8\npath=\(avd.path)\ntarget=android-37.0\n"
        try Data(ini.utf8).write(
            to: avdHome.appendingPathComponent("\(PlayerFiles.avdName).ini"))
    }

    private func qcowHeader(backing: String) -> Data {
        var data = Data([0x51, 0x46, 0x49, 0xfb])
        data.append(contentsOf: [0, 0, 0, 3])
        data.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 24])
        let size = UInt32(backing.utf8.count)
        data.append(contentsOf: [
            UInt8((size >> 24) & 0xff), UInt8((size >> 16) & 0xff),
            UInt8((size >> 8) & 0xff), UInt8(size & 0xff)
        ])
        data.append(contentsOf: [0, 0, 0, 0])
        data.append(Data(backing.utf8))
        return data
    }
}
