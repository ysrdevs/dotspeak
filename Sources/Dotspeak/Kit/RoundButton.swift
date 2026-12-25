import AppKit

/// A small round button with a symbol: quiet until the pointer is on it.
final class RoundButton: NSView {
    var action: (() -> Void)?
    var symbol: String { didSet { redraw() } }
    /// Lit in the accent, for a switch that is on.
    var isOn = false { didSet { redraw() } }
    var pointSize: CGFloat = 9.5 { didSet { redraw() } }
    var weight: NSFont.Weight = .bold

    private let disc = CALayer()
    private let glyph = CALayer()
    private var hovering = false { didSet { redraw() } }
    private var pressed = false {
        didSet {
            redraw()
            if pressed != oldValue { Motion.press(layer, down: pressed, to: 0.88) }
        }
    }
    private var tracking: NSTrackingArea?
    /// A symbol shown for a moment in place of the usual one, to say the thing was done.
    private var done: String? { didSet { redraw() } }
    private var doneCount = 0
    /// Whether it looks as it did when it was made: no pointer on it, not held down, and no tick showing.
    var isAtRest: Bool { !hovering && !pressed && done == nil }

    init(symbol: String, help: String, action: (() -> Void)? = nil) {
        self.symbol = symbol
        self.action = action
        super.init(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        wantsLayer = true
        layer?.addSublayer(disc)
        layer?.addSublayer(glyph)
        glyph.contentsGravity = .center
        toolTip = help
        setAccessibilityRole(.button)
        setAccessibilityLabel(help)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        withoutAnimation {
            disc.frame = bounds
            disc.cornerRadius = bounds.height / 2
            glyph.frame = bounds
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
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

    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { action?() }
    }

    override func accessibilityPerformPress() -> Bool {
        action?()
        return true
    }

    /// Shows a tick in the lit colour for a moment.
    func confirm(_ symbol: String = "checkmark") {
        doneCount += 1
        let mine = doneCount
        swap()
        done = symbol
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.doneCount == mine else { return }
            self.swap()
            self.done = nil
        }
    }

    /// Lets the next change of symbol fade in.
    private func swap() {
        guard Motion.on else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.16
        glyph.add(fade, forKey: "swap")
    }

    private func redraw() {
        let scale = dotScale
        let ink: NSColor = isOn || done != nil ? Look.accent.ns() : (hovering ? Look.text.ns() : Look.secondary.ns())
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        disc.backgroundColor = (pressed ? Look.buttonHover.mixed(with: .white, 0.08) : hovering ? Look.buttonHover : Look.button).cg(isOn && !hovering ? 0.9 : 1)
        CATransaction.commit()
        withoutAnimation {
            glyph.contentsScale = scale
            glyph.contents = NSImage.symbol(done ?? symbol, pointSize: pointSize, weight: weight, color: ink, scale: scale)
        }
    }
}
