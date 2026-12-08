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
    private var ticker: Timer?
    private var began: CFTimeInterval = 0
    private var once = false
    /// True while the meter moves by itself.
    var isMoving: Bool { ticker != nil }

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
        stop()
        levels.removeFirst()
        levels.append(level)
        place()
    }

    func set(_ levels: [Float]) {
        stop()
        // The newest is on the right: what there is no voice for is silence before it.
        self.levels = Array(([Float](repeating: 0, count: Self.columns) + levels).suffix(Self.columns))
        place()
    }

    /// Silence: one line of dots.
    func rest() { set([]) }

    /// While the words are being written down: a wave that keeps crossing from the left.
    func think() { run(once: false) }

    /// When they are typed: one quick wave across, and then silence.
    func sweep() { run(once: true) }

    /// How far across the wave's top is after `time`, in columns: it starts and ends out of sight.
    static func head(at time: CFTimeInterval, period: CFTimeInterval) -> Double {
        (time / period).truncatingRemainder(dividingBy: 1) * (Double(columns) + 8) - 4
    }

    /// The wave with its top at `head`.
    static func wave(head: Double) -> [Float] {
        (0..<columns).map { column in
            let away = (Double(column) - head) / 2.4
            return Float(exp(-away * away))
        }
    }

    private func run(once: Bool) {
        guard Motion.on else {
            rest()
            return
        }
        if ticker != nil, self.once == once { return }
        stop()
        self.once = once
        began = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        step()
    }

    private func step() {
        let time = CACurrentMediaTime() - began
        let period: CFTimeInterval = once ? 0.42 : 0.95
        if once, time >= period {
            rest()
            return
        }
        levels = Self.wave(head: Self.head(at: time, period: period))
        place()
    }

    private func stop() {
        ticker?.invalidate()
        ticker = nil
    }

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
    private var shownWord = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.well.cg(0.97)
        layer?.cornerRadius = 16
        layer?.borderWidth = 1
        layer?.borderColor = RGB.white.cg(0.12)
        // Its own shadow, which moves and grows with it.
        layer?.masksToBounds = false
        layer?.shadowColor = RGB.black.cg()
        layer?.shadowOpacity = 0.5
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: 6)
        // The newest words are the ones to see.
        line.lineBreakMode = .byTruncatingHead
        line.wantsLayer = true
        clock.showsGrid = false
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
        // The line waits until the card has grown enough to hold it.
        Motion.fade(line, shown: !oneLine, over: 0.18, after: 0.07)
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
        let fresh = words.word != shownWord
        shownWord = words.word
        word.write(words.word, lit: words.colour)
        clock.set(words.clock, lit: Look.secondary)
        line.stringValue = words.line
        line.textColor = (words.said ? Look.label : Look.secondary).ns()
        meter.colour = words.colour
        switch state {
        case .listening, .locked: break
        case .writing: meter.think()
        default:
            // What is said afterwards: one wave across when the words were typed, and silence otherwise.
            if fresh, message?.good == true { meter.sweep() } else if fresh || !meter.isMoving { meter.rest() }
        }
        setAccessibilityLabel("\(words.word). \(words.line)")
    }
}

/// What the panel holds: the card, with room around it for its shadow and for it to move in. The panel never
/// changes its size: the card grows and shrinks inside it.
@MainActor
final class HudStage: FlippedView {
    nonisolated static let margin: CGFloat = 32
    nonisolated static let size = CGSize(width: HudView.size.width + margin * 2, height: HudView.tall + margin * 2)

    let card: HudView
    /// The card keeps its lower edge where it is at the bottom of the screen, and its upper edge under the menu bar.
    var atBottom = true { didSet { if atBottom != oldValue { needsLayout = true } } }
    var height = HudView.tall { didSet { if height != oldValue { needsLayout = true } } }

    init(card: HudView) {
        self.card = card
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        addSubview(card)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Where the card is in the panel.
    static func cardFrame(height: CGFloat, atBottom: Bool) -> CGRect {
        CGRect(x: margin, y: atBottom ? size.height - margin - height : margin, width: HudView.size.width, height: height)
    }

    override func layout() {
        super.layout()
        card.frame = Self.cardFrame(height: height, atBottom: atBottom)
    }
}

/// The small panel that is on screen while a dictation runs. It never takes the keyboard or the pointer from
/// the app that is being typed into.
@MainActor
final class Hud {
    static let shared = Hud()

    let panel: NSPanel
    let view = HudView(frame: CGRect(origin: .zero, size: HudView.size))
    let stage: HudStage
    private(set) var isShown = false

