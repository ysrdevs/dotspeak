import AppKit

/// How far along something is, as a row of dots lit from the left, with a glint that keeps crossing the lit ones.
@MainActor
final class DotBar: NSView {
    static let columns = 40
    static let rows = 3
    static let pitch: CGFloat = 3
    static let size = CGSize(width: CGFloat(columns) * pitch, height: CGFloat(rows) * pitch)

    private let unlit = CALayer.plain()
    private let lit = CALayer.plain()
    private let dots = CALayer.plain()
    private let fill = CALayer.plain()
    private let glint = CAGradientLayer()
    private var drawnScale: CGFloat = 0
    /// From nothing to one.
    var share: Double = 0 { didSet { if share != oldValue { place() } } }

    init() {
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.addSublayer(unlit)
        layer?.addSublayer(lit)
        lit.mask = dots
        fill.anchorPoint = .zero
        fill.masksToBounds = true
        lit.addSublayer(fill)
        glint.colors = [RGB.white.cg(0), RGB.white.cg(0.7), RGB.white.cg(0)]
        glint.startPoint = CGPoint(x: 0, y: 0.5)
        glint.endPoint = CGPoint(x: 1, y: 0.5)
        glint.actions = ["position": NSNull(), "bounds": NSNull()]
        fill.addSublayer(glint)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        place()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// How many columns are lit for a share: none for nothing, all of them only when it is whole.
    static func lit(_ share: Double) -> Int {
        let share = min(max(share, 0), 1)
        return share >= 1 ? columns : min(Int((share * Double(columns)).rounded(.down)), columns - 1)
    }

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
                unlit.contents = Dots.grid(columns: Self.columns, rows: Self.rows, pitch: Self.pitch, scale: scale, color: RGB.white.cg(0.1))
                dots.contents = Dots.grid(columns: Self.columns, rows: Self.rows, pitch: Self.pitch, scale: scale, color: RGB.white.cg())
            }
        }
        place()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        place()
    }

    private func place() {
        let wide = CGFloat(Self.lit(share)) * Self.pitch
        withoutAnimation {
            fill.backgroundColor = Look.accent.cg()
            fill.position = .zero
            fill.bounds = CGRect(x: 0, y: 0, width: wide, height: Self.size.height)
            glint.bounds = CGRect(x: 0, y: 0, width: 30, height: Self.size.height)
            glint.position = CGPoint(x: -30, y: Self.size.height / 2)
        }
        // The glint crosses the whole bar at one pace, and is seen only where the dots are lit.
        guard Motion.on, window != nil else {
            glint.removeAnimation(forKey: "cross")
            return
        }
        guard glint.animation(forKey: "cross") == nil else { return }
        let cross = CABasicAnimation(keyPath: "position.x")
        cross.fromValue = -30
        cross.toValue = Self.size.width + 30
        cross.duration = 1.3
        cross.repeatCount = .infinity
        glint.add(cross, forKey: "cross")
    }
}

/// Which page of several is shown: a short row of dots, the lit one longer.
@MainActor
final class StepDots: NSView {
    private var dots: [CALayer] = []
    var current = 0 { didSet { if current != oldValue { place(moving: true) } } }

    static let height: CGFloat = 6

    init(count: Int) {
        super.init(frame: CGRect(x: 0, y: 0, width: CGFloat(count - 1) * 12 + 18, height: Self.height))
        wantsLayer = true
        for _ in 0..<count {
            let dot = CALayer.plain()
            dot.cornerRadius = Self.height / 2
            layer?.addSublayer(dot)
            dots.append(dot)
        }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place(moving: false) }
        }
        place(moving: false)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func place(moving: Bool) {
        var x: CGFloat = 0
        for (index, dot) in dots.enumerated() {
            let wide: CGFloat = index == current ? 18 : 6
            let frame = CGRect(x: x, y: 0, width: wide, height: Self.height)
            let colour = index == current ? Look.accent.cg() : RGB.white.cg(0.16)
            if moving, Motion.on {
                dot.settle("position", to: NSValue(point: frame.center))
                dot.settle("bounds", to: NSValue(rect: CGRect(origin: .zero, size: frame.size)))
                dot.glide("backgroundColor", to: colour, over: Motion.smooth)
            } else {
                withoutAnimation {
                    for key in ["settle.position", "settle.bounds", "glide.backgroundColor"] { dot.removeAnimation(forKey: key) }
                    dot.frame = frame
                    dot.backgroundColor = colour
                }
            }
            x += wide + 6
        }
    }
}

