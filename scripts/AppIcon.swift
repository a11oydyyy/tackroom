// Draws Tackroom's app icon: a lowercase “t” whose foot is the hook it hangs
// things on, in glazed cream on a terracotta tile, with light and shadow.
// Usage: swift scripts/AppIcon.swift <out.png> <pixels>
import AppKit

let args = CommandLine.arguments
let out = URL(fileURLWithPath: args[1]), px = Int(args[2])!
let s = CGFloat(px) / 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { rgb($0.0, $0.1) } as CFArray, locations: stops.map(\.2))!
}
// Work in a 1024 canvas with y pointing down.
ctx.scaleBy(x: s, y: s)
ctx.translateBy(x: 0, y: 1024)
ctx.scaleBy(x: 1, y: -1)

// Tile with a soft drop shadow.
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let tile = CGPath(roundedRect: tileRect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14 * s), blur: 30 * s, color: rgb(0x000000, 0.32))
ctx.addPath(tile); ctx.setFillColor(rgb(0x9A4423)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(tile); ctx.clip()
ctx.drawLinearGradient(gradient([(0xD4794B, 1, 0), (0xB85A31, 1, 0.55), (0x8E3E1F, 1, 1)]),
                       start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
// Light from above: a glow on the upper half and a thin bright rim.
ctx.drawRadialGradient(gradient([(0xFFFFFF, 0.20, 0), (0xFFFFFF, 0, 1)]),
                       startCenter: CGPoint(x: 400, y: 160), startRadius: 0,
                       endCenter: CGPoint(x: 400, y: 160), endRadius: 620, options: [])
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: tileRect.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
ctx.setLineWidth(4)
ctx.replacePathWithStrokedPath(); ctx.clip()
ctx.drawLinearGradient(gradient([(0xFFFFFF, 0.38, 0), (0xFFFFFF, 0.0, 0.35), (0x000000, 0.0, 0.7), (0x000000, 0.22, 1)]),
                       start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
ctx.restoreGState()

// The “t”: a stem, a crossbar, and a foot that turns up into a hook.
let dy: CGFloat = 26
let glyph = CGMutablePath()
glyph.move(to: CGPoint(x: 470, y: 232 + dy))
glyph.addLine(to: CGPoint(x: 470, y: 640 + dy))
glyph.addArc(center: CGPoint(x: 560, y: 640 + dy), radius: 90, startAngle: .pi, endAngle: 0, clockwise: true)
glyph.addLine(to: CGPoint(x: 650, y: 596 + dy))
let bar = CGMutablePath()
bar.move(to: CGPoint(x: 372, y: 372 + dy))
bar.addLine(to: CGPoint(x: 600, y: 372 + dy))
// One outline for both strokes, so no seam shows where they cross.
let solid = glyph.copy(strokingWithWidth: 74, lineCap: .round, lineJoin: .round, miterLimit: 10)
    .union(bar.copy(strokingWithWidth: 74, lineCap: .round, lineJoin: .round, miterLimit: 10))

// Cast shadow on the tile.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 10 * s, height: -22 * s), blur: 26 * s, color: rgb(0x3A1408, 0.45))
ctx.addPath(solid); ctx.setFillColor(rgb(0xEBDCCB)); ctx.fillPath()
ctx.restoreGState()
// Glazed body: lighter top left, warmer bottom right.
ctx.saveGState()
ctx.addPath(solid); ctx.clip()
ctx.drawLinearGradient(gradient([(0xFFFBF5, 1, 0), (0xF4E6D6, 1, 0.55), (0xDCC2A8, 1, 1)]),
                       start: CGPoint(x: 360, y: 240), end: CGPoint(x: 680, y: 780), options: [])
// Rounded edge: darker along the lower right, a highlight along the upper left.
ctx.addPath(solid); ctx.setLineWidth(10); ctx.setStrokeColor(rgb(0xB98E6C, 0.35)); ctx.strokePath()
ctx.translateBy(x: -5, y: -7)
ctx.addPath(solid); ctx.setLineWidth(8); ctx.setStrokeColor(rgb(0xFFFFFF, 0.55)); ctx.strokePath()
ctx.restoreGState()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: out)
