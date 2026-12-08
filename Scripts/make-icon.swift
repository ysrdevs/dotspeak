// Draws the Dotspeak app icon: the dark squircle its sister apps share, with a voice as bars of glowing dots.
//
// Usage: swift Scripts/make-icon.swift <out-dir> [--sheet <png>]
//   Writes <out-dir>/AppIcon.icns (16 to 512 points, each with its @2x, through an .iconset and iconutil) and,
//   beside <out-dir>, docs/icon.png (512 px).
//   --sheet writes the icon at 256, 64, 32 and 16 px on a light and a dark background instead, the small ones
//   enlarged, to judge it.
//
// Every size is drawn at that size from the same code. The small ones are not the large one shrunk: the dots
// sit on whole pixels and the bars lose dots where there is no room for them.
import AppKit

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}
guard arguments.count >= 2, !arguments[1].hasPrefix("--") else {
    print("usage: make-icon.swift <out-dir> [--sheet <png>]")
    exit(1)
}
let outDir = URL(fileURLWithPath: arguments[1])

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// The app's dot colour, the deeper shade its glow falls off into, and the one dot of another colour that
/// every icon of the family has.
let amber: UInt32 = 0xFFB02E
let deep: UInt32 = 0xD9820F
let ember: UInt32 = 0xFF6B4A
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func drawBackground(_ ctx: CGContext, side s: CGFloat, rect: CGRect) {
    let radius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.035, color: rgb(0x000000, 0.35))
    ctx.addPath(squircle)
    ctx.setFillColor(rgb(0x1A160F))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let slate = CGGradient(colorsSpace: space, colors: [rgb(0x3A3327), rgb(0x16130D)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(slate, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    let sheen = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    let top = CGPoint(x: rect.midX, y: rect.maxY)
    ctx.drawRadialGradient(sheen, startCenter: top, startRadius: 0, endCenter: top, endRadius: rect.width * 0.9, options: [])
    // The warmth the lit dots throw on the slate.
    let pool = CGGradient(colorsSpace: space, colors: [rgb(deep, 0.20), rgb(deep, 0.07), rgb(deep, 0)] as CFArray, locations: [0, 0.45, 1])!
    let middle = CGPoint(x: rect.midX, y: rect.midY)
    ctx.drawRadialGradient(pool, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: rect.width * 0.62, options: [])
    ctx.restoreGState()
}

/// A lit dot: a glow around it, and paler in the middle than at its rim.
func glowDot(_ ctx: CGContext, side s: CGFloat, center: CGPoint, radius: CGFloat, color: UInt32, level: CGFloat = 1, glow: Bool = true) {
    let disc = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    let small = s <= 32
    ctx.saveGState()
    if glow {
        ctx.setShadow(offset: .zero, blur: s * (small ? 0.03 : 0.06), color: rgb(color == amber ? deep : color, (small ? 0.55 : 0.95) * level))
    }
    ctx.setFillColor(rgb(color, level))
    if radius <= 1 { ctx.fill(disc) } else { ctx.fillEllipse(in: disc) }
    ctx.restoreGState()
    guard !small, level > 0.6 else { return }
    ctx.saveGState()
    ctx.addEllipse(in: disc)
    ctx.clip()
    let pale: UInt32 = color == amber ? 0xFFF4D9 : 0xFFE6DA
    let rim: UInt32 = color == amber ? 0xD98A12 : 0xE2492A
    let shine = CGGradient(colorsSpace: space, colors: [rgb(pale, 1), rgb(pale, 0.62), rgb(color, 0), rgb(rim, 0.5)] as CFArray, locations: [0, 0.33, 0.78, 1])!
    ctx.drawRadialGradient(shine, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    ctx.restoreGState()
}

/// A voice as five bars of dots, each centred on the middle. The top dot of the tallest bar is the dot of
/// another colour.
func draw(_ ctx: CGContext, side s: CGFloat) {
    let inset = max((s * 0.098).rounded(.down), 1)
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    drawBackground(ctx, side: s, rect: rect)
    let w = rect.width
    let centre = CGPoint(x: rect.midX, y: rect.midY)
    let tiny = s <= 16
    let small = s <= 32
    if tiny {
        // No room for dots: each bar is a line one pixel wide.
        let heights: [CGFloat] = [3, 7, 4, 9, 6]
        for (column, tall) in heights.enumerated() {
            let x = (centre.x - 4.5 + CGFloat(column) * 2).rounded(.down)
            let y = (centre.y - tall / 2).rounded()
            ctx.setFillColor(rgb(amber, 0.95))
            ctx.fill(CGRect(x: x, y: y, width: 1, height: tall))
            if column == 3 {
                ctx.setFillColor(rgb(ember))
                ctx.fill(CGRect(x: x, y: y + tall - 2, width: 1, height: 2))
            }
        }
        return
    }
    // The dots of a bar sit closer together than the bars do, so the bars read as bars.
    let heights = small ? [1, 3, 2, 4, 3] : [2, 5, 3, 6, 4]
    let rows = small ? 4 : 6
    let reach = w * (small ? 0.24 : 0.285)
    let pitch = reach * 2 / CGFloat(rows - 1)
    let across = pitch * (small ? 1.18 : 1.24)
    let radius = max(w * (small ? 0.066 : 0.045), 1)
    for (column, tall) in heights.enumerated() {
        for row in 0..<tall {
            var p = CGPoint(x: centre.x + (CGFloat(column) - 2) * across, y: centre.y - pitch * CGFloat(tall - 1) / 2 + CGFloat(row) * pitch)
            if s <= 64 { p = CGPoint(x: (p.x * 2).rounded() / 2, y: (p.y * 2).rounded() / 2) }
            let peak = column == 3 && row == tall - 1
            // The ends of a bar are a little dimmer, as if the middle were the loudest.
            let end = row == 0 || row == tall - 1
            let level: CGFloat = small || peak ? (peak ? 1 : 0.95) : (end && tall > 2 ? 0.84 : 1)
            glowDot(ctx, side: s, center: p, radius: radius, color: peak ? ember : amber, level: level, glow: !small)
        }
    }
}

func render(pixels: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(ctx, side: CGFloat(pixels))
    return ctx.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do { try png.write(to: url) } catch { print("could not write \(url.path): \(error.localizedDescription)"); exit(1) }
}

if let sheet = option("--sheet") {
    let sizes = [(256, 1), (64, 2), (32, 4), (16, 6)]
    let gap = 28, pad = 30
    let cell = sizes.reduce(0) { $0 + $1.0 * $1.1 } + gap * (sizes.count - 1)
    let panel = cell + pad * 2
    let height = 256 + pad * 2
    let ctx = CGContext(data: nil, width: panel * 2, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .none
    for (half, hex) in [UInt32(0xE9ECF2), UInt32(0x1E1F22)].enumerated() {
        ctx.setFillColor(rgb(hex))
        ctx.fill(CGRect(x: half * panel, y: 0, width: panel, height: height))
        var x = half * panel + pad
        for (size, zoom) in sizes {
            ctx.draw(render(pixels: size), in: CGRect(x: x, y: pad, width: size * zoom, height: size * zoom))
            x += size * zoom + gap
        }
    }
    write(ctx.makeImage()!, to: URL(fileURLWithPath: sheet))
    print("wrote \(sheet)")
    exit(0)
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try? FileManager.default.removeItem(at: iconset)
let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, size) in sizes {
    write(render(pixels: size), to: iconset.appendingPathComponent("\(name).png"))
}
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let icns = outDir.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", "-o", icns.path, iconset.path]
do { try iconutil.run() } catch { print("could not run iconutil: \(error.localizedDescription)"); exit(1) }
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
guard iconutil.terminationStatus == 0 else {
    print("iconutil failed")
    exit(1)
}
let preview = outDir.deletingLastPathComponent().appendingPathComponent("docs/icon.png")
write(render(pixels: 512), to: preview)
print("wrote \(icns.path) and \(preview.path)")
