import Darwin
import Foundation
import Security

protocol IdentifierStore {
    func read() throws -> String
    func write(_ value: String) throws
}

struct KeychainIdentifier: IdentifierStore {
    let account: String
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.nyx.player.imei",
         kSecAttrAccount as String: account]
    }
    private let unavailable = PlayerError("無法存取 IMEI。請解鎖 macOS 鑰匙圈並允許 Nyx Player 存取，再試一次。")

    func read() throws -> String {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8), Profile.hasIMEIDigits(value) else { throw unavailable }
        return value
    }

    func write(_ value: String) throws {
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw unavailable }
            return
        }
        let data = [kSecValueData as String: Data(value.utf8)]
        var status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data[kSecValueData as String]
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw unavailable }
    }
}

extension PlayerFiles {
    // Settings have a stable home even when another disk owns the running VM.
    private func settingsLock() throws -> Int32 {
        try prepare()
        let fd = open(root.appendingPathComponent("settings.lock").path,
                      O_RDWR | O_CREAT | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PlayerError("無法鎖定設定，請檢查權限或稍後再試。") }
        return fd
    }

    func loadIdentifier() throws -> String {
        let fd = try settingsLock()
        defer { close(fd) }
        return try migrateIdentifier()
    }

    private func migrateIdentifier() throws -> String {
        let stored = try identifierStore.read()
        var info = stat()
        let failure = PlayerError("無法安全遷移 imei.private，已保留原檔。請檢查檔案格式、權限與鑰匙圈項目。")
        guard lstat(identifier.path, &info) == 0 else {
            if errno == ENOENT { return stored }
            throw failure
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size <= 64 else { throw failure }
        let legacy = try String(contentsOf: identifier, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        // Older versions accepted 15 digits without a checksum. Preserve them for correction in the UI.
        if !legacy.isEmpty {
            guard Profile.hasIMEIDigits(legacy), stored.isEmpty || stored == legacy else { throw failure }
            if stored.isEmpty { try identifierStore.write(legacy) }
            guard try identifierStore.read() == legacy else { throw failure }
        }
        var current = stat()
        guard lstat(identifier.path, &current) == 0, current.st_ino == info.st_ino, current.st_dev == info.st_dev,
              current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec,
              unlink(identifier.path) == 0 else { throw failure }
        return legacy.isEmpty ? stored : legacy
    }

    func saveDocument(_ data: Data, to destination: URL, imei: String) throws {
        guard imei.isEmpty || Profile.validIMEI(imei) else { throw PlayerError(Profile.imeiHint) }
        let fd = try settingsLock()
        defer { close(fd) }
        let previous = try migrateIdentifier()
        let staged = root.appendingPathComponent(".settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staged) }
        try Self.privateWrite(data, to: staged)
        if previous != imei { try identifierStore.write(imei) }
        // Commit only after chmod and Keychain succeed; a failed rename leaves the old document intact.
        guard rename(staged.path, destination.path) == 0 else {
            if previous != imei {
                do { try identifierStore.write(previous) }
                catch { throw PlayerError("設定未儲存，且無法還原 IMEI。請檢查 macOS 鑰匙圈。") }
            }
            throw PlayerError("無法儲存設定。請檢查磁碟空間與檔案權限。")
        }
    }
}
