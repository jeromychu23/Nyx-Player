import Darwin
import Foundation

/// Validates alternate VM roots and performs conservative, offline-only migration.
///
/// Settings and identifiers deliberately remain in the original application-support
/// root. Only the AVD tree and its system-image pin are copied.
enum StorageLocation {
    private static let markerName = ".nyx-player-storage"
    private static let markerContents = "Nyx Player VM storage v1\n"
    private static let minimumHeadroom: Int64 = 4 * 1_024 * 1_024 * 1_024

    static func resolve(configuredPath: String?, fallbackRoot: URL) throws -> URL {
        guard let configuredPath,
              !configuredPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return fallbackRoot.standardizedFileURL
        }
        guard configuredPath.hasPrefix("/") else {
            throw PlayerError("裝置儲存位置必須是絕對路徑。")
        }
        let requested = URL(fileURLWithPath: configuredPath, isDirectory: true).standardizedFileURL
        try rejectLeafSymbolicLink(requested)
        let root = requested.resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PlayerError("找不到所選的裝置儲存位置。請重新連接外接磁碟，或在「全域」按「還原」切回預設裝置。")
        }
        guard try isRecognizedRoot(root) else {
            throw PlayerError("所選位置不是 Nyx Player 建立的裝置儲存空間。")
        }
        return root
    }

    static func createNew(at destination: URL, sourceRoot: URL) throws {
        let requestedTarget = destination.standardizedFileURL
        let requestedSource = sourceRoot.standardizedFileURL
        try rejectLeafSymbolicLink(requestedTarget)
        try rejectLeafSymbolicLink(requestedSource)
        let target = requestedTarget.resolvingSymlinksInPath().standardizedFileURL
        try validateRelationship(requestedSource.resolvingSymlinksInPath().standardizedFileURL, target)
        try requireVacantTarget(target)
        try validateParent(of: target)
        try requireCapacity(at: target.deletingLastPathComponent(), bytes: minimumHeadroom)

        var created = false
        do {
            try FileManager.default.createDirectory(
                at: target, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            created = true
            try privateWrite(Data(markerContents.utf8), to: target.appendingPathComponent(markerName))
        } catch {
            if created { cleanupFreshTarget(target) }
            throw PlayerError("無法建立新的裝置儲存空間：\(error.localizedDescription)")
        }
    }

    static func migrate(from source: URL, to destination: URL,
                        avdName: String = PlayerFiles.avdName,
                        destinationAVDName: String? = nil) throws {
        let targetAVDName = destinationAVDName ?? avdName
        guard PlayerFiles.validAVDName(avdName), PlayerFiles.validAVDName(targetAVDName) else {
            throw PlayerError("AVD 名稱無效，無法安全搬移。")
        }
        let requestedSource = source.standardizedFileURL
        let requestedDestination = destination.standardizedFileURL
        try rejectLeafSymbolicLink(requestedSource)
        try rejectLeafSymbolicLink(requestedDestination)
        let source = requestedSource.resolvingSymlinksInPath().standardizedFileURL
        let destination = requestedDestination.resolvingSymlinksInPath().standardizedFileURL
        try validateRelationship(source, destination)
        try rejectLeafSymbolicLink(source)
        try requireVacantTarget(destination)
        try validateParent(of: destination)

        let lock = try OfflineLock(root: source)
        defer { lock.unlock() }

        let android = source.appendingPathComponent(".android", isDirectory: true)
        let avdHome = android.appendingPathComponent("avd", isDirectory: true)
        let avd = avdHome.appendingPathComponent(
            avdName + ".avd", isDirectory: true)
        let descriptor = avdHome.appendingPathComponent(avdName + ".ini")
        try rejectLeafSymbolicLink(android)
        try rejectLeafSymbolicLink(avdHome)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: avd.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PlayerError("原裝置沒有可遷移的 AVD 資料。")
        }
        guard FileManager.default.fileExists(atPath: descriptor.path) else {
            throw PlayerError("原裝置缺少 AVD 描述檔，無法安全搬移。")
        }
        try lock.checkEmulator(in: avd)
        try rejectSymbolicLinks(in: avd)
        try rejectLeafSymbolicLink(descriptor)
        try validateQCOWBackingFiles(in: avd)

        let allocated = try allocatedBytes(in: avd)
        try requireCapacity(
            at: destination.deletingLastPathComponent(),
            bytes: allocated + minimumHeadroom)

        let staging = destination.deletingLastPathComponent().appendingPathComponent(
            ".\(destination.lastPathComponent).migrating-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            let stagedAVDHome = staging.appendingPathComponent(".android/avd", isDirectory: true)
            try FileManager.default.createDirectory(
                at: stagedAVDHome, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let stagedAVD = stagedAVDHome.appendingPathComponent(targetAVDName + ".avd", isDirectory: true)
            try FileManager.default.copyItem(at: avd, to: stagedAVD)
            try FileManager.default.copyItem(
                at: descriptor,
                to: stagedAVDHome.appendingPathComponent(targetAVDName + ".ini"))
            try copyPrivateADBKeys(from: android, to: staging.appendingPathComponent(".android"))
            for pinName in ["system-image", "system-image-kind"] {
                let pin = source.appendingPathComponent(pinName)
                if FileManager.default.fileExists(atPath: pin.path) {
                    try rejectLeafSymbolicLink(pin)
                    try FileManager.default.copyItem(at: pin, to: staging.appendingPathComponent(pinName))
                }
            }
            try rewriteAVDDescriptor(in: staging, oldRoot: source, newRoot: destination,
                                     oldAVDName: avdName, newAVDName: targetAVDName)
            if targetAVDName != avdName {
                try rewriteAVDConfigId(in: stagedAVD, newAVDName: targetAVDName)
            }
            try privateWrite(Data(markerContents.utf8), to: staging.appendingPathComponent(markerName))
            try FileManager.default.moveItem(at: staging, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw PlayerError("裝置資料遷移失敗，原裝置已完整保留：\(error.localizedDescription)")
        }
    }

    static func isRecognizedRoot(_ root: URL) throws -> Bool {
        let marker = root.appendingPathComponent(markerName)
        try rejectLeafSymbolicLink(marker)
        let values: URLResourceValues
        do {
            values = try marker.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        } catch {
            return false
        }
        guard values.isRegularFile == true, let size = values.fileSize, size <= 128 else {
            return false
        }
        guard let data = try? Data(contentsOf: marker),
              data.count == size,
              let value = String(data: data, encoding: .utf8) else { return false }
        return value == markerContents
    }

    private static func copyPrivateADBKeys(from sourceAndroid: URL, to destinationAndroid: URL) throws {
        for name in ["adbkey", "adbkey.pub"] {
            let source = sourceAndroid.appendingPathComponent(name)
            var info = stat()
            guard lstat(source.path, &info) == 0 else {
                if errno == ENOENT { continue }
                throw PlayerError("無法檢查此裝置的 ADB 授權檔。")
            }
            guard (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_size >= 0, info.st_size <= 1_048_576 else {
                throw PlayerError("此裝置的 ADB 授權檔不是安全的 regular file。")
            }
            let data = try Data(contentsOf: source, options: [.mappedIfSafe])
            guard data.count == Int(info.st_size) else {
                throw PlayerError("讀取此裝置的 ADB 授權檔時內容發生變化，已停止搬移。")
            }
            try privateWrite(data, to: destinationAndroid.appendingPathComponent(name))
        }
    }

    private static func validateRelationship(_ source: URL, _ destination: URL) throws {
        let sourcePath = source.resolvingSymlinksInPath().standardizedFileURL.path
        let destinationPath = destination.resolvingSymlinksInPath().standardizedFileURL.path
        let sourcePrefix = sourcePath.hasSuffix("/") ? sourcePath : sourcePath + "/"
        let destinationPrefix = destinationPath.hasSuffix("/") ? destinationPath : destinationPath + "/"
        guard sourcePath != destinationPath,
              !sourcePath.hasPrefix(destinationPrefix),
              !destinationPath.hasPrefix(sourcePrefix) else {
            throw PlayerError("新舊裝置儲存位置不可相同或互相包含。")
        }
    }

    private static func requireVacantTarget(_ target: URL) throws {
        var info = stat()
        if lstat(target.path, &info) == 0 {
            throw PlayerError("目的位置已有資料。請選擇新的子資料夾名稱，以免覆寫檔案。")
        }
    }

    private static func validateParent(of target: URL) throws {
        let parent = target.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw PlayerError("目的位置的父資料夾不存在。")
        }
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw PlayerError("目的位置無法寫入。")
        }
    }

    private static func rejectSymbolicLinks(in url: URL) throws {
        try rejectLeafSymbolicLink(url)
        var traversalFailed = false
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [], errorHandler: { _, _ in
                traversalFailed = true
                return false
            }) else {
            throw PlayerError("無法檢查裝置資料內容，已停止搬移。")
        }
        for case let child as URL in enumerator {
            if (try child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw PlayerError("裝置資料內含符號連結，已停止以免複製外部檔案。")
            }
        }
        if traversalFailed {
            throw PlayerError("無法完整檢查裝置資料內容，已停止搬移。")
        }
    }

    private static func rejectLeafSymbolicLink(_ url: URL) throws {
        var info = stat()
        if lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK {
            throw PlayerError("裝置儲存路徑不可使用符號連結。")
        }
    }

    private static func validateQCOWBackingFiles(in root: URL) throws {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]) else { return }
        for case let file as URL in enumerator {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            guard let header = try? handle.read(upToCount: 24), header.count >= 24,
                  header.prefix(4) == Data([0x51, 0x46, 0x49, 0xfb]) else { continue }
            let backingOffset = header[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let backingSize = header[16..<20].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            if backingOffset == 0 && backingSize == 0 { continue }
            guard backingOffset > 0, backingSize > 0, backingSize <= 4_096,
                  backingOffset <= UInt64.max - UInt64(backingSize) else {
                throw PlayerError("AVD 磁碟的 backing file header 無效，無法安全搬移。")
            }
            try handle.seek(toOffset: backingOffset)
            guard let nameData = try handle.read(upToCount: Int(backingSize)),
                  nameData.count == Int(backingSize),
                  let name = String(data: nameData, encoding: .utf8),
                  !name.isEmpty, !name.hasPrefix("/"),
                  !name.split(separator: "/").contains("..") else {
                throw PlayerError("AVD 磁碟使用外部或無效的 backing file，無法安全搬移。")
            }
            let backing = file.deletingLastPathComponent()
                .appendingPathComponent(name).standardizedFileURL
            let rootPath = root.standardizedFileURL.path + "/"
            var backingIsDirectory: ObjCBool = false
            guard backing.path.hasPrefix(rootPath),
                  FileManager.default.fileExists(
                    atPath: backing.path, isDirectory: &backingIsDirectory),
                  !backingIsDirectory.boolValue else {
                throw PlayerError("AVD 磁碟的 backing file 不在裝置資料內，無法安全搬移。")
            }
        }
    }

    private static func rewriteAVDDescriptor(in root: URL, oldRoot: URL, newRoot: URL,
                                             oldAVDName: String, newAVDName: String) throws {
        let descriptor = root.appendingPathComponent(".android/avd/\(newAVDName).ini")
        guard FileManager.default.fileExists(atPath: descriptor.path) else { return }
        let old = try String(contentsOf: descriptor, encoding: .utf8)
        var lines = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let pathLines = lines.indices.filter { lines[$0].hasPrefix("path=") }
        guard pathLines.count == 1 else {
            throw PlayerError("AVD 描述檔不含預期的原始位置，無法安全搬移。")
        }
        let index = pathLines[0]
        let storedPath = String(lines[index].dropFirst("path=".count))
        let stored = URL(fileURLWithPath: storedPath, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        let expected = oldRoot.appendingPathComponent(
            ".android/avd/\(oldAVDName).avd", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        guard stored == expected else {
            throw PlayerError("AVD 描述檔指向其他位置，無法安全搬移。")
        }
        lines[index] = "path=" + newRoot.appendingPathComponent(
            ".android/avd/\(newAVDName).avd", isDirectory: true).path
        let rewritten = lines.joined(separator: "\n")
        try privateWrite(Data(rewritten.utf8), to: descriptor)
    }

    private static func rewriteAVDConfigId(in avd: URL, newAVDName: String) throws {
        let config = avd.appendingPathComponent("config.ini")
        guard FileManager.default.fileExists(atPath: config.path) else { return }
        let old = try String(contentsOf: config, encoding: .utf8)
        var lines = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for index in lines.indices {
            if lines[index].hasPrefix("AvdId=") {
                lines[index] = "AvdId=\(newAVDName)"
            } else if lines[index].hasPrefix("avd.ini.displayname=") {
                lines[index] = "avd.ini.displayname=\(newAVDName)"
            }
        }
        try privateWrite(Data(lines.joined(separator: "\n").utf8), to: config)
    }

    private static func allocatedBytes(in root: URL) throws -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.fileAllocatedSizeKey, .isRegularFileKey],
            options: []) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys: [.fileAllocatedSizeKey, .isRegularFileKey])
            if values.isRegularFile == true { total += Int64(values.fileAllocatedSize ?? 0) }
        }
        return total
    }

    private static func requireCapacity(at url: URL, bytes: Int64) throws {
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values.volumeAvailableCapacityForImportantUsage, available < bytes {
            throw PlayerError("目的磁碟可用空間不足。至少還需要 \(bytes / 1_000_000_000) GB。")
        }
    }

    private static func privateWrite(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func cleanupFreshTarget(_ target: URL) {
        let manager = FileManager.default
        guard let contents = try? manager.contentsOfDirectory(
            at: target, includingPropertiesForKeys: nil),
              contents.allSatisfy({ $0.lastPathComponent == markerName }) else { return }
        for item in contents { try? manager.removeItem(at: item) }
        try? manager.removeItem(at: target)
    }
}

final class OfflineLock {
    private var descriptor: Int32

    init(root: URL) throws {
        let path = root.appendingPathComponent("session.lock").path
        descriptor = Darwin.open(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw PlayerError("找不到原裝置的 session lock，無法確認已離線。")
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            descriptor = -1
            throw PlayerError("裝置仍在執行中，請完整關機後再試。")
        }
    }

    func checkEmulator(in avd: URL) throws {
        var info = stat()
        guard lstat(avd.appendingPathComponent("hardware-qemu.ini.lock").path, &info) < 0,
              errno == ENOENT else {
            throw PlayerError("無法確認 Android Emulator 已停止，請完整關機並確認磁碟連線。")
        }
    }

    func unlock() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
        descriptor = -1
    }

    deinit { unlock() }
}
