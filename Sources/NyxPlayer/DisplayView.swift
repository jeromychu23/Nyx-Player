import AppKit
import Carbon.HIToolbox
import Combine
import Metal
import QuartzCore
import SwiftUI

private struct AspectUniforms {
    var scaleX: Float
    var scaleY: Float
}

/// Triple-buffered linear uncompressed Metal renderer with real GPU completion tracking.
/// Linear MTLBuffer-backed textures bypass AppleCompressionGen2 CPU compression and prevent
/// CPU/GPU compressed-tile race corruption (flashing green blocks) during 60+ FPS streaming.
private final class MetalFramePresenter {
    private struct Slot {
        var buffer: MTLBuffer?
        var texture: MTLTexture?
        var pendingCopy: MTLBuffer?
        var width: Int = 0
        var height: Int = 0
        var alignedBytesPerRow: Int = 0
        var inFlightCount: Int = 0
    }

    let layer = CAMetalLayer()
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let samplerState: MTLSamplerState
    private let linearRowAlignment: Int
    private let lock = NSLock()
    private var slots: [Slot] = [Slot(), Slot(), Slot()]
    private var mappedSource: MTLBuffer?
    private var latestSlot = -1
    private var writingSlot = -1
    private var latestWidth = 0
    private var latestHeight = 0
    private var presentScheduled = false
    private let presentation = DispatchQueue(label: "player.metal", qos: .userInteractive, autoreleaseFrequency: .workItem)
    private let pass = MTLRenderPassDescriptor()
    private var reportedSize = CGSize.zero
    private var presentedFrameCount: UInt64 = 0