    private init() {
        stage = HudStage(card: view)
        panel = NSPanel(contentRect: CGRect(origin: .zero, size: HudStage.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The card casts its own shadow, which can move with it.
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = stage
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

    /// How a dictation stands at one moment, as far as the panel shows it.
    struct Moment {
        var state = Dictation.State.idle
        var heard = ""
        var note = ""
        var message: Dictation.Message?
        var elapsed: TimeInterval = 0
    }

    func refresh() {
        let dictation = Dictation.shared
        show(Moment(state: dictation.state, heard: dictation.heard, note: dictation.note, message: dictation.message, elapsed: dictation.elapsed),
             live: Preferences.shared.showsWords)
    }

    /// Shows a moment, or goes away when there is nothing to show in it.
    func show(_ moment: Moment, live: Bool) {
        let wanted = moment.state != .idle || moment.message != nil
        if wanted {
            if !isShown { place() }
            fit(HudView.height(live: live, note: moment.note, message: moment.message))
            view.show(state: moment.state, heard: moment.heard, note: moment.note, message: moment.message, elapsed: moment.elapsed, key: Self.keyWords, live: live)
        }
        guard wanted != isShown else { return }
        isShown = wanted
        if wanted {
            view.meter.rest()
            panel.orderFrontRegardless()
            arrive()
        } else {
            leave()
        }
    }

    /// Makes the card as tall as it has to be: at once while it is out of sight, and by growing or shrinking
    /// while it is shown. Says whether that was a change.
    @discardableResult
    func fit(_ height: CGFloat) -> Bool {
        guard stage.height != height else { return false }
        let change = { [self] in
            stage.height = height
            stage.layoutSubtreeIfNeeded()
        }
        if isShown {
            Motion.carry([view, view.meter, view.word, view.clock, view.line], change)
        } else {
            change()
        }
        return true
    }

    /// How far off its place the card starts and ends, towards the edge of the screen it sits at.
    private var away: CGFloat { stage.atBottom ? 14 : -14 }

    /// The card comes up out of nothing: a little smaller, from a little nearer the edge.
    private func arrive() {
        guard let layer = view.layer else { return }
        let seen = layer.animation(forKey: "leave") != nil ? (layer.presentation() ?? layer).opacity : 0
        layer.removeAnimation(forKey: "leave")
        guard Motion.on else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = seen
        fade.toValue = 1
        fade.duration = 0.16
        fade.timingFunction = Motion.arrive
        layer.add(fade, forKey: "arrive.opacity")
        let pop = Motion.spring("transform", stiffness: 420, damping: 27)
        pop.fromValue = NSValue(caTransform3D: layer.scaled(0.88, dy: away))
        pop.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        layer.add(pop, forKey: "arrive.transform")
    }

    /// And goes the way it came, quicker.
    private func leave() {
        guard Motion.on, let layer = view.layer else {
            view.meter.rest()
            panel.orderOut(nil)
            return
        }
        let seen = layer.presentation() ?? layer
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = seen.opacity
        fade.toValue = 0
        let shrink = CABasicAnimation(keyPath: "transform")
        shrink.fromValue = NSValue(caTransform3D: seen.transform)
        shrink.toValue = NSValue(caTransform3D: layer.scaled(0.94, dy: away * 0.6))
        let both = CAAnimationGroup()
        both.animations = [fade, shrink]
        both.duration = 0.18
        both.timingFunction = Motion.leave
        both.fillMode = .forwards
        both.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.isShown else { return }
                    self.view.meter.rest()
                    self.panel.orderOut(nil)
                    self.view.layer?.removeAnimation(forKey: "leave")
                }
            }
        }
        layer.removeAnimation(forKey: "arrive.opacity")
        layer.removeAnimation(forKey: "arrive.transform")
        layer.add(both, forKey: "leave")
        CATransaction.commit()
    }

    /// Where the card goes on a screen: in the middle, a little above the bottom or just under the menu bar.
    static func origin(in area: CGRect, atBottom: Bool, size: CGSize = HudView.size) -> CGPoint {
        CGPoint(x: (area.midX - size.width / 2).rounded(), y: (atBottom ? area.minY + 24 : area.maxY - size.height - 10).rounded())
    }

    /// Where the panel goes so that the card is there, whatever the card's height.
    static func panelOrigin(in area: CGRect, atBottom: Bool) -> CGPoint {
        let card = origin(in: area, atBottom: atBottom)
        let margin = HudStage.margin
        // At the bottom the card's lower edge is what stays put; under the menu bar, its upper edge.
        return CGPoint(x: card.x - margin, y: atBottom ? card.y - margin : card.y + HudView.size.height + margin - HudStage.size.height)
    }

    private func place() {
        stage.atBottom = Preferences.shared.panelAtBottom
        // In a scratch home the panel stays far off screen, like every window of a test run.
        guard !MainWindow.offScreen else {
            panel.setFrameOrigin(CGPoint(x: -30000, y: -20000))
            return
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.main ?? NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.screens.first else { return }
        panel.setFrameOrigin(Self.panelOrigin(in: screen.visibleFrame, atBottom: stage.atBottom))
    }
}
