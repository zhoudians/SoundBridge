// Draws the app icon and writes the Mac and Windows files. Run from the project root:
//   swift Icon/make-icon.swift [path to an iOS Assets.xcassets, to write the iPhone icon too]
import AppKit

func color(_ hex: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

let pink = color(0xFF5FA2), gold = color(0xF2C14E), white = color(0xFFFFFF), screen = color(0x141216), gap = color(0x19161B)

/// The artwork on a 1024-point canvas, y pointing down: a Z leading from two computers to the phone in the middle,
/// where their colors mix. `simple` drops the computers and thickens the rest, for sizes too small to show them.
func draw(_ c: CGContext, simple: Bool) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(0x2A252C), color(0x0B0A0C)] as CFArray, locations: nil)!,
                         start: .init(x: 200, y: 0), end: .init(x: 824, y: 1024), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.setLineCap(.round)
    c.setLineJoin(.round)

    func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, _ fill: CGColor) {
        c.setFillColor(fill)
        c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil))
        c.fillPath()
    }
    func line(_ stroke: CGColor, _ width: Double, _ build: () -> Void) {
        c.setStrokeColor(stroke)
        c.setLineWidth(width)
        build()
        c.strokePath()
    }

    if simple {
        line(gold, 130) { c.addLines(between: [.init(x: 512, y: 512), .init(x: 220, y: 784), .init(x: 804, y: 784)]) }
        line(pink, 130) { c.addLines(between: [.init(x: 220, y: 240), .init(x: 804, y: 240), .init(x: 512, y: 512)]) }
        box(352, 292, 320, 440, 90, gap)
        box(402, 342, 220, 340, 54, white)
        return
    }

    line(gold, 66) {
        c.move(to: .init(x: 512, y: 512))
        c.addLine(to: .init(x: 240, y: 718))
        c.addQuadCurve(to: .init(x: 258, y: 762), control: .init(x: 188, y: 762))
        c.addLine(to: .init(x: 604, y: 762))
    }
    line(pink, 66) {
        c.move(to: .init(x: 420, y: 250))
        c.addLine(to: .init(x: 766, y: 250))
        c.addQuadCurve(to: .init(x: 784, y: 294), control: .init(x: 836, y: 250))
        c.addLine(to: .init(x: 512, y: 512))
    }

    // Laptop, top left
    box(150, 140, 200, 158, 32, pink)
    box(182, 172, 136, 94, 10, screen)
    box(120, 312, 260, 42, 21, pink)

    // Desktop computer, bottom right
    box(754, 815, 40, 45, 0, gold)
    box(664, 662, 220, 164, 32, gold)
    box(696, 694, 156, 100, 10, screen)
    box(704, 846, 140, 38, 19, gold)

    // Phone, with a gap separating it from the Z
    box(382, 322, 260, 380, 72, gap)
    box(402, 342, 220, 340, 54, white)
    box(430, 370, 164, 284, 30, screen)

    // The two computers' colors overlapping on its screen
    let upper = CGRect(x: 480, y: 420, width: 108, height: 108), lower = CGRect(x: 436, y: 496, width: 108, height: 108)
    c.setFillColor(pink)
    c.fillEllipse(in: upper)
    c.setFillColor(gold)
    c.fillEllipse(in: lower)
    c.saveGState()
    c.addEllipse(in: upper)
    c.clip()
    c.setFillColor(white)
    c.fillEllipse(in: lower)
    c.restoreGState()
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
    draw(c, simple: size <= 32)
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
