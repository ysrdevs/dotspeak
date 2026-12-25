import AppKit

/// A voice as a meter follows it: towards what was last heard, quickly up and slowly down, and a column further
/// along many times a second. What is heard comes in pieces, a few to each buffer of sound, and is shown at the
/// pace it was said.
struct VoiceTrack {
    /// The voice a column at a time, the newest last.
    private(set) var levels: [Float]
    /// What was heard and is still to be shown: each level, and how long it lasts.
    private var waiting: [(level: Float, lasts: Double)] = []
    /// What the newest column is on its way to, and where it is now.
    private(set) var target: Float = 0
    private(set) var level: Float = 0
    private var carried = 0.0

    /// Columns a second.
    static let pace = 26.0
    var pace = VoiceTrack.pace
    /// How hard the newest column is pulled up, and down.
    static let rise = 32.0
    static let fall = 7.0
    /// With more than this many seconds still to show, the meter is behind the voice: the oldest goes unseen.
    static let behind = 0.3

    init(columns: Int, pace: Double = VoiceTrack.pace) {
        levels = [Float](repeating: 0, count: max(columns, 1))
        self.pace = pace
    }

    /// The voice as it is drawn: each column part of the way to the next one, as far as the time since the
    /// last move says, so the voice flows along instead of stepping a column at a time.
    var flowing: [Float] {
        guard carried > 0 else { return levels }
        let part = Float(min(carried, 1))
        return levels.indices.map { index in
            index + 1 < levels.count ? levels[index] + (levels[index + 1] - levels[index]) * part : levels[index]
        }
    }

    /// More of the voice: `heard` in order, each level lasting `each` seconds.
    mutating func hear(_ heard: [Float], each: Double) {
        waiting += heard.map { ($0, max(each, 0.001)) }
        var total = waiting.reduce(0) { $0 + $1.lasts }
        while total > Self.behind, waiting.count > 1 { total -= waiting.removeFirst().lasts }
    }

    /// Moves on by `time` seconds.
    mutating func step(_ time: Double) {
        var left = time
        while let next = waiting.first {
            target = next.level
            if next.lasts > left {
                waiting[0].lasts -= left
                break
            }
            left -= next.lasts
            waiting.removeFirst()
        }
        let pull = target > level ? Self.rise : Self.fall
        level += (target - level) * Float(1 - exp(-pull * time))
        carried += time * pace
        while carried >= 1 {
            levels.removeFirst()
            levels.append(level)
            carried -= 1
        }
        levels[levels.count - 1] = level
    }

    /// One more moment of the voice, at once: everything moves one place along.
    mutating func push(_ heard: Float) {
        waiting = []
        target = heard
        level = heard
        carried = 0
        levels.removeFirst()
        levels.append(heard)
    }

    /// The newest is last: what there is no voice for is silence before it.
    mutating func set(_ heard: [Float]) {
        let columns = levels.count
        waiting = []
        levels = Array(([Float](repeating: 0, count: columns) + heard).suffix(columns))
        target = levels.last ?? 0
        level = target
        carried = 0
    }
}

/// Something that shows the voice of the dictation that is running.
@MainActor
protocol VoiceFollower: AnyObject {
    func hear(_ levels: [Float], each: Double)
}

/// The voice of the dictation that is running, handed to everything that shows it.
@MainActor
final class Voice {
    static let shared = Voice()
    private let followers = NSHashTable<AnyObject>.weakObjects()

    func add(_ follower: VoiceFollower) { followers.add(follower) }

    func feed(_ levels: [Float], each: Double) {
        for follower in followers.allObjects { (follower as? VoiceFollower)?.hear(levels, each: each) }
    }
}

