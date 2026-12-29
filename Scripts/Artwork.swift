import AppKit

// Render Nyx.iconset from the curated Assets/AppIcon.png artwork.
let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let sourceURL = repoRoot.appendingPathComponent("Assets/AppIcon.png")

guard let sourceImage = NSImage(contentsOf: sourceURL),
      let sourceCG = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Missing or unreadable Assets/AppIcon.png at \(sourceURL.path)\n", stderr)
    exit(1)
}

let iconset = outDir.appendingPathComponent("Nyx.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ pixels: Int, to url: URL) throws {
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw NSError(domain: "NyxArtwork", code: 1)
    }
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.draw(sourceCG, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    guard let image = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw NSError(domain: "NyxArtwork", code: 2)
    }
    try png.write(to: url, options: .atomic)
}

for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let pixels = size * scale
        let suffix = scale == 1 ? "" : "@2x"
        let url = iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try render(pixels, to: url)
    }
}
