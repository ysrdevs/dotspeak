import AppKit

/// The voice as a short row of bars made of dots, newest on the right.
///
/// While a dictation is heard it follows the voice at the screen's own pace: the newest bar goes quickly up to
/// what is heard and slowly down again, a dot at the end of a bar can be partly lit, and the bars move along
/// many times a second.
///
/// The pill's shows it from the middle instead: the newest moment there, and older ones further out on both
/// sides, lower the further they are. Its dots are the pill's own shape, so it fills the pill from end to end.
final class MeterView: NSView, VoiceFollower {
    static let columns = 21
    static let rows = 7
    static let pitch: CGFloat = 3
    static let size = size(columns: columns)

    static func size(columns: Int) -> CGSize {
        CGSize(width: CGFloat(columns) * pitch, height: CGFloat(rows) * pitch)
    }

    let columns: Int
    let fromMiddle: Bool
    var size: CGSize { Self.size(columns: columns) }
    /// The dots that are not lit, behind the ones that are.
    var showsGrid = true { didSet { unlit.isHidden = !showsGrid } }
    /// Whether it follows the voice it is told of. Off, what it hears goes unseen.
    var listens = false { didSet { if !listens, case .voice = motion { halt() } } }

    private let unlit = CALayer.plain()
    private let bars: DotBars
    private var track: VoiceTrack
    /// The voice a column at a time, the newest last.
    var levels: [Float] { track.levels }
    var colour = Look.accent { didSet { if colour != oldValue { bars.colour = colour } } }
    private var drawnScale: CGFloat = 0

    private enum Moving { case none, voice, wave(once: Bool) }
    private var motion = Moving.none
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var began: CFTimeInterval = 0
    /// What a wave of the meter's own looks like right now. Nil while it shows a voice.
    private var wave: [Float]?
    /// True while the meter moves by itself.
    var isMoving: Bool { if case .wave = motion { return true } else { return false } }

    /// Which dots there are, by column and row. Nil is all of them.
    private let holds: ((Int, Int) -> Bool)?

    init(columns: Int = MeterView.columns, fromMiddle: Bool = false, pace: Double = VoiceTrack.pace, holds: ((Int, Int) -> Bool)? = nil) {
        self.columns = columns
        self.fromMiddle = fromMiddle
        self.holds = holds
        track = VoiceTrack(columns: columns, pace: pace)
        bars = DotBars(columns: columns, rows: Self.rows, pitch: Self.pitch)
        bars.holds = holds
        super.init(frame: CGRect(origin: .zero, size: Self.size(columns: columns)))
        wantsLayer = true
        layer?.addSublayer(unlit)
        layer?.addSublayer(bars)
        bars.colour = colour
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let scale = dotScale
        withoutAnimation {
            let frame = CGRect(origin: .zero, size: size)
            unlit.frame = frame
            bars.frame = frame
            if scale != drawnScale {
                drawnScale = scale
                unlit.contentsScale = scale
                unlit.contents = Dots.grid(columns: columns, rows: Self.rows, pitch: Self.pitch, scale: scale, color: RGB.white.cg(0.08), holds: holds)
            }
        }
        bars.fit(scale: scale)
        place()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { halt() }
    }

    /// How many dots high a level is: one for silence, the whole height for a raised voice.
    static func height(_ level: Float) -> Int {
        1 + 2 * Int((min(max(level, 0), 1) * Float(rows / 2)).rounded())
    }

    /// One more moment of the voice, at once: everything moves one place to the left.
    func push(_ level: Float) {
        halt()
        track.push(level)
        place()
    }

    func set(_ levels: [Float]) {
        halt()
        track.set(levels)
        place()
    }

    /// Silence: one line of dots.
    func rest() { set([]) }

    /// More of the voice, in order, each level lasting `each` seconds. The meter moves towards it by itself.
    func hear(_ levels: [Float], each: Double) {
        guard listens, !levels.isEmpty else { return }
        guard Motion.on, window != nil else {
            // Where nothing moves, the newest is simply there.
            halt()
            track.push(levels.max() ?? 0)
            place()
            return
        }
        if case .wave = motion { halt() }
        track.hear(levels, each: each)
        if case .none = motion {
            motion = .voice
            run()
        }
    }

    /// While the words are being written down: a wave that keeps crossing from the left.
    func think() { wave(once: false) }

    /// When they are typed: one quick wave across, and then silence.
    func sweep() { wave(once: true) }

    /// How far across the wave's top is after `time`, in columns: it starts and ends out of sight.
    static func head(at time: CFTimeInterval, period: CFTimeInterval, columns: Int = MeterView.columns) -> Double {
        (time / period).truncatingRemainder(dividingBy: 1) * (Double(columns) + 8) - 4
    }

