import CoreGraphics
import Foundation
import Darwin

enum VideoPowerMode: String, Equatable {
    case active = "active"
    case background = "background"
    case paused = "paused"
}

enum WindowPowerPolicy {
    static func mode(isKeyWindow: Bool, appActive: Bool, appHidden: Bool,
                     miniaturized: Bool, visible: Bool, throttleInBackground: Bool) -> VideoPowerMode {
        guard throttleInBackground else { return .active }
        if appHidden || miniaturized || !visible { return .paused }
        if isKeyWindow && appActive { return .active }
        return .background
    }
}

struct DisplayGeometry {
    // Android can rotate an activity without rotating the emulator's physical panel.
    static func panelAcceleration(_ state: String) -> String? {
        guard let orientation = state.split(separator: "\n").first(where: { $0.contains("mCurrentAppOrientation=") }),
              let rotation = state.split(separator: "\n").first(where: { $0.contains("mCurrentRotation=") }) else { return nil }
        // Release the simulated tilt when returning to a sensor-driven launcher.
        if orientation.contains("SCREEN_ORIENTATION_UNSPECIFIED") { return "0:9.77:0.81" }
        switch rotation.split(separator: "=").last {
        case "ROTATION_0": return "0:9.77:0.81"
        case "ROTATION_90": return "9.77:0:0.81"
        case "ROTATION_180": return "0:-9.77:0.81"
        case "ROTATION_270": return "-9.77:0:0.81"
        default: return nil
        }
    }

    let surface: CGSize
    let guest: CGSize

    static func orientedGuestSize(screen: ScreenSpec, frameVertical: Bool) -> CGSize {
        let baseVertical = screen.height > screen.width
        let rotated = frameVertical != baseVertical
        return CGSize(width: rotated ? screen.height : screen.width,
                      height: rotated ? screen.width : screen.height)
    }

    static func panelPoint(x: Int, y: Int, screen: ScreenSpec, rotation: UInt32) -> (x: Int, y: Int) {
        switch rotation {
        case 1: return (screen.width - 1 - y, x)
        case 2: return (screen.width - 1 - x, screen.height - 1 - y)
        case 3: return (y, screen.height - 1 - x)
        default: return (x, y)
        }
    }

    static func panelInput(_ input: [String: Any], screen: ScreenSpec, rotation: UInt32) -> [String: Any] {
        guard rotation != 0 else { return input }
        func rotate(_ item: [String: Any]) -> [String: Any] {
            guard let x = item["x"] as? Int, let y = item["y"] as? Int else { return item }
            var result = item
            let point = panelPoint(x: x, y: y, screen: screen, rotation: rotation)
            result["x"] = point.x
            result["y"] = point.y
            return result
        }
        var result = rotate(input)
        if let contacts = input["touches"] as? [[String: Any]] {
            result["touches"] = contacts.map(rotate)
        }
        return result
    }

    var contentRect: CGRect {
        guard guest.width > 0, guest.height > 0, surface.width > 0, surface.height > 0 else { return .zero }
        let scale = min(surface.width / guest.width, surface.height / guest.height)
        let w = guest.width * scale, h = guest.height * scale
        return CGRect(x: (surface.width - w) / 2, y: (surface.height - h) / 2, width: w, height: h)
    }

    func normalized(_ point: CGPoint, inset: CGFloat = 0) -> CGPoint? {
        let rect = contentRect
        guard !rect.isEmpty, rect.contains(point) else { return nil }
        let dx = min(0.5, inset / rect.width), dy = min(0.5, inset / rect.height)
        return CGPoint(x: min(1 - dx, max(dx, (point.x - rect.minX) / rect.width)),
                       y: min(1 - dy, max(dy, (point.y - rect.minY) / rect.height)))
    }

    func map(_ point: CGPoint, clamp: Bool = false) -> (x: Int, y: Int)? {
        let rect = contentRect
        guard !rect.isEmpty else { return nil }
        let x = (point.x - rect.minX) / rect.width * guest.width
        let y = (point.y - rect.minY) / rect.height * guest.height
        if !clamp && (x < 0 || y < 0 || x >= guest.width || y >= guest.height) { return nil }
        return (Int(max(0, min(guest.width - 1, x))), Int(max(0, min(guest.height - 1, y))))
    }
}

