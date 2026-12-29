import Darwin
import Foundation

struct DeviceRecord: Codable, Equatable, Identifiable {
    let id: String
    var index: Int
    var name: String
    var avdName: String
    var storagePath: String
    var imageKind: SystemImageKind
    var createdAt: Date

    var isPrimary: Bool { id == DeviceRegistry.primaryID }
}

struct DeviceRegistryDocument: Codable, Equatable {
    var version = 1
    var devices: [DeviceRecord]
}

/// Manages `devices.json` so multiple isolated Android devices (Google Play or Developer)
/// can be created, cloned, renamed, deleted, and booted concurrently without AVD or port collisions.
final class DeviceRegistry {
    static let primaryID = "primary"
    let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    var fileURL: URL { root.appendingPathComponent("devices.json") }
    /// Sibling directory keeps each device's HOME and AVD storage strictly non-nested from the primary root.
    var devicesDirectory: URL {
        root.deletingLastPathComponent()
            .appendingPathComponent(root.lastPathComponent + " Devices", isDirectory: true)
            .standardizedFileURL
    }
    private var lockURL: URL { root.appendingPathComponent("registry.lock") }

    func settingsFiles(for record: DeviceRecord,
                       identifierStore: (any IdentifierStore)? = nil) -> PlayerFiles {
        let base = record.isPrimary ? root : URL(fileURLWithPath: record.storagePath, isDirectory: true)
        return PlayerFiles(root: base, avdName: record.avdName, identifierStore: identifierStore)
    }

    func storageFiles(for record: DeviceRecord,
                      configuredCustomDirectory: String? = nil,
                      identifierStore: (any IdentifierStore)? = nil) throws -> PlayerFiles {
        if record.isPrimary {
            let resolved = try StorageLocation.resolve(configuredPath: configuredCustomDirectory,
                                                       fallbackRoot: root)
            return PlayerFiles(root: resolved, avdName: record.avdName, identifierStore: identifierStore)
        }
        let path = record.storagePath
        let resolved = try StorageLocation.resolve(configuredPath: path, fallbackRoot: root)
        return PlayerFiles(root: resolved, avdName: record.avdName, identifierStore: identifierStore)
    }

    private func rejectSymlink(_ url: URL) throws {
        var info = stat()
        if lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK {
            throw PlayerError("無法使用指向其他位置的裝置註冊資料。")
        }
    }

