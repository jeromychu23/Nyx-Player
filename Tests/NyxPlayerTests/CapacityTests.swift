import Foundation
import Darwin
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class CapacityTests: XCTestCase {
    func testAndroidStorageAccounting() throws {
        let sample = """
        Filesystem      1K-blocks   Used Available Use% Mounted on
        /dev/block/dm-5  16337876 686084  15504336   5% /data/user/0
        /dev/fuse        65871612 661756  65062400   2% /storage/emulated
        """
        let parsed = try XCTUnwrap(GuestStorage(df: sample))
        XCTAssertEqual(parsed.totalKiB, 65_871_612)
        XCTAssertEqual(parsed.availableKiB, 65_062_400)
        XCTAssertEqual(parsed.summary, "可用 62.0 / 62.8 GiB")
        XCTAssertEqual(GuestStorage(df: "tmp 100 100 0 100% /storage/emulated/0")?.availableKiB, 0)
        for invalid in ["", "tmp 100 1 99 1% /data", "tmp 90 1 99 1% /sdcard",
                        "tmp 100 100 -1 99% /sdcard", "tmp 100 100 -- 99% /sdcard"] {
            XCTAssertNil(GuestStorage(df: invalid))
        }
    }

    func testCapacityAndHardwareAreAppliedWithoutResizingExistingDisks() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("Original"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        XCTAssertEqual(try files.diskSizeGiB(), 64)
        try files.configure(.defaultProfile, sdk: sdk, screen: ScreenSpec(1080, 1920, 360), fastGPU: true)
        let config = files.avd.appendingPathComponent("config.ini")
        let new = try String(contentsOf: config, encoding: .utf8)
        for entry in ["disk.dataPartition.size=64G", "hw.gpu.mode=host", "hw.lcd.width=1080",
                      "hw.lcd.height=1920", "hw.lcd.density=360", "hw.initialOrientation=portrait"] {
            XCTAssertTrue(new.contains(entry), entry)
        }
        var header = Data(repeating: 0, count: 32)
        header.replaceSubrange(0..<4, with: [0x51, 0x46, 0x49, 0xfb])
        header[27] = 4 // 16 GiB in the big-endian QCOW virtual-size field.
        let image = files.avd.appendingPathComponent("userdata-qemu.img.qcow2")
        try header.write(to: image)
        try files.configure(.defaultProfile, sdk: sdk)
        XCTAssertEqual(try files.diskSizeGiB(), 16)
        XCTAssertTrue(try String(contentsOf: config, encoding: .utf8).contains("disk.dataPartition.size=16G"))
        XCTAssertEqual(try Data(contentsOf: image), header)
        XCTAssertNotEqual(files.largeDevice.path, files.root.path)
        XCTAssertFalse(files.largeDevice.path.hasPrefix(files.root.path + "/"))
    }

    func testOfflineCompactionSafetyAndRollback() throws {
        let manager = FileManager.default
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("Device"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        try files.configure(.defaultProfile, sdk: sdk)
        XCTAssertThrowsError(try DiskCompactor.requireSpace(size: 1, available: 2 << 30))
        XCTAssertNoThrow(try DiskCompactor.requireSpace(size: 1, available: (2 << 30) + 1))
        XCTAssertThrowsError(try DiskCompactor.requireSpace(size: .max, available: .max))
        let source = files.userdataOverlay
        var bytes = Data(repeating: 0, count: 64 * 1024)
        bytes.replaceSubrange(0..<4, with: [0x51, 0x46, 0x49, 0xfb])
        bytes[7] = 3
        bytes[23] = 16
        bytes[27] = 4
        bytes[103] = 104
        try bytes.write(to: source)
        let tool = sdk.root.appendingPathComponent("emulator/qemu-img")
        let ran = files.root.appendingPathComponent("invoked")
        func install(_ convert: String, compare: Int = 0) throws {
            let script = """
            #!/bin/sh
            echo "$1" >> "$HOME/invoked"
            case "$1" in
                convert) \(convert) ;;
                check) exit 0 ;;
                compare) exit \(compare) ;;
                *) exit 1 ;;
            esac
            """
            try Data(script.utf8).write(to: tool)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        }
        func compact() throws -> Int64 { try DiskCompactor.compact(files, sdk: sdk) }
        try install("exit 1")
        try withExtendedLifetime(DeviceLock(files)) {
            XCTAssertThrowsError(try compact())
        }
        let sdkLock = files.avd.appendingPathComponent("hardware-qemu.ini.lock")
        try Data().write(to: sdkLock)
        XCTAssertThrowsError(try compact())
        try manager.removeItem(at: sdkLock)
        var unsafe = bytes
        unsafe[15] = 104
        unsafe[19] = 2
        unsafe.replaceSubrange(104..<106, with: "..".utf8)
        try unsafe.write(to: source)
        XCTAssertThrowsError(try compact())
        try manager.removeItem(at: source)
        try manager.createSymbolicLink(at: source, withDestinationURL: files.imagePin)
        XCTAssertThrowsError(try compact())
        try manager.removeItem(at: source)
        XCTAssertFalse(manager.fileExists(atPath: ran.path))
        try bytes.write(to: source)
        XCTAssertThrowsError(try compact())
        try install("echo damaged > \"$8\"")
        XCTAssertThrowsError(try compact())
        let smaller = "dd if=\"$7\" of=\"$8\" bs=104 count=1"
        try install(smaller, compare: 1)
        XCTAssertThrowsError(try compact())
        XCTAssertTrue(try String(contentsOf: ran, encoding: .utf8).hasSuffix("convert\ncheck\ncompare\n"))
        XCTAssertTrue(try Data(contentsOf: source) == bytes)
        XCTAssertFalse(try manager.contentsOfDirectory(atPath: files.avd.path).contains { $0.hasPrefix(".compact-") })
        try install("cp \"$7\" \"$8\"")
        XCTAssertEqual(try compact(), 0)
        XCTAssertTrue(try Data(contentsOf: source) == bytes)
        // An emulator may acquire its own lock while the conversion runs.
        try install(smaller + " && touch \"\(sdkLock.path)\"")
        XCTAssertThrowsError(try compact())
        XCTAssertTrue(try Data(contentsOf: source) == bytes)
        try manager.removeItem(at: sdkLock)
        try install(smaller)
        XCTAssertTrue(try compact() > 0)
        XCTAssertTrue(try Data(contentsOf: source) == bytes.prefix(104))
    }

    func testDiskSelectionRejectsLinks() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("Original"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        try files.configure(.defaultProfile, sdk: sdk)
        try FileManager.default.createSymbolicLink(at: files.avd.appendingPathComponent("userdata-qemu.img"),
                                                    withDestinationURL: root.appendingPathComponent("missing"))
        XCTAssertThrowsError(try files.diskSizeGiB())
        XCTAssertThrowsError(try files.configure(.defaultProfile, sdk: sdk))
    }

    func testPreferredTransportFallsBackWithoutTakingAnOccupiedPort() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PlayerError("test socket") }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = UInt16(5555).bigEndian
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        // A port already occupied by another emulator is also a valid test case.
        guard result == 0 || errno == EADDRINUSE else { throw PlayerError("could not simulate occupied port") }
        let endpoints = try Endpoints.available(preferADB5555: true)
        XCTAssertNotEqual(endpoints.console, 5554)
        XCTAssertNotEqual(endpoints.adb, 5555)
        XCTAssertNotEqual(endpoints.adb, 5037)
        XCTAssertTrue((5556...5584).contains(endpoints.console))
    }

    func testSessionOptionsAndSafeEmulatorArguments() throws {
        var settings = PlayerSettings()
        settings.performance.fastGPU = true
        settings.display.enhancedGraphics = true
        settings.device.phone = "+1 (555) 010-1000"
        settings.developer.cutout = .centered
        settings.display.kind = .phone
        let plan = try settings.runtimePlan
        XCTAssertTrue(plan.guest.fastGPU)
        XCTAssertTrue(plan.preferADB5555)
        XCTAssertTrue(plan.enhancedGraphics)
        XCTAssertEqual(plan.screen, settings.display.phone)
        let endpoints = Endpoints(console: 5554, adb: 56222, grpc: 57222)
        let args = endpoints.emulatorArguments(plan.profile, fastGPU: plan.guest.fastGPU)
        XCTAssertTrue(args.contains("host"))
        XCTAssertFalse(args.contains("auto"))
        XCTAssertFalse(args.joined().contains("15550101000"))
        XCTAssertFalse(args.contains("-wipe-data"))
        XCTAssertFalse(String(describing: plan).contains("15550101000"))
        settings.device.phone = "123+456"
        XCTAssertThrowsError(try settings.runtimePlan)
    }
}