/// Columns of dots, each lit from the middle row outwards as far as its level reaches. The dot at the end of a
/// column can be partly lit, so a column grows smoothly and not a whole dot at a time.
///
/// The dots are a mask over plain colour, and which of them are lit is a second one with a pixel to a dot: when the
/// voice changes only that small one is made again, however many columns there are, and no dot is drawn.
final class DotBars: CALayer {
    let columns: Int
    let rows: Int
    let pitch: CGFloat
    /// Whether the columns are dimmer towards the left, where the voice is older.
    let fades: Bool
    private let grid = DotRows()
    private let fill = CALayer.plain()
    private let lit = CALayer.plain()
    private var shown: [CGFloat] = []
    private var drawnScale: CGFloat = 0
    var colour = RGB.white { didSet { if colour != oldValue { paint() } } }
    /// Which dots there are, by column and row. Nil is all of them. Set before it is first drawn.
    var holds: ((Int, Int) -> Bool)?

    init(columns: Int, rows: Int, pitch: CGFloat, fades: Bool = false) {
        self.columns = max(columns, 1)
        self.rows = rows
        self.pitch = pitch
        self.fades = fades
        super.init()
        actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "opacity": NSNull()]
        mask = grid
        lit.magnificationFilter = .nearest
        lit.minificationFilter = .nearest
        fill.mask = lit
        addSublayer(fill)
        withoutAnimation { for layer in [fill, lit] { layer.frame = CGRect(origin: .zero, size: size) } }
        shown = [CGFloat](repeating: -1, count: self.columns)
        paint()
        set([CGFloat](repeating: 0, count: self.columns))
    }

    override init(layer: Any) {
        let other = layer as? DotBars
        columns = other?.columns ?? 1
        rows = other?.rows ?? 1
        pitch = other?.pitch ?? 1
        fades = other?.fades ?? false
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError() }

    var size: CGSize { CGSize(width: CGFloat(columns) * pitch, height: CGFloat(rows) * pitch) }

    /// How far from the middle row a level reaches, in dots.
    static func reach(_ level: Float, rows: Int) -> CGFloat {
        CGFloat(min(max(level, 0), 1)) * CGFloat(rows / 2)
    }

    /// Draws the dots for a screen of `scale` pixels to a point. Asked for again, it does nothing.
    func fit(scale: CGFloat) {
        withoutAnimation { grid.frame = CGRect(origin: .zero, size: size) }
        guard scale != drawnScale else { return }
        drawnScale = scale
        let diameter = Dots.diameter(pitch: pitch, scale: scale)
        let offset = Dots.inset(pitch: pitch, diameter: diameter, scale: scale)
        withoutAnimation {
            // Without `holds` every row is the same.
            let drawn = holds == nil ? 1 : rows
            let picture = Dots.bitmap(size: CGSize(width: size.width, height: CGFloat(drawn) * pitch), scale: scale) { context in
                for column in 0..<columns {
                    let alpha = fades ? 0.25 + 0.75 * Double(column) / Double(max(columns - 1, 1)) : 1
                    context.setFillColor(RGB.white.cg(alpha))
                    for row in 0..<drawn where holds?(column, row) ?? true {
                        Dots.dot(context, x: CGFloat(column) * pitch + offset, y: CGFloat(row) * pitch + offset, diameter: diameter, scale: scale)
                    }
                }
            }
            grid.show(picture, scale: scale, size: size, times: holds == nil ? rows : 1)
        }
    }

    private func paint() {
        withoutAnimation { fill.backgroundColor = colour.cg() }
    }

    func set(levels: [Float]) {
        set(levels.map { Self.reach($0, rows: rows) })
    }

    /// Lights each column as far from the middle row as its number says, in dots: nothing is the middle dot alone.
    func set(_ reaches: [CGFloat]) {
        let middle = rows / 2
        var changed = false
        for column in 0..<min(columns, reaches.count) {
            let reach = min(max(reaches[column], 0), CGFloat(middle))
            guard abs(reach - shown[column]) > 0.004 else { continue }
            shown[column] = reach
            changed = true
        }
        guard changed else { return }
        let picture = Self.picture(shown, rows: rows)
        withoutAnimation { lit.contents = picture }
    }

    /// How brightly each dot is lit, a pixel to a dot.
    static func picture(_ reaches: [CGFloat], rows: Int) -> CGImage? {
        let middle = rows / 2
        guard let context = CGContext(data: nil, width: reaches.count, height: rows, bitsPerComponent: 8, bytesPerRow: reaches.count, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let dots = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        memset(dots, 0, context.bytesPerRow * rows)
        for (column, reach) in reaches.enumerated() where reach >= 0 {
            let whole = Int(reach)
            let part = reach - CGFloat(whole)
            for row in (middle - whole)...(middle + whole) { dots[row * context.bytesPerRow + column] = 255 }
            guard whole < middle, part > 0.02 else { continue }
            for row in [middle - whole - 1, middle + whole + 1] { dots[row * context.bytesPerRow + column] = UInt8((part * 255).rounded()) }
        }
        return context.makeImage()
    }
}