    private func withRegistryLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try rejectSymlink(root)
        let fd = open(lockURL.path,
                      O_RDWR | O_CREAT | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PlayerError("裝置清單正被其他程序使用，請稍後再試。") }
        defer { close(fd) }
        return try body()
    }

    private func validateName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw PlayerError("裝置名稱需為 1 至 32 個字元。")
        }
        return trimmed
    }

    private func validateDocument(_ doc: DeviceRegistryDocument) throws {
        guard doc.version == 1 else {
            throw PlayerError("不支援此版本的 devices.json（版本 \(doc.version)），已保留原檔。")
        }
        guard !doc.devices.isEmpty else {
            throw PlayerError("devices.json 內容異常，至少需保留一台裝置。")
        }
        var ids = Set<String>()
        var avds = Set<String>()
        var paths = Set<String>()
        for device in doc.devices {
            guard !device.id.isEmpty, ids.insert(device.id).inserted else {
                throw PlayerError("devices.json 包含重複或無效的裝置識別碼。")
            }
            guard PlayerFiles.validAVDName(device.avdName), avds.insert(device.avdName).inserted else {
                throw PlayerError("devices.json 包含重複或無效的 AVD 名稱。")
            }
            guard device.storagePath.hasPrefix("/") else {
                throw PlayerError("devices.json 包含無效的裝置路徑。")
            }
            let normalized = URL(fileURLWithPath: device.storagePath).standardizedFileURL.path
            guard paths.insert(normalized).inserted else {
                throw PlayerError("devices.json 中有多台裝置共用同一個儲存路徑。")
            }
            _ = try validateName(device.name)
        }
    }

    private func bootstrapRecords() -> [DeviceRecord] {
        let primaryFiles = PlayerFiles(root: root)
        let settings = (try? primaryFiles.loadSettings()) ?? PlayerSettings(profile: primaryFiles.loadProfile())
        let primaryStorage: String
        if let custom = settings.global.customDirectory, !custom.isEmpty {
            primaryStorage = URL(fileURLWithPath: custom, isDirectory: true).standardizedFileURL.path
        } else {
            primaryStorage = root.path
        }
        let primaryKind = (try? primaryFiles.pinnedImageKind()) ?? settings.imageKind
        return [
            DeviceRecord(id: Self.primaryID, index: 0, name: settings.device.name,
                         avdName: PlayerFiles.avdName, storagePath: primaryStorage,
                         imageKind: primaryKind, createdAt: Date())
        ]
    }

    private func readUnlocked() throws -> [DeviceRecord] {
        try rejectSymlink(root)
        try rejectSymlink(fileURL)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return bootstrapRecords()
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let doc = try decoder.decode(DeviceRegistryDocument.self, from: data)
        try validateDocument(doc)
        return doc.devices.sorted { $0.index < $1.index }
    }

    private func writeUnlocked(_ devices: [DeviceRecord]) throws {
        let doc = DeviceRegistryDocument(version: 1, devices: devices.sorted { $0.index < $1.index })
        try validateDocument(doc)
        try rejectSymlink(fileURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(doc)
        try PlayerFiles.privateWrite(data, to: fileURL)
    }

    func load() throws -> [DeviceRecord] {
        try rejectSymlink(root)
        try rejectSymlink(fileURL)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return bootstrapRecords()
        }
        return try readUnlocked()
    }

    private func nextIndex(in devices: [DeviceRecord]) -> Int {
        let used = Set(devices.map(\.index))
        var candidate = 0
        while used.contains(candidate) { candidate += 1 }
        return candidate
    }

    private func uniqueAVDName(id: String, kind: SystemImageKind, existing: [DeviceRecord]) -> String {
        let prefix = kind == .developer ? "Nyx_Dev_" : "Nyx_Device_"
        let token = String(id.replacingOccurrences(of: "-", with: "").prefix(8))
        var candidate = prefix + token
        var suffix = 1
        let used = Set(existing.map(\.avdName))
        while used.contains(candidate) {
            candidate = "\(prefix)\(token)_\(suffix)"
            suffix += 1
        }
        return candidate
    }

    @discardableResult
    func createDevice(name: String, imageKind: SystemImageKind = .playStore,
                      profile: Profile = .defaultProfile, screen: ScreenSpec = .defaultTablet,
                      directory: URL? = nil,
                      identifierStore: (any IdentifierStore)? = nil) throws -> DeviceRecord {
        let cleanName = try validateName(name)
        guard profile.supported, screen.valid else { throw PlayerError("裝置規格無效。") }
        return try withRegistryLock {
            var devices = try readUnlocked()
            let id = UUID().uuidString.lowercased()
            let avdName = uniqueAVDName(id: id, kind: imageKind, existing: devices)
            let targetDir: URL
            if let directory {
                targetDir = directory.standardizedFileURL
            } else {
                try FileManager.default.createDirectory(at: devicesDirectory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try rejectSymlink(devicesDirectory)
                targetDir = devicesDirectory.appendingPathComponent(id, isDirectory: true).standardizedFileURL
            }
            try StorageLocation.createNew(at: targetDir, sourceRoot: root)
            let newFiles = PlayerFiles(root: targetDir, avdName: avdName, identifierStore: identifierStore)
            do {
                try PlayerFiles.privateWrite(Data(imageKind.rawValue.utf8), to: newFiles.imageKindPin)
                var settings = PlayerSettings(profile: profile, imageKind: imageKind)
                settings.device.name = cleanName
                if ScreenSpec.tablets.contains(screen) {
                    settings.display.kind = .tablet
                    settings.display.tablet = screen
                } else if ScreenSpec.phones.contains(screen) {
                    settings.display.kind = .phone
                    settings.display.phone = screen
                } else {
                    settings.display.kind = .custom
                    settings.display.custom = screen
                }
                try newFiles.saveSettings(settings, imei: "")
                let record = DeviceRecord(id: id, index: nextIndex(in: devices), name: cleanName,
                                          avdName: avdName, storagePath: targetDir.path,
                                          imageKind: imageKind, createdAt: Date())
                devices.append(record)
                try writeUnlocked(devices)
                return record
            } catch {
                try? FileManager.default.removeItem(at: targetDir)
                throw error
            }
        }
    }

    @discardableResult
    func cloneDevice(id: String, newName: String, directory: URL? = nil,
                     identifierStore: (any IdentifierStore)? = nil) throws -> DeviceRecord {
        let cleanName = try validateName(newName)
        return try withRegistryLock {
            var devices = try readUnlocked()
            guard let source = devices.first(where: { $0.id == id }) else {
                throw PlayerError("找不到要複製的裝置。")
            }
            let sourceSettingsFiles = settingsFiles(for: source, identifierStore: identifierStore)
            let sourceSettings = (try? sourceSettingsFiles.loadSettings())
                ?? PlayerSettings(imageKind: source.imageKind)
            let sourceStorage = try storageFiles(for: source,
                                                 configuredCustomDirectory: sourceSettings.global.customDirectory,
                                                 identifierStore: identifierStore)
            let newID = UUID().uuidString.lowercased()
            let newAVD = uniqueAVDName(id: newID, kind: source.imageKind, existing: devices)
            let targetDir: URL
            if let directory {
                targetDir = directory.standardizedFileURL
            } else {
                try FileManager.default.createDirectory(at: devicesDirectory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try rejectSymlink(devicesDirectory)
                targetDir = devicesDirectory.appendingPathComponent(newID, isDirectory: true).standardizedFileURL
            }

            let hasAVD = FileManager.default.fileExists(atPath: sourceStorage.avd.path)
            if hasAVD {
                try StorageLocation.migrate(from: sourceStorage.root, to: targetDir,
                                            avdName: source.avdName, destinationAVDName: newAVD)
            } else {
                // Source has not booted yet; still require it to be offline if a lock exists.
                let lock = try DeviceLock(sourceStorage)
                try withExtendedLifetime(lock) {
                    try StorageLocation.createNew(at: targetDir, sourceRoot: sourceStorage.root)
                }
            }

            let cloneFiles = PlayerFiles(root: targetDir, avdName: newAVD, identifierStore: identifierStore)
            do {
                try PlayerFiles.privateWrite(Data(source.imageKind.rawValue.utf8), to: cloneFiles.imageKindPin)
                var clonedSettings = sourceSettings
                clonedSettings.imageKind = source.imageKind
                clonedSettings.device.name = cleanName
                clonedSettings.global.customDirectory = nil
                try cloneFiles.saveSettings(clonedSettings, imei: "")
                let sourceKeymap = sourceSettingsFiles.root.appendingPathComponent("keymap.json")
                if FileManager.default.fileExists(atPath: sourceKeymap.path) {
                    try rejectSymlink(sourceKeymap)
                    let keymap = try Data(contentsOf: sourceKeymap)
                    try PlayerFiles.privateWrite(keymap, to: cloneFiles.root.appendingPathComponent("keymap.json"))
                }
                let record = DeviceRecord(id: newID, index: nextIndex(in: devices), name: cleanName,
                                          avdName: newAVD, storagePath: targetDir.path,
                                          imageKind: source.imageKind, createdAt: Date())
                devices.append(record)
                try writeUnlocked(devices)
                return record
            } catch {
                try? FileManager.default.removeItem(at: targetDir)
                throw error
            }
        }
    }

    @discardableResult
    func renameDevice(id: String, newName: String,
                      identifierStore: (any IdentifierStore)? = nil) throws -> DeviceRecord {
        let cleanName = try validateName(newName)
        return try withRegistryLock {
            var devices = try readUnlocked()
            guard let idx = devices.firstIndex(where: { $0.id == id }) else {
                throw PlayerError("找不到要重新命名的裝置。")
            }
            var updated = devices[idx]
            let sFiles = settingsFiles(for: updated, identifierStore: identifierStore)
            var settings = (try? sFiles.loadSettings()) ?? PlayerSettings(imageKind: updated.imageKind)
            settings.device.name = cleanName
            let imei = (try? sFiles.loadIdentifier()) ?? ""
            try sFiles.saveSettings(settings, imei: imei)
            updated.name = cleanName
            devices[idx] = updated
            try writeUnlocked(devices)
            return updated
        }
    }

    @discardableResult
    func attachExistingDevice(name: String, storagePath: URL,
                              avdName: String = PlayerFiles.avdName,
                              identifierStore: (any IdentifierStore)? = nil) throws -> DeviceRecord {
        let cleanName = try validateName(name)
        guard PlayerFiles.validAVDName(avdName) else { throw PlayerError("AVD 名稱無效。") }
        let resolved = try StorageLocation.resolve(configuredPath: storagePath.path, fallbackRoot: root)
        return try withRegistryLock {
            var devices = try readUnlocked()
            guard !devices.contains(where: {
                URL(fileURLWithPath: $0.storagePath).standardizedFileURL.path == resolved.path
            }) else {
                throw PlayerError("這個儲存位置已在裝置清單中。")
            }
            let targetFiles = PlayerFiles(root: resolved, avdName: avdName, identifierStore: identifierStore)
            let kind = (try targetFiles.pinnedImageKind()) ?? .playStore
            let existingAVDName: String
            if FileManager.default.fileExists(atPath: targetFiles.avd.path) {
                existingAVDName = avdName
            } else {
                // Detect any single existing *.avd directory under .android/avd
                let entries = (try? FileManager.default.contentsOfDirectory(atPath: targetFiles.avdHome.path)) ?? []
                let avds = entries.filter { $0.hasSuffix(".avd") }.map { String($0.dropLast(4)) }
                    .filter(PlayerFiles.validAVDName)
                existingAVDName = avds.count == 1 ? avds[0] : uniqueAVDName(id: UUID().uuidString.lowercased(),
                                                                             kind: kind, existing: devices)
            }
            let id = UUID().uuidString.lowercased()
            let finalAVD = devices.contains(where: { $0.avdName == existingAVDName })
                ? uniqueAVDName(id: id, kind: kind, existing: devices)
                : existingAVDName
            let record = DeviceRecord(id: id, index: nextIndex(in: devices), name: cleanName,
                                      avdName: finalAVD, storagePath: resolved.path,
                                      imageKind: kind, createdAt: Date())
            devices.append(record)
            try writeUnlocked(devices)
            return record
        }
    }

    /// Removes a device from the registry. Only removes its directory on disk if it lives inside
    /// `devicesDirectory` (managed by Nyx); external or primary directories are unregistered without deleting files.
    @discardableResult
    func deleteDevice(id: String) throws -> Bool {
        try withRegistryLock {
            var devices = try readUnlocked()
            guard devices.count > 1 else {
                throw PlayerError("至少須保留一台裝置，無法刪除最後一台裝置。")
            }
            guard let idx = devices.firstIndex(where: { $0.id == id }) else {
                throw PlayerError("找不到要刪除的裝置。")
            }
            let target = devices[idx]
            guard !target.isPrimary else {
                throw PlayerError("無法刪除主要裝置，請保留主要裝置或改為刪除其他裝置。")
            }
            let targetURL = URL(fileURLWithPath: target.storagePath, isDirectory: true).standardizedFileURL
            let targetFiles = PlayerFiles(root: targetURL, avdName: target.avdName)
            let isManagedSubdir = targetURL.path.hasPrefix(devicesDirectory.standardizedFileURL.path + "/")
            if FileManager.default.fileExists(atPath: targetURL.path) {
                let lease = try DeviceLock(targetFiles)
                try withExtendedLifetime(lease) {
                    var info = stat()
                    guard lstat(targetFiles.avd.appendingPathComponent("hardware-qemu.ini.lock").path, &info) < 0,
                          errno == ENOENT else {
                        throw PlayerError("這台裝置仍在執行中，請先關機再刪除。")
                    }
                }
            }
            devices.remove(at: idx)
            try writeUnlocked(devices)
            if isManagedSubdir, FileManager.default.fileExists(atPath: targetURL.path) {
                try rejectSymlink(targetURL)
                try FileManager.default.removeItem(at: targetURL)
                return true
            }
            return false
        }
    }

    func syncRecord(id: String, name: String, storagePath: String? = nil) throws {
        let cleanName = try validateName(name)
        try withRegistryLock {
            var devices = try readUnlocked()
            guard let idx = devices.firstIndex(where: { $0.id == id }) else { return }
            let normalized = storagePath.map {
                URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path
            } ?? devices[idx].storagePath
            if devices[idx].name == cleanName && devices[idx].storagePath == normalized { return }
            devices[idx].name = cleanName
            devices[idx].storagePath = normalized
            try writeUnlocked(devices)
        }
    }

    func syncPrimary(name: String, storagePath: String) throws {
        try syncRecord(id: Self.primaryID, name: name, storagePath: storagePath)
    }
}
