import AppKit

/// Pictures made of dots, drawn once into bitmaps and handed to layers.
///
/// Nothing here is drawn per frame: motion comes from layers the render server moves, with these pictures as
/// their contents or their masks.
enum Dots {
    /// A bitmap of `size` points at `scale`, drawn by `body` with the origin at the top left.
    static func bitmap(size: CGSize, scale: CGFloat, _ body: (CGContext) -> Void) -> CGImage? {
        let width = max(Int((size.width * scale).rounded(.up)), 1)
        let height = max(Int((size.height * scale).rounded(.up)), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        body(context)
        return context.makeImage()
    }

    /// One dot of a grid: a disc where there are pixels enough for one, a square pixel where there are not.
    static func dot(_ context: CGContext, x: CGFloat, y: CGFloat, diameter: CGFloat, scale: CGFloat) {
        let rect = CGRect(x: x, y: y, width: diameter, height: diameter)
        if diameter * scale < 2.5 { context.fill(rect) } else { context.fillEllipse(in: rect) }
    }

    /// How big a dot is for a pitch: three quarters of it and a whole pixel at least, with a pixel of dark left
    /// between it and the next wherever there are two pixels to a dot.
    static func diameter(pitch: CGFloat, scale: CGFloat) -> CGFloat {
        let room = (pitch * scale).rounded()
        let dot = max((pitch * 0.75 * scale).rounded(), 1)
        return (room >= 2 ? min(dot, room - 1) : dot) / scale
    }

    /// How far into its place a dot starts: in the middle of it as nearly as whole pixels allow. A dot that
    /// starts between two pixels is smeared over both, and on a screen with a pixel to a point that is a blur.
    static func inset(pitch: CGFloat, diameter: CGFloat, scale: CGFloat) -> CGFloat {
        ((pitch - diameter) / 2 * scale).rounded(.down) / scale
    }

    /// Words on a dot display: the lit dots in `lit`, and every other dot of the grid in `unlit` when given.
    static func text(_ text: String, columns: Int, pitch: CGFloat, scale: CGFloat, lit: CGColor, unlit: CGColor?, align: Align = .centre) -> CGImage? {
        let size = CGSize(width: CGFloat(columns) * pitch, height: CGFloat(DotFont.height) * pitch)
        let diameter = diameter(pitch: pitch, scale: scale)
        let offset = inset(pitch: pitch, diameter: diameter, scale: scale)
        let width = DotFont.columns(text)
        let start: Int
        switch align {
        case .left: start = 0
        case .centre: start = max((columns - width) / 2, 0)
        case .right: start = max(columns - width, 0)
        }
        var on = Set<Int>()
        for (index, character) in text.enumerated() {
            let rows = DotFont.rows(character)
            for (row, bits) in rows.enumerated() {
                for column in 0..<DotFont.width where bits & (1 << (DotFont.width - 1 - column)) != 0 {
                    let x = start + index * (DotFont.width + 1) + column
                    if x < columns { on.insert(row * columns + x) }
                }
            }
        }
        return bitmap(size: size, scale: scale) { context in
            for row in 0..<DotFont.height {
                for column in 0..<columns {
                    let isOn = on.contains(row * columns + column)
                    guard isOn || unlit != nil else { continue }
                    context.setFillColor(isOn ? lit : unlit!)
                    dot(context, x: CGFloat(column) * pitch + offset, y: CGFloat(row) * pitch + offset, diameter: diameter, scale: scale)
                }
            }
        }
    }

    enum Align { case left, centre, right }

    /// A grid of dots, `columns` by `rows`, every one in `color`. Used as a picture and as a mask. With `holds`,
    /// only the dots it says yes to, by column and row.
    static func grid(columns: Int, rows: Int, pitch: CGFloat, scale: CGFloat, color: CGColor, holds: ((Int, Int) -> Bool)? = nil) -> CGImage? {
        let diameter = diameter(pitch: pitch, scale: scale)
        let offset = inset(pitch: pitch, diameter: diameter, scale: scale)
        return bitmap(size: CGSize(width: CGFloat(columns) * pitch, height: CGFloat(rows) * pitch), scale: scale) { context in
            context.setFillColor(color)
            for row in 0..<rows {
                for column in 0..<columns where holds?(column, row) ?? true {
                    dot(context, x: CGFloat(column) * pitch + offset, y: CGFloat(row) * pitch + offset, diameter: diameter, scale: scale)
                }
            }
        }
    }

    /// A picture in dots: the rows of `glyph`, "#" lit in `color` and "." in `unlit` when given.
    static func glyph(_ glyph: [String], pitch: CGFloat, scale: CGFloat, color: CGColor, unlit: CGColor? = nil) -> CGImage? {
        let diameter = diameter(pitch: pitch, scale: scale)
        let offset = inset(pitch: pitch, diameter: diameter, scale: scale)
        let size = glyphSize(glyph, pitch: pitch)
        return bitmap(size: size, scale: scale) { context in
            for (row, line) in glyph.enumerated() {
                for (column, character) in line.enumerated() {
                    let lit = character == "#"
                    guard lit || unlit != nil else { continue }
                    context.setFillColor(lit ? color : unlit!)
                    dot(context, x: CGFloat(column) * pitch + offset, y: CGFloat(row) * pitch + offset, diameter: diameter, scale: scale)
                }
            }
        }
    }

    static func glyphSize(_ glyph: [String], pitch: CGFloat) -> CGSize {
        CGSize(width: CGFloat(glyph.map(\.count).max() ?? 0) * pitch, height: CGFloat(glyph.count) * pitch)
    }

    /// Bars of dots, each centred on the middle row: `heights` in dots, with an empty column between bars.
    static func bars(_ heights: [Int], rows: Int) -> [String] {
        (0..<rows).map { row in
            heights.map { tall in
                let top = (rows - tall) / 2
                return row >= top && row < top + tall ? "#" : "."
            }.joined(separator: ".")
        }
    }

}

/// A grid whose rows are all alike: one row is drawn, and the layer shows it as many times as there are rows. A
/// window drawn wider needs a new row for every column, and that is a small picture however tall the grid is.
final class DotRows: CAReplicatorLayer {
    private let row = CALayer.plain()