/// The display: a field of dots across the top of a page, in which the page's word is lit. While a dictation
/// runs it shows that instead, as the pill does: the word for how things stand, the voice, and the clock.
///
/// It is what the app says. What the user said is in plain type under it.
@MainActor
final class Board: NSView, VoiceFollower {
    let pitch: CGFloat
    let rows: Int
    static let pad: CGFloat = 6

    /// How many columns in the words begin.
    var inset = 5 { didSet { needsLayout = true } }
    /// Whether the word sits in the middle when nothing is going on.
    var centred = false { didSet { needsLayout = true } }
    /// Whether a voice at rest is drawn beside the word.
    var waves = false { didSet { needsLayout = true } }
    /// Whether it shows a dictation while one runs.
    var follows = false { didSet { if follows != oldValue { watch() } } }

    /// What it says when nothing is going on.
    private(set) var word = ""
    private(set) var side = ""
    /// What it says now.
    private(set) var text = ""
    private(set) var sideText = ""

    private let ground = DotRows()
    private let words = DotDisplayLayer()
    private let aside = DotDisplayLayer()
    private let rule = CALayer.plain()
    private var bars: DotBars?
    private var track = VoiceTrack(columns: 1)
    private var drawn = ""
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var began: CFTimeInterval = 0
    private var watching = false

    private enum Mode: Equatable { case resting, listening, thinking }
    private var mode = Mode.resting
    private var colour: RGB?