/// One model on the introduction's last page: what it is good at, and the way to get it, with how far the
/// download has come while it runs.
@MainActor
final class ModelIntroRow: FlippedView {
    enum State: Equatable {
        /// Not on this Mac. `problem` is what went wrong the last time it was asked for.
        case absent(canFetch: Bool, problem: String?)
        case fetching(Double)
        case here(inUse: Bool)
    }

    /// The model that writes words down. The row of the one that tidies has `.mac` here, which has no row of its own.
    let model: Engine
    /// The row of the model that tidies what the others wrote.
    let tidies: Bool
    private let title: String
    private let blurb: String
    private let sizeWords: String
    /// The row with the lit button: the one to start with.
    private let prominent: Bool
    let name = Make.label(size: 13.5, weight: .semibold, color: Look.text)
    let badge = Make.label("RECOMMENDED", size: 9.5, weight: .semibold, color: Look.accent)
    let about = Make.label(size: 12.5, color: Look.secondary)
    let size = Make.label(size: 12, color: Look.tertiary)
    let get: PillButton
    let getQuietly = QuietButton("Download")
    let use = QuietButton("Use")
    let stop = RoundButton(symbol: "xmark", help: "Stop the download")
    let bar = DotBar()
    let percent = DotDisplayView(columns: 23, align: .right)
    let ready = Make.label("In use", size: 12.5, weight: .medium, color: Look.accent)
    private let lamp = CALayer.plain()
    private let rule = CALayer.plain()
    var ruled = true { didSet { rule.isHidden = !ruled } }
    private(set) var state = State.absent(canFetch: true, problem: nil)
    var onGet: () -> Void = {}
    var onUse: () -> Void = {}
    var onStop: () -> Void = {}

    static let height: CGFloat = 74

    /// The one to start with, and what each is good at, in a few words.
    static let recommended = Engine.nano

    static func about(_ model: Engine) -> String {
        switch model {
        case .nano: return "The fastest. 14 languages."
        case .transcribe: return "Very fast and accurate. 14 languages."
        case .parakeet: return "Fast and accurate. 25 European languages."
        case .mac: return "macOS's own recognition."
        }
    }

    /// What the model that tidies is for.
    static let tidierAbout = "Tidies the text: takes out repeats and corrections."

    /// How the model that tidies stands right now. In use is Tidy with a model switched on.
    static func tidierState() -> State {
        if let pretended = WelcomePane.pretendedTidier { return pretended }
        let models = Models.shared
        if models.isFetching(.cleanup) { return .fetching(models.extraProgress[.cleanup] ?? 0) }
        if models.has(.cleanup) { return .here(inUse: Polisher.wanted) }
        return .absent(canFetch: models.canFetch(.cleanup), problem: models.extraProblems[.cleanup])
    }

    /// How a model stands right now.
    static func state(of model: Engine) -> State {
        if let pretended = WelcomePane.pretended[model] { return pretended }
        let models = Models.shared
        if models.isFetching(model) { return .fetching(models.progress[model] ?? 0) }
        if models.has(model) { return .here(inUse: Preferences.shared.engine == model) }
        return .absent(canFetch: models.canFetch(model), problem: models.problems[model])
    }

    convenience init(_ model: Engine) {
        self.init(model: model, tidies: false, title: model.title, blurb: Self.about(model), size: model.size)
    }

    /// The row of the model that tidies.
    static func tidier() -> ModelIntroRow {
        ModelIntroRow(model: .mac, tidies: true, title: CleanupFiles.title, blurb: tidierAbout, size: Extra.cleanup.size)
    }