    override init() {
        super.init()
        actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "instanceCount": NSNull(), "instanceTransform": NSNull()]
        addSublayer(row)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// Shows `picture`, drawn at `scale`, `times` over from the top down, to fill `size`.
    func show(_ picture: CGImage?, scale: CGFloat, size: CGSize, times: Int) {
        let tall = size.height / CGFloat(max(times, 1))
        row.contentsScale = scale
        row.contents = picture
        row.frame = CGRect(x: 0, y: 0, width: size.width, height: tall)
        instanceCount = times
        instanceTransform = CATransform3DMakeTranslation(0, tall, 0)
    }
}

/// A small dot display on a layer: a row of dots with words lit in it.
final class DotDisplayLayer: CALayer {
    private(set) var text = ""
    private var key = ""
    var columns = 53 { didSet { redraw() } }
    var pitch = Look.displayPitch { didSet { redraw() } }
    var lit = Look.accent { didSet { redraw() } }
    var unlit: RGB? = RGB(0xFFFFFF) { didSet { redraw() } }
    var unlitAlpha = 0.07
    var align = Dots.Align.centre

    override init() {
        super.init()
        contentsGravity = .resize
        magnificationFilter = .nearest
        actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    /// The dots are drawn for the screen they are on.
    override var contentsScale: CGFloat { didSet { if contentsScale != oldValue { redraw() } } }

    var size: CGSize { CGSize(width: CGFloat(columns) * pitch, height: CGFloat(DotFont.height) * pitch) }

    func set(_ text: String) {
        self.text = text
        redraw()
    }

    func redraw() {
        let scale = max(contentsScale, 1)
        let next = "\(text)|\(columns)|\(pitch)|\(scale)|\(lit)|\(String(describing: unlit))|\(align)"
        guard next != key else { return }
        key = next
        contents = Dots.text(text.uppercased(), columns: columns, pitch: pitch, scale: scale, lit: lit.cg(), unlit: unlit?.cg(unlitAlpha), align: align)
    }
}

extension NSImage {
    /// The picture as a bitmap at `scale`, drawn at its own size (or at `size` when given).
    func bitmap(scale: CGFloat, size: CGSize? = nil) -> CGImage? {
        let size = size ?? self.size
        guard size.width > 0, size.height > 0 else { return nil }
        return Dots.bitmap(size: size, scale: scale) { context in
            let graphics = NSGraphicsContext(cgContext: context, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            self.draw(in: CGRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// A symbol in one colour, as a picture ready for a layer.
    static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, color: NSColor, scale: CGFloat) -> CGImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight).applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)?.bitmap(scale: scale)
    }
}
