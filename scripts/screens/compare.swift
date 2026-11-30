// Compares two folders of screenshots. Writes a diff image (changed pixels in
// red over a faded copy) for each shot that changed, and prints one line per
// shot. Usage: swift compare.swift <before dir> <after dir> <diff dir>
import AppKit

let args = CommandLine.arguments
let before = URL(fileURLWithPath: args[1]), after = URL(fileURLWithPath: args[2]), out = URL(fileURLWithPath: args[3])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func pixels(_ url: URL) -> (CGImage, [UInt8])? {
    guard let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let ctx = CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return (image, data)
}

var changed = 0
func pngs(_ dir: URL) -> Set<String> {
    Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".png") })
}
let expected = pngs(before), actual = pngs(after)
for name in expected.subtracting(actual).sorted() { print("MISSING\t\(name)"); changed += 1 }
for name in actual.sorted() {
    guard let (newImage, new) = pixels(after.appendingPathComponent(name)) else { print("UNREADABLE\t\(name)"); changed += 1; continue }
    guard expected.contains(name) else { print("NEW\t\(name)"); changed += 1; continue }
    guard let (oldImage, old) = pixels(before.appendingPathComponent(name)) else { print("UNREADABLE BASELINE\t\(name)"); changed += 1; continue }
    guard oldImage.width == newImage.width, oldImage.height == newImage.height else {
        print("SIZE\t\(name)\t\(oldImage.width)x\(oldImage.height) → \(newImage.width)x\(newImage.height)"); changed += 1; continue
    }
    var diff = [UInt8](repeating: 0, count: new.count)
    var count = 0
    // The window buttons change color with focus; leave that corner out.
    let corner = (width: newImage.width / 10, height: newImage.height / 16)
    for i in stride(from: 0, to: new.count, by: 4) {
        let x = (i / 4) % newImage.width, y = (i / 4) / newImage.width
        if x < corner.width && y < corner.height { diff[i + 3] = 255; continue }
        let d = abs(Int(new[i]) - Int(old[i])) + abs(Int(new[i + 1]) - Int(old[i + 1])) + abs(Int(new[i + 2]) - Int(old[i + 2]))
        if d > 24 {
            count += 1
            diff[i] = 230; diff[i + 1] = 30; diff[i + 2] = 30; diff[i + 3] = 255
        } else {
            let g = UInt8((Int(new[i]) + Int(new[i + 1]) + Int(new[i + 2])) / 3 / 4 + 190)
            diff[i] = g; diff[i + 1] = g; diff[i + 2] = g; diff[i + 3] = 255
        }
    }
    let share = Double(count) / Double(new.count / 4) * 100
    // A blinking text cursor alone is not a change.
    if share < 0.01 { print("SAME\t\(name)"); continue }
    changed += 1
    print(String(format: "CHANGED\t%@\t%.2f%%", name, share))
    let ctx = CGContext(data: &diff, width: newImage.width, height: newImage.height, bitsPerComponent: 8, bytesPerRow: newImage.width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if let image = ctx.makeImage() {
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name))
    }
}
exit(changed == 0 ? 0 : 1)