    init(pitch: CGFloat = 6, rows: Int = 17) {
        self.pitch = pitch
        self.rows = rows
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Look.face.cg()
        layer?.masksToBounds = true
        for display in [words, aside] {
            display.pitch = pitch
            display.unlit = nil
            display.align = .left
        }
        rule.backgroundColor = Look.line.cg()
        for sub in [ground, words, aside, rule] as [CALayer] { layer?.addSublayer(sub) }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.paint() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    /// How tall it is, with the hairline under it.
    var tall: CGFloat { Self.tall(pitch: pitch, rows: rows) }

    static func tall(pitch: CGFloat, rows: Int) -> CGFloat { CGFloat(rows) * pitch + pad * 2 + 1 }

    /// Sets what it says when nothing is going on: the word, and something short at the right when given.
    func set(_ word: String, side: String = "") {
        let fresh = word.uppercased() != self.word
        self.word = word.uppercased()
        self.side = side.uppercased()
        guard mode == .resting else { return }
        show(self.word, self.side, writes: fresh)
    }

    /// Debug: the display as it is while a dictation runs, for a picture.
    func pretend(_ word: String, clock: String, voice: [Float]) {
        mode = .listening
        show(word, clock, writes: false)
        layoutSubtreeIfNeeded()
        track = VoiceTrack(columns: bars?.columns ?? 1)
        track.set(Array(repeating: voice, count: 8).flatMap { $0 })
        bars?.set(levels: scaled(track.levels))
    }

    private func show(_ word: String, _ side: String, writes: Bool) {
        let changed = word != text
        text = word
        sideText = side
        setAccessibilityLabel(side.isEmpty ? word.capitalized : "\(word.capitalized), \(side)")
        paint()
        needsLayout = true
        if changed, writes, window != nil { wipe() }
    }

    /// Whether what it says at rest is that something went wrong.
    var warns = false { didSet { if warns != oldValue { paint() } } }

    private func paint() {
        let lit = colour ?? (warns ? Look.red : Look.accent)
        if words.lit != lit { words.lit = lit }
        let dimmer = mode == .resting ? lit : Look.secondary
        if aside.lit != dimmer { aside.lit = dimmer }
        bars?.colour = lit
    }

    /// New words are written on from the left, as a display of dots would write them.
    private func wipe() {
        guard Motion.on, !text.isEmpty else { return }
        layoutSubtreeIfNeeded()
        let size = words.bounds.size
        let cover = CALayer()
        cover.backgroundColor = RGB.white.cg()
        cover.anchorPoint = .zero
        cover.frame = CGRect(origin: .zero, size: size)
        words.mask = cover
        let wipe = CABasicAnimation(keyPath: "bounds.size.width")
        wipe.fromValue = 0
        wipe.toValue = size.width
        wipe.duration = 0.12 + Double(min(size.width, 400) / 400) * 0.2
        wipe.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.words.mask === cover else { return }
                    self.words.mask = nil
                }
            }
        }
        cover.add(wipe, forKey: "wipe")
        CATransaction.commit()
    }

    /// How many columns of dots fit, and where the first one is.
    private var field: (columns: Int, left: CGFloat) {
        let columns = max(Int(bounds.width / pitch), 1)
        let scale = dotScale
        return (columns, (((bounds.width - CGFloat(columns) * pitch) / 2) * scale).rounded() / scale)
    }

    override func layout() {
        super.layout()
        let scale = dotScale
        let (columns, left) = field
        let top = Self.pad + CGFloat((rows - DotFont.height) / 2) * pitch
        let wide = DotFont.columns(text)
        let sideWide = DotFont.columns(sideText)
        let middle = centred && mode == .resting
        let start = middle ? max((columns - wide) / 2, 0) : inset
        withoutAnimation {
            let key = "\(columns)|\(scale)"
            let size = CGSize(width: CGFloat(columns) * pitch, height: CGFloat(rows) * pitch)
            ground.frame = CGRect(origin: CGPoint(x: left, y: Self.pad), size: size)
            if key != drawn {
                drawn = key
                ground.show(Dots.grid(columns: columns, rows: 1, pitch: pitch, scale: scale, color: Look.dim.cg()), scale: scale, size: size, times: rows)
            }
            for (display, text, at) in [(words, text, start), (aside, sideText, columns - inset - sideWide)] {
                display.contentsScale = scale
                display.columns = max(DotFont.columns(text), 1)
                display.set(text)
                display.frame = CGRect(x: left + CGFloat(at) * pitch, y: top, width: display.size.width, height: display.size.height)
                display.isHidden = text.isEmpty
            }
            rule.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
        }
        // The voice has what is left between the word and what is at the right.
        let from = start + wide + (wide > 0 ? 8 : 0)
        let end = columns - inset - (sideWide > 0 ? sideWide + 6 : 0)
        let wanted = (waves || mode != .resting) && !middle ? max(end - from, 0) : 0
        if wanted != (bars?.columns ?? 0) || wanted == 0 {
            bars?.removeFromSuperlayer()
            bars = nil
            if wanted >= 6 {
                let fresh = DotBars(columns: wanted, rows: rows, pitch: pitch, fades: true)
                layer?.insertSublayer(fresh, above: ground)
                bars = fresh
                var next = VoiceTrack(columns: wanted)
                next.set(track.levels)
                track = next
            }
        }
        if let bars {
            withoutAnimation { bars.frame = CGRect(x: left + CGFloat(from) * pitch, y: Self.pad, width: bars.size.width, height: bars.size.height) }
            bars.fit(scale: scale)
            paint()
            if mode == .resting { bars.set(Self.atRest(columns: bars.columns, from: from, rows: rows)) } else if link == nil { bars.set(levels: scaled(track.levels)) }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    /// A voice that is not one: the shape of speech, standing still.
    static func atRest(columns: Int, from: Int, rows: Int) -> [CGFloat] {
        let most = Double(max(rows / 2 - 2, 1))
        return (0..<columns).map { index in
            let column = Double(index + from)
            let shape = abs(sin(column * 1.9) * sin(column * 0.37 + 2) + 0.35 * sin(column * 4.3))
            let swell = 0.5 + 0.5 * pow(sin(column * 0.11 + 0.6), 2)
            return CGFloat((shape * most * swell).rounded())
        }
    }

    /// The voice leaves the top and bottom rows of the display alone.
    private func scaled(_ levels: [Float]) -> [Float] {
        let share = Float(max(rows / 2 - 2, 1)) / Float(max(rows / 2, 1))
        return levels.map { $0 * share }
    }

    // MARK: A dictation

    private func watch() {
        guard follows, !watching else { return }
        watching = true
        Voice.shared.add(self)
        NotificationCenter.default.addObserver(forName: .dictationChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
    }

    func hear(_ levels: [Float], each: Double) {
        guard mode == .listening else { return }
        track.hear(levels, each: each)
    }

    /// What it says for how a dictation stands: the word, its colour, and whether the voice is drawn.
    static func words(state: Dictation.State, message: Dictation.Message?, editing: Bool, hearing: Bool) -> (word: String, colour: RGB?, listens: Bool, thinks: Bool)? {
        switch state {
        case .listening: return (editing ? "EDITING" : "LISTENING", hearing ? nil : Look.tertiary, true, false)
        case .locked: return ("HANDS-FREE", hearing ? nil : Look.tertiary, true, false)
        case .writing: return (editing ? "CHANGING" : "WRITING", nil, false, true)
        case .idle:
            guard let message else { return nil }
            return (message.title, message.good ? nil : Look.red, false, false)
        }
    }

    /// Keeps in step with the dictation, while its page can be seen.
    func follow() {
        guard follows, window != nil, !isHiddenOrHasHiddenAncestor else {
            if mode != .resting { rest() }
            return
        }
        let dictation = Dictation.shared
        guard let now = Self.words(state: dictation.state, message: dictation.message, editing: dictation.editing != nil, hearing: dictation.hearing) else {
            if mode != .resting || text != word { rest() }
            return
        }
        let next: Mode = now.listens ? .listening : (now.thinks ? .thinking : .resting)
        let turned = next != mode
        if turned, next == .listening { track = VoiceTrack(columns: track.levels.count) }
        mode = next
        colour = now.colour
        show(now.word, next == .resting ? "" : Words.clock(dictation.elapsed), writes: true)
        if next == .resting { stop() } else { run() }
    }

    private func rest() {
        mode = .resting
        colour = nil
        stop()
        show(word, side, writes: true)
    }

    override func viewDidHide() {
        super.viewDidHide()
        if mode != .resting { rest() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        follow()
    }

    private func run() {
        guard link == nil, Motion.on, window != nil else { return }
        let next = displayLink(target: self, selector: #selector(tick(_:)))
        next.add(to: .main, forMode: .common)
        link = next
        last = 0
        began = CACurrentMediaTime()
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let time = last == 0 ? 0 : min(now - last, 0.05)
        last = now
        guard let bars else { return }
        if mode == .thinking {
            // While the words are written down: waves that keep crossing from the left.
            let head = (CACurrentMediaTime() - began) * 34
            bars.set(levels: (0..<bars.columns).map { column in
                let away = (Double(column) - head).truncatingRemainder(dividingBy: 30)
                let near = (away < -15 ? away + 30 : (away > 15 ? away - 30 : away)) / 3
                return Float(0.62 * exp(-near * near))
            })
            return
        }
        track.step(time)
        bars.set(levels: scaled(track.flowing))
    }
}

/// A number in dots with what it counts beside it in plain words: "99 words".
final class Readout: NSView {
    private let digits = DotDisplayLayer()
    private let words = Make.label(size: 12, color: Look.secondary)
    private(set) var number = ""
    private(set) var label = ""

    static let height: CGFloat = 22

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        digits.unlit = nil
        digits.align = .left
        digits.lit = Look.text
        layer?.addSublayer(digits)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// What it says, as one line.
    var stringValue: String { number.isEmpty ? label : "\(number) \(label)" }

    /// Whether the words are a warning.
    var warns = false { didSet { words.textColor = (warns ? Look.red : Look.secondary).ns() } }

    func set(_ number: String, _ label: String) {
        guard number != self.number || label != self.label else { return }
        self.number = number
        self.label = label
        words.stringValue = label
        setAccessibilityLabel(stringValue)
        needsLayout = true
        superview?.needsLayout = true
    }

    private var pitch: CGFloat { Look.fine(dotScale) }
    private var digitsWide: CGFloat { number.isEmpty ? 0 : CGFloat(DotFont.columns(number)) * pitch }

    /// The width the number and its words need.
    var fitting: CGFloat {
        digitsWide + (number.isEmpty ? 0 : 7) + ceil(words.attributedStringValue.size().width) + 4
    }

    override func layout() {
        super.layout()
        let pitch = pitch
        let tall = CGFloat(DotFont.height) * pitch
        let top = ((bounds.height - tall) / 2).rounded()
        withoutAnimation {
            digits.contentsScale = dotScale
            digits.pitch = pitch
            digits.columns = max(DotFont.columns(number), 1)
            digits.set(number)
            digits.frame = CGRect(x: 0, y: top, width: digitsWide, height: tall)
            digits.isHidden = number.isEmpty
        }
        let left = digitsWide + (number.isEmpty ? 0 : 7)
        words.frame = CGRect(x: left, y: top + tall - 15.5, width: max(bounds.width - left, 0), height: 16)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}

/// A page of the window. The window's one display is above every page and says the page's word; under it the
/// page has a strip for what it is about, and then its rows, a hairline apart.
@MainActor
class Page: FlippedView {
    private let stripRule = CALayer.plain()
    /// Called when what the display should say has changed.
    var onWord: () -> Void = {}

    /// How much of the page's top the display covers.
    static let head: CGFloat = Board.tall(pitch: 6, rows: 17)

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        stripRule.backgroundColor = Look.line.cg()
        layer?.addSublayer(stripRule)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What the display says for this page, what it says at its right, and whether a voice at rest is drawn.
    var word: String { "" }
    var side: String { "" }
    var waves: Bool { false }

    /// How tall the strip under the display is.
    var strip: CGFloat { 54 }
    /// Where the strip begins, and where the rows do.
    var stripTop: CGFloat { Self.head }
    var top: CGFloat { Self.head + strip + 1 }

    /// Where something `height` tall sits in the middle of the strip.
    func inStrip(_ height: CGFloat) -> CGFloat { stripTop + ((strip - height) / 2).rounded() }

    func placeHead() {
        withoutAnimation { stripRule.frame = CGRect(x: Look.edge, y: top - 1, width: max(bounds.width - Look.edge * 2, 0), height: 1) }
    }

    /// A list that scrolls, set up the way every page has it.
    static func scroller(_ list: NSView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        scroll.automaticallyAdjustsContentInsets = false
        return scroll
    }
}

extension Make {
    /// The words of a heading: small capitals, set a little apart.
    static func caps(_ text: String, size: CGFloat = 11, color: RGB = Look.tertiary) -> NSAttributedString {
        NSAttributedString(string: text.uppercased(), attributes: [.font: Look.font(size, .semibold), .foregroundColor: color.ns(), .kern: size * 0.08])
    }

    /// A heading over a group of rows.
    static func heading(_ text: String) -> NSTextField {
        let field = label(size: 11, weight: .semibold, color: Look.tertiary)
        field.attributedStringValue = caps(text)
        return field
    }

    /// A hairline.
    static func rule() -> CALayer {
        let rule = CALayer.plain()
        rule.backgroundColor = Look.line.cg()
        return rule
    }
}
