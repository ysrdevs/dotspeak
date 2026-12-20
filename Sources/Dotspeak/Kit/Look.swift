import AppKit

/// A plain colour triple, cheap to mix.
struct RGB: Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = r; self.g = g; self.b = b
    }

    init(_ hex: UInt32) {
        r = Double((hex >> 16) & 0xff) / 255
        g = Double((hex >> 8) & 0xff) / 255
        b = Double(hex & 0xff) / 255
    }

    func mixed(with other: RGB, _ t: Double) -> RGB {
        let k = min(max(t, 0), 1)
        return RGB(r: r + (other.r - r) * k, g: g + (other.g - g) * k, b: b + (other.b - b) * k)
    }

    func cg(_ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    func ns(_ alpha: Double = 1) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    static let white = RGB(0xFFFFFF)
    static let black = RGB(0x000000)
}

/// The colour the dots are lit in.
enum Accent: String, CaseIterable, Identifiable {
    case amber, violet, blue, pink, mint, white

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pink: return "Pink"
        case .amber: return "Amber"
        case .blue: return "Blue"
        case .mint: return "Mint"
        case .violet: return "Violet"
        case .white: return "White"
        }
    }

    var rgb: RGB {
        switch self {
        case .pink: return RGB(0xF4609F)
        case .amber: return RGB(0xFFB02E)
        case .blue: return RGB(0x4C9BFF)
        case .mint: return RGB(0x3DDBB4)
        case .violet: return RGB(0xA98BFF)
        case .white: return RGB(0xD8DCE2)
        }
    }
}

/// The look every part of the app is drawn from. All lengths are in points.
enum Look {
    // Surfaces
    /// The window's ground. Nothing sits on a card: rows lie straight on it, a hairline apart.
    static let card = RGB(0x0C0C0D)
    /// A place to type.
    static let well = RGB(0x131315)
    static let button = RGB(0x1A1A1D)
    static let buttonHover = RGB(0x242428)
    /// The side of the window.
    static let rail = RGB(0x09090A)
    /// A hairline between rows.
    static let line = RGB(0x1E1E21)
    /// The face of a display, and a dot of it that is not lit.
    static let face = RGB(0x101012)
    static let dim = RGB(0x1B1B1E)
    /// A marker, a lamp or an outline that is not lit.
    static let off = RGB(0x2A2A2E)

    // Text
    static let text = RGB(0xF2F2F3)
    static let label = RGB(0xEDEDEE)
    static let secondary = RGB(0x9A9CA0)
    static let tertiary = RGB(0x6F7175)
    static let red = RGB(0xE5484D)

    // Geometry
    static let cardRadius: CGFloat = 16
    /// Dots of the small displays: two points apart, so a dot is a whole pixel on any screen.
    static let displayPitch: CGFloat = 2

    /// The colour in use. It means lit: dots that are on, and the one thing a page is for.
    static var accent: RGB { Preferences.shared.accent.rgb }
    /// What is written on something lit.
    static var ink: RGB { accent.mixed(with: .black, 0.9) }

    // The one row every list is made of: what it is filed under, the words, and what there is to add.
    static let rowHeight: CGFloat = 41
    /// Where a page begins and ends, and where a row's words begin.
    static let edge: CGFloat = 32
    static let column: CGFloat = 96

    /// How far apart the dots of small lettering are: whole pixels on any screen.
    static func fine(_ scale: CGFloat) -> CGFloat { 3 }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    /// Debug: DOTSPEAK_SCALE=2 fixes how many pixels a point is, so a picture comes out the same on any screen.
    static let fixedScale: CGFloat? = App.environment["DOTSPEAK_SCALE"].flatMap(Double.init).map { CGFloat($0) }
    /// Debug: DOTSPEAK_STILL=1 stops all motion, so a picture shows the settled state.
    static let still = App.environment["DOTSPEAK_STILL"] == "1"
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

/// Runs `body` with implicit layer animations off, for changes that should simply be there.
func withoutAnimation(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}

extension NSView {
    /// How many pixels a point is where this view is shown.
    var dotScale: CGFloat {
        if let fixed = Look.fixedScale { return fixed }
        return window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }
}

extension CALayer {
    /// A layer that changes at once, with no fade of its own.
    static func plain() -> CALayer {
        let layer = CALayer()
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull(), "hidden": NSNull()]
        return layer
    }
}
