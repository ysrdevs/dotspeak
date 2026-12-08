import AppKit

/// Whether anything macOS must allow is still missing.
@MainActor
enum Setup {
    /// The microphone is needed for everything; the other permission only for the held key and for typing.
    static var missing: Bool {
        MicPermission.state != .granted || (Preferences.shared.holdKey != .none && !Trust.granted)
    }
}

/// Where one of macOS's permissions stands, with the button that asks for it or leads to System Settings.
/// The welcome page and Settings both show it. Nothing here asks macOS anything until its button is pressed.
@MainActor
final class PermissionControl: FlippedView {
    enum Kind {
        /// Listening: needed for every dictation.
        case microphone
        /// Seeing the held key and pressing ⌘V: one switch in System Settings covers both.
        case accessibility
        /// What macOS itself does when 🌐 is pressed. Not a permission, but in the way just the same.
        case globe
    }

    let kind: Kind
    let status = Make.label(size: 12.5, weight: .medium, color: Look.accent)
    let button = QuietButton("Allow")
    /// Called when the answer may have changed, so whoever shows the control can say so too.
    var onChange: () -> Void = {}
    private var watch: Timer?
    private var shown = ""

    init(_ kind: Kind) {
        self.kind = kind
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: QuietButton.height))
        addSubview(status)
        addSubview(button)
        button.action = { [weak self] in self?.press() }
        // Coming back from System Settings is when the answer has most likely changed.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.isVisible == true, !self.isHiddenOrHasHiddenAncestor else { return }
                self.refresh()
                self.onChange()
            }
        }
        for name in [Notification.Name.lookChanged, .trustChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Whether there is nothing left to do here.
    var allowed: Bool {
        switch kind {
        case .microphone: return MicPermission.state == .granted
        case .accessibility: return Trust.granted
        case .globe: return Trust.globeKeyUse == 0
        }
    }

    /// What the control says, as one line.
    var words: String {
        if button.isHidden { return status.stringValue }
        return status.stringValue.isEmpty ? button.title : "\(status.stringValue), \(button.title)"
    }

    func press() {
        switch kind {
        case .microphone:
            if MicPermission.state == .unknown {
                MicPermission.request { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.refresh()
                        self?.onChange()
                        NotificationCenter.default.post(name: .trustChanged, object: nil)
                    }
                }
            } else {
                MicPermission.openSystemSettings()
            }
        case .accessibility:
            // macOS shows its question once in a run. After that the switch is in System Settings.
            if Trust.requests > 0 { Trust.openSystemSettings() } else { Trust.ask() }
            refresh()
            onChange()
        case .globe:
            Trust.openKeyboardSettings()
        }
    }

    /// What macOS does with the 🌐 key, in a few words.
    static func globeWords(_ use: Int?) -> String {
        switch use {
        case 0: return "Free"
        case 1: return "Changes input source"
        case 2: return "Shows emoji"
        case 3: return "Starts macOS dictation"
        default: return ""
        }
    }

    func refresh() {
        var word = "", colour = Look.accent, press: String?
        switch kind {
        case .microphone:
            switch MicPermission.state {
            case .granted: word = "Allowed"
            case .unknown: press = "Allow"
            case .denied: (word, colour, press) = ("Not allowed", Look.red, "Open System Settings")
            }
        case .accessibility:
            if Trust.granted { word = "Allowed" } else { press = Trust.requests > 0 ? "Open System Settings" : "Allow" }
        case .globe:
            let use = Trust.globeKeyUse
            word = Self.globeWords(use)
            if use != 0 { (colour, press) = (Look.secondary, "Open Keyboard Settings") }
        }
        status.stringValue = word
        status.textColor = colour.ns()
        status.isHidden = word.isEmpty
        button.isHidden = press == nil
        if let press { button.title = press }
        shown = words
        setFrameSize(CGSize(width: fitting, height: QuietButton.height))
        setAccessibilityLabel(words)
        needsLayout = true
        superview?.needsLayout = true
        watchAnswer()
    }

    /// The width the word and the button need.
    var fitting: CGFloat {
        let word = status.isHidden ? 0 : ceil(status.attributedStringValue.size().width) + 6
        let press = button.isHidden ? 0 : button.fitting
        return word + (word > 0 && press > 0 ? 10 : 0) + press
    }

    override func layout() {
        super.layout()
        let press = button.isHidden ? 0 : button.fitting
        button.frame = CGRect(x: bounds.width - press, y: 0, width: press, height: QuietButton.height)
        let right = button.isHidden ? bounds.width : button.frame.minX - 10
        let word = ceil(status.attributedStringValue.size().width) + 6
        status.frame = CGRect(x: right - word, y: (bounds.height - 17) / 2, width: word, height: 17)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    /// While it can be seen, looks once a second whether the answer changed: macOS does not say when a switch
    /// is flipped. Asking what the answer is never brings up a question.
    private func watchAnswer() {
        guard watch == nil, window != nil, App.scratchHome == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                guard self.window?.isVisible == true, !self.isHiddenOrHasHiddenAncestor else { return }
                let before = self.shown
                self.refresh()
                if self.shown != before { self.onChange() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }
}

/// One permission on the welcome page: what it is, how much Dotspeak needs it, what for, and where it stands.
@MainActor
final class PermissionRow: FlippedView {
    let name = Make.label(size: 13.5, weight: .semibold, color: Look.text)
    let need = Make.label(size: 9.5, weight: .semibold, color: Look.tertiary)
    let why = Make.label(size: 12.5, color: Look.secondary)
    let control: PermissionControl
    private let lamp = CALayer.plain()
    private let rule = CALayer.plain()
    var ruled = true { didSet { rule.isHidden = !ruled } }

    static let height: CGFloat = 82

    init(_ kind: PermissionControl.Kind) {
        control = PermissionControl(kind)
        super.init(frame: .zero)
        wantsLayer = true
        why.maximumNumberOfLines = 2
        why.lineBreakMode = .byWordWrapping
        why.cell?.wraps = true
        rule.backgroundColor = RGB.white.cg(0.06)
        layer?.addSublayer(lamp)
        layer?.addSublayer(rule)
        for view in [name, need, why, control] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Sets the words, and lights the dot when there is nothing left to do.
    func set(name: String, need: String, needed: Bool, why: String) {
        self.name.stringValue = name
        self.need.stringValue = need.uppercased()
        self.need.textColor = (needed ? Look.accent : Look.tertiary).ns()
        self.why.stringValue = why
        control.refresh()
        setAccessibilityLabel("\(name), \(need). \(why) \(control.words)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let left: CGFloat = 44
        let size = control.frame.size
        control.frame = CGRect(x: bounds.width - 18 - size.width, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
        let wide = ceil(name.attributedStringValue.size().width) + 4
        name.frame = CGRect(x: left, y: 14, width: wide, height: 18)
        need.frame = CGRect(x: left + wide + 6, y: 18, width: 140, height: 13)
        why.frame = CGRect(x: left, y: 36, width: max(control.frame.minX - left - 20, 80), height: 34)
        withoutAnimation {
            let lit = control.allowed
            lamp.frame = CGRect(x: 20, y: 18, width: 10, height: 10)
            lamp.cornerRadius = 5
            lamp.backgroundColor = lit ? Look.accent.cg() : RGB.white.cg(0.12)
            lamp.shadowColor = Look.accent.cg()
            lamp.shadowOpacity = lit ? 0.7 : 0
            lamp.shadowRadius = 4
            lamp.shadowOffset = .zero
            rule.frame = CGRect(x: 18, y: bounds.height - 1, width: bounds.width - 36, height: 1)
        }
    }
}

/// What the window shows the first time the app is opened: what macOS will ask about, and what each is for.
/// Nothing here asks macOS by itself: each question comes up only when its button is pressed.
@MainActor
final class WelcomePane: FlippedView {
    private let glyph = GlyphView(Dots.wave, pitch: 5)
    private let title = Make.label("Welcome to Dotspeak", size: 22, weight: .semibold, color: Look.text)
    private let line = Make.label("Hold a key and speak. Your words are typed at the cursor, all on this Mac.", size: 13, color: Look.secondary)
    private let card = CardView()
    let microphone = PermissionRow(.microphone)
    let accessibility = PermissionRow(.accessibility)
    let globe = PermissionRow(.globe)
    private let promise = Make.label("Dotspeak watches that one key and nothing else you type, and keeps no sound.", size: 12, color: Look.tertiary)
    let start = PillButton("Get Started")
    private let later = Make.label("All of this is in Settings too.", size: 12, color: Look.tertiary)
    var onDone: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        for label in [title, line, promise, later] { label.alignment = .center }
        for row in rows { card.addSubview(row) }
        for view in [glyph, title, line, card, promise, start, later] as [NSView] { addSubview(view) }
        start.action = { [weak self] in self?.onDone() }
        for row in rows { row.control.onChange = { [weak self] in self?.refresh() } }
        NotificationCenter.default.addObserver(forName: .shortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.isHidden == false { self?.refresh() } }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var rows: [PermissionRow] { [microphone, accessibility, globe] }
    /// The rows that apply: the 🌐 key only matters while fn is the key that is held.
    var shownRows: [PermissionRow] { rows.filter { !$0.isHidden } }

    func refresh() {
        let key = Preferences.shared.holdKey
        let shortcut = Preferences.shared.shortcut?.words
        microphone.set(name: "Microphone", need: "Needed", needed: true, why: "To hear you. Dotspeak listens only while you dictate.")
        let held = key == .none ? "To type your words where the cursor is." : "To see \(key.word) held down, and to type your words where the cursor is."
        let without = shortcut.map { " Without it, hold \($0) and paste with ⌘V." } ?? ""
        accessibility.set(name: "Accessibility", need: "Recommended", needed: false, why: held + without)
        globe.isHidden = key != .fn
        globe.set(name: "The 🌐 key", need: "For fn", needed: false, why: "macOS uses this key too. Set “Press 🌐 key to” to “Do Nothing”, or pick another key in Settings.")
        let shown = shownRows
        for row in rows { row.ruled = row !== shown.last }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let middle = bounds.width / 2
        let width = min(bounds.width - 64, 600)
        let shown = shownRows
        let cardTall = PermissionRow.height * CGFloat(shown.count)
        let tall = glyph.frame.height + 20 + 28 + 8 + 18 + 24 + cardTall + 16 + 16 + 22 + PillButton.height + 12 + 16
        var y = max(((bounds.height - tall) / 2).rounded(), 24)
        glyph.frame = CGRect(x: (middle - glyph.frame.width / 2).rounded(), y: y, width: glyph.frame.width, height: glyph.frame.height)
        y += glyph.frame.height + 20
        title.frame = CGRect(x: 0, y: y, width: bounds.width, height: 28)
        y += 28 + 8
        line.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 18)
        y += 18 + 24
        card.frame = CGRect(x: (middle - width / 2).rounded(), y: y, width: width, height: cardTall)
        for (index, row) in shown.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(index) * PermissionRow.height, width: width, height: PermissionRow.height)
        }
        y += cardTall + 16
        promise.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 16)
        y += 16 + 22
        start.frame = CGRect(x: (middle - start.fitting / 2).rounded(), y: y, width: start.fitting, height: PillButton.height)
        y += PillButton.height + 12
        later.frame = CGRect(x: 0, y: y, width: bounds.width, height: 16)
    }
}
