import Foundation
#if canImport(XCTest)
import XCTest
#endif
@testable import NyxPlayer

enum TestSupport {
    static func temporaryDirectory(_ test: XCTestCase) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("NyxPlayerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    static func makeSDK(at root: URL, image: String = "android-37.0",
                        tag: String = "google_apis_playstore",
                        abi: String = "arm64-v8a",
                        kind: SystemImageKind? = nil) throws -> AndroidSDK {
        let manager = FileManager.default
        for tool in ["platform-tools/adb", "emulator/emulator"] {
            let url = root.appendingPathComponent(tool)
            try manager.createDirectory(at: url.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }

        let resolvedKind = kind ?? (SystemImageKind(rawValue: tag) ?? .playStore)
        let folderTag = kind?.tagId ?? (tag == "google_apis" ? "google_apis" : "google_apis_playstore")
        let imageFolder = root.appendingPathComponent(
            "system-images/\(image)/\(folderTag)/arm64-v8a")
        try manager.createDirectory(at: imageFolder, withIntermediateDirectories: true)
        for filename in ["system.img", "vendor.img", "ramdisk.img", "kernel-ranchu"] {
            try Data(filename.utf8).write(to: imageFolder.appendingPathComponent(filename))
        }
        let properties = "SystemImage.TagId=\(tag)\nSystemImage.Abi=\(abi)\n"
        try Data(properties.utf8).write(to: imageFolder.appendingPathComponent("source.properties"))
        return AndroidSDK(root: root, image: image, kind: resolvedKind)
    }

    static func littleEndianHeader(width: UInt32, height: UInt32) -> Data {
        var littleWidth = width.littleEndian
        var littleHeight = height.littleEndian
        var data = Data(bytes: &littleWidth, count: MemoryLayout<UInt32>.size)
        data.append(Data(bytes: &littleHeight, count: MemoryLayout<UInt32>.size))
        return data
    }
}
