import Foundation
import Darwin
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

final class ProcessesTests: XCTestCase {
    func testDeviceLockIsExclusiveAndReleasesOnDeinit() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root)
        var first: DeviceLock? = try DeviceLock(files)
        XCTAssertNotNil(first)
        XCTAssertThrowsError(try DeviceLock(files))
        first = nil
        XCTAssertNoThrow(try DeviceLock(files))
    }

    func testEndpointAllocationAndEnvironmentAreIsolated() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        let endpoints = try Endpoints.available()

        XCTAssertEqual(endpoints.console % 2, 0)
        XCTAssertTrue((5556...5584).contains(endpoints.console))
        XCTAssertNotEqual(endpoints.adb, endpoints.console)
        XCTAssertNotEqual(endpoints.grpc, endpoints.console)
        XCTAssertNotEqual(endpoints.adb, endpoints.grpc)
        XCTAssertEqual(endpoints.serial, "emulator-\(endpoints.console)")

        let env = endpoints.environment(files: files, sdk: sdk)
        XCTAssertEqual(env["HOME"], files.root.path)
        XCTAssertEqual(env["ANDROID_USER_HOME"], files.android.path)
        XCTAssertEqual(env["ANDROID_AVD_HOME"], files.avdHome.path)
        XCTAssertEqual(env["ANDROID_ADB_SERVER_PORT"], String(endpoints.adb))
        XCTAssertEqual(env["ADB_SERVER_SOCKET"], "tcp:\(endpoints.adb)")
        XCTAssertEqual(env["ADB_USB"], "0")
        XCTAssertEqual(env["ADB_MDNS"], "0")
        XCTAssertEqual(env["TOKIO_WORKER_THREADS"], "2")
        XCTAssertEqual(env["LP_NUM_THREADS"], "4")
        XCTAssertEqual(env["ANDROID_EMU_VK_SELECT_ICD"], "moltenvk")
        XCTAssertNil(env["GALLIVM_PERF"])
        XCTAssertNil(env["MESA_SHADER_CACHE_DIR"])
        let moltenEnv = endpoints.environment(files: files, sdk: sdk, cores: 4, fastGPU: true,
                                              gpuBackend: .metalMoltenAngle)
        XCTAssertEqual(moltenEnv["ANDROID_EMU_VK_SELECT_ICD"], "moltenvk")
        XCTAssertNil(moltenEnv["GALLIVM_PERF"])
        XCTAssertNil(moltenEnv["MESA_SHADER_CACHE_DIR"])
        let kosmicEnv = endpoints.environment(files: files, sdk: sdk, cores: 4, fastGPU: true,
                                              gpuBackend: .metalKosmicAngle)
        XCTAssertNil(kosmicEnv["ANDROID_EMU_VK_SELECT_ICD"])
        XCTAssertNil(kosmicEnv["GALLIVM_PERF"])
        XCTAssertNil(kosmicEnv["MESA_SHADER_CACHE_DIR"])
        XCTAssertEqual(endpoints.environment(files: files, sdk: sdk, cores: 2, fastGPU: false,
                                             hostCPUs: 4)["LP_NUM_THREADS"], "2")
        XCTAssertEqual(endpoints.environment(files: files, sdk: sdk, cores: 8, fastGPU: false,
                                             hostCPUs: 12)["LP_NUM_THREADS"], "8")
        XCTAssertFalse(env["PATH", default: ""].contains("/usr/local/bin"))
        XCTAssertEqual(endpoints.adbTarget,
                       ["-H", "127.0.0.1", "-P", String(endpoints.adb), "-s", endpoints.serial])
    }

    func testSoftwareRenderThreadsAndEnvironment() throws {
        let cases: [(hostCPUs: Int, guestCores: Int, expected: Int)] = [
            (4, 2, 2), (4, 4, 2), (4, 8, 2),
            (8, 2, 4), (8, 4, 4), (8, 8, 6),
            (12, 2, 6), (12, 4, 6), (12, 8, 8),
            (18, 2, 8), (18, 4, 8), (18, 8, 8),
            (2, 4, 1)
        ]
        for entry in cases {
            XCTAssertEqual(
                Endpoints.softwareRenderThreads(guestCores: entry.guestCores, fastGPU: false,
                                                hostCPUs: entry.hostCPUs),
                entry.expected,
                "hostCPUs=\(entry.hostCPUs) guestCores=\(entry.guestCores)")
        }
        XCTAssertEqual(Endpoints.softwareRenderThreads(guestCores: 2, fastGPU: true, hostCPUs: 18), 2)
        XCTAssertEqual(Endpoints.softwareRenderThreads(guestCores: 4, fastGPU: true, hostCPUs: 18), 4)
        XCTAssertEqual(Endpoints.softwareRenderThreads(guestCores: 8, fastGPU: true, hostCPUs: 18), 4)

        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        let endpoints = Endpoints(console: 5584, adb: 49152, grpc: 49153)

        let softwareEnv = endpoints.environment(files: files, sdk: sdk, cores: 4, fastGPU: false, hostCPUs: 12)
        XCTAssertEqual(softwareEnv["LP_NUM_THREADS"], "6")
        XCTAssertEqual(softwareEnv["GALLIVM_PERF"], "brilinear,rho_approx")
        XCTAssertEqual(softwareEnv["MESA_SHADER_CACHE_DIR"], files.mesaShaderCache.path)
        XCTAssertNil(softwareEnv["ANDROID_EMU_VK_SELECT_ICD"])

        for backend in PerformancePreferences.GPUBackend.allCases {
            let hardwareEnv = endpoints.environment(files: files, sdk: sdk, cores: 8, fastGPU: true,
                                                    gpuBackend: backend, hostCPUs: 18)
            XCTAssertEqual(hardwareEnv["LP_NUM_THREADS"], "4")
            XCTAssertNil(hardwareEnv["GALLIVM_PERF"])
            XCTAssertNil(hardwareEnv["MESA_SHADER_CACHE_DIR"])
        }
    }

    func testEmulatorArgumentsPinPortsProfileAndHeadlessMode() {
        let endpoints = Endpoints(console: 5584, adb: 49152, grpc: 49153)
        let args = endpoints.emulatorArguments(.defaultProfile)
        XCTAssertTrue(args.contains("Nyx_Tablet"))
        XCTAssertTrue(args.contains("-no-window"))
        XCTAssertTrue(args.contains("-no-snapshot"))
        XCTAssertEqual(value(after: "-port", in: args), "5584")
        XCTAssertEqual(value(after: "-grpc", in: args), "49153")
        XCTAssertEqual(value(after: "-cores", in: args), "4")
        XCTAssertEqual(value(after: "-memory", in: args), "6144")
        XCTAssertEqual(value(after: "-gpu", in: args), "host")
        XCTAssertTrue(args.contains("-GuestAngle"))
        XCTAssertTrue(args.contains("Vulkan"))
        XCTAssertEqual(value(after: "-vsync-rate", in: args), "60")

        let kosmicArgs = endpoints.emulatorArguments(.defaultProfile, fastGPU: true,
                                                     gpuBackend: .metalKosmicAngle, refreshRate: 60)
        XCTAssertTrue(kosmicArgs.contains("GuestAngle"))
        XCTAssertTrue(kosmicArgs.contains("-GLPipeChecksum"))

        let softwareArgs = endpoints.emulatorArguments(.defaultProfile, fastGPU: false, refreshRate: 60)
        XCTAssertEqual(value(after: "-gpu", in: softwareArgs), "lavapipe")
        XCTAssertEqual(features(in: softwareArgs), ["GuestAngle", "Vulkan"])
        XCTAssertFalse(softwareArgs.contains("-GuestAngle"))
        XCTAssertFalse(softwareArgs.contains("-GLPipeChecksum"))
    }

    func testDiscoveryAcceptsOnlyOwnedAVDAndExactPorts() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        try FileManager.default.createDirectory(at: files.avd, withIntermediateDirectories: true)
        let valid = discovery(files: files, console: 5584, grpc: 49153, token: "local-token")
        let connection = try XCTUnwrap(Connection(discovery: valid, files: files,
                                                  consolePort: 5584, grpcPort: 49153))
        XCTAssertEqual(connection.token, "local-token")
        XCTAssertEqual(connection.port, 49153)

        XCTAssertNil(Connection(discovery: valid.replacingOccurrences(of: "avd.id=Nyx_Tablet",
                                                                       with: "avd.id=Foreign"),
                                files: files, consolePort: 5584, grpcPort: 49153))
        XCTAssertNil(Connection(discovery: valid.replacingOccurrences(of: "port.adb=5585",
                                                                       with: "port.adb=5586"),
                                files: files, consolePort: 5584, grpcPort: 49153))
        XCTAssertNil(Connection(discovery: valid.replacingOccurrences(of: "grpc.port=49153",
                                                                       with: "grpc.port=49154"),
                                files: files, consolePort: 5584, grpcPort: 49153))
        XCTAssertNil(Connection(discovery: valid.replacingOccurrences(of: "grpc.token=local-token",
                                                                       with: "grpc.token="),
                                files: files, consolePort: 5584, grpcPort: 49153))

        let foreign = root.appendingPathComponent("foreign.avd")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        XCTAssertNil(Connection(discovery: valid.replacingOccurrences(of: files.avd.path,
                                                                       with: foreign.path),
                                files: files, consolePort: 5584, grpcPort: 49153))
    }

    func testQuickBootRestoresOnlyOneUnchangedCleanSnapshot() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        try files.configure(.defaultProfile, sdk: sdk)
        let manager = FileManager.default
        let snapshot = files.avd.appendingPathComponent("snapshots/default_boot")
        let metadata = snapshot.appendingPathComponent("snapshot.pb")
        let other = files.avd.appendingPathComponent("snapshots/manual")
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        let disk = Data("persistent userdata".utf8)
        try disk.write(to: files.userdataOverlay)
        func begin(_ backend: PerformancePreferences.GPUBackend = .metalGame,
                   enabled: Bool = true) throws -> QuickBootSession {
            try QuickBootSession(files: files, sdk: sdk, backend: backend, enabled: enabled)
        }
        func save(_ session: QuickBootSession) throws {
            try manager.createDirectory(at: snapshot, withIntermediateDirectories: true)
            try Data("metadata".utf8).write(to: metadata, options: .atomic)
            try Data("memory".utf8).write(to: snapshot.appendingPathComponent("ram.img"))
            XCTAssertTrue(try session.recordCleanExit())
        }

        let ports = Endpoints(console: 5584, adb: 49152, grpc: 49153)
        let first = try begin()
        XCTAssertEqual(first.mode, .cold)
        XCTAssertTrue(ports.emulatorArguments(.defaultProfile, quickBoot: first.mode).contains("-no-snapshot-load"))
        XCTAssertFalse(try first.recordCleanExit())
        try save(first)
        let warm = try begin()
        XCTAssertEqual(warm.mode, .restore)
        let args = ports.emulatorArguments(.defaultProfile, quickBoot: warm.mode)
        XCTAssertTrue(args.contains("-force-snapshot-load"))
        XCTAssertFalse(args.contains("-no-snapshot"))
        XCTAssertFalse(args.contains("-wipe-data"))
        XCTAssertFalse(try warm.recordCleanExit(), "A failed save must never reauthorize old RAM")

        // No fresh receipt after a crash or failed restore, even if the SDK left all files behind.
        let retry = try begin()
        XCTAssertEqual(retry.mode, .cold)
        XCTAssertFalse(manager.fileExists(atPath: snapshot.path))
        try save(retry)
        var changed = Profile.defaultProfile
        changed.cores = 2
        try files.configure(changed, sdk: sdk)
        let cpuChange = try begin()
        XCTAssertEqual(cpuChange.mode, .cold)
        try save(cpuChange)
        let gpuChange = try begin(.metalMoltenAngle)
        XCTAssertEqual(gpuChange.mode, .cold)
        try save(gpuChange)
        try Data().write(to: metadata)
        let damaged = try begin(.metalMoltenAngle)
        XCTAssertEqual(damaged.mode, .cold)
        try save(damaged)
        let off = try begin(enabled: false)
        XCTAssertEqual(off.mode, .disabled)
        XCTAssertFalse(manager.fileExists(atPath: snapshot.path))
        XCTAssertTrue(manager.fileExists(atPath: other.path))
        XCTAssertEqual(try Data(contentsOf: files.userdataOverlay), disk)
        XCTAssertEqual(try begin().mode, .cold)
    }

    func testQuickBootRejectsLinkedSnapshotAndReceipt() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        try files.configure(.defaultProfile, sdk: sdk)
        let snapshots = files.avd.appendingPathComponent("snapshots")
        let manager = FileManager.default
        let external = root.appendingPathComponent("default_boot")
        try manager.createDirectory(at: external, withIntermediateDirectories: true)
        func start() throws {
            _ = try QuickBootSession(files: files, sdk: sdk, backend: .metalGame, enabled: true)
        }
        try manager.createSymbolicLink(at: snapshots, withDestinationURL: root)
        XCTAssertThrowsError(try start())
        try manager.removeItem(at: snapshots)
        try manager.createDirectory(at: snapshots, withIntermediateDirectories: false)
        let boot = snapshots.appendingPathComponent("default_boot")
        try manager.createSymbolicLink(at: boot, withDestinationURL: external)
        XCTAssertThrowsError(try start())
        try manager.removeItem(at: boot)
        try manager.createSymbolicLink(at: files.root.appendingPathComponent("quick-boot.receipt"),
                                       withDestinationURL: external)
        XCTAssertThrowsError(try start())
        XCTAssertTrue(manager.fileExists(atPath: external.path))
    }

    func testEmulatorLockRecoveryRequiresMatchingDeadOwner() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        let sdk = try TestSupport.makeSDK(at: root.appendingPathComponent("sdk"))
        let manager = FileManager.default
        try files.configure(.defaultProfile, sdk: sdk)
        try manager.createDirectory(at: files.discovery, withIntermediateDirectories: true)
        let lock = files.avd.appendingPathComponent("hardware-qemu.ini.lock")
        let valid = discovery(files: files, console: 5584, grpc: 49153, token: "test")
        func writeRecord(pid: Int32, content: String) throws -> URL {
            try Data("\(pid)\0".utf8).write(to: lock)
            let record = files.discovery.appendingPathComponent("pid_\(pid).ini")
            try Data(content.utf8).write(to: record)
            return record
        }
        let live = try writeRecord(pid: ProcessInfo.processInfo.processIdentifier, content: valid)
        XCTAssertThrowsError(try files.configure(.defaultProfile, sdk: sdk))
        XCTAssertTrue(manager.fileExists(atPath: live.path))
        let child = try Child.launch(URL(fileURLWithPath: "/usr/bin/true"), [], env: [:])
        child.waitUntilExit()
        let record = try writeRecord(pid: child.processIdentifier,
                                     content: valid.replacingOccurrences(of: files.avd.path, with: "/foreign"))
        XCTAssertThrowsError(try files.configure(.defaultProfile, sdk: sdk))
        XCTAssertTrue(manager.fileExists(atPath: lock.path))
        try Data(valid.utf8).write(to: record)
        XCTAssertNoThrow(try files.configure(.defaultProfile, sdk: sdk))
        XCTAssertFalse(manager.fileExists(atPath: lock.path))
        XCTAssertFalse(manager.fileExists(atPath: record.path))
        XCTAssertTrue(manager.fileExists(atPath: live.path))

        // A late GPU teardown crash may leave both locks but no discovery record.
        let snapshotLock = files.avd.appendingPathComponent("snapshot.lock.lock")
        let pidBytes = Data("\(child.processIdentifier)\0".utf8)
        try pidBytes.write(to: lock)
        try pidBytes.write(to: snapshotLock)
        XCTAssertFalse(files.recoverAbandonedEmulator())
        let other = try Child.launch(URL(fileURLWithPath: "/usr/bin/true"), [], env: [:])
        other.waitUntilExit()
        XCTAssertFalse(files.recoverAbandonedEmulator(exitedChild: other))
        XCTAssertTrue(files.recoverAbandonedEmulator(exitedChild: child))
        XCTAssertFalse(manager.fileExists(atPath: lock.path))
        XCTAssertFalse(manager.fileExists(atPath: snapshotLock.path))
    }

    func testDiscoveryRejectsOversizedToken() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        try FileManager.default.createDirectory(at: files.avd, withIntermediateDirectories: true)
        let value = discovery(files: files, console: 5584, grpc: 49153,
                              token: String(repeating: "x", count: 16_384))
        XCTAssertNil(Connection(discovery: value, files: files,
                                consolePort: 5584, grpcPort: 49153))
        #if !canImport(XCTest)
        try testChildBackgroundQoSTogglesDarwinBackgroundPriority()
        try testVideoLinkBackgroundQoSAndSingleCloseCallback()
        #endif
    }

    func testChildBackgroundQoSTogglesDarwinBackgroundPriority() throws {
        XCTAssertFalse(Child.setBackgroundQoS(nil, enabled: true))

        let sleeper = try Child.launch(URL(fileURLWithPath: "/bin/sleep"), ["30"], env: [:])
        addTeardownBlock { Child.stop(sleeper, grace: 0.2) }
        let pid = sleeper.processIdentifier
        XCTAssertTrue(pid > 0)

        func taskPriority(_ targetPID: Int32) throws -> Int32 {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.stride)
            guard proc_pidinfo(targetPID, PROC_PIDTASKINFO, 0, &info, size) == size else {
                throw PlayerError("proc_pidinfo failed for pid \(targetPID)")
            }
            return info.pti_priority
        }

        let baseline = try taskPriority(pid)
        XCTAssertTrue(baseline > 4)

        XCTAssertTrue(Child.setBackgroundQoS(sleeper, enabled: true))
        XCTAssertEqual(try taskPriority(pid), 4)

        XCTAssertTrue(Child.setBackgroundQoS(sleeper, enabled: false))
        XCTAssertEqual(try taskPriority(pid), baseline)

        Child.stop(sleeper, grace: 0.2)
        XCTAssertFalse(Child.setBackgroundQoS(sleeper, enabled: true))
    }

    func testVideoLinkBackgroundQoSAndSingleCloseCallback() throws {
        let root = try TestSupport.temporaryDirectory(self)
        let files = PlayerFiles(root: root.appendingPathComponent("player"))
        try FileManager.default.createDirectory(at: files.avd, withIntermediateDirectories: true)
        let connection = try XCTUnwrap(Connection(
            discovery: discovery(files: files, console: 5584, grpc: 49153, token: "bridge-token"),
            files: files, consolePort: 5584, grpcPort: 49153))
        let fakeBridge = root.appendingPathComponent("fake-bridge.sh")
        try Data("#!/bin/sh\nIFS= read -r _token\nsleep 30\n".utf8).write(to: fakeBridge)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeBridge.path)

        let closeLock = NSLock()
        var closeCount = 0
        let closed = DispatchSemaphore(value: 0)
        let link = try VideoLink(url: fakeBridge, env: [:], connection: connection,
                                 onClose: {
                                     closeLock.withLock { closeCount += 1 }
                                     closed.signal()
                                 },
                                 onRawFrame: { _, _, _, _, _ in })
        addTeardownBlock { link.close() }

        XCTAssertTrue(link.setBackgroundQoS(true))
        XCTAssertTrue(link.setBackgroundQoS(false))

        link.close()
        XCTAssertEqual(closed.wait(timeout: .now() + 2), .success)
        link.close()
        XCTAssertEqual(closeLock.withLock { closeCount }, 1)
    }

    private func discovery(files: PlayerFiles, console: Int, grpc: Int, token: String) -> String {
        """
        avd.id=\(PlayerFiles.avdName)
        avd.dir=\(files.avd.path)
        port.serial=\(console)
        port.adb=\(console + 1)
        grpc.port=\(grpc)
        grpc.token=\(token)
        """
    }

    private func value(after option: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }

    private func features(in arguments: [String]) -> [String] {
        var result = [String]()
        var index = 0
        while index + 1 < arguments.count {
            if arguments[index] == "-feature" {
                result.append(arguments[index + 1])
                index += 2
            } else {
                index += 1
            }
        }
        return result
    }
}