struct FramePacketHeader: Equatable {
    static let magic: UInt32 = 0x4E595832
    static let byteSize = 24
    static let flagMMAP: UInt32 = 1 << 0

    let seq: UInt32
    let width: Int
    let height: Int
    let stride: Int
    let flags: UInt32

    var isMMAP: Bool { (flags & Self.flagMMAP) != 0 }
    var rotation: UInt32 { (flags >> 1) & 3 }
    var byteCount: Int { stride * height }

    static func decode(_ bytes: UnsafeRawBufferPointer, maxWidth: Int, maxHeight: Int) -> Self? {
        guard bytes.count == Self.byteSize else { return nil }
        let magic = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
        guard magic == Self.magic else { return nil }
        let seq = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
        let width = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        let height = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 12, as: UInt32.self)))
        let stride = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 16, as: UInt32.self)))
        let flags = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 20, as: UInt32.self))
        let normal = (1...maxWidth).contains(width) && (1...maxHeight).contains(height)
        let rotated = (1...maxHeight).contains(width) && (1...maxWidth).contains(height)
        guard normal || rotated, stride == width * 4 else { return nil }
        return Self(seq: seq, width: width, height: height, stride: stride, flags: flags)
    }
}

enum FrameCodec {
    static let width = Profile.width
    static let height = Profile.height

