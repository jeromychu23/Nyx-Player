import Darwin
import Foundation

/// Manages writable system-partition QCOW2 diff layers for isolated Developer (google_apis) AVDs.
/// Google Play AVDs are strictly rejected at every entry point.
enum SystemDiskOverlay {
    static let overlayFilenames = [
        "system.img.qcow2",
        "vendor.img.qcow2",
        "system-qemu.img.qcow2",
        "vendor-qemu.img.qcow2"
    ]

    static func diffLayerURLs(in files: PlayerFiles) throws -> [URL] {
        for dir in [files.root, files.android, files.avdHome, files.avd] {
            try files.rejectSymlink(dir)
        }
        let manager = FileManager.default
        guard manager.fileExists(atPath: files.avd.path) else { return [] }
        var existing = [URL]()
        for name in overlayFilenames {
            let url = files.avd.appendingPathComponent(name)
            try files.rejectSymlink(url)
            if manager.fileExists(atPath: url.path) {
                existing.append(url)
            }
        }
        return existing
    }

    static func diffLayerBytes(in files: PlayerFiles) throws -> Int64 {
        let urls = try diffLayerURLs(in: files)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var total: Int64 = 0
        for url in urls {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true else {
                throw PlayerError("系統差異層不是有效的檔案，已停止讀取。")
            }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// Removes writable system-partition diff layers while preserving userdata.
    /// Must only run offline on a Developer (`google_apis`) device.
    @discardableResult
    static func reset(_ files: PlayerFiles, imageKind: SystemImageKind) throws -> Int64 {
        guard imageKind.allowsDeveloperPrivileges else {
            throw PlayerError("Google Play 映像不支援可寫系統磁碟或差異層還原。")
        }
        if let pinned = try files.pinnedImageKind(), !pinned.allowsDeveloperPrivileges {
            throw PlayerError("此裝置綁定 Google Play 映像，禁止操作系統磁碟差異層。")
        }
        let lease = try DeviceLock(files)
        return try withExtendedLifetime(lease) {
            var lockInfo = stat()
            guard lstat(files.avd.appendingPathComponent("hardware-qemu.ini.lock").path, &lockInfo) < 0,
                  errno == ENOENT else {
                throw PlayerError("請等開發者裝置完全關機後，再還原系統磁碟差異層。")
            }
            let urls = try diffLayerURLs(in: files)
            let bytes = try diffLayerBytes(in: files)
            let manager = FileManager.default
            for url in urls {
                var info = stat()
                guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
                    throw PlayerError("系統差異層檔案狀態異常，已停止還原。")
                }
                try manager.removeItem(at: url)
            }
            // Invalidate any Quick Boot snapshot so RAM is never restored against a reset system partition.
            let snapshots = files.avd.appendingPathComponent("snapshots")
            let defaultBoot = snapshots.appendingPathComponent("default_boot")
            try files.rejectSymlink(snapshots)
            try files.rejectSymlink(defaultBoot)
            if manager.fileExists(atPath: defaultBoot.path) {
                try manager.removeItem(at: defaultBoot)
            }
            let receipt = files.root.appendingPathComponent("quick-boot.receipt")
            try files.rejectSymlink(receipt)
            if manager.fileExists(atPath: receipt.path) {
                try manager.removeItem(at: receipt)
            }
            return bytes
        }
    }
}