    /// The wave with its top at `head`.
    static func wave(head: Double, columns: Int = MeterView.columns) -> [Float] {
        (0..<columns).map { column in
            let away = (Double(column) - head) / 2.4
            return Float(exp(-away * away))
        }
    }

    private func wave(once: Bool) {
        guard Motion.on, window != nil else {
            rest()
            return
        }
        if case .wave(let was) = motion, was == once { return }
        halt()
        motion = .wave(once: once)
        began = CACurrentMediaTime()
        run()
        step(0)
    }

    private func run() {
        guard link == nil else { return }
        let next = displayLink(target: self, selector: #selector(tick(_:)))
        next.add(to: .main, forMode: .common)
        link = next
        last = 0
    }

    /// Stops moving, and shows the voice as it stands.
    private func halt() {
        link?.invalidate()
        link = nil
        motion = .none
        wave = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let time = last == 0 ? 0 : min(now - last, 0.05)
        last = now
        step(time)
    }

    private func step(_ time: CFTimeInterval) {
        switch motion {
        case .none:
            return
        case .voice:
            track.step(time)
        case .wave(let once):
            let since = CACurrentMediaTime() - began
            let period: CFTimeInterval = once ? 0.42 : 0.95
            if once, since >= period {
                rest()
                return
            }
            wave = Self.wave(head: Self.head(at: since, period: period, columns: columns), columns: columns)
        }
        place()
    }

    /// The voice as it is drawn from the middle: the newest moment there, and each older one a column further
    /// out on both sides, lower the further it is.
    static func outwards(_ levels: [Float]) -> [Float] {
        let middle = levels.count / 2
        return levels.indices.map { column in
            let away = abs(column - middle)
            return levels[levels.count - 1 - away] * (1 - Float(away) / Float(middle + 2))
        }
    }

    private func place() {
        // While it follows a voice the columns flow along; standing still they are what was heard.
        var levels = track.levels
        if case .voice = motion { levels = track.flowing }
        bars.set(levels: wave ?? (fromMiddle ? Self.outwards(levels) : levels))
    }
}

/// What is on screen while a dictation runs. Most of the time that is a small dark pill with the voice in it
/// and nothing else. When there are words to show it is a card instead: the voice, a word in dots for how
/// things stand, how long it has been, and a line of words.
@MainActor
final class HudView: FlippedView {
    /// The card, with its line of words under the word in dots.
    nonisolated static let tall: CGFloat = 50
    nonisolated static let size = CGSize(width: 328, height: tall)
    /// The pill: its dots, and the same dark edge all the way round them.
    nonisolated static let pillColumns = 23
    nonisolated static let pillEdge: CGFloat = 7
    nonisolated static let pill = CGSize(width: CGFloat(pillColumns) * MeterView.pitch + 2 * (pillEdge + 1), height: CGFloat(MeterView.rows) * MeterView.pitch + 2 * pillEdge)
    static let pillFill = RGB(0x151517)

    /// Whether the pill has a dot at a column and row: every one that is clear of its round ends.
    nonisolated static func pillHolds(_ column: Int, _ row: Int) -> Bool {
        let pitch = MeterView.pitch
        let radius = pill.height / 2
        let x = pillEdge + 1 + (CGFloat(column) + 0.5) * pitch
        let y = pillEdge + (CGFloat(row) + 0.5) * pitch
        let nearest = min(max(x, radius), pill.width - radius)
        return hypot(x - nearest, y - radius) <= radius - pillEdge
    }

