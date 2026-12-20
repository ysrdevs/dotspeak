import AppKit

extension Notification.Name {
    /// Posted when the lit colour changes, so everything drawn in it is drawn again.
    static let lookChanged = Notification.Name("DotspeakLookChanged")
}

/// A view that counts from its top left, like a page.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

enum Make {
    /// A line of plain text that is not for typing in.
    static func label(_ text: String = "", size: CGFloat = 12, weight: NSFont.Weight = .regular, color: RGB = Look.label) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = Look.font(size, weight)
        field.textColor = color.ns()
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.isSelectable = false
        return field
    }

    /// Shows a menu just under a view.
    static func popUp(_ items: [NSMenuItem], under view: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach { menu.addItem($0) }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4), in: view)
    }
}

/// What is chosen, in plain words, with a small arrow that says there are other choices: a click opens them.
final class MenuButton: NSView {
    var action: ((MenuButton) -> Void)?
    var title: String { didSet { if title != oldValue { redraw(); superview?.needsLayout = true } } }
    var isEnabled = true { didSet { redraw() } }
    /// Whether the small arrow that says "there is a menu here" is shown.
    var arrows = true { didSet { redraw() } }
    /// Smaller and dimmer, for a choice that is beside the point of its page.
    var quiet = false { didSet { restyle() } }
    private let label = CATextLayer()
    private let glyph = CALayer.plain()
    private var hovering = false { didSet { redraw() } }
    private var tracking: NSTrackingArea?

    static let height: CGFloat = 24

    init(_ title: String, action: ((MenuButton) -> Void)? = nil) {
        self.title = title
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: Self.height))
        wantsLayer = true
        label.truncationMode = .end
        label.alignmentMode = .right
        label.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        glyph.contentsGravity = .center
        layer?.addSublayer(label)
        layer?.addSublayer(glyph)
        setAccessibilityRole(.popUpButton)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var font: NSFont { Look.font(quiet ? 12 : 13) }

    private func restyle() {
        label.font = font
        label.fontSize = font.pointSize
        needsLayout = true
        redraw()
    }

    /// The width the words need.
    var fitting: CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font]).width) + (arrows ? 18 : 2)
    }

    override func layout() {
        super.layout()
        withoutAnimation {
            label.contentsScale = dotScale
            label.frame = CGRect(x: 0, y: (bounds.height - 17) / 2 - 0.5, width: bounds.width - (arrows ? 16 : 0), height: 17)
            glyph.frame = CGRect(x: bounds.width - 11, y: 1, width: 11, height: bounds.height)
        }
        redraw()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        action?(self)
        hovering = false
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        action?(self)
        return true
    }

    private func redraw() {
        setAccessibilityLabel(title)
        let bright = hovering && isEnabled
        withoutAnimation {
            label.string = title
            label.foregroundColor = (!isEnabled ? Look.tertiary : (quiet && !bright ? Look.secondary : Look.text)).cg()
            glyph.isHidden = !arrows
            glyph.contentsScale = dotScale
            glyph.contents = NSImage.symbol("chevron.down", pointSize: 8, weight: .bold, color: (bright ? Look.text : Look.tertiary).ns(), scale: dotScale)
        }
    }
}

/// A small display of lit dots as a view.
final class DotDisplayView: NSView {
    let display = DotDisplayLayer()
    /// The unlit dots, which stay as they are while the lit ones change.
    private let ground = DotDisplayLayer()
    var showsGrid = true { didSet { ground.isHidden = !showsGrid } }

    init(columns: Int, pitch: CGFloat = Look.displayPitch, align: Dots.Align = .left) {
        super.init(frame: .zero)
        wantsLayer = true
        for layer in [ground, display] {
            layer.columns = columns
            layer.pitch = pitch
            layer.align = align
            self.layer?.addSublayer(layer)
        }
        display.unlit = nil
        ground.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        setFrameSize(display.size)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.display.redraw() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        withoutAnimation {
            for layer in [ground, display] {
                layer.contentsScale = dotScale
                layer.frame = CGRect(origin: .zero, size: display.size)
            }
        }
        ground.redraw()
        display.redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    func set(_ text: String, lit: RGB? = nil) {
        if let lit, display.lit != lit { display.lit = lit }
        display.set(text)
    }

    /// Sets the words, and when they are new ones writes them on from the left, as a display of dots would.
    func write(_ text: String, lit: RGB? = nil) {
        let fresh = text.uppercased() != display.text.uppercased()
        set(text, lit: lit)
        guard fresh, !text.isEmpty, Motion.on else { return }
        let cover = CALayer()
        cover.backgroundColor = RGB.white.cg()
        cover.anchorPoint = .zero
        cover.frame = CGRect(origin: .zero, size: display.size)
        display.mask = cover
        // As long as the words, and no longer: a short word is there sooner.
        let wide = min(display.size.width, CGFloat(text.count * 6 + 4) * display.pitch)
        let wipe = CABasicAnimation(keyPath: "bounds.size.width")
        wipe.fromValue = 0
        wipe.toValue = wide
        wipe.duration = 0.1 + Double(wide / display.size.width) * 0.22
        wipe.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.display.mask === cover else { return }
                    self.display.mask = nil
                }
            }
        }
        cover.add(wipe, forKey: "wipe")
        CATransaction.commit()
    }
}

