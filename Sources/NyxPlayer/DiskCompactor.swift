import Darwin
import Foundation

/// Only the private, offline userdata overlay is replaceable. Never modify its base image.
enum DiskCompactor {
    static func requireSpace(size: Int64, available: Int64) throws {
        guard size > 0, available >= size, available - size >= 2 << 30 else {
            throw PlayerError("磁碟空間不足。整理需要原檔大小再加 2 GiB，請先釋放空間。")
        }
    }

    static func compact(_ files: PlayerFiles, sdk: AndroidSDK) throws -> Int64 {
        let manager = FileManager.default
        for url in [files.root, files.android, files.avdHome, files.avd, files.imagePin] {
            try files.rejectSymlink(url)
        }
        let lock = try OfflineLock(root: files.root)
        defer { lock.unlock() }
        try lock.checkEmulator(in: files.avd)
        guard try String(contentsOf: files.imagePin, encoding: .utf8) == sdk.image else {
            throw PlayerError("無法確認裝置的系統映像。")
        }
        if let pinnedKind = try files.pinnedImageKind(), pinnedKind != sdk.kind {
            throw PlayerError("無法確認裝置的系統映像類型。")
        }
        let source = files.userdataOverlay
        let before = try regularFile(source)
        let size = try virtualSize(source, base: files.avd.appendingPathComponent("userdata-qemu.img"))
        let space = try manager.attributesOfFileSystem(forPath: files.avd.path)
        try requireSpace(size: before.st_size, available: (space[.systemFreeSize] as? NSNumber)?.int64Value ?? 0)
        let emulator = sdk.emulator.deletingLastPathComponent()
        guard let tool = ["qemu-img", "qemu/darwin-aarch64/qemu-img", "bin64/qemu-img"]
            .map({ emulator.appendingPathComponent($0) }).first(where: { manager.isExecutableFile(atPath: $0.path) }) else {
            throw PlayerError("找不到 SDK 的 qemu-img，請檢查 Android Emulator 安裝。")
        }
        let staging = files.avd.appendingPathComponent(".compact-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let output = staging.appendingPathComponent("userdata.qcow2")
        func run(_ arguments: [String]) throws {
            do {
                _ = try Child.capture(tool, arguments, env: ["HOME": files.root.path, "PATH": "/usr/bin:/bin"], timeout: 1800)
            } catch {
                throw PlayerError("qemu-img \(arguments[0]) 失敗。已保留原檔，請檢查可用空間、磁碟及 SDK 版本。")
            }
        }
        try run(["convert", "-f", "qcow2", "-O", "qcow2", "-c", source.path, output.path])
        let after = try regularFile(output)
        guard try virtualSize(output, base: nil) == size else { throw PlayerError("整理後容量不符，已保留原檔。") }
        let saved = (before.st_blocks - after.st_blocks) * 512
        guard saved > 0 else { return 0 }
        try run(["check", "-f", "qcow2", output.path])
        try run(["compare", "-f", "qcow2", "-F", "qcow2", source.path, output.path])
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
        let handle = try FileHandle(forWritingTo: output)
        try handle.synchronize()
        try handle.close()
        try lock.checkEmulator(in: files.avd)
        let current = try regularFile(source)
        guard current.st_dev == before.st_dev, current.st_ino == before.st_ino,
              current.st_size == before.st_size, current.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              rename(output.path, source.path) == 0 else {
            throw PlayerError("磁碟已變動或無法置換，已停止整理。")
        }
        return saved
    }

    private static func regularFile(_ url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_size > 0 else {
            throw PlayerError("找不到可安全整理的裝置磁碟。請確認已開機過且未使用連結。")
        }
        return info
    }

    private static func virtualSize(_ url: URL, base: URL?) throws -> UInt64 {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let invalid = PlayerError("不支援此 QCOW2 標頭、快照或基底檔，已保留原檔。")
        guard let header = try file.read(upToCount: 104), header.count == 104 else { throw invalid }
        func field(_ range: Range<Int>) -> UInt64 {
            header[range].reduce(0) { ($0 << 8) | UInt64($1) }
        }
        let version = field(4..<8), size = field(24..<32)
        guard field(0..<4) == 0x514649fb, version == 2 || version == 3,
              (9...21).contains(field(20..<24)), size > 0, size.isMultiple(of: 512),
              field(32..<36) == 0, field(60..<64) == 0,
              version == 2 || field(72..<80) == 0 else { throw invalid }
        let clusterSize: UInt64 = 1 << field(20..<24)
        let headerSize = version == 2 ? 72 : field(100..<104)
        guard version == 2 || (headerSize >= 104 && headerSize <= clusterSize && headerSize.isMultiple(of: 8)) else {
            throw invalid
        }
        let offset = field(8..<16), length = Int(field(16..<20))
        if offset != 0 || length != 0 {
            guard let base, offset >= headerSize, offset < clusterSize, (1...4096).contains(length),
                  UInt64(length) <= clusterSize - offset else { throw invalid }
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: length), data.count == length,
                  let name = String(data: data, encoding: .utf8),
                  [base.lastPathComponent, base.path, base.resolvingSymlinksInPath().path].contains(name) else { throw invalid }
            _ = try regularFile(base)
            let raw = try FileHandle(forReadingFrom: base)
            defer { try? raw.close() }
            // The SDK can use an independent QCOW2 image even for the .img base.
            if try raw.read(upToCount: 4) == header.prefix(4) {
                guard try virtualSize(base, base: nil) == size else { throw invalid }
            }
        }
        return size
    }
}