    func takePresentedFrames() -> UInt64 {
        lock.withLock {
            let count = presentedFrameCount
            presentedFrameCount = 0
            return count
        }
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct AspectUniforms {
        float scaleX;
        float scaleY;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut nyx_vertex(uint vid [[vertex_id]],
                                constant AspectUniforms &u [[buffer(0)]]) {
        constexpr float2 pos[4] = {
            float2(-1.0,  1.0),
            float2( 1.0,  1.0),
            float2(-1.0, -1.0),
            float2( 1.0, -1.0)
        };
        constexpr float2 uv[4] = {
            float2(0.0, 0.0),
            float2(1.0, 0.0),
            float2(0.0, 1.0),
            float2(1.0, 1.0)
        };
        VertexOut out;
        out.position = float4(pos[vid].x * u.scaleX, pos[vid].y * u.scaleY, 0.0, 1.0);
        out.uv = uv[vid];
        return out;
    }

    fragment float4 nyx_fragment(VertexOut in [[stage_in]],
                                 texture2d<float> tex [[texture(0)]],
                                 sampler samp [[sampler(0)]]) {
        float4 c = tex.sample(samp, in.uv);
        return float4(c.rgb, 1.0);
    }
    """

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let vert = library.makeFunction(name: "nyx_vertex"),
              let frag = library.makeFunction(name: "nyx_fragment") else {
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vert
        desc.fragmentFunction = frag
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }

        let sampDesc = MTLSamplerDescriptor()
        sampDesc.minFilter = .linear
        sampDesc.magFilter = .linear
        sampDesc.sAddressMode = .clampToEdge
        sampDesc.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: sampDesc) else { return nil }

        self.device = device
        self.commandQueue = queue
        self.pipelineState = pipeline
        self.samplerState = sampler
        self.linearRowAlignment = max(64, device.minimumLinearTextureAlignment(for: .rgba8Unorm))

        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.presentsWithTransaction = false
        layer.backgroundColor = NSColor.black.cgColor
    }

    private func makeLinearSlot(width: Int, height: Int) -> (buffer: MTLBuffer, texture: MTLTexture, alignedRowBytes: Int)? {
        let rawRowBytes = width * 4
        let alignedRowBytes = ((rawRowBytes + linearRowAlignment - 1) / linearRowAlignment) * linearRowAlignment
        let totalBytes = alignedRowBytes * height
        guard totalBytes > 0,
              let buffer = device.makeBuffer(length: totalBytes, options: .storageModeShared) else {
            return nil
        }
        let td = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        td.usage = .shaderRead
        td.storageMode = .shared
        td.allowGPUOptimizedContents = false
        guard let texture = buffer.makeTexture(descriptor: td, offset: 0, bytesPerRow: alignedRowBytes) else {
            return nil
        }
        return (buffer, texture, alignedRowBytes)
    }

    func uploadFrame(bytes: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int,
                     mapping: MappedFrameBuffer? = nil) -> Bool {
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return false }

        lock.lock()
        var candidate = -1
        for i in 0..<slots.count {
            if i != latestSlot && slots[i].inFlightCount == 0 {
                candidate = i
                break
            }
        }
        if candidate < 0, latestSlot >= 0, slots[latestSlot].inFlightCount == 0 {
            candidate = latestSlot
        }
        guard candidate >= 0 else {
            lock.unlock()
            return false
        }

        writingSlot = candidate
        let buffer: MTLBuffer
        let alignedRowBytes: Int
        if let existingBuffer = slots[candidate].buffer,
           slots[candidate].texture != nil,
           slots[candidate].width == width,
           slots[candidate].height == height {
            buffer = existingBuffer
            alignedRowBytes = slots[candidate].alignedBytesPerRow
        } else if let created = makeLinearSlot(width: width, height: height) {
            slots[candidate].buffer = created.buffer
            slots[candidate].texture = created.texture
            slots[candidate].width = width
            slots[candidate].height = height
            slots[candidate].alignedBytesPerRow = created.alignedRowBytes
            buffer = created.buffer
            alignedRowBytes = created.alignedRowBytes
        } else {
            writingSlot = -1
            lock.unlock()
            return false
        }
        if let mapping, mapping.baseAddress == bytes, bytesPerRow == alignedRowBytes,
           mapping.size >= bytesPerRow * height {
            if mappedSource?.contents() != UnsafeMutableRawPointer(mutating: bytes) {
                // Metal owns whole pages and must keep the mapping alive past VideoLink.close().
                mappedSource = device.makeBuffer(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes),
                                                  length: NSRoundUpToMultipleOfPageSize(mapping.size),
                                                  options: .storageModeShared) { [mapping] _, _ in
                    withExtendedLifetime(mapping) {}
                }
            }
            slots[candidate].pendingCopy = mappedSource
        } else {
            slots[candidate].pendingCopy = nil
        }
        if slots[candidate].pendingCopy == nil {
            lock.unlock()
            let dst = buffer.contents()
            if bytesPerRow == alignedRowBytes {
                memcpy(dst, bytes, bytesPerRow * height)
            } else {
                for row in 0..<height {
                    memcpy(dst.advanced(by: row * alignedRowBytes),
                           bytes.advanced(by: row * bytesPerRow), width * 4)
                }
            }
            lock.lock()
        }
        latestSlot = candidate
        latestWidth = width
        latestHeight = height
        writingSlot = -1
        let shouldSchedule = !presentScheduled
        if shouldSchedule { presentScheduled = true }
        lock.unlock()
        return shouldSchedule
    }

    func invalidateReportedSize() {
        lock.withLock { reportedSize = .zero }
    }

    func present(metadata: @escaping (Int, Int) -> Void) {
        presentation.async { [self] in
            guard let size = drawLatest(drawableSize: layer.drawableSize) else { return }
            let report = lock.withLock {
                let next = CGSize(width: size.width, height: size.height)
                guard next != reportedSize else { return false }
                reportedSize = next
                return true
            }
            if report { DispatchQueue.main.async { metadata(size.width, size.height) } }
        }
    }

    private func drawLatest(drawableSize: CGSize, countFrame: Bool = true) -> (width: Int, height: Int)? {
        lock.lock()
        presentScheduled = false
        let slotIndex = latestSlot
        let width = latestWidth
        let height = latestHeight
        guard slotIndex >= 0, slotIndex != writingSlot, let texture = slots[slotIndex].texture else {
            lock.unlock()
            return nil
        }
        slots[slotIndex].inFlightCount += 1
        let source = slots[slotIndex].pendingCopy
        lock.unlock()

        if render(texture: texture, source: source, slotIndex: slotIndex, drawableSize: drawableSize), countFrame {
            lock.withLock { presentedFrameCount &+= 1 }
        }
        return (width, height)
    }

    func redrawCurrent(drawableSize: CGSize) {
        layer.drawableSize = drawableSize
        presentation.async { [self] in
            _ = drawLatest(drawableSize: drawableSize, countFrame: false)
        }
    }

    private func markSlotCompleted(_ slotIndex: Int) {
        lock.lock()
        if slots.indices.contains(slotIndex) {
            slots[slotIndex].inFlightCount = max(0, slots[slotIndex].inFlightCount - 1)
        }
        lock.unlock()
    }

    func clear(drawableSize: CGSize) {
        lock.lock()
        mappedSource = nil
        for i in slots.indices { slots[i].pendingCopy = nil }
        latestSlot = -1
        latestWidth = 0
        latestHeight = 0
        reportedSize = .zero
        presentedFrameCount = 0
        presentScheduled = false
        lock.unlock()
        layer.drawableSize = drawableSize
        presentation.async { [self] in clearDrawable() }
    }

    private func clearDrawable() {
        guard layer.drawableSize.width >= 1, layer.drawableSize.height >= 1 else { return }
        guard let drawable = layer.nextDrawable(),
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        pass.colorAttachments[0].texture = drawable.texture
        defer { pass.colorAttachments[0].texture = nil }
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            encoder.endEncoding()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func render(texture: MTLTexture, source: MTLBuffer?, slotIndex: Int, drawableSize: CGSize) -> Bool {
        guard drawableSize.width >= 1, drawableSize.height >= 1 else {
            markSlotCompleted(slotIndex)
            return false
        }
        guard let drawable = layer.nextDrawable(),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            markSlotCompleted(slotIndex)
            return false
        }

        if let source {
            guard let destination = texture.buffer, let blit = commandBuffer.makeBlitCommandEncoder() else {
                markSlotCompleted(slotIndex)
                return false
            }
            blit.copy(from: source, sourceOffset: 0, to: destination, destinationOffset: 0, size: destination.length)
            blit.endEncoding()
            lock.withLock { slots[slotIndex].pendingCopy = nil }
        }
        let viewAspect = Float(drawableSize.width / drawableSize.height)
        let texAspect = Float(texture.width) / Float(texture.height)
        var uniforms = AspectUniforms(scaleX: 1, scaleY: 1)
        if viewAspect > texAspect {
            uniforms.scaleX = texAspect / viewAspect
        } else if texAspect > viewAspect {
            uniforms.scaleY = viewAspect / texAspect
        }

        pass.colorAttachments[0].texture = drawable.texture
        defer { pass.colorAttachments[0].texture = nil }
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            encoder.setRenderPipelineState(pipelineState)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<AspectUniforms>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentSamplerState(samplerState, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
        }
        commandBuffer.addCompletedHandler { [weak self] _ in
            self?.markSlotCompleted(slotIndex)
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        return true
    }
}

final class AndroidDisplay: NSView {
    weak var controller: DeviceController?
    private let metal = MetalFramePresenter()
    private let fallbackScreen = CALayer()
    private let fpsLabel = CATextLayer()
    private let rendererLabel = CATextLayer()
    private let keymapEngine = KeymapTouchEngine()
    private var gamepad: AnyCancellable?
    private var pinch: PinchGesture?
    private var vertical = false
    private var guestScreen = ScreenSpec.defaultTablet
    private var showFPS = false
    private var autoRotate = true
    private var enhancedGraphics = false
    private var customCursor = false
    private var rendererBadgeText = ""
    private var directFrameCount: UInt64 = 0
    private var frameWindowStart = CACurrentMediaTime()
    private var fpsTimer: DispatchSourceTimer?
    private var lastReportedSize = CGSize.zero
    private var pressing = false
    private var previous: (Int, Int)?
    private lazy var scrollInput = ScrollInput { [weak self] in self?.controller?.send($0.payload) }
    private var pressedPhysicalKeys = [UInt16: String]()
    private var pressedModifiers = Set<String>()
    private var composition = GuestTextInput()
    private let compositionLabel = CATextLayer()
    private var discardingComposition = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        if let metal {
            layer?.addSublayer(metal.layer)
        } else {
            fallbackScreen.contentsGravity = .resizeAspect
            fallbackScreen.minificationFilter = .linear
            layer?.addSublayer(fallbackScreen)
        }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        fpsLabel.alignmentMode = .center
        fpsLabel.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        fpsLabel.cornerRadius = 5
        fpsLabel.fontSize = 12
        fpsLabel.foregroundColor = NSColor.white.cgColor
        fpsLabel.contentsScale = scale
        fpsLabel.isHidden = true
        layer?.addSublayer(fpsLabel)

        rendererLabel.alignmentMode = .center
        rendererLabel.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        rendererLabel.cornerRadius = 5
        rendererLabel.fontSize = 11
        rendererLabel.foregroundColor = NSColor(white: 0.9, alpha: 1).cgColor
        rendererLabel.contentsScale = scale
        rendererLabel.isHidden = true
        layer?.addSublayer(rendererLabel)

        compositionLabel.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        compositionLabel.foregroundColor = NSColor.white.cgColor
        compositionLabel.cornerRadius = 5
        compositionLabel.fontSize = 16
        compositionLabel.truncationMode = .start
        compositionLabel.isHidden = true
        layer?.addSublayer(compositionLabel)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Android 畫面")
    }

    required init?(coder: NSCoder) { nil }

    deinit { fpsTimer?.cancel() }

    static func effectiveDrawableSize(bounds: CGSize, backingScale: CGFloat, enhancedGraphics: Bool,
                                      maxStandardEdge: CGFloat = 1600) -> CGSize {
        let rawWidth = max(1, (bounds.width * backingScale).rounded())
        let rawHeight = max(1, (bounds.height * backingScale).rounded())
        let longest = max(rawWidth, rawHeight)
        guard !enhancedGraphics, longest > maxStandardEdge else {
            return CGSize(width: rawWidth, height: rawHeight)
        }
        let factor = maxStandardEdge / longest
        return CGSize(width: max(1, (rawWidth * factor).rounded()),
                      height: max(1, (rawHeight * factor).rounded()))
    }

    private var drawablePixelSize: CGSize {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        return Self.effectiveDrawableSize(bounds: bounds.size, backingScale: scale,
                                          enhancedGraphics: enhancedGraphics)
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        withoutAnimations {
            if let metal {
                metal.layer.frame = bounds
                metal.layer.contentsScale = scale
            } else {
                fallbackScreen.frame = bounds
            }
            fpsLabel.contentsScale = scale
            let x = max(8, bounds.maxX - 202)
            fpsLabel.frame = CGRect(x: x, y: 8, width: 194, height: 18)
            rendererLabel.contentsScale = scale
            rendererLabel.frame = CGRect(x: x, y: 27, width: 194, height: 17)
            compositionLabel.contentsScale = scale
            compositionLabel.frame = CGRect(x: 8, y: 8, width: max(1, min(380, bounds.width - 16)), height: 24)
        }
        metal?.redrawCurrent(drawableSize: drawablePixelSize)
    }

    private func withoutAnimations(_ action: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        action()
        CATransaction.commit()
    }

    func submitFrame(bytes: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int,
                     mapping: MappedFrameBuffer?) {
        guard let metal else {
            let data = Data(bytes: bytes, count: bytesPerRow * height)
            guard let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: width, height: height,
                                      bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
                return
            }
            DispatchQueue.main.async { [weak self] in self?.update(image) }
            return
        }
        if metal.uploadFrame(bytes: bytes, width: width, height: height, bytesPerRow: bytesPerRow, mapping: mapping) {
            metal.present { [weak self] width, height in
                self?.handleFrameMetadata(width: width, height: height)
            }
        }
    }

    private func handleFrameMetadata(width: Int, height: Int) {
        let nextVertical = height > width
        if nextVertical != vertical {
            releaseInputs()
            vertical = nextVertical
            controller?.objectWillChange.send()
        }
        let size = DisplayGeometry.orientedGuestSize(screen: guestScreen, frameVertical: nextVertical)
        if autoRotate, size != lastReportedSize {
            lastReportedSize = size
            controller?.displaySizeDidChange(width: Int(size.width), height: Int(size.height))
        }
        if showFPS {
            startFPSTimerIfNeeded()
        }
    }

    func update(_ image: CGImage?) {
        if let image {
            if let metal {
                let width = image.width
                let height = image.height
                let bytesPerRow = width * 4
                var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
                let colorSpace = CGColorSpaceCreateDeviceRGB()
                if let ctx = CGContext(data: &pixels, width: width, height: height,
                                       bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: colorSpace,
                                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                    _ = pixels.withUnsafeBytes { raw in
                        metal.uploadFrame(bytes: raw.baseAddress!, width: width, height: height, bytesPerRow: bytesPerRow)
                    }
                    metal.redrawCurrent(drawableSize: drawablePixelSize)
                }
            } else {
                withoutAnimations { fallbackScreen.contents = image }
            }
            directFrameCount &+= 1
            handleFrameMetadata(width: image.width, height: image.height)
        } else {
            stopFPSTimer()
            frameWindowStart = CACurrentMediaTime()
            withoutAnimations { fpsLabel.string = nil }
            if let metal {
                metal.clear(drawableSize: drawablePixelSize)
            } else {
                withoutAnimations { fallbackScreen.contents = nil }
            }
        }
    }

    func setKeymap(_ config: KeymapConfig) {
        if keymapEngine.config != config {
            finishPinch(resumeJoystick: false)
            for cmd in keymapEngine.releaseAll() {
                controller?.send(cmd.payload)
            }
            keymapEngine.config = config
            if config.enabled && gamepad == nil {
                gamepad = GamepadMonitor.shared.observe { [weak self] state in
                    guard let self else { return }
                    let focused = self.window?.isKeyWindow == true && self.window?.firstResponder === self
                        && NSApp.isActive && self.controller?.ready == true && self.controller?.editingKeymap == false
                    let updates = self.keymapEngine.updateGamepad(state, focused: focused, guestSize: self.currentGuestSize)
                    for command in updates { self.controller?.send(command.payload) }
                }
            } else if !config.enabled {
                gamepad = nil
            }
        }
    }

    func setRendererBadge(_ text: String, isSoftware: Bool, guestMode: String = "—") {
        rendererBadgeText = text
        let renderer = isSoftware ? "Software" : text
        withoutAnimations {
            rendererLabel.string = "\(renderer)  ·  Guest \(guestMode)"
            rendererLabel.foregroundColor = isSoftware
                ? NSColor.systemOrange.cgColor
                : NSColor(white: 0.9, alpha: 1).cgColor
            rendererLabel.isHidden = !showFPS || text.isEmpty
        }
    }

    func configure(screen guestScreen: ScreenSpec, showFPS: Bool, autoRotate: Bool,
                   enhancedGraphics: Bool, customCursor: Bool) {
        if self.guestScreen != guestScreen || self.autoRotate != autoRotate {
            scrollInput.cancel()
            lastReportedSize = .zero
            metal?.invalidateReportedSize()
        }
        self.guestScreen = guestScreen
        let showFPSChanged = showFPS != self.showFPS
        self.showFPS = showFPS
        let enhancedChanged = self.enhancedGraphics != enhancedGraphics
        self.enhancedGraphics = enhancedGraphics
        self.autoRotate = autoRotate
        self.customCursor = customCursor
        withoutAnimations {
            if showFPS {
                if showFPSChanged || fpsLabel.string == nil {
                    fpsLabel.string = "Host — FPS"
                }
            } else {
                fpsLabel.string = nil
            }
            fpsLabel.isHidden = !showFPS
            rendererLabel.isHidden = !showFPS || rendererBadgeText.isEmpty
            fallbackScreen.minificationFilter = enhancedGraphics ? .trilinear : .linear
            fallbackScreen.magnificationFilter = .linear
            fallbackScreen.allowsEdgeAntialiasing = enhancedGraphics
        }
        if showFPS {
            if controller?.isActive != false {
                startFPSTimerIfNeeded(resetCounts: showFPSChanged)
            }
        } else {
            stopFPSTimer()
        }
        if enhancedChanged {
            metal?.redrawCurrent(drawableSize: drawablePixelSize)
        }
        window?.invalidateCursorRects(for: self)
    }

    private func startFPSTimerIfNeeded(resetCounts: Bool = false) {
        guard showFPS, fpsTimer == nil else { return }
        if resetCounts {
            _ = metal?.takePresentedFrames()
            directFrameCount = 0
        }
        frameWindowStart = CACurrentMediaTime()
        if fpsLabel.string == nil {
            withoutAnimations { fpsLabel.string = "Host — FPS" }
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            self?.tickFPS()
        }
        fpsTimer = timer
        timer.resume()
    }

    private func stopFPSTimer() {
        fpsTimer?.cancel()
        fpsTimer = nil
        _ = metal?.takePresentedFrames()
        directFrameCount = 0
    }

    private func tickFPS() {
        guard showFPS else {
            stopFPSTimer()
            return
        }
        let now = CACurrentMediaTime()
        let elapsed = now - frameWindowStart
        guard elapsed > 0 else { return }
        let count = (metal?.takePresentedFrames() ?? 0) &+ directFrameCount
        directFrameCount = 0
        frameWindowStart = now
        let text = count == 0 ? "Host 0.0 FPS" : String(format: "Host %.1f FPS", Double(count) / elapsed)
        if fpsLabel.string as? String != text {
            withoutAnimations { fpsLabel.string = text }
        }
    }

    static let nyxCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 24, height: 24))
        for scale in [1, 2] {
            let pixels = 24 * scale
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            let cg = context.cgContext
            cg.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            let ring = CGRect(x: 5, y: 5, width: 14, height: 14)
            for (color, width) in [(NSColor.black, 4.0), (NSColor.white, 2.0)] {
                cg.setStrokeColor(color.cgColor)
                cg.setLineWidth(width)
                cg.strokeEllipse(in: ring)
                cg.strokeLineSegments(between: [CGPoint(x: 12, y: 1), CGPoint(x: 12, y: 5),
                                                CGPoint(x: 19, y: 12), CGPoint(x: 23, y: 12)])
            }
            cg.setFillColor(NSColor.cyan.cgColor)
            cg.setStrokeColor(NSColor.black.cgColor)
            cg.setLineWidth(1)
            cg.addEllipse(in: CGRect(x: 9.5, y: 9.5, width: 5, height: 5))
            cg.drawPath(using: .fillStroke)
            rep.size = image.size
            image.addRepresentation(rep)
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
    }()

    override func resetCursorRects() {
        super.resetCursorRects()
        if customCursor { addCursorRect(bounds, cursor: Self.nyxCursor) }
    }

    var currentGuestSize: CGSize {
        DisplayGeometry.orientedGuestSize(screen: guestScreen, frameVertical: vertical)
    }

    private var geometry: DisplayGeometry {
        DisplayGeometry(surface: bounds.size, guest: currentGuestSize)
    }

    private func touch(_ event: NSEvent, down: Bool) {
        guard let point = geometry.map(convert(event.locationInWindow, from: nil), clamp: pressing) else { return }
        if down, let last = previous, last.0 == point.x, last.1 == point.y { return }
        controller?.send(["type": "touch", "id": 0, "x": point.x, "y": point.y, "down": down])
        previous = down ? point : nil
        pressing = down
    }

    func releaseTouch() {
        scrollInput.cancel()
        if let last = previous {
            controller?.send(["type": "touch", "id": 0, "x": last.0, "y": last.1, "down": false])
        }
        pressing = false
        previous = nil
    }

    private func sendPinch(_ contacts: [TouchCommand]) {
        guard !contacts.isEmpty else { return }
        controller?.send(["type": "touch", "touches": contacts.map(\.payload)])
    }

    private func beginPinch(_ source: PinchGesture.Source, event: NSEvent) {
        guard pinch == nil, controller?.ready == true, controller?.editingKeymap == false,
              let anchor = geometry.map(convert(event.locationInWindow, from: nil)),
              let gesture = PinchGesture(source: source, anchor: anchor, guest: currentGuestSize) else { return }
        releaseTouch()
        for command in keymapEngine.setPinching(true, guestSize: currentGuestSize) {
            controller?.send(command.payload)
        }
        pinch = gesture
        sendPinch(gesture.contacts(down: true))
    }

    private func finishPinch(resumeJoystick: Bool = true) {
        guard let pinch else { return }
        self.pinch = nil
        sendPinch(pinch.contacts(down: false))
        if resumeJoystick {
            for command in keymapEngine.setPinching(false, guestSize: currentGuestSize) {
                controller?.send(command.payload)
            }
        }
    }

    override func magnify(with event: NSEvent) {
        if event.phase == .began || event.phase.isEmpty {
            guard window?.isKeyWindow == true else { return }
            beginPinch(.trackpad, event: event)
        }
        guard pinch?.source == .trackpad else { return }
        if event.phase != .cancelled { sendPinch(pinch?.magnify(by: event.magnification) ?? []) }
        if event.phase == .ended || event.phase == .cancelled || event.phase.isEmpty { finishPinch() }
    }

    func releaseInputs() {
        cancelComposition()
        releaseTouch()
        finishPinch(resumeJoystick: false)
        for cmd in keymapEngine.releaseAll() {
            controller?.send(cmd.payload)
        }
        for (_, key) in pressedPhysicalKeys {
            controller?.send(["type": "key", "key": key, "action": "up"])
        }
        pressedPhysicalKeys.removeAll()
        for mod in pressedModifiers {
            controller?.send(["type": "key", "key": mod, "action": "up"])
        }
        pressedModifiers.removeAll()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resignFirstResponder() -> Bool {
        releaseInputs()
        return super.resignFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
        guard controller?.editingKeymap != true, pinch == nil else { return }
        scrollInput.cancel()
        cancelComposition()
        window?.makeFirstResponder(self)
        if event.modifierFlags.contains(.option) {
            beginPinch(.optionDrag(origin: event.locationInWindow), event: event)
        } else {
            touch(event, down: true)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let contacts = pinch?.drag(to: event.locationInWindow) { sendPinch(contacts) }
        if pressing { touch(event, down: true) }
    }

    override func mouseUp(with event: NSEvent) {
        if case .optionDrag = pinch?.source { finishPinch() }
        if pressing { touch(event, down: false) }
        if pressing { releaseTouch() }
    }

    override func rightMouseDown(with event: NSEvent) {
        scrollInput.cancel()
        cancelComposition()
        if controller?.editingKeymap != true { controller?.navigate(.back) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard window?.isKeyWindow == true, controller?.ready == true,
              controller?.editingKeymap == false, !pressing, pinch == nil else {
            scrollInput.cancel()
            return
        }
        scrollInput.handle(event, at: convert(event.locationInWindow, from: nil),
                           geometry: geometry, dpi: guestScreen.dpi)
    }

    override func keyDown(with event: NSEvent) {
        if controller?.editingKeymap == true {
            controller?.captureKeyForEditor(event)
            return
        }
        if event.modifierFlags.contains(.command) {
            let lower = event.charactersIgnoringModifiers?.lowercased()
            if lower == "v" { pasteText(); return }
            if lower == "c" { copy(nil); return }
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 {
            if hasMarkedText() { cancelComposition(); return }
            if !event.isARepeat { controller?.navigate(.back) }
            return
        }

        let composing = hasMarkedText()
        if !composing, let mappedCommands = keymapEngine.handleKeyDown(
            event.keyCode, isRepeat: event.isARepeat, guestSize: currentGuestSize
        ) {
            for cmd in mappedCommands {
                controller?.send(cmd.payload)
            }
            return
        }

        if composition.shouldInterpret(event.characters, inputMethod: Self.usesInputMethod,
                                       shortcut: !event.modifierFlags.isDisjoint(with: [.control, .option])) {
            if inputContext?.handleEvent(event) == true || composing { return }
        }

        if let entry = PhysicalKeyMap.entry(for: event.keyCode) {
            if event.isARepeat { return }
            pressedPhysicalKeys[event.keyCode] = entry.w3cKey
            controller?.send(["type": "key", "key": entry.w3cKey, "action": "down"])
            return
        }

        if let text = event.characters, !text.isEmpty {
            insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    override func keyUp(with event: NSEvent) {
        guard controller?.editingKeymap != true else { return }
        if let mappedCommands = keymapEngine.handleKeyUp(event.keyCode, guestSize: currentGuestSize) {
            for cmd in mappedCommands {
                controller?.send(cmd.payload)
            }
            return
        }
        if let key = pressedPhysicalKeys.removeValue(forKey: event.keyCode) {
            controller?.send(["type": "key", "key": key, "action": "up"])
        }
    }

    override func flagsChanged(with event: NSEvent) {
        guard controller?.editingKeymap != true else { return }
        let flags = event.modifierFlags
        let states: [(String, Bool)] = [
            ("Shift", flags.contains(.shift)),
            ("Control", flags.contains(.control)),
            ("Alt", flags.contains(.option))
        ]
        for (name, isDown) in states {
            let wasDown = pressedModifiers.contains(name)
            if isDown && !wasDown && !hasMarkedText() {
                pressedModifiers.insert(name)
                controller?.send(["type": "key", "key": name, "action": "down"])
            } else if !isDown && wasDown {
                pressedModifiers.remove(name)
                controller?.send(["type": "key", "key": name, "action": "up"])
            }
        }
    }

    @objc func paste(_ sender: Any?) { pasteText() }
    @objc func copy(_ sender: Any?) {
        if !hasMarkedText() { controller?.copySelection() }
    }

    private func pasteText() {
        guard controller?.editingKeymap != true else { return }
        cancelComposition()
        guard let string = controller?.pasteboard.string(forType: .string), !string.isEmpty else { return }
        if string.utf8.count <= 16_384 {
            controller?.send(["type": "paste", "text": string])
        } else {
            controller?.showHint("剪貼簿文字過長（上限 16 KB）")
        }
    }
}

extension AndroidDisplay: NSTextInputClient {
    private static var usesInputMethod: Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return false }
        let type = Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        return type == kTISTypeKeyboardInputMode as String || type == kTISTypeKeyboardInputMethodWithoutModes as String
    }

    private var acceptsGuestText: Bool {
        !discardingComposition && window?.firstResponder === self && window?.isKeyWindow == true
            && controller?.ready == true && controller?.editingKeymap == false
    }

    private static func plainText(_ value: Any) -> String {
        (value as? NSAttributedString)?.string ?? (value as? String ?? "")
    }

    private func refreshComposition() {
        withoutAnimations {
            compositionLabel.string = hasMarkedText() ? " " + composition.marked : nil
            compositionLabel.isHidden = !hasMarkedText()
        }
    }

    func cancelComposition() {
        guard hasMarkedText() else { return }
        discardingComposition = true
        unmarkText()
        inputContext?.discardMarkedText()
        discardingComposition = false
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard acceptsGuestText else { return }
        composition.mark(Self.plainText(string), selection: selectedRange)
        refreshComposition()
    }

    func unmarkText() {
        composition.clear()
        refreshComposition()
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let command = composition.commit(Self.plainText(string), focused: acceptsGuestText)
        refreshComposition()
        switch command {
        case .ignore: break
        case .tooLong: controller?.showHint("輸入文字過長（上限 16 KB）")
        case .text(let text): controller?.send(["type": "text", "text": text])
        case .paste(let text): controller?.send(["type": "paste", "text": text])
        }
    }

    func hasMarkedText() -> Bool { !composition.marked.isEmpty }
    func markedRange() -> NSRange { composition.markedRange }
    func selectedRange() -> NSRange { composition.selection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        let text = NSAttributedString(string: composition.marked)
        guard range.location >= 0, range.location < text.length, range.length > 0 else { return nil }
        let covered = NSRange(location: range.location, length: min(range.length, text.length - range.location))
        actualRange?.pointee = covered
        return text.attributedSubstring(from: covered)
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        actualRange?.pointee = hasMarkedText() ? markedRange() : selectedRange()
        return window.convertToScreen(convert(compositionLabel.frame, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int {
        guard let window, hasMarkedText(),
              compositionLabel.frame.contains(convert(window.convertPoint(fromScreen: point), from: nil))
        else { return NSNotFound }
        return composition.selection.location
    }
}

struct DisplayHost: NSViewRepresentable {
    let view: AndroidDisplay
    func makeNSView(context: Context) -> AndroidDisplay { view }
    func updateNSView(_ nsView: AndroidDisplay, context: Context) {}
}

struct DragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