    private init(model: Engine, tidies: Bool, title: String, blurb: String, size sizeWords: String) {
        self.model = model
        self.tidies = tidies
        self.title = title
        self.blurb = blurb
        self.sizeWords = sizeWords
        prominent = !tidies && model == Self.recommended
        get = PillButton("Download")
        super.init(frame: .zero)
        wantsLayer = true
        name.stringValue = title
        badge.isHidden = !prominent && !tidies
        if tidies {
            badge.stringValue = "OPTIONAL"
            badge.textColor = Look.tertiary.ns()
        }
        size.stringValue = sizeWords
        size.alignment = .right
        percent.showsGrid = false
        rule.backgroundColor = RGB.white.cg(0.06)
        lamp.cornerRadius = 5
        lamp.shadowRadius = 4
        lamp.shadowOffset = .zero
        layer?.addSublayer(lamp)
        layer?.addSublayer(rule)
        for view in [name, badge, about, size, get, getQuietly, use, stop, bar, percent, ready] as [NSView] {
            view.wantsLayer = true
            addSubview(view)
        }
        get.action = { [weak self] in self?.onGet() }
        getQuietly.action = { [weak self] in self?.onGet() }
        use.action = { [weak self] in self?.onUse() }
        stop.action = { [weak self] in self?.onStop() }
        for view in [get, getQuietly, use, stop, bar, percent, ready] as [NSView] { view.isHidden = true }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.show(self.state, moving: false)
            }
        }
        show(state, moving: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What the row says, as one line.
    var words: String {
        switch state {
        case .absent(_, let problem): return problem ?? "Download, \(sizeWords)"
        case .fetching(let share): return "Downloading, \(Self.percent(share))"
        case .here(let inUse): return inUse ? "In use" : "On this Mac"
        }
    }

    static func percent(_ share: Double) -> String { "\(Int((min(max(share, 0), 1) * 100).rounded(.down)))%" }

    func show(_ next: State, moving: Bool = true) {
        let was = state
        state = next
        var problem: String?
        var lit = 0.0, pulses = false
        var shown: [NSView] = []
        switch next {
        case .absent(let canFetch, let wrong):
            problem = wrong
            let button: NSView = prominent ? get : getQuietly
            get.title = wrong == nil ? "Download" : "Try Again"
            getQuietly.title = get.title
            getQuietly.isEnabled = canFetch
            shown = [size, button]
        case .fetching(let share):
            bar.share = share
            percent.set(Self.percent(share), lit: Look.accent)
            (lit, pulses) = (0.55, true)
            shown = [bar, percent, stop]
        case .here(let inUse):
            ready.stringValue = inUse ? "In use" : "On this Mac"
            ready.textColor = (inUse ? Look.accent : Look.secondary).ns()
            lit = inUse ? 1 : 0.4
            shown = inUse ? [ready] : [ready, use]
        }
        about.stringValue = problem ?? blurb
        about.textColor = (problem == nil ? Look.secondary : Look.red).ns()
        // One set of controls gives way to the next.
        let kind: (State) -> Int = { state in
            switch state {
            case .absent: return 0
            case .fetching: return 1
            case .here(let inUse): return inUse ? 2 : 3
            }
        }
        let swaps = moving && kind(was) != kind(next)
        for view in [size, get, getQuietly, use, stop, bar, percent, ready] as [NSView] {
            let wanted = shown.contains(view)
            if swaps { Motion.fade(view, shown: wanted, over: Motion.smooth) } else if view.isHidden == wanted { view.isHidden = !wanted }
        }
        // The lamp: dark for a model that is not here, lit for the one in use, and breathing while one arrives.
        let colour = lit > 0 ? Look.accent.cg(lit) : RGB.white.cg(0.12)
        withoutAnimation { lamp.shadowColor = Look.accent.cg() }
        if moving {
            lamp.glide("backgroundColor", to: colour, over: Motion.smooth)
            lamp.glide("shadowOpacity", to: Float(lit >= 1 ? 0.7 : 0), over: Motion.smooth)
        } else {
            withoutAnimation {
                lamp.backgroundColor = colour
                lamp.shadowOpacity = lit >= 1 ? 0.7 : 0
            }
        }
        if pulses, Motion.on {
            if lamp.animation(forKey: "breathe") == nil {
                let breathe = CABasicAnimation(keyPath: "opacity")
                breathe.fromValue = 1
                breathe.toValue = 0.35
                breathe.duration = 0.8
                breathe.autoreverses = true
                breathe.repeatCount = .infinity
                breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                lamp.add(breathe, forKey: "breathe")
            }
        } else {
            lamp.removeAnimation(forKey: "breathe")
        }
        // A model that has just arrived: its lamp jumps once.
        if moving, Motion.on, case .fetching = was, case .here = next {
            let pop = Motion.spring("transform.scale", stiffness: 420, damping: 12)
            pop.fromValue = 1.9
            pop.toValue = 1
            lamp.add(pop, forKey: "pop")
        }
        setAccessibilityLabel("\(title). \(about.stringValue) \(words)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let left: CGFloat = 44
        let right = bounds.width - 18
        let middle = bounds.height / 2
        func centred(_ view: NSView, _ size: CGSize, right edge: CGFloat) -> CGFloat {
            view.frame = CGRect(x: edge - size.width, y: (middle - size.height / 2).rounded(), width: size.width, height: size.height)
            return view.frame.minX
        }
        // Not here: the size, and the button.
        var x = centred(get, CGSize(width: get.fitting, height: PillButton.height), right: right)
        _ = centred(getQuietly, CGSize(width: getQuietly.fitting, height: QuietButton.height), right: right)
        if !prominent { x = getQuietly.frame.minX }
        _ = centred(size, CGSize(width: 70, height: 16), right: x - 12)
        // Arriving: the bar, how far, and the way to stop.
        x = centred(stop, CGSize(width: 20, height: 20), right: right)
        x = centred(percent, percent.display.size, right: x - 12)
        _ = centred(bar, DotBar.size, right: x - 8)
        // Here.
        x = right
        if case .here(false) = state { x = centred(use, CGSize(width: use.fitting, height: QuietButton.height), right: right) - 12 }
        let readyWide = ceil(ready.attributedStringValue.size().width) + 6
        _ = centred(ready, CGSize(width: readyWide, height: 17), right: x)

        let controls: CGFloat
        switch state {
        case .absent: controls = size.frame.minX
        case .fetching: controls = bar.frame.minX
        case .here: controls = ready.frame.minX
        }
        let wide = ceil(name.attributedStringValue.size().width) + 4
        name.frame = CGRect(x: left, y: 17, width: wide, height: 18)
        badge.frame = CGRect(x: left + wide + 6, y: 21, width: 100, height: 13)
        about.frame = CGRect(x: left, y: 39, width: max(controls - left - 16, 80), height: 17)
        withoutAnimation {
            lamp.frame = CGRect(x: 20, y: 21, width: 10, height: 10)
            rule.frame = CGRect(x: 18, y: bounds.height - 1, width: bounds.width - 36, height: 1)
        }
    }
}

/// What the window shows the first time the app is opened, a page at a time: what Dotspeak does, what macOS
/// will ask about, the models that can write the words down, and a box to try a dictation in. Nothing here
/// asks macOS by itself, and nothing is downloaded until its button is pressed.
@MainActor
final class WelcomePane: FlippedView {
    enum Step: Int, CaseIterable {
        case hello, access, models, practice
    }

    /// Debug: how the models are made to look for a picture, whatever is on this Mac.
    static var pretended: [Engine: ModelIntroRow.State] = [:]
    static var pretendedTidier: ModelIntroRow.State?

    private(set) var step = Step.hello
    private let hello = FlippedView()
    private let access = FlippedView()
    private let models = FlippedView()
    private let practice = FlippedView()

    // What Dotspeak does, with the panel doing it.
    private let glyph = GlyphView(Dots.wave, pitch: 5)
    private let title = Make.label("Welcome to Dotspeak", size: 22, weight: .semibold, color: Look.text)
    private let line = Make.label("Hold a key and speak. Your words are typed at the cursor, all on this Mac.", size: 13, color: Look.secondary)
    let demo = HudView(frame: CGRect(origin: .zero, size: HudView.pill))
    /// The words, where the pill was, once they are typed.
    let typed = Make.label(WelcomePane.sentence, size: 13.5, color: Look.label)
    private let caption = Make.label("This small pill is all you see while you dictate.", size: 12, color: Look.tertiary)
    private var ticker: Timer?
    private var began: CFTimeInterval = 0
    private var ticks = 0

    // What macOS asks about.
    private let accessTitle = Make.label("Let Dotspeak hear and type", size: 22, weight: .semibold, color: Look.text)
    private let accessLine = Make.label("macOS asks before an app may do either. Each button asks once.", size: 13, color: Look.secondary)
    private let card = CardView()
    let microphone = PermissionRow(.microphone)
    let accessibility = PermissionRow(.accessibility)
    let globe = PermissionRow(.globe)
    private let promise = Make.label("Dotspeak watches that one key and nothing else you type, and keeps no sound.", size: 12, color: Look.tertiary)

    // Who writes the words down.
    private let modelsTitle = Make.label("Choose who writes your words down", size: 22, weight: .semibold, color: Look.text)
    private let modelsLine = Make.label("A model is downloaded once and then runs on this Mac.", size: 13, color: Look.secondary)
    private let modelCard = CardView()
    let modelRows: [ModelIntroRow] = [ModelIntroRow(.nano), ModelIntroRow(.transcribe), ModelIntroRow(.parakeet)]
    /// Under them, on a card of its own, the model that tidies what they write.
    private let tidyCard = CardView()
    let tidyRow = ModelIntroRow.tidier()
    private let modelsNote = Make.label("Or go on without one: macOS's own recognition needs no download. Settings has all of this too.", size: 12, color: Look.tertiary)

    // Trying it.
    private let practiceTitle = Make.label("Try it", size: 22, weight: .semibold, color: Look.text)
    private let practiceLine = Make.label(size: 13, color: Look.secondary)
    let box = FieldBox(placeholder: "Your words land here", lines: 3)
    let status = Make.label(size: 12, color: Look.tertiary)
    /// How many dictations had ended in words when the page was opened: one more, and it has been tried.
    private var writtenBefore = 0
    var tried: Bool { Dictation.shared.written > writtenBefore }

    let start = PillButton("Continue")
    let back = QuietButton("Back")
    let dots = StepDots(count: Step.allCases.count)
    var onDone: () -> Void = {}

    /// What the panel on the first page hears, a word at a time.
    static let sentence = "Hi Nadia, the photos from Saturday are in. Pick the ones you like."

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        for label in [title, line, typed, caption, accessTitle, accessLine, promise, modelsTitle, modelsLine, modelsNote, practiceTitle, practiceLine, status] { label.alignment = .center }
        for view in [practiceTitle, practiceLine, box, status] as [NSView] { practice.addSubview(view) }
        demo.isPill = true
        typed.isHidden = true
        for view in [glyph, title, line, demo, typed, caption] as [NSView] { hello.addSubview(view) }
        for row in rows { card.addSubview(row) }
        for view in [accessTitle, accessLine, card, promise] as [NSView] { access.addSubview(view) }
        for row in modelRows {
            modelCard.addSubview(row)
            row.onGet = { [weak self] in self?.take(row.model) }
            row.onUse = { [weak self] in self?.take(row.model) }
            row.onStop = { [weak self] in
                Models.shared.stop(row.model)
                self?.refreshModels()
            }
        }
        modelRows.last?.ruled = false
        tidyCard.addSubview(tidyRow)
        tidyRow.ruled = false
        tidyRow.onGet = { [weak self] in self?.takeTidier() }
        tidyRow.onUse = { [weak self] in self?.useTidier() }
        tidyRow.onStop = { [weak self] in
            Models.shared.stop(.cleanup)
            self?.refreshModels()
        }
        for view in [modelsTitle, modelsLine, modelCard, tidyCard, modelsNote] as [NSView] { models.addSubview(view) }
        for page in pages {
            page.wantsLayer = true
            for view in page.subviews { view.wantsLayer = true }
            addSubview(page)
        }
        back.wantsLayer = true
        for view in [start, back, dots] as [NSView] { addSubview(view) }
        start.action = { [weak self] in self?.forward() }
        back.action = { [weak self] in
            guard let self, let before = Step(rawValue: self.step.rawValue - 1) else { return }
            self.go(to: before)
        }
        for row in rows { row.control.onChange = { [weak self] in self?.refresh() } }
        NotificationCenter.default.addObserver(forName: .shortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isHidden == false { self?.refresh() } }
        }
        NotificationCenter.default.addObserver(forName: Models.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isHidden == false { self?.refreshModels() } }
        }
        NotificationCenter.default.addObserver(forName: .dictationChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isHidden == false { self?.follow() } }
        }
        show(step, moving: false)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var pages: [FlippedView] { [hello, access, models, practice] }
    private var rows: [PermissionRow] { [microphone, accessibility, globe] }
    /// The rows that apply: the 🌐 key only matters while fn is the key that is held.
    var shownRows: [PermissionRow] { rows.filter { !$0.isHidden } }

    // MARK: From page to page

    /// The button's doing: on to the next page, and out of the introduction after the last.
    func forward() {
        if let next = Step(rawValue: step.rawValue + 1) { go(to: next) } else { onDone() }
    }

    func go(to next: Step, moving: Bool = true) {
        guard next != step else { return }
        let before = step
        step = next
        show(next, from: before, moving: moving)
        refresh()
    }

    private func show(_ next: Step, from before: Step? = nil, moving: Bool) {
        let page = pages[next.rawValue]
        if next == .practice, before != .practice {
            writtenBefore = Dictation.shared.written
            box.text = ""
        }
        follow()
        dots.current = next.rawValue
        let moves = moving && Motion.on && window != nil && !isHidden
        if moves {
            Motion.fade(back, shown: next != .hello, over: Motion.smooth)
        } else {
            back.isHidden = next == .hello
        }
        needsLayout = true
        guard moves, let before, before != next else {
            for (index, other) in pages.enumerated() {
                other.layer?.removeAnimation(forKey: "exit")
                other.isHidden = index != next.rawValue
            }
            tend()
            aim()
            return
        }
        // The old page leaves towards where it came from, and the new one's parts arrive one after another.
        let way: CGFloat = next.rawValue > before.rawValue ? 1 : -1
        Motion.exit(pages[before.rawValue], aside: -36 * way) { [weak self] in self?.step == before }
        page.isHidden = false
        layoutSubtreeIfNeeded()
        var delay = 0.06
        for view in arriving(on: next) {
            // What sits on a card comes with the card, and a little further on its own.
            let inCard = view.superview is CardView
            Motion.enter(view, from: 0, aside: (inCard ? 18 : 36) * way, over: 0.34, after: delay)
            delay += 0.045
        }
        tend()
        aim()
    }

    /// The parts of a page in the order they arrive.
    private func arriving(on step: Step) -> [NSView] {
        switch step {
        case .hello: return [glyph, title, line, typed.isHidden ? demo : typed, caption]
        case .access: return [accessTitle, accessLine, card] + shownRows + [promise]
        case .models: return [modelsTitle, modelsLine, modelCard] + modelRows + [tidyCard, tidyRow, modelsNote]
        case .practice: return [practiceTitle, practiceLine, box, status]
        }
    }

    // MARK: Trying it

    /// What the page says under its box, for how a dictation stands.
    static func practiceWords(state: Dictation.State, message: Dictation.Message?, tried: Bool, key: String) -> (words: String, warns: Bool) {
        switch state {
        case .listening: return ("Listening. Let go when you are done.", false)
        case .locked: return ("Listening. Press \(key) again when you are done.", false)
        case .writing: return ("Writing it down", false)
        case .idle:
            if let message, !message.good {
                let detail = message.detail.hasSuffix(".") ? String(message.detail.dropLast()) : message.detail
                return (detail + ".", true)
            }
            return (tried ? "That is all there is to it." : "Waiting for \(key)", false)
        }
    }

    /// Keeps the page for trying it in step with the dictation, and the button with the page.
    private func follow() {
        start.title = step == .practice ? (tried ? "Get Started" : "Skip") : "Continue"
        guard step == .practice else { return }
        let dictation = Dictation.shared
        let words = Self.practiceWords(state: dictation.state, message: dictation.message, tried: tried, key: Hud.keyWords)
        status.stringValue = words.words
        status.textColor = (words.warns ? Look.red : (dictation.state == .idle && !tried ? Look.tertiary : Look.accent)).ns()
        needsLayout = true
    }

    /// The box takes the typing, so that the words dictated on this page land in it.
    private func aim() {
        guard step == .practice, !isHidden, let window, window.firstResponder !== box.field.currentEditor() else { return }
        window.makeFirstResponder(box.field)
    }

    // MARK: The panel on the first page

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tend()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        tend()
    }

    override func viewDidHide() {
        super.viewDidHide()
        tend()
    }

    /// Keeps the made-up dictation going while its page can be seen, and stops it otherwise.
    private func tend() {
        let wanted = step == .hello && window != nil && !isHiddenOrHasHiddenAncestor && Motion.on
        if !wanted {
            ticker?.invalidate()
            ticker = nil
            if step == .hello || !Motion.on { rest() }
            return
        }
        guard ticker == nil else { return }
        began = CACurrentMediaTime()
        ticks = 0
        let timer = Timer(timeInterval: 1.0 / 18, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        tick()
    }

    /// The pill as a picture shows it: listening, with a voice.
    private func rest() {
        demo.isHidden = false
        typed.isHidden = true
        demo.show(state: .listening, heard: "", note: "", message: nil, elapsed: 5, key: "fn", live: false)
        demo.small.set(Demo.voice)
    }

    /// How the made-up dictation stands after `time`: it listens, writes, says Typed, and begins again.
    static func moment(at time: CFTimeInterval) -> (state: Dictation.State, heard: String, typed: Bool, elapsed: TimeInterval) {
        let round = time.truncatingRemainder(dividingBy: 7.4)
        let words = sentence.split(separator: " ")
        if round < 4.2 {
            let said = min(max(Int((round - 0.5) / 0.28), 0), words.count)
            return (.listening, words.prefix(said).joined(separator: " "), false, round)
        }
        if round < 5 { return (.writing, sentence, false, 4.2) }
        return (.idle, sentence, true, 0)
    }

    private func tick() {
        let now = Self.moment(at: CACurrentMediaTime() - began)
        ticks += 1
        // The pill goes the moment the words are typed, and they are there instead.
        Motion.fade(demo, shown: !now.typed, over: 0.14)
        Motion.fade(typed, shown: now.typed, over: 0.2)
        guard !now.typed else { return }
        demo.show(state: now.state, heard: "", note: "", message: nil, elapsed: now.elapsed, key: "fn", live: false)
        // A voice that rises and falls like speech, and is quiet before the first word.
        if now.state == .listening {
            demo.small.push(now.elapsed < 0.4 || now.elapsed > 4 ? 0.04 : Demo.voice[ticks % Demo.voice.count])
        }
    }

    // MARK: The models

    private func take(_ model: Engine) {
        Models.shared.take(model) { [weak self] in self?.refreshModels() }
        refreshModels()
    }

    /// Downloads the model that tidies. Asked for here, it is put to use when it has arrived.
    private func takeTidier() {
        Models.shared.fetch(.cleanup) { [weak self] arrived in
            if arrived { self?.useTidier() } else { self?.refreshModels() }
        }
        refreshModels()
    }

    /// Switches Tidy with a model on, with the tidying by rule it goes after.
    private func useTidier() {
        Preferences.shared.cleansUp = true
        Preferences.shared.polishes = true
        if Polisher.wanted { Polisher.shared.prepare() }
        Rest.used()
        refreshModels()
    }

    func refreshModels() {
        let moving = window != nil && !isHidden && step == .models
        for row in modelRows { row.show(ModelIntroRow.state(of: row.model), moving: moving) }
        tidyRow.show(ModelIntroRow.tidierState(), moving: moving)
    }

    func refresh() {
        let key = Preferences.shared.holdKey
        let shortcut = Preferences.shared.shortcut?.words
        microphone.set(name: "Microphone", need: "Needed", needed: true, why: "To hear you. Dotspeak listens only while you dictate.")
        let held = key == .none ? "To type your words where the cursor is." : "To see \(key.word) held down, and to type your words where the cursor is."
        let without = shortcut.map { " Without it, hold \($0) and paste with ⌘V." } ?? ""
        accessibility.set(name: "Accessibility", need: "Recommended", needed: false, why: held + without)
        globe.isHidden = key != .fn
        globe.set(name: "The 🌐 key", need: "For fn", needed: false, why: "macOS uses this key too. Set “Press 🌐 key to” to “Do Nothing”, or pick another key in Settings.")
        practiceLine.stringValue = "Hold \(Hud.keyWords) and say a few words. Let go, and they are typed here."
        follow()
        let shown = shownRows
        for row in rows { row.ruled = row !== shown.last }
        refreshModels()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let middle = bounds.width / 2
        let width = min(bounds.width - 64, 600)
        // The foot is the same on every page: the way on, the way back, and which page this is.
        let foot = bounds.height - 96
        let backWide = back.isHidden ? 0 : back.fitting + 10
        let pair = backWide + start.fitting
        back.frame = CGRect(x: (middle - pair / 2).rounded(), y: foot, width: back.fitting, height: QuietButton.height)
        start.frame = CGRect(x: (middle - pair / 2 + backWide).rounded(), y: foot, width: start.fitting, height: PillButton.height)
        dots.frame = CGRect(x: (middle - dots.frame.width / 2).rounded(), y: foot + PillButton.height + 22, width: dots.frame.width, height: StepDots.height)
        for page in pages { page.frame = CGRect(x: 0, y: 0, width: bounds.width, height: foot - 16) }
        let room = foot - 16

        // What Dotspeak does.
        var tall = glyph.frame.height + 20 + 28 + 8 + 18 + 36 + HudView.tall + 14 + 16
        var y = max(((room - tall) / 2).rounded(), 24)
        glyph.frame = CGRect(x: (middle - glyph.frame.width / 2).rounded(), y: y, width: glyph.frame.width, height: glyph.frame.height)
        y += glyph.frame.height + 20
        title.frame = CGRect(x: 0, y: y, width: bounds.width, height: 28)
        y += 28 + 8
        line.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 18)
        y += 18 + 36
        demo.frame = CGRect(x: (middle - HudView.pill.width / 2).rounded(), y: y + ((HudView.tall - HudView.pill.height) / 2).rounded(), width: HudView.pill.width, height: HudView.pill.height)
        typed.frame = CGRect(x: 16, y: y + ((HudView.tall - 18) / 2).rounded(), width: bounds.width - 32, height: 18)
        y += HudView.tall + 14
        caption.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 16)

        // What macOS asks about.
        let shown = shownRows
        let cardTall = PermissionRow.height * CGFloat(shown.count)
        tall = 28 + 8 + 18 + 24 + cardTall + 16 + 16
        y = max(((room - tall) / 2).rounded(), 24)
        accessTitle.frame = CGRect(x: 0, y: y, width: bounds.width, height: 28)
        y += 28 + 8
        accessLine.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 18)
        y += 18 + 24
        card.frame = CGRect(x: (middle - width / 2).rounded(), y: y, width: width, height: cardTall)
        for (index, row) in shown.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(index) * PermissionRow.height, width: width, height: PermissionRow.height)
        }
        y += cardTall + 16
        promise.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 16)

        // Who writes the words down.
        let modelsTall = ModelIntroRow.height * CGFloat(modelRows.count)
        tall = 28 + 8 + 18 + 24 + modelsTall + 12 + ModelIntroRow.height + 16 + 16
        y = max(((room - tall) / 2).rounded(), 24)
        modelsTitle.frame = CGRect(x: 0, y: y, width: bounds.width, height: 28)
        y += 28 + 8
        modelsLine.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 18)
        y += 18 + 24
        modelCard.frame = CGRect(x: (middle - width / 2).rounded(), y: y, width: width, height: modelsTall)
        for (index, row) in modelRows.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(index) * ModelIntroRow.height, width: width, height: ModelIntroRow.height)
        }
        y += modelsTall + 12
        tidyCard.frame = CGRect(x: (middle - width / 2).rounded(), y: y, width: width, height: ModelIntroRow.height)
        tidyRow.frame = CGRect(x: 0, y: 0, width: width, height: ModelIntroRow.height)
        y += ModelIntroRow.height + 16
        modelsNote.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 16)

        // Trying it.
        let boxWide = min(width, 440)
        tall = 28 + 8 + 18 + 24 + 76 + 14 + 16
        y = max(((room - tall) / 2).rounded(), 24)
        practiceTitle.frame = CGRect(x: 0, y: y, width: bounds.width, height: 28)
        y += 28 + 8
        practiceLine.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 18)
        y += 18 + 24
        box.frame = CGRect(x: (middle - boxWide / 2).rounded(), y: y, width: boxWide, height: 76)
        y += 76 + 14
        status.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 16)
    }
}
