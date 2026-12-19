// Single-size PNG export. The app bundle is built by scripts/make-icon.sh.
// Usage: swift scripts/AppIcon.swift <out.png> <pixels>
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let pixels = Int(args[2]), pixels > 0 else {
    fputs("Usage: swift scripts/AppIcon.swift <out.png> <pixels>\n", stderr)
    exit(64)
}

let master = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("icon/master.png")
guard let source = NSImage(contentsOf: master),
      let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
    throw CocoaError(.fileReadCorruptFile)
}
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high
source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
NSGraphicsContext.restoreGraphicsState()
guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
try png.write(to: URL(fileURLWithPath: args[1]), options: .atomic)