    let meter = MeterView()
    /// The pill's own meter: the voice from the middle outwards, in dots the shape of the pill. It moves along
    /// faster than the card's, so the ends are never far behind the voice.
    let small = MeterView(columns: HudView.pillColumns, fromMiddle: true, pace: 40, holds: HudView.pillHolds)
    /// Whether this is the pill. Set before the view is laid out.
    var isPill = false { didSet { if isPill != oldValue { dress(moving: true) } } }
    /// Wide enough for the longest word the panel says, NOTHING HEARD.
    let word = DotDisplayView(columns: 79, align: .left)
    let clock = DotDisplayView(columns: 29, align: .right)
    let line = Make.label(size: 12, color: Look.secondary)
    private var shownWord = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.borderWidth = 1
        // Its own shadow, which moves and grows with it.
        layer?.masksToBounds = false
        layer?.shadowColor = RGB.black.cg()
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: 6)
        // The newest words are the ones to see.
        line.lineBreakMode = .byTruncatingHead
        line.wantsLayer = true
        clock.showsGrid = false
        for view in [meter, small, word, clock, line] as [NSView] { addSubview(view) }
        dress(moving: false)
    }

    /// The pill has its meter and nothing else, and the card everything but that meter.
    private func dress(moving: Bool) {
        let fades = moving && window != nil
        for (view, shown) in [(small, isPill), (meter, !isPill), (word, !isPill), (clock, !isPill)] as [(NSView, Bool)] {
            if fades { Motion.fade(view, shown: shown, over: 0.16) } else { view.isHidden = !shown }
        }
        if isPill { line.isHidden = true }
        withoutAnimation {
            layer?.backgroundColor = (isPill ? HudView.pillFill : Look.card).cg(0.97)
            layer?.borderColor = RGB.white.cg(isPill ? 0.16 : 0.13)
            layer?.shadowOpacity = isPill ? 0.35 : 0.5
            layer?.shadowRadius = isPill ? 8 : 14
            layer?.shadowOffset = CGSize(width: 0, height: isPill ? 3 : 6)
        }
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // On whole points, so its dots are whole pixels on any screen.
        small.frame = CGRect(origin: CGPoint(x: ((bounds.width - small.size.width) / 2).rounded(), y: ((bounds.height - small.size.height) / 2).rounded()), size: small.size)
        let top: CGFloat = 10
        meter.frame = CGRect(origin: CGPoint(x: 14, y: ((bounds.height - MeterView.size.height) / 2).rounded()), size: MeterView.size)
        let left = meter.frame.maxX + 12
        word.frame = CGRect(origin: CGPoint(x: left, y: top), size: word.display.size)
        clock.frame = CGRect(origin: CGPoint(x: bounds.width - 14 - clock.display.size.width, y: top), size: clock.display.size)
        // The line waits until the card has grown enough to hold it.
        Motion.fade(line, shown: !isPill, over: 0.18, after: 0.07)
        line.frame = CGRect(x: left, y: 28, width: bounds.width - 14 - left, height: 16)
        layer?.cornerRadius = isPill ? bounds.height / 2 : min(14, bounds.height / 2)
    }

    /// What is on screen: the pill, unless there are words to show. Those are what is heard, when that is
    /// switched on, and anything the app has to say.
    /// The colour of the word and the dots while the microphone has not started.
    static let waiting = Look.tertiary

    static func form(live: Bool, note: String, message: Dictation.Message?) -> CGSize {
        live || message != nil || !note.isEmpty ? size : pill
    }

    /// What is said after a dictation, as far as it is shown. When the words went where they were meant to
    /// there is nothing to say, and the pill simply goes: only the card, which shows words anyway, says so.
    static func said(_ message: Dictation.Message?, live: Bool) -> Dictation.Message? {
        guard let message, live || !message.routine else { return nil }
        return message
    }

    /// What the panel says for how a dictation stands: the word in dots, its colour, the clock, the line under
    /// it, and whether that line is something that was said.
    static func words(state: Dictation.State, heard: String, note: String, message: Dictation.Message?, elapsed: TimeInterval, key: String, live: Bool = true, editing: Bool = false) -> (word: String, colour: RGB, clock: String, line: String, said: Bool) {
        if state == .idle, let message {
            return (message.title, message.good ? Look.accent : Look.red, "", message.detail, false)
        }
        let clock = Words.clock(elapsed)
        let heardLine = live ? Dictation.firstLine(heard) : ""
        switch state {
        case .writing:
            if editing { return ("CHANGING", Look.accent, clock, note.isEmpty ? "One moment" : note, false) }
            return ("WRITING", Look.accent, clock, heardLine.isEmpty ? "One moment" : heardLine, !heardLine.isEmpty)
        case .locked:
            if !heardLine.isEmpty { return ("HANDS-FREE", Look.accent, clock, heardLine, true) }
            return ("HANDS-FREE", Look.accent, clock, note.isEmpty ? "Press \(key) again to type it. esc cancels" : note, false)
        default:
            if !heardLine.isEmpty { return (editing ? "EDITING" : "LISTENING", Look.accent, clock, heardLine, true) }
            return (editing ? "EDITING" : "LISTENING", Look.accent, clock, note.isEmpty ? "Speak, then let go to type it" : note, false)
        }
    }

    func show(state: Dictation.State, heard: String, note: String, message: Dictation.Message?, elapsed: TimeInterval, key: String, live: Bool = true, editing: Bool = false, hearing: Bool = true) {
        var words = Self.words(state: state, heard: heard, note: note, message: message, elapsed: elapsed, key: key, live: live, editing: editing)
        // Until the microphone has started nothing is heard, and nothing is lit: the colour is the sign to speak.
        if !hearing, state == .listening || state == .locked {
            words.colour = Self.waiting
            if !words.said, note.isEmpty { words.line = "The microphone is starting" }
        }
        let fresh = words.word != shownWord
        shownWord = words.word
        word.write(words.word, lit: words.colour)
        clock.set(words.clock, lit: Look.secondary)
        line.stringValue = words.line
        line.textColor = (words.said ? Look.label : Look.secondary).ns()
        meter.colour = words.colour
        small.colour = words.colour
        let hears = state == .listening || state == .locked
        meter.listens = hears
        small.listens = hears
        switch state {
        case .listening, .locked: break
        case .writing:
            meter.think()
            small.think()
        default:
            // What is said afterwards: one wave across when the words were typed, and silence otherwise.
            if fresh, message?.good == true { meter.sweep() } else if fresh || !meter.isMoving { meter.rest() }
            small.rest()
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
    /// The pill's size, or the card's.
    var form = HudView.size { didSet { if form != oldValue { needsLayout = true } } }

    init(card: HudView) {
        self.card = card
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        addSubview(card)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Where the card is in the panel: in the middle, whatever its size.
    static func cardFrame(_ form: CGSize, atBottom: Bool) -> CGRect {
        CGRect(x: ((size.width - form.width) / 2).rounded(), y: atBottom ? size.height - margin - form.height : margin, width: form.width, height: form.height)
    }

    override func layout() {
        super.layout()
        card.frame = Self.cardFrame(form, atBottom: atBottom)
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
    /// Debug: lets the panel on to the real screen in a scratch home, for a look at it.
    static var onScreen = false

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
        // The voice goes to everything that shows it: the pill, and the display of the window when it is open.
        Voice.shared.add(view.meter)
        Voice.shared.add(view.small)
        Dictation.shared.onVoice = { levels, each in Voice.shared.feed(levels, each: each) }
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
        /// What is said is what to do with the selected text.
        var editing = false
        /// The microphone has started. Until it has, the dots are unlit.
        var hearing = true
    }

    func refresh() {
        let dictation = Dictation.shared
        show(Moment(state: dictation.state, heard: dictation.heard, note: dictation.note, message: dictation.message, elapsed: dictation.elapsed, editing: dictation.editing != nil, hearing: dictation.hearing),
             live: Preferences.shared.showsWords)
    }

    /// Shows a moment, or goes away when there is nothing to show in it.
    func show(_ moment: Moment, live: Bool) {
        let message = HudView.said(moment.message, live: live)
        let wanted = moment.state != .idle || message != nil
        if wanted {
            if !isShown { place() }
            fit(HudView.form(live: live, note: moment.note, message: message))
            view.show(state: moment.state, heard: moment.heard, note: moment.note, message: message, elapsed: moment.elapsed, key: Self.keyWords, live: live, editing: moment.editing, hearing: moment.hearing)
        }
        guard wanted != isShown else { return }
        isShown = wanted
        if wanted {
            view.meter.rest()
            view.small.rest()
            panel.orderFrontRegardless()
            arrive()
        } else {
            leave()
        }
    }

    /// Makes what is shown the pill or the card: at once while it is out of sight, and by growing or shrinking
    /// while it is shown. Says whether that was a change.
    @discardableResult
    func fit(_ form: CGSize) -> Bool {
        guard stage.form != form else { return false }
        let change = { [self] in
            view.isPill = form == HudView.pill
            stage.form = form
            stage.layoutSubtreeIfNeeded()
        }
        if isShown {
            Motion.carry([view, view.meter, view.small, view.word, view.clock, view.line], change)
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
        pop.fromValue = NSValue(caTransform3D: layer.scaled(view.isPill ? 0.6 : 0.88, dy: view.isPill ? away * 0.4 : away))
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
        shrink.toValue = NSValue(caTransform3D: layer.scaled(view.isPill ? 0.6 : 0.94, dy: view.isPill ? away * 0.3 : away * 0.6))
        let both = CAAnimationGroup()
        both.animations = [fade, shrink]
        both.duration = view.isPill ? 0.14 : 0.18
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
        guard !MainWindow.offScreen || Self.onScreen else {
            panel.setFrameOrigin(CGPoint(x: -30000, y: -20000))
            return
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.main ?? NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.screens.first else { return }
        panel.setFrameOrigin(Self.panelOrigin(in: screen.visibleFrame, atBottom: stage.atBottom))
    }
}
