import AppKit

/// The voice as a short row of bars made of dots, newest on the right.
///
/// The dots are a mask over plain bars: when the voice changes only the bars' heights are set, and nothing is
/// drawn again.
final class MeterView: NSView {
    static let columns = 21
    static let rows = 7
    static let pitch: CGFloat = 3
    static let size = CGSize(width: CGFloat(columns) * pitch, height: CGFloat(rows) * pitch)

    private let unlit = CALayer.plain()
    private let lit = CALayer.plain()
    private let dots = CALayer.plain()
    private var bars: [CALayer] = []
    private(set) var levels = [Float](repeating: 0, count: MeterView.columns)
    var colour = Look.accent { didSet { if colour != oldValue { paint() } } }
    private var drawnScale: CGFloat = 0

    init() {
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.addSublayer(unlit)
        layer?.addSublayer(lit)
        lit.mask = dots
        for _ in 0..<Self.columns {
            let bar = CALayer.plain()
            lit.addSublayer(bar)
            bars.append(bar)
        }
        paint()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let scale = dotScale
        withoutAnimation {
            let frame = CGRect(origin: .zero, size: Self.size)
            unlit.frame = frame
            lit.frame = frame
            dots.frame = frame
            if scale != drawnScale {
                drawnScale = scale
                unlit.contentsScale = scale
                dots.contentsScale = scale
                unlit.contents = Dots.grid(columns: Self.columns, rows: Self.rows, pitch: Self.pitch, scale: scale, color: RGB.white.cg(0.08))
                dots.contents = Dots.grid(columns: Self.columns, rows: Self.rows, pitch: Self.pitch, scale: scale, color: RGB.white.cg())
            }
        }
        place()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    /// How many dots high a level is: one for silence, the whole height for a raised voice.
    static func height(_ level: Float) -> Int {
        1 + 2 * Int((min(max(level, 0), 1) * Float(rows / 2)).rounded())
    }

    /// One more moment of the voice: everything moves one place to the left.
    func push(_ level: Float) {
        levels.removeFirst()
        levels.append(level)
        place()
    }

    func set(_ levels: [Float]) {
        // The newest is on the right: what there is no voice for is silence before it.
        self.levels = Array(([Float](repeating: 0, count: Self.columns) + levels).suffix(Self.columns))
        place()
    }

    /// Silence: one line of dots.
    func rest() { set([]) }

    private func paint() {
        withoutAnimation { bars.forEach { $0.backgroundColor = colour.cg() } }
    }

    private func place() {
        withoutAnimation {
            for (column, bar) in bars.enumerated() {
                let tall = Self.height(levels[column])
                bar.frame = CGRect(x: CGFloat(column) * Self.pitch, y: CGFloat((Self.rows - tall) / 2) * Self.pitch, width: Self.pitch, height: CGFloat(tall) * Self.pitch)
            }
        }
    }
}

/// What the small panel shows: the voice, a word in dots for how things stand, how long it has been, and the
/// words as they are heard.
@MainActor
final class HudView: FlippedView {
    /// With a line of words under the word in dots, and without one.
    nonisolated static let tall: CGFloat = 50
    nonisolated static let short: CGFloat = 34
    nonisolated static let size = CGSize(width: 328, height: tall)

    let meter = MeterView()
    /// Wide enough for the longest word the panel says, NOTHING HEARD.
    let word = DotDisplayView(columns: 79, align: .left)
    let clock = DotDisplayView(columns: 29, align: .right)
    let line = Make.label(size: 12, color: Look.secondary)

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.well.cg(0.97)
        layer?.cornerRadius = 16
        layer?.borderWidth = 1
        layer?.borderColor = RGB.white.cg(0.12)
        // The newest words are the ones to see.
        line.lineBreakMode = .byTruncatingHead
        clock.display.unlit = nil
        for view in [meter, word, clock, line] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let oneLine = bounds.height < Self.tall
        let top = oneLine ? ((bounds.height - word.display.size.height) / 2).rounded() : 10
        meter.frame = CGRect(origin: CGPoint(x: 14, y: ((bounds.height - MeterView.size.height) / 2).rounded()), size: MeterView.size)
        let left = meter.frame.maxX + 12
        word.frame = CGRect(origin: CGPoint(x: left, y: top), size: word.display.size)
        clock.frame = CGRect(origin: CGPoint(x: bounds.width - 14 - clock.display.size.width, y: top), size: clock.display.size)
        line.isHidden = oneLine
        line.frame = CGRect(x: left, y: 28, width: bounds.width - 14 - left, height: 16)
        layer?.cornerRadius = min(16, bounds.height / 2)
    }

    /// How tall the panel is: one short line when the words are not shown and there is nothing else to say.
    static func height(live: Bool, note: String, message: Dictation.Message?) -> CGFloat {
        live || message != nil || !note.isEmpty ? tall : short
    }

