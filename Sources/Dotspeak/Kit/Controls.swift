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

/// A quiet button that shows what is chosen and opens a menu of the other choices.
final class MenuButton: NSView {
    var action: ((MenuButton) -> Void)?
    var title: String { didSet { if title != oldValue { redraw() } } }
    var isEnabled = true { didSet { redraw() } }
    /// Whether the two small arrows that say "there is a menu here" are shown.
    var arrows = true { didSet { redraw() } }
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
        layer?.cornerRadius = 7
        label.fontSize = 12
        label.font = Look.font(12, .medium)
        label.truncationMode = .end
        label.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        glyph.contentsGravity = .center
        layer?.addSublayer(label)
        layer?.addSublayer(glyph)
        setAccessibilityRole(.popUpButton)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The width the words need.
    var fitting: CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: Look.font(12, .medium)]).width) + (arrows ? 34 : 20)
    }

    override func layout() {
        super.layout()
        withoutAnimation {
            label.contentsScale = dotScale
            label.frame = CGRect(x: 10, y: (bounds.height - 15) / 2 - 0.5, width: bounds.width - (arrows ? 28 : 20), height: 15)
            glyph.frame = CGRect(x: bounds.width - 20, y: 0, width: 14, height: bounds.height)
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
        withoutAnimation {
            label.string = title
            label.foregroundColor = (isEnabled ? Look.label : Look.tertiary).cg()
            glyph.isHidden = !arrows
            glyph.contentsScale = dotScale
            glyph.contents = NSImage.symbol("chevron.up.chevron.down", pointSize: 8, weight: .bold, color: Look.secondary.ns(), scale: dotScale)
        }
        layer?.glide("backgroundColor", to: (hovering && isEnabled ? Look.buttonHover : Look.button).cg())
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

/// A switch: a short track with a knob, lit in the accent when on.
final class DotSwitch: NSView {
    var onChange: ((Bool) -> Void)?
    /// A switch moves when it is pressed, and is simply the other way round when the app sets it.
    var isOn: Bool { didSet { if isOn != oldValue { redraw(animated: byHand) } } }
    private var byHand = false
    var isEnabled = true { didSet { redraw(animated: false) } }
    private let track = CALayer.plain()
    private let knob = CALayer.plain()
    /// The knob grows a little towards the other side while the pointer holds it.
    private var held = false { didSet { if held != oldValue { redraw(animated: true) } } }

    static let size = CGSize(width: 34, height: 20)

    init(_ on: Bool = false, help: String = "", onChange: ((Bool) -> Void)? = nil) {
        isOn = on
        self.onChange = onChange
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.addSublayer(track)
        layer?.addSublayer(knob)
        track.cornerRadius = Self.size.height / 2
        knob.cornerRadius = 8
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
        let wide: CGFloat = held ? 21 : 16
        let place = CGRect(x: isOn ? Self.size.width - 2 - wide : 2, y: 2, width: wide, height: 16)
        let fill = (isOn ? Look.accent : Look.buttonHover).cg(isEnabled ? 1 : 0.4)
        let ink = (isOn ? RGB(0x101113) : Look.secondary).cg()
        withoutAnimation { track.frame = CGRect(origin: .zero, size: Self.size) }
        guard animated, Motion.on else {
            withoutAnimation {
                for key in ["glide.backgroundColor", "settle.position", "settle.bounds"] {
                    track.removeAnimation(forKey: key)
                    knob.removeAnimation(forKey: key)
                }
                track.backgroundColor = fill
                knob.frame = place
                knob.backgroundColor = ink
            }
            return
        }
        track.glide("backgroundColor", to: fill, over: 0.2)
        knob.glide("backgroundColor", to: ink, over: 0.2)
        // The knob crosses like something with a little weight: quick, and just past its place before it settles.
        knob.settle("position", to: NSValue(point: CGPoint(x: place.midX, y: place.midY)), stiffness: 620, damping: 34)
        knob.settle("bounds", to: NSValue(rect: CGRect(origin: .zero, size: place.size)), stiffness: 620, damping: 40)
    }
}

/// A quiet button with a word on it, and a symbol before the word when given.
final class QuietButton: NSView {
    var action: (() -> Void)?
    var title: String { didSet { if title != oldValue { redraw(); invalidateIntrinsicContentSize() } } }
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

    static let height: CGFloat = 26

    init(_ title: String, symbol: String? = nil, help: String? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.symbol = symbol
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = 8
        label.fontSize = 12
        label.font = Look.font(12, .medium)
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
        ceil((title as NSString).size(withAttributes: [.font: Look.font(12, .medium)]).width) + (symbol == nil ? 22 : 42)
    }

    override func layout() {
        super.layout()
        withoutAnimation {
            let left: CGFloat = symbol == nil ? 11 : 31
            label.contentsScale = dotScale
            label.frame = CGRect(x: left, y: (bounds.height - 15) / 2 - 0.5, width: bounds.width - left - 8, height: 15)
            glyph.frame = CGRect(x: 9, y: 0, width: 18, height: bounds.height)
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
        let ink = isEnabled ? Look.label : Look.tertiary
        withoutAnimation {
            label.string = title
            label.foregroundColor = ink.cg()
            glyph.isHidden = symbol == nil
            if let symbol {
                glyph.contentsScale = dotScale
                glyph.contents = NSImage.symbol(symbol, pointSize: 11, weight: .semibold, color: (isEnabled ? Look.secondary.mixed(with: .white, hovering ? 0.5 : 0.2) : Look.tertiary).ns(), scale: dotScale)
            }
        }
        layer?.glide("backgroundColor", to: (pressed ? Look.buttonHover.mixed(with: .white, 0.08) : hovering && isEnabled ? Look.buttonHover : Look.button).cg())
    }
}

/// A card: the rounded panel a group of settings or a tool bar sits on.
class CardView: FlippedView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.cardTop.cg()
        layer?.cornerRadius = Look.cardRadius
        layer?.borderWidth = 1
        layer?.borderColor = RGB.white.cg(0.07)
    }

    required init?(coder: NSCoder) { fatalError() }
}