    static func dimensions(_ data: Data, maxWidth: Int = width, maxHeight: Int = height) -> (width: Int, height: Int)? {
        guard data.count == 8 else { return nil }
        let values = data.withUnsafeBytes { bytes in
            (Int(UInt32(littleEndian: bytes.loadUnaligned(as: UInt32.self))),
             Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self))))
        }
        let normal = (1...maxWidth).contains(values.0) && (1...maxHeight).contains(values.1)
        let rotated = (1...maxHeight).contains(values.0) && (1...maxWidth).contains(values.1)
        guard normal || rotated else { return nil }
        return values
    }

    static func readExact(fd: Int32, into base: UnsafeMutableRawPointer, count: Int) -> Bool {
        var offset = 0
        while offset < count {
            let n = Darwin.read(fd, base.advanced(by: offset), count - offset)
            if n == -1 && errno == EINTR { continue }
            if n <= 0 { return false }
            offset += n
        }
        return true
    }

    static func read(_ handle: FileHandle, count: Int) -> Data? {
        var data = Data(count: count)
        let ok = data.withUnsafeMutableBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return false }
            return readExact(fd: handle.fileDescriptor, into: base, count: count)
        }
        return ok ? data : nil
    }

    static func frame(_ handle: FileHandle, maxWidth: Int = width, maxHeight: Int = height) -> CGImage? {
        guard let header = read(handle, count: 8), let size = dimensions(header, maxWidth: maxWidth, maxHeight: maxHeight),
              let bytes = read(handle, count: size.width * size.height * 4),
              let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: size.width, height: size.height,
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

final class MappedFrameBuffer {
    private let fd: Int32
    let baseAddress: UnsafeRawPointer
    let size: Int

    init?(path: String, minSize: Int) {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              Int(info.st_size) >= minSize else {
            Darwin.close(descriptor)
            return nil
        }
        let mapSize = Int(info.st_size)
        let ptr = mmap(nil, mapSize, PROT_READ, MAP_SHARED, descriptor, 0)
        guard ptr != MAP_FAILED, let validPtr = ptr else {
            Darwin.close(descriptor)
            return nil
        }
        self.fd = descriptor
        self.baseAddress = UnsafeRawPointer(validPtr)
        self.size = mapSize
    }

    deinit {
        munmap(UnsafeMutableRawPointer(mutating: baseAddress), size)
        Darwin.close(fd)
    }
}

final class VideoLink {
    typealias RawFrameHandler = (_ bytes: UnsafeRawPointer, _ width: Int, _ height: Int, _ bytesPerRow: Int,
                                 _ mapping: MappedFrameBuffer?) -> Void

    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "player.input")
    private let child: Process
    private let connection: Connection
    private let stateLock = NSLock()
    private var closed = false
    private var receivedFrame = false
    private var observedMMAP = false
    private var rotation: UInt32 = 0
    private let screen: ScreenSpec
    private let foregroundFPS: Int
    private let mmapFileURL: URL?
    private let onClose: (() -> Void)?

    var running: Bool { child.isRunning && !stateLock.withLock { closed } }
    var hasFrame: Bool { stateLock.withLock { receivedFrame } }
    var usedMMAP: Bool { stateLock.withLock { observedMMAP } }

    init(url: URL, env: [String: String], connection: Connection,
         profile: Profile = .defaultProfile, screen: ScreenSpec = .defaultTablet,
         enhancedGraphics: Bool = false, shmDirectory: URL? = nil,
         onClose: (() -> Void)? = nil,
         onRawFrame: @escaping RawFrameHandler) throws {
        self.screen = screen
        self.connection = connection
        self.onClose = onClose
        let capture = Self.captureSize(screen: screen, enhancedGraphics: enhancedGraphics)
        foregroundFPS = enhancedGraphics ? profile.refreshRate : min(profile.refreshRate, 60)

        var args = ["--port", String(connection.port),
                    "--width", String(capture.width), "--height", String(capture.height),
                    "--fps", String(foregroundFPS)]
        let mmapURL: URL?
        if let shmDirectory {
            try FileManager.default.createDirectory(at: shmDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let candidate = shmDirectory.appendingPathComponent("frame-\(UUID().uuidString).shm")
            args += ["--mmap", candidate.path]
            mmapURL = candidate
        } else {
            mmapURL = nil
        }
        self.mmapFileURL = mmapURL

        var bridgeEnv = env
        if mmapURL != nil { bridgeEnv["GOMAXPROCS"] = "1" }
        child = try Child.launch(url, args, env: bridgeEnv, input: input, output: output)
        do {
            try input.fileHandleForWriting.write(contentsOf: Data((connection.token + "\n").utf8))
        } catch {
            Child.stop(child)
            if let mmapURL { try? FileManager.default.removeItem(at: mmapURL) }
            throw PlayerError("無法連接 Android 畫面。")
        }
        child.terminationHandler = { [weak self] _ in self?.markClosed() }

        let maxBytes = capture.width * capture.height * 4
        DispatchQueue.global(qos: .userInteractive).async { [weak self, pipe = output.fileHandleForReading] in
            let fd = pipe.fileDescriptor
            var mappedBuffer: MappedFrameBuffer?
            var fallbackBuffer: UnsafeMutableRawBufferPointer?
            defer {
                fallbackBuffer?.deallocate()
                self?.markClosed()
            }

            if let mmapURL {
                var headerBytes = [UInt8](repeating: 0, count: FramePacketHeader.byteSize)
                while let self, !self.stateLock.withLock({ self.closed }) {
                    let readOK = headerBytes.withUnsafeMutableBytes { raw -> Bool in
                        guard let base = raw.baseAddress else { return false }
                        return FrameCodec.readExact(fd: fd, into: base, count: FramePacketHeader.byteSize)
                    }
                    guard readOK else { break }
                    let header = headerBytes.withUnsafeBytes {
                        FramePacketHeader.decode($0, maxWidth: capture.width, maxHeight: capture.height)
                    }
                    guard let header else { break }

                    if header.isMMAP {
                        if mappedBuffer == nil {
                            mappedBuffer = MappedFrameBuffer(path: mmapURL.path, minSize: maxBytes)
                        }
                        guard let mapped = mappedBuffer, header.byteCount <= mapped.size else { break }
                        self.stateLock.withLock {
                            self.receivedFrame = true
                            self.observedMMAP = true
                            self.rotation = header.rotation
                        }
                        onRawFrame(mapped.baseAddress, header.width, header.height, header.stride, mapped)
                    } else {
                        if fallbackBuffer == nil {
                            fallbackBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: maxBytes, alignment: 64)
                        }
                        guard let storage = fallbackBuffer, header.byteCount <= storage.count,
                              let base = storage.baseAddress,
                              FrameCodec.readExact(fd: fd, into: base, count: header.byteCount) else { break }
                        self.stateLock.withLock {
                            self.receivedFrame = true
                            self.rotation = header.rotation
                        }
                        onRawFrame(UnsafeRawPointer(base), header.width, header.height, header.stride, nil)
                    }
                }
            } else {
                var headerBytes = [UInt8](repeating: 0, count: 8)
                let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: maxBytes, alignment: 64)
                fallbackBuffer = storage
                while let self, self.running {
                    let readOK = headerBytes.withUnsafeMutableBytes { raw -> Bool in
                        guard let base = raw.baseAddress else { return false }
                        return FrameCodec.readExact(fd: fd, into: base, count: 8)
                    }
                    guard readOK else { break }
                    let size = FrameCodec.dimensions(Data(headerBytes), maxWidth: capture.width, maxHeight: capture.height)
                    guard let size else { break }
                    let byteCount = size.width * size.height * 4
                    guard byteCount <= storage.count, let base = storage.baseAddress,
                          FrameCodec.readExact(fd: fd, into: base, count: byteCount) else { break }
                    self.stateLock.withLock { self.receivedFrame = true }
                    onRawFrame(UnsafeRawPointer(base), size.width, size.height, size.width * 4, nil)
                }
            }
        }
    }

    static func captureSize(screen: ScreenSpec, enhancedGraphics: Bool) -> (width: Int, height: Int) {
        guard !enhancedGraphics else { return (screen.width, screen.height) }
        let longest = max(screen.width, screen.height)
        guard longest > 1600 else { return (screen.width, screen.height) }
        let scale = 1600.0 / Double(longest)
        return (max(1, Int((Double(screen.width) * scale).rounded())),
                max(1, Int((Double(screen.height) * scale).rounded())))
    }

    private func markClosed() {
        let shouldNotify = stateLock.withLock { () -> Bool in
            guard !closed else { return false }
            closed = true
            return true
        }
        if shouldNotify { onClose?() }
    }

    @discardableResult
    func setBackgroundQoS(_ enabled: Bool) -> Bool {
        Child.setBackgroundQoS(child, enabled: enabled)
    }

    func copySelection() throws -> String? {
        guard running, let url = child.executableURL else { return nil }
        let request = Pipe(), response = Pipe()
        let helper = try Child.launch(url, ["--port", String(connection.port), "--copy-selection"],
                                      env: child.environment ?? [:], input: request, output: response)
        let watchdog = DispatchWorkItem { if helper.isRunning { helper.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: watchdog)
        defer { watchdog.cancel(); Child.stop(helper, grace: 0.2) }
        try request.fileHandleForWriting.write(contentsOf: Data((connection.token + "\n").utf8))
        try request.fileHandleForWriting.close()
        let data = response.fileHandleForReading.readDataToEndOfFile()
        helper.waitUntilExit()
        guard running, helper.terminationStatus == 0, (1...16_384).contains(data.count) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func send(_ object: [String: Any]) {
        let object = DisplayGeometry.panelInput(object, screen: screen, rotation: stateLock.withLock { rotation })
        guard running, var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(10)
        let payload = data
        writer.async { [weak self] in
            guard let self, self.running else { return }
            do { try self.input.fileHandleForWriting.write(contentsOf: payload) }
            catch { self.markClosed() }
        }
    }

    func setMode(_ mode: VideoPowerMode) {
        send(["type": "video", "mode": mode.rawValue, "fps": foregroundFPS])
    }

    func close() {
        markClosed()
        try? input.fileHandleForWriting.close()
        Child.stop(child, grace: 1)
        if let mmapFileURL { try? FileManager.default.removeItem(at: mmapFileURL) }
    }
}