    /// What the panel says for how a dictation stands: the word in dots, its colour, the clock, the line under
    /// it, and whether that line is something that was said.
    static func words(state: Dictation.State, heard: String, note: String, message: Dictation.Message?, elapsed: TimeInterval, key: String, live: Bool = true) -> (word: String, colour: RGB, clock: String, line: String, said: Bool) {
        if state == .idle, let message {
            return (message.title, message.good ? Look.accent : Look.red, "", message.detail, false)
        }
        let clock = Words.clock(elapsed)
        let heardLine = live ? Dictation.firstLine(heard) : ""
        switch state {
        case .writing:
            return ("WRITING", Look.accent, clock, heardLine.isEmpty ? "One moment" : heardLine, !heardLine.isEmpty)
        case .locked:
            if !heardLine.isEmpty { return ("HANDS-FREE", Look.accent, clock, heardLine, true) }
            return ("HANDS-FREE", Look.accent, clock, note.isEmpty ? "Press \(key) again to type it. esc cancels" : note, false)
        default:
            if !heardLine.isEmpty { return ("LISTENING", Look.accent, clock, heardLine, true) }
            return ("LISTENING", Look.accent, clock, note.isEmpty ? "Speak, then let go to type it" : note, false)
        }
    }

    func show(state: Dictation.State, heard: String, note: String, message: Dictation.Message?, elapsed: TimeInterval, key: String, live: Bool = true) {
        let words = Self.words(state: state, heard: heard, note: note, message: message, elapsed: elapsed, key: key, live: live)
        word.set(words.word, lit: words.colour)
        clock.set(words.clock, lit: Look.secondary)
        line.stringValue = words.line
        line.textColor = (words.said ? Look.label : Look.secondary).ns()
        meter.colour = words.colour
        if state != .listening && state != .locked { meter.rest() }
        setAccessibilityLabel("\(words.word). \(words.line)")
    }
}

/// The small panel that is on screen while a dictation runs. It never takes the keyboard or the pointer from
/// the app that is being typed into.
@MainActor
final class Hud {
    static let shared = Hud()

    let panel: NSPanel
    let view = HudView(frame: CGRect(origin: .zero, size: HudView.size))
    private(set) var isShown = false

    private init() {
        panel = NSPanel(contentRect: CGRect(origin: .zero, size: HudView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = view
        panel.setAccessibilityLabel("\(App.name) dictation")
    }

    /// Follows the dictation from here on.
    func start() {
        Dictation.shared.onLevel = { [weak self] level in self?.view.meter.push(level) }
        NotificationCenter.default.addObserver(forName: .dictationChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// The key to press again, in the words of a sentence.
    static var keyWords: String {
        let key = Preferences.shared.holdKey
        if key != .none, Trust.granted { return key.word }
        return Hotkeys.shortcut?.words ?? "the key"
    }

    func refresh() {
        let dictation = Dictation.shared
        let wanted = dictation.state != .idle || dictation.message != nil
        if wanted {
            let live = Preferences.shared.showsWords
            let resized = fit(HudView.height(live: live, note: dictation.note, message: dictation.message))
            view.show(state: dictation.state, heard: dictation.heard, note: dictation.note, message: dictation.message, elapsed: dictation.elapsed, key: Self.keyWords, live: live)
            if resized, isShown { place() }
        }
        guard wanted != isShown else { return }
        isShown = wanted
        let moves = !Look.still && !MainWindow.offScreen
        if wanted {
            place()
            view.meter.rest()
            panel.alphaValue = moves ? 0 : 1
            panel.orderFrontRegardless()
            if moves {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    panel.animator().alphaValue = 1
                }
            }
        } else if moves {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.18
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isShown else { return }
                    self.panel.orderOut(nil)
                }
            })
        } else {
            panel.orderOut(nil)
        }
    }

    /// Makes the panel as tall as it has to be. Says whether that was a change.
    @discardableResult
    func fit(_ height: CGFloat) -> Bool {
        guard panel.frame.height != height else { return false }
        panel.setContentSize(CGSize(width: HudView.size.width, height: height))
        view.needsLayout = true
        return true
    }

    /// Where the panel goes on a screen: in the middle, a little above the bottom or just under the menu bar.
    static func origin(in area: CGRect, atBottom: Bool, size: CGSize = HudView.size) -> CGPoint {
        CGPoint(x: (area.midX - size.width / 2).rounded(), y: (atBottom ? area.minY + 24 : area.maxY - size.height - 10).rounded())
    }

    private func place() {
        // In a scratch home the panel stays far off screen, like every window of a test run.
        guard !MainWindow.offScreen else {
            panel.setFrameOrigin(CGPoint(x: -30000, y: -20000))
            return
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.main ?? NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.screens.first else { return }
        panel.setFrameOrigin(Self.origin(in: screen.visibleFrame, atBottom: Preferences.shared.panelAtBottom, size: panel.frame.size))
    }
}