/// A switch, as two lamps: the left one is lit when it is off, and the right one, in the lit colour, when it
/// is on. The light crosses from one to the other.
final class DotSwitch: NSView {
    var onChange: ((Bool) -> Void)?
    /// A switch moves when it is pressed, and is simply the other way round when the app sets it.
    var isOn: Bool { didSet { if isOn != oldValue { redraw(animated: byHand) } } }
    private var byHand = false
    var isEnabled = true { didSet { redraw(animated: false) } }
    private let track = CALayer.plain()
    private let lamps = [CALayer.plain(), CALayer.plain()]
    private let light = CALayer.plain()
    /// The light leans towards the other side while the pointer holds it.
    private var held = false { didSet { if held != oldValue { redraw(animated: true) } } }

    static let size = CGSize(width: 36, height: 18)

    init(_ on: Bool = false, help: String = "", onChange: ((Bool) -> Void)? = nil) {
        isOn = on
        self.onChange = onChange
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        track.cornerRadius = Self.size.height / 2
        track.borderWidth = 1
        track.frame = CGRect(origin: .zero, size: Self.size)
        layer?.addSublayer(track)
        for (index, lamp) in lamps.enumerated() {
            lamp.cornerRadius = 4
            lamp.frame = CGRect(x: index == 0 ? 5 : 23, y: 5, width: 8, height: 8)
            layer?.addSublayer(lamp)
        }
        light.cornerRadius = 4
        layer?.addSublayer(light)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(help)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw(animated: false) }
        }
        redraw(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { Self.size }

    override func mouseDown(with event: NSEvent) { if isEnabled { held = true } }

    override func mouseUp(with event: NSEvent) {
        held = false
        guard isEnabled, bounds.insetBy(dx: -6, dy: -6).contains(convert(event.locationInWindow, from: nil)) else { return }
        press()
    }

    /// Does what a click does. Also for checks.
    func press() {
        guard isEnabled else { return }
        byHand = true
        isOn.toggle()
        byHand = false
        onChange?(isOn)
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }

    private func redraw(animated: Bool) {
        setAccessibilityValue(isOn ? "on" : "off")
        let wide: CGFloat = held ? 13 : 8
        let place = CGRect(x: isOn ? 31 - wide : 5, y: 5, width: wide, height: 8)
        let fill = (isOn ? Look.accent : Look.secondary).cg()
        withoutAnimation {
            track.backgroundColor = RGB(0x141416).cg()
            track.borderColor = Look.off.cg()
            lamps.forEach { $0.backgroundColor = Look.off.cg() }
            layer?.opacity = isEnabled ? 1 : 0.4
        }
        guard animated, Motion.on else {
            withoutAnimation {
                for key in ["glide.backgroundColor", "settle.position", "settle.bounds"] { light.removeAnimation(forKey: key) }
                light.frame = place
                light.backgroundColor = fill
            }
            return
        }
        light.glide("backgroundColor", to: fill, over: 0.2)
        // The light crosses like something with a little weight: quick, and just past its place before it settles.
        light.settle("position", to: NSValue(point: CGPoint(x: place.midX, y: place.midY)), stiffness: 620, damping: 34)
        light.settle("bounds", to: NSValue(rect: CGRect(origin: .zero, size: place.size)), stiffness: 620, damping: 40)
    }
}

/// A button with a word on it, drawn as an outline: for everything that is not what its page is for.
final class QuietButton: NSView {
    var action: (() -> Void)?
    var title: String { didSet { if title != oldValue { redraw(); invalidateIntrinsicContentSize(); superview?.needsLayout = true } } }
    var symbol: String? { didSet { redraw() } }
    var isEnabled = true { didSet { redraw() } }
    private let label = CATextLayer()
    private let glyph = CALayer.plain()
    private var hovering = false { didSet { redraw() } }
    private var pressed = false {
        didSet {
            redraw()
            if pressed != oldValue { Motion.press(layer, down: pressed) }
        }
    }
    private var tracking: NSTrackingArea?

    static let height: CGFloat = 28
    private static let font = Look.font(12.5, .medium)

    init(_ title: String, symbol: String? = nil, help: String? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.symbol = symbol
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 1
        label.fontSize = 12.5
        label.font = Self.font
        label.alignmentMode = .center
        label.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        glyph.contentsGravity = .center
        layer?.addSublayer(label)
        layer?.addSublayer(glyph)
        toolTip = help
        setAccessibilityRole(.button)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The width the word and the symbol need.
    var fitting: CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: Self.font]).width) + (symbol == nil ? 26 : 40)
    }

    override func layout() {
        super.layout()
        withoutAnimation {
            let right: CGFloat = symbol == nil ? 0 : 14
            label.contentsScale = dotScale
            label.frame = CGRect(x: 0, y: (bounds.height - 16) / 2 - 0.5, width: bounds.width - right, height: 16)
            glyph.frame = CGRect(x: bounds.width - 24, y: 0.5, width: 14, height: bounds.height)
        }
        redraw()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false; pressed = false }
    override func mouseDown(with event: NSEvent) { if isEnabled { pressed = true } }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        let was = pressed
        pressed = false
        if inside, was, isEnabled { action?() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        action?()
        return true
    }

    private func redraw() {
        setAccessibilityLabel(title)
        withoutAnimation {
            label.string = title
            label.foregroundColor = (isEnabled ? Look.text : Look.tertiary).cg()
            layer?.borderColor = (isEnabled ? Look.off : Look.line).cg()
            glyph.isHidden = symbol == nil
            if let symbol {
                glyph.contentsScale = dotScale
                glyph.contents = NSImage.symbol(symbol, pointSize: 8, weight: .bold, color: (isEnabled ? Look.secondary : Look.tertiary).ns(), scale: dotScale)
            }
        }
        layer?.glide("backgroundColor", to: (pressed ? Look.buttonHover : Look.button).cg(isEnabled && (hovering || pressed) ? 1 : 0))
    }
}
