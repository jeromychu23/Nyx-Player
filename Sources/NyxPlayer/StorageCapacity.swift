import Foundation

enum StorageOperation { case select, create, copy }

/// The free space visible to apps comes from the emulated storage mount, not the AVD's host file size.
struct GuestStorage: Equatable {
    let totalKiB: Int64
    let availableKiB: Int64

    init?(df: String) {
        for line in df.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 6, fields[5] == "/storage/emulated" ||
                    fields[5].hasPrefix("/storage/emulated/") || fields[5] == "/sdcard",
                  let total = Int64(fields[1]), total > 0,
                  let available = Int64(fields[3]), (0...total).contains(available) else { continue }
            totalKiB = total
            availableKiB = available
            return
        }
        return nil
    }

    var summary: String {
        String(format: "可用 %.1f / %.1f GiB", Double(availableKiB) / 1_048_576, Double(totalKiB) / 1_048_576)
    }
}

extension PlayerFiles {
    static let newDiskGiB = 64

    var userdataOverlay: URL { avd.appendingPathComponent("userdata-qemu.img.qcow2") }

    var largeDevice: URL {
        root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + " 64GiB", isDirectory: true)
    }

    /// The SDK only uses the requested size when it initializes userdata. Changing the number
    /// later does not grow Android's mounted filesystem. Preserve older disks and report them honestly.
    func diskSizeGiB() throws -> Int {
        for directory in [root, android, avdHome, avd] { try rejectSymlink(directory) }
        let manager = FileManager.default
        let images = [userdataOverlay, avd.appendingPathComponent("userdata-qemu.img")]
        for image in images { try rejectSymlink(image) }
        guard let image = images.first(where: { manager.fileExists(atPath: $0.path) }) else {
            return Self.newDiskGiB
        }
        let handle = try FileHandle(forReadingFrom: image)
        defer { try? handle.close() }
        if let header = try handle.read(upToCount: 32), header.count == 32,
           header.prefix(4) == Data([0x51, 0x46, 0x49, 0xfb]) {
            let bytes = header[24..<32].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            if bytes > 0, bytes.isMultiple(of: 1 << 30) { return Int(bytes >> 30) }
        }
        let config = avd.appendingPathComponent("config.ini")
        try rejectSymlink(config)
        if let line = try String(contentsOf: config, encoding: .utf8)
            .split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("disk.dataPartition.size=") }),
           let size = line.split(separator: "=").last, size.last?.uppercased() == "G",
           let gib = Int(size.dropLast()), gib > 0 { return gib }
        throw PlayerError("無法確認原裝置的資料分割區大小，已保留原檔。")
    }
}
