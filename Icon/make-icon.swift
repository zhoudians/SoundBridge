// Draws the app icon and writes the Mac and Windows files. Run from the project root:
//   swift Icon/make-icon.swift [path to an iOS Assets.xcassets, to write the iPhone icon too]
import AppKit

func color(_ hex: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

/// The artwork on a 1024-point canvas, y pointing down.
func draw(_ c: CGContext) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(0x2F8CFF), color(0x3A2FC4)] as CFArray, locations: nil)!,
                         start: .init(x: 200, y: 0), end: .init(x: 824, y: 1024), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.setStrokeColor(color(0xFFFFFF))
    c.setFillColor(color(0xFFFFFF))
    c.setLineCap(.round)
    c.setLineJoin(.round)

    // Headphones, left
    let x = 304.0, top = 372.0, r = 134.0
    c.setLineWidth(42)
    c.move(to: .init(x: x - r, y: 470))
    c.addArc(center: .init(x: x, y: top), radius: r, startAngle: .pi, endAngle: 0, clockwise: false)
    c.addLine(to: .init(x: x + r, y: 470))
    c.strokePath()
    for side in [-1.0, 1] {  // ear cups, set slightly inward from the band
        c.addPath(CGPath(roundedRect: CGRect(x: x + side * (r - 14) - 42, y: 416, width: 84, height: 164),
                         cornerWidth: 34, cornerHeight: 34, transform: nil))
        c.fillPath()
    }

    // Two Wi-Fi symbols, right
    c.setLineWidth(38)
    for base in [346.0, 612.0] {
        let p = CGPoint(x: 704, y: base)
        c.fillEllipse(in: CGRect(x: p.x - 28, y: p.y - 28, width: 56, height: 56))
        for r in [76.0, 132, 188] {
            c.addArc(center: p, radius: r, startAngle: -.pi * 0.75, endAngle: -.pi * 0.25, clockwise: false)
            c.strokePath()
        }
    }

    // Ethernet socket, bottom
    c.setLineWidth(36)
    c.addLines(between: [(-150, 712), (150, 712), (150, 836), (84, 836), (84, 884), (-84, 884), (-84, 836), (-150, 836)]
        .map { CGPoint(x: 512 + $0.0, y: $0.1) })
    c.closePath()
    c.strokePath()
    c.setLineWidth(26)
    for dx in [-78.0, -26, 26, 78] {
        c.move(to: .init(x: 512 + dx, y: 722))
        c.addLine(to: .init(x: 512 + dx, y: 776))
        c.strokePath()
    }
}

/// `inset` and `radius` shape the tile; iOS wants a full, opaque square.
func render(_ size: Int, inset: CGFloat, radius: CGFloat) -> CGContext {
    let alpha: CGImageAlphaInfo = inset == 0 && radius == 0 ? .noneSkipLast : .premultipliedLast
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)!
    c.interpolationQuality = .high
    c.translateBy(x: 0, y: CGFloat(size))
    c.scaleBy(x: CGFloat(size) / 1024, y: -CGFloat(size) / 1024)
    if radius > 0 {
        c.addPath(CGPath(roundedRect: CGRect(x: inset, y: inset, width: 1024 - 2 * inset, height: 1024 - 2 * inset),
                         cornerWidth: radius, cornerHeight: radius, transform: nil))
        c.clip()
    }
    c.translateBy(x: inset, y: inset)
    c.scaleBy(x: (1024 - 2 * inset) / 1024, y: (1024 - 2 * inset) / 1024)
    draw(c)
    return c
}

func png(_ c: CGContext) -> Data { NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])! }

func write(_ d: Data, _ path: String) throws {
    let u = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try d.write(to: u)
}

func catalog(_ dir: String, _ images: [[String: String]]) throws {
    let info: [String: Any] = ["author": "xcode", "version": 1]
    try write(JSONSerialization.data(withJSONObject: ["info": info], options: .prettyPrinted), "\(dir)/Contents.json")
    try write(JSONSerialization.data(withJSONObject: ["images": images, "info": info], options: [.prettyPrinted, .sortedKeys]),
              "\(dir)/AppIcon.appiconset/Contents.json")
}

// iOS (the receiver app is built from a separate repository)
if CommandLine.arguments.count > 1 {
    let ios = CommandLine.arguments[1]
    try write(png(render(1024, inset: 0, radius: 0)), "\(ios)/AppIcon.appiconset/icon.png")
    try catalog(ios, [["filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]])
}

// macOS
let mac = "Mac/Mac/Assets.xcassets"
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon-\(points)@\(scale)x.png"
        try write(png(render(points * scale, inset: 100, radius: 185)), "\(mac)/AppIcon.appiconset/\(name)")
        images.append(["filename": name, "idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x"])
    }
}
try catalog(mac, images)

// Windows: classic 32-bit bitmaps for small sizes, PNG for 256
extension Data {
    mutating func le<T: FixedWidthInteger>(_ v: T) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
func bitmap(_ n: Int) -> Data {
    let c = render(n, inset: 0, radius: 200)
    let p = c.data!.assumingMemoryBound(to: UInt8.self)
    var d = Data()
    d.le(UInt32(40)); d.le(Int32(n)); d.le(Int32(n * 2)); d.le(UInt16(1)); d.le(UInt16(32))
    for _ in 0..<6 { d.le(UInt32(0)) }
    for y in (0..<n).reversed() {
        for x in 0..<n {
            let q = p + y * c.bytesPerRow + x * 4
            let a = Int(q[3])
            for k in [2, 1, 0] { d.append(a == 0 ? 0 : UInt8(min(255, Int(q[k]) * 255 / a))) }
            d.append(q[3])
        }
    }
    d.append(Data(count: (n + 31) / 32 * 4 * n))  // unused mask
    return d
}
let sizes = [16, 20, 24, 32, 48, 64, 256]
let entries = sizes.map { $0 == 256 ? png(render(256, inset: 0, radius: 200)) : bitmap($0) }
var ico = Data()
ico.le(UInt16(0)); ico.le(UInt16(1)); ico.le(UInt16(sizes.count))
var offset = 6 + 16 * sizes.count
for (n, e) in zip(sizes, entries) {
    ico.append(contentsOf: [UInt8(n & 255), UInt8(n & 255), 0, 0])
    ico.le(UInt16(1)); ico.le(UInt16(32)); ico.le(UInt32(e.count)); ico.le(UInt32(offset))
    offset += e.count
}
entries.forEach { ico.append($0) }
try write(ico, "Windows/Sender/icon.ico")
