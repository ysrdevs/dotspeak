import AppKit

/// A picture made of dots, as a view.
final class GlyphView: NSView {
    private let rows: [String]
    private let pitch: CGFloat

    init(_ rows: [String], pitch: CGFloat = 7) {
        self.rows = rows
        self.pitch = pitch
        super.init(frame: CGRect(origin: .zero, size: Dots.glyphSize(rows, pitch: pitch)))
        wantsLayer = true
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        withoutAnimation {
            layer?.contentsScale = dotScale
            layer?.contentsGravity = .center
            layer?.contents = Dots.glyph(rows, pitch: pitch, scale: dotScale, color: Look.accent.cg(), unlit: RGB.white.cg(0.07))
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}

/// A text field that says when typing in it starts.
final class FocusField: NSTextField {
    var onFocus: () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus() }
        return took
    }
}

/// A place to type a line or a few, in a dark well. Its edge lights up while it is typed in.
final class FieldBox: FlippedView, NSTextFieldDelegate {
    let field = FocusField()
    private(set) var focused = false {
        didSet {
            guard focused != oldValue else { return }
            layer?.glide("borderColor", to: focused ? Look.accent.cg(0.75) : RGB.white.cg(0.1), over: Motion.smooth)
        }
    }
    let lines: Int
    var onChange: () -> Void = {}
    var onReturn: () -> Void = {}

    static let height: CGFloat = 30

    init(placeholder: String, lines: Int = 1) {
        self.lines = lines
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Look.well.cg()
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = RGB.white.cg(0.1)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Look.font(13)
        field.textColor = Look.text.ns()
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: Look.font(13), .foregroundColor: Look.tertiary.ns()])
        field.delegate = self
        field.onFocus = { [weak self] in self?.focused = true }
        field.setAccessibilityLabel(placeholder)
        if lines > 1 {
            field.usesSingleLineMode = false
            field.maximumNumberOfLines = lines
            field.lineBreakMode = .byWordWrapping
            field.cell?.wraps = true
            field.cell?.isScrollable = false
        } else {
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingTail
            field.cell?.isScrollable = true
        }
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError() }

    var text: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    override func layout() {
        super.layout()
        field.frame = lines > 1 ? bounds.insetBy(dx: 8, dy: 6) : CGRect(x: 8, y: ((bounds.height - 18) / 2).rounded(), width: bounds.width - 16, height: 18)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }

    func controlTextDidChange(_ notification: Notification) { onChange() }

    func controlTextDidEndEditing(_ notification: Notification) { focused = false }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        if lines > 1 {
            // In a field of several lines Return starts the next one.
            textView.insertNewlineIgnoringFieldEditor(nil)
        } else {
            onReturn()
        }
        return true
    }
}

/// One dictation in the history: what was typed, and a line of facts about it.
@MainActor
final class HistoryRow: HoverView {
    nonisolated static let height: CGFloat = 64

    let text = Make.label(size: 13, color: Look.label)
    let facts = Make.label(size: 11.5, color: Look.tertiary)
    let copy = RoundButton(symbol: "doc.on.doc", help: "Copy")
    let delete = RoundButton(symbol: "trash", help: "Delete")
    private let rule = CALayer.plain()
    private(set) var entry: Entry?
    var onMenu: (Entry, NSEvent, NSView) -> Void = { _, _, _ in }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        text.maximumNumberOfLines = 2
        text.lineBreakMode = .byWordWrapping
        text.cell?.wraps = true
        text.cell?.truncatesLastVisibleLine = true
        rule.backgroundColor = RGB.white.cg(0.06)
        layer?.addSublayer(rule)
        for view in [text, facts, copy, delete] as [NSView] { addSubview(view) }
        copy.isHidden = true
        delete.isHidden = true
        copy.action = { [weak self] in
            guard let self, let entry = self.entry else { return }
            Typist.copy(entry.text)
            self.copy.confirm()
        }
        delete.action = { [weak self] in
            if let entry = self?.entry { History.shared.remove(entry.id) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The small line under a dictation: at what time, where, how much and how long. Its day is the heading
    /// it is listed under.
    static func facts(for entry: Entry) -> String {
        var parts = [Words.time(entry.date)]
        if !entry.app.isEmpty { parts.append(entry.app) }
        parts.append(Words.count(entry.words, "word", "words"))
        parts.append(Words.length(entry.seconds))
        if entry.copied { parts.append("Copied, not typed") }
        return parts.joined(separator: " · ")
    }

    func set(_ entry: Entry) {
        guard entry != self.entry else { return }
        self.entry = entry
        needsLayout = true
        text.stringValue = entry.text.replacingOccurrences(of: "\n\n", with: " ¶ ").replacingOccurrences(of: "\n", with: " ↵ ")
        facts.stringValue = Self.facts(for: entry)
        setAccessibilityLabel("\(entry.text). \(facts.stringValue)")
    }

    override func hoverChanged() {
        Motion.fade(copy, shown: hovering)
        Motion.fade(delete, shown: hovering)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let entry { onMenu(entry, event, self) }
    }

    override func layout() {
        super.layout()
        let right = bounds.width - 8
        let middle = ((bounds.height - 22) / 2).rounded()
        delete.frame = CGRect(x: right - 22, y: middle, width: 22, height: 22)
        copy.frame = CGRect(x: right - 22 - 6 - 22, y: middle, width: 22, height: 22)
        // One line of text or two: either way the words and their facts sit in the middle of the row together.
        let wide = max(bounds.width - 16 - 64, 60)
        let needed = text.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: wide, height: 200)).height ?? 17
        let tall: CGFloat = needed > 24 ? 34 : 17
        let top = ((bounds.height - tall - 5 - 15) / 2).rounded()
        text.frame = CGRect(x: 8, y: top, width: wide, height: tall)
        facts.frame = CGRect(x: 8, y: top + tall + 5, width: bounds.width - 16, height: 15)
        withoutAnimation { rule.frame = CGRect(x: 8, y: bounds.height - 1, width: bounds.width - 16, height: 1) }
    }
}

/// The top of the home page: which key to hold, which microphone hears it, and how much was dictated.
@MainActor
final class HomeCard: CardView {
    static let height: CGFloat = 76

    let key = DotDisplayView(columns: 91, align: .left)
    let hint = Make.label(size: 11.5, color: Look.tertiary)
    let mic = Make.label(size: 13, weight: .medium, color: Look.text)
    private let micCaption = Make.label("Microphone", size: 11.5, color: Look.tertiary)
    let words = Make.label(size: 13, weight: .medium, color: Look.text)
    let speed = Make.label(size: 11.5, color: Look.tertiary)
    private let rules = [CALayer.plain(), CALayer.plain()]

    override init(frame: CGRect) {
        super.init(frame: frame)
        key.showsGrid = false
        for label in [hint, mic, micCaption, words, speed] { label.lineBreakMode = .byTruncatingTail }
        for view in [key, hint, mic, micCaption, words, speed] as [NSView] { addSubview(view) }
        for rule in rules {
            rule.backgroundColor = RGB.white.cg(0.07)
            layer?.addSublayer(rule)
        }
        // It says how things stand even while another page is in front.
        for name in [History.changed, .shortcutsChanged, .trustChanged, .lookChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// How much was dictated, and how fast: "95 words", "71 a minute".
    static func stats(words: Int, speed: Int?) -> (words: String, speed: String) {
        (Words.count(words, "word", "words"), speed.map { "\($0) a minute" } ?? "Dictated")
    }

    func refresh() {
        let how = Sidebar.howTo()
        key.set(how.dots, lit: Look.accent)
        hint.stringValue = how.short
        mic.stringValue = Mics.title(for: Preferences.shared.microphone)
        let stats = Self.stats(words: History.shared.words, speed: History.shared.speed)
        words.stringValue = stats.words
        speed.stringValue = stats.speed
        setAccessibilityLabel("\(how.dots.capitalized) \(how.short). Microphone: \(mic.stringValue). \(stats.words), \(stats.speed).")
    }

    override func layout() {
        super.layout()
        // The key has the room its longest name needs, and the other two share the rest.
        let first = min(max(key.display.size.width + 40, 230), bounds.width / 2)
        let rest = ((bounds.width - first) / 2).rounded()
        key.frame = CGRect(origin: CGPoint(x: 20, y: 21), size: key.display.size)
        hint.frame = CGRect(x: 20, y: 42, width: first - 32, height: 15)
        for (index, pair) in [(mic, micCaption), (words, speed)].enumerated() {
            let x = first + CGFloat(index) * rest
            pair.0.frame = CGRect(x: x + 20, y: 18, width: rest - 32, height: 17)
            pair.1.frame = CGRect(x: x + 20, y: 42, width: rest - 32, height: 15)
            withoutAnimation { rules[index].frame = CGRect(x: x, y: 16, width: 1, height: bounds.height - 32) }
        }
    }
}

/// The home page: how things stand, and everything that was dictated and kept, newest first, a day at a time.
@MainActor
final class HistoryPane: FlippedView {
    let card = HomeCard()
    private let title = Make.label("Dictations", size: 15, weight: .semibold, color: Look.text)
    let facts = Make.label(size: 12.5, color: Look.secondary)
    let clear = QuietButton("Clear")
    /// Where each dictation and each day's heading goes in the list.
    private(set) var plan = Plan()
    /// The headings that can be seen, by which day they are.
    private(set) var heads: [Int: NSTextField] = [:]

    /// The list laid out: a heading for each day, and its dictations under it.
    struct Plan: Equatable {
        var rows: [CGFloat] = []
        var days: [Day] = []
        var height: CGFloat = 0

        struct Day: Equatable {
            var y: CGFloat
            var title: String
        }

        static let heading: CGFloat = 34

        init() {}

        init(_ entries: [Entry], now: Date) {
            let calendar = Calendar.current
            var last: Date?
            for entry in entries {
                let day = calendar.startOfDay(for: entry.date)
                if day != last {
                    days.append(Day(y: height, title: Words.day(entry.date, now: now)))
                    height += Self.heading
                    last = day
                }
                rows.append(height)
                height += HistoryRow.height
            }
        }
    }

    /// The top of the list, under the card and the heading.
    static let top: CGFloat = 20 + HomeCard.height + 56
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let glyph = GlyphView(Dots.wave)
    private let none = Make.label("Nothing dictated yet", size: 20, weight: .semibold, color: Look.text)
    private let how = Make.label(size: 13, color: Look.secondary)
    /// Only the rows that can be seen exist: a long history costs nothing to open.
    private(set) var live: [Int: HistoryRow] = [:]
    /// The rows of a moment ago, by the dictation they show: one that is still there keeps its row.
    private var spare: [String: HistoryRow] = [:]
    private var wasEmpty: Bool?

    /// Debug: what counts as now, so a picture says the same on any day.
    static var now: () -> Date = { Date() }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.postsBoundsChangedNotifications = true
        none.alignment = .center
        how.alignment = .center
        for view in [card, title, facts, clear, scroll, glyph, none, how] as [NSView] { addSubview(view) }
        clear.action = { [weak self] in self?.confirmClear() }
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        for name in [History.changed, .shortcutsChanged, .trustChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.isHidden == false { self?.refresh() } }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        let history = History.shared
        let count = history.entries.count
        let empty = count == 0
        if Preferences.shared.historyLimit == 0 {
            facts.stringValue = "Nothing is kept. Settings can change that."
        } else {
            facts.stringValue = empty ? "What you dictate is kept here, on this Mac." : "\(count) kept, on this Mac only"
        }
        card.refresh()
        plan = Plan(history.entries, now: Self.now())
        heads.values.forEach { $0.removeFromSuperview() }
        heads = [:]
        clear.isHidden = empty
        scroll.isHidden = empty
        glyph.isHidden = !empty
        none.isHidden = !empty
        how.isHidden = !empty
        let way = Sidebar.howTo()
        how.stringValue = way.dots == "NO KEY SET" ? "Choose a key in Settings, then hold it in any app and speak." : "\(AppMenu.hint.replacingOccurrences(of: "Or hold", with: "Hold"))."
        // What is shown may have changed under the same places. A dictation that is still there keeps its row, so
        // that it can travel to its new place; a new one arrives, and one that has gone fades out.
        let moving = Motion.on && window != nil && wasEmpty != nil
        var was: [String: CGRect] = [:]
        for row in live.values {
            guard let id = row.entry?.id else { row.removeFromSuperview(); continue }
            spare[id] = row
            was[id] = row.frame
        }
        live = [:]
        needsLayout = true
        layoutSubtreeIfNeeded()
        place()
        for row in spare.values {
            if moving { Motion.remove(row) } else { row.removeFromSuperview() }
        }
        let gone = !spare.isEmpty
        spare = [:]
        let turned = wasEmpty != empty
        wasEmpty = empty
        guard moving else { return }
        if turned {
            if empty {
                Motion.enter(glyph)
                Motion.enter(none, after: 0.05)
                Motion.enter(how, after: 0.1)
            } else {
                Motion.enter(scroll, from: 0)
            }
        }
        guard !was.isEmpty else { return }
        for row in live.values {
            guard let id = row.entry?.id else { continue }
            if let old = was[id] {
                Motion.travel(row, from: old, after: gone ? 0.05 : 0)
            } else {
                // The rows under a new one make room first.
                Motion.enter(row, from: row.frame.minY < 1 ? -8 : 0, after: 0.1)
            }
        }
    }

    /// Makes the rows that can be seen, and lets go of the ones that cannot.
    private func place() {
        let entries = History.shared.entries
        if plan.rows.count != entries.count { plan = Plan(entries, now: Self.now()) }
        let tall = HistoryRow.height
        // A little more than can be seen, so that nothing has to be made in the middle of a scroll.
        let visible = scroll.contentView.bounds.insetBy(dx: 0, dy: -2 * tall)
        func seen(_ y: CGFloat, _ height: CGFloat) -> Bool { y + height > visible.minY && y < visible.maxY }
        for (index, day) in plan.days.enumerated() {
            guard seen(day.y, Plan.heading) else {
                heads[index]?.removeFromSuperview()
                heads[index] = nil
                continue
            }
            let head = heads[index] ?? {
                let label = Make.label(day.title.uppercased(), size: 10, weight: .semibold, color: Look.tertiary)
                list.addSubview(label)
                heads[index] = label
                return label
            }()
            head.frame = CGRect(x: 24, y: day.y + 15, width: list.bounds.width - 48, height: 13)
        }
        for index in Array(live.keys) where index >= entries.count || !seen(plan.rows[index], tall) {
            live[index]?.removeFromSuperview()
            live[index] = nil
        }
        for index in entries.indices where seen(plan.rows[index], tall) {
            let row = live[index] ?? {
                if let row = spare.removeValue(forKey: entries[index].id) {
                    live[index] = row
                    return row
                }
                let row = HistoryRow()
                row.onMenu = { [weak self] entry, event, view in
                    guard let self else { return }
                    NSMenu.popUpContextMenu(self.menu(for: entry), with: event, for: view)
                }
                list.addSubview(row)
                live[index] = row
                return row
            }()
            row.frame = CGRect(x: 16, y: plan.rows[index], width: list.bounds.width - 32, height: tall)
            row.set(entries[index])
        }
    }

    func menu(for entry: Entry) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionItem("Copy") { Typist.copy(entry.text) })
        menu.addItem(ActionItem("Copy What Was Heard") { Typist.copy(entry.heard) })
        // A text that was changed by speaking: what it was before is kept beside what it became.
        if let before = entry.before { menu.addItem(ActionItem("Copy the Text Before") { Typist.copy(before) }) }
        menu.addItem(ActionItem("Fix…") { FixWindow.shared.open(entry) })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Delete") { History.shared.remove(entry.id) })
        return menu
    }

    /// Asks before every kept dictation goes.
    func confirmClear() {
        guard App.scratchHome == nil else {
            History.shared.clear()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Clear the history?"
        alert.informativeText = "Every dictation Dotspeak has kept goes. What you typed with it stays where it is."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let finish: (NSApplication.ModalResponse) -> Void = { answer in
            if answer == .alertFirstButtonReturn { History.shared.clear() }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: finish) } else { finish(alert.runModal()) }
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 24
        let top = Self.top
        card.frame = CGRect(x: inset, y: 20, width: bounds.width - inset * 2, height: HomeCard.height)
        let under = card.frame.maxY + 22
        let wide = ceil(title.attributedStringValue.size().width) + 6
        title.frame = CGRect(x: inset, y: under, width: wide, height: 20)
        facts.frame = CGRect(x: inset + wide + 6, y: under + 3, width: max(bounds.width - inset * 2 - wide - 110, 40), height: 16)
        clear.frame = CGRect(x: bounds.width - inset - clear.fitting, y: under - 3, width: clear.fitting, height: QuietButton.height)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(plan.height + 12, scroll.frame.height))
        let middle = bounds.width / 2
        var y = max(((bounds.height - top - 190) / 2).rounded(), 12) + top
        glyph.frame = CGRect(x: (middle - glyph.frame.width / 2).rounded(), y: y, width: glyph.frame.width, height: glyph.frame.height)
        y += glyph.frame.height + 28
        none.frame = CGRect(x: 0, y: y, width: bounds.width, height: 26)
        y += 32
        how.frame = CGRect(x: 16, y: y, width: bounds.width - 32, height: 18)
        if !scroll.isHidden { place() }
    }
}

/// One of the user's own words, or one saved text, in its list.
@MainActor
final class EntryRow: HoverView {
    static let height: CGFloat = 50

    let id: String
    let name = Make.label(size: 13, weight: .medium, color: Look.label)
    let detail = Make.label(size: 11.5, color: Look.secondary)
    let delete = RoundButton(symbol: "xmark", help: "Remove")
    private let rule = CALayer.plain()
    var onClick: () -> Void = {}
    var selected = false { didSet { paint() } }

    init(id: String) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        rule.backgroundColor = RGB.white.cg(0.06)
        layer?.addSublayer(rule)
        delete.pointSize = 8
        delete.isHidden = true
        for view in [name, detail, delete] as [NSView] { addSubview(view) }
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { onClick() }

    override func hoverChanged() {
        Motion.fade(delete, shown: hovering)
        paint()
    }

    private func paint() {
        layer?.glide("backgroundColor", to: Look.button.cg(selected ? 1 : (hovering ? 0.45 : 0)))
    }

    override func layout() {
        super.layout()
        delete.frame = CGRect(x: bounds.width - 10 - 20, y: 15, width: 20, height: 20)
        let hasDetail = !detail.stringValue.isEmpty
        detail.isHidden = !hasDetail
        name.frame = CGRect(x: 12, y: hasDetail ? 8 : 16, width: bounds.width - 24 - 30, height: 17)
        detail.frame = CGRect(x: 12, y: 27, width: bounds.width - 24 - 30, height: 15)
        withoutAnimation { rule.frame = CGRect(x: 12, y: bounds.height - 1, width: bounds.width - 24, height: 1) }
    }
}

/// The user's own words, or their saved texts: a place to type one in, and the ones there are.
@MainActor
final class EntryPane: FlippedView {
    enum Kind {
        /// Words and names to be spelled the user's way.
        case terms
        /// Texts that are typed when their name is said.
        case snippets
    }

    let kind: Kind
    private let title: NSTextField
    private let line: NSTextField
    private let card = CardView()
    let first: FieldBox
    let second: FieldBox
    let add = PillButton("Add")
    let cancel = QuietButton("Cancel")
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let none: NSTextField
    private(set) var rows: [EntryRow] = []
    /// The one being changed, when one is.
    private(set) var editing: String?
    private var drawn = false

    init(_ kind: Kind) {
        self.kind = kind
        switch kind {
        case .terms:
            title = Make.label("Dictionary", size: 20, weight: .semibold, color: Look.text)
            line = Make.label("Names and words to spell your way, however they were heard.", size: 12.5, color: Look.secondary)
            first = FieldBox(placeholder: "Word or name")
            second = FieldBox(placeholder: "Also heard as, with commas between (optional)")
            none = Make.label("No words yet. Add a name that keeps coming out wrong.", size: 12.5, color: Look.tertiary)
        case .snippets:
            title = Make.label("Snippets", size: 20, weight: .semibold, color: Look.text)
            line = Make.label("Say a snippet's name by itself, or “insert” and its name, and its text is typed.", size: 12.5, color: Look.secondary)
            first = FieldBox(placeholder: "What you say")
            second = FieldBox(placeholder: "What is typed", lines: 3)
            none = Make.label("No snippets yet. An address or a sign-off is a good first one.", size: 12.5, color: Look.tertiary)
        }
        super.init(frame: .zero)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        scroll.automaticallyAdjustsContentInsets = false
        for view in [first, second, add, cancel] as [NSView] { card.addSubview(view) }
        for view in [title, line, card, scroll, none] as [NSView] { addSubview(view) }
        first.field.nextKeyView = second.field
        second.field.nextKeyView = first.field
        first.onReturn = { [weak self] in
            guard let self else { return }
            if self.kind == .terms { self.save() } else { self.window?.makeFirstResponder(self.second.field) }
        }
        second.onReturn = { [weak self] in self?.save() }
        add.action = { [weak self] in self?.save() }
        cancel.action = { [weak self] in self?.stopEditing() }
        cancel.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The saved text of a snippet on one line.
    static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ↵ ")
    }

    func refresh() {
        let preferences = Preferences.shared
        let entries: [(id: String, name: String, detail: String)]
        switch kind {
        case .terms:
            entries = preferences.terms.map { ($0.id, $0.write, $0.heard.isEmpty ? "" : "Also heard as \($0.heard.joined(separator: ", "))") }
        case .snippets:
            entries = preferences.snippets.map { ($0.id, $0.trigger, Self.oneLine($0.text)) }
        }
        // One that is still there keeps its row and travels to its place; a new one arrives; one that went fades.
        let moving = Motion.on && window != nil && drawn
        var old: [String: EntryRow] = [:]
        var was: [String: CGRect] = [:]
        for row in rows {
            old[row.id] = row
            was[row.id] = row.frame
        }
        rows = entries.map { entry in
            let row = old.removeValue(forKey: entry.id) ?? {
                let row = EntryRow(id: entry.id)
                row.onClick = { [weak self] in self?.edit(entry.id) }
                row.delete.action = { [weak self] in self?.remove(entry.id) }
                list.addSubview(row)
                return row
            }()
            row.name.stringValue = entry.name
            row.detail.stringValue = entry.detail
            row.selected = entry.id == editing
            row.setAccessibilityLabel(entry.detail.isEmpty ? entry.name : "\(entry.name). \(entry.detail)")
            row.needsLayout = true
            return row
        }
        let gone = !old.isEmpty
        for row in old.values {
            if moving { Motion.remove(row) } else { row.removeFromSuperview() }
        }
        if moving { Motion.fade(none, shown: rows.isEmpty, over: Motion.smooth) } else { none.isHidden = !rows.isEmpty }
        add.title = editing == nil ? "Add" : "Save"
        if moving { Motion.fade(cancel, shown: editing != nil) } else { cancel.isHidden = editing == nil }
        needsLayout = true
        drawn = true
        guard moving else { return }
        layoutSubtreeIfNeeded()
        for row in rows {
            if let old = was[row.id] {
                Motion.travel(row, from: old, after: gone ? 0.05 : 0)
            } else {
                Motion.enter(row, from: -8, after: was.isEmpty ? 0 : 0.1)
            }
        }
    }

    /// Puts one into the fields to be changed.
    func edit(_ id: String) {
        let preferences = Preferences.shared
        switch kind {
        case .terms:
            guard let term = preferences.terms.first(where: { $0.id == id }) else { return }
            first.text = term.write
            second.text = term.heard.joined(separator: ", ")
        case .snippets:
            guard let snippet = preferences.snippets.first(where: { $0.id == id }) else { return }
            first.text = snippet.trigger
            second.text = snippet.text
        }
        editing = id
        refresh()
        window?.makeFirstResponder(first.field)
    }

    func stopEditing() {
        editing = nil
        first.text = ""
        second.text = ""
        window?.makeFirstResponder(nil)
        refresh()
    }

    /// Keeps what is in the fields: a new one, or the one being changed. Returns whether there was enough to keep.
    @discardableResult
    func save() -> Bool {
        let name = Self.trimmed(first.text)
        let preferences = Preferences.shared
        switch kind {
        case .terms:
            guard !name.isEmpty else {
                Motion.refuse(first)
                return false
            }
            let heard = second.text.split(separator: ",").map { Self.trimmed(String($0)) }.filter { !$0.isEmpty }
            var terms = preferences.terms
            if let index = terms.firstIndex(where: { $0.id == editing }) ?? terms.firstIndex(where: { $0.write.caseInsensitiveCompare(name) == .orderedSame }) {
                terms[index].write = name
                terms[index].heard = heard
            } else {
                terms.insert(Term(write: name, heard: heard), at: 0)
            }
            preferences.terms = terms
        case .snippets:
            let text = second.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !text.isEmpty else {
                Motion.refuse(name.isEmpty ? first : second)
                return false
            }
            var snippets = preferences.snippets
            if let index = snippets.firstIndex(where: { $0.id == editing }) ?? snippets.firstIndex(where: { $0.trigger.caseInsensitiveCompare(name) == .orderedSame }) {
                snippets[index].trigger = name
                snippets[index].text = text
            } else {
                snippets.insert(Snippet(trigger: name, text: text), at: 0)
            }
            preferences.snippets = snippets
        }
        editing = nil
        first.text = ""
        second.text = ""
        window?.makeFirstResponder(first.field)
        NotificationCenter.default.post(name: .entriesChanged, object: nil)
        refresh()
        return true
    }

    func remove(_ id: String) {
        let preferences = Preferences.shared
        switch kind {
        case .terms: preferences.terms = preferences.terms.filter { $0.id != id }
        case .snippets: preferences.snippets = preferences.snippets.filter { $0.id != id }
        }
        if editing == id {
            editing = nil
            first.text = ""
            second.text = ""
        }
        NotificationCenter.default.post(name: .entriesChanged, object: nil)
        refresh()
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 24
        let width = bounds.width - inset * 2
        title.frame = CGRect(x: inset + 4, y: 14, width: 300, height: 26)
        line.frame = CGRect(x: inset + 5, y: 43, width: width - 10, height: 17)
        let buttons = add.fitting + (cancel.isHidden ? 0 : 8 + cancel.fitting)
        let pad: CGFloat = 12
        switch kind {
        case .terms:
            card.frame = CGRect(x: inset, y: 76, width: width, height: pad * 2 + FieldBox.height)
            let room = width - pad * 2 - buttons - 20
            let left = min((room * 0.36).rounded(), 240)
            first.frame = CGRect(x: pad, y: pad, width: left, height: FieldBox.height)
            second.frame = CGRect(x: pad + left + 10, y: pad, width: room - left, height: FieldBox.height)
        case .snippets:
            card.frame = CGRect(x: inset, y: 76, width: width, height: pad * 2 + FieldBox.height + 8 + 66)
            first.frame = CGRect(x: pad, y: pad, width: min(width - pad * 2 - buttons - 10, 320), height: FieldBox.height)
            second.frame = CGRect(x: pad, y: pad + FieldBox.height + 8, width: width - pad * 2, height: 66)
        }
        add.frame = CGRect(x: width - pad - add.fitting, y: pad + 2, width: add.fitting, height: PillButton.height)
        cancel.frame = CGRect(x: add.frame.minX - 8 - cancel.fitting, y: pad + 2, width: cancel.fitting, height: QuietButton.height)
        let top = card.frame.maxY + 14
        none.frame = CGRect(x: inset + 5, y: top + 6, width: width - 10, height: 17)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        for (index, row) in rows.enumerated() {
            row.frame = CGRect(x: inset, y: CGFloat(index) * EntryRow.height, width: width, height: EntryRow.height)
        }
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(CGFloat(rows.count) * EntryRow.height + 12, scroll.frame.height))
    }
}

/// A field that shows the shortcut and takes a new one: click it, then press the keys.
@MainActor
final class ShortcutField: NSView {
    private let label = CATextLayer()
    private let clear = RoundButton(symbol: "xmark", help: "No shortcut")
    private(set) var recording = false { didSet { redraw() } }

    static let size = CGSize(width: 140, height: 28)
    /// Which of the app's shortcuts it holds.
    enum Purpose { case dictation, fix }
    let purpose: Purpose

    init(_ purpose: Purpose = .dictation) {
        self.purpose = purpose
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = RGB.white.cg(0.1)
        label.fontSize = 13
        label.font = Look.font(13, .medium)
        label.alignmentMode = .center
        label.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(label)
        clear.pointSize = 7.5
        clear.action = { [weak self] in self?.take(nil) }
        addSubview(clear)
        setAccessibilityRole(.button)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw() }
        }
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    var shortcut: Shortcut? { purpose == .fix ? Preferences.shared.fixShortcut : Preferences.shared.shortcut }

    override func layout() {
        super.layout()
        withoutAnimation {
            label.contentsScale = dotScale
            label.frame = CGRect(x: 8, y: (bounds.height - 17) / 2 - 0.5, width: bounds.width - 16, height: 17)
        }
        clear.frame = CGRect(x: bounds.width - 6 - 16, y: (bounds.height - 16) / 2, width: 16, height: 16)
    }

    override func mouseDown(with event: NSEvent) {
        begin()
    }

    /// Starts waiting for keys. The app's own shortcut is let go meanwhile, so it can be typed again.
    func begin() {
        guard !recording else { return }
        recording = true
        Hotkeys.paused = true
        if App.scratchHome == nil { Hotkeys.release() }
        window?.makeFirstResponder(self)
    }

    func end() {
        guard recording else { return }
        recording = false
        Hotkeys.paused = false
        Hotkeys.apply()
    }

    /// Keeps a shortcut, or none, and stops waiting.
    func take(_ shortcut: Shortcut?) {
        recording = false
        Hotkeys.paused = false
        if purpose == .fix { Hotkeys.setFix(shortcut) } else { Hotkeys.set(shortcut) }
        redraw()
    }

    override func resignFirstResponder() -> Bool {
        end()
        return super.resignFirstResponder()
    }

    /// What a key does while waiting. Returns whether the key was used.
    func press(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard recording else { return false }
        if keyCode == 53 { end(); return true }
        let pressed = Shortcut(keyCode: UInt32(keyCode), modifiers: modifiers)
        if (keyCode == 51 || keyCode == 117) && pressed.modifiers.isEmpty { take(nil); return true }
        // A key by itself is something people type: it needs Command, Control or Option with it.
        guard pressed.isUsable else {
            if App.scratchHome == nil { NSSound.beep() }
            return true
        }
        take(pressed)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !press(keyCode: event.keyCode, modifiers: event.modifierFlags) { super.keyDown(with: event) }
    }

    /// Keys with Command go to the menus first: while waiting, they are taken here instead.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        return press(keyCode: event.keyCode, modifiers: event.modifierFlags)
    }

    var words: String {
        if recording { return "Press the keys" }
        return shortcut?.words ?? "None"
    }

    func redraw() {
        setAccessibilityLabel("Shortcut: \(words)")
        let taken = (purpose == .fix ? Hotkeys.fixStanding : Hotkeys.standing) == .taken
        withoutAnimation {
            label.string = words
            label.foregroundColor = (recording ? Look.accent : (shortcut == nil ? Look.tertiary : (taken ? Look.red : Look.label))).cg()
            layer?.backgroundColor = Look.well.cg()
        }
        layer?.glide("borderColor", to: recording ? Look.accent.cg() : RGB.white.cg(0.1), over: Motion.smooth)
        // While it waits for keys the words breathe, so the field is seen to be waiting.
        if recording, Motion.on {
            if label.animation(forKey: "wait") == nil {
                let wait = CABasicAnimation(keyPath: "opacity")
                wait.fromValue = 1
                wait.toValue = 0.45
                wait.duration = 0.7
                wait.autoreverses = true
                wait.repeatCount = .infinity
                wait.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                label.add(wait, forKey: "wait")
            }
        } else {
            label.removeAnimation(forKey: "wait")
        }
        Motion.fade(clear, shown: !(recording || shortcut == nil))
    }
}

/// One line of a settings card: what it is on the left, the control on the right.
final class SettingRow: FlippedView {
    let name: NSTextField
    let detail = Make.label(size: 11.5, color: Look.secondary)
    let control: NSView?
    private let rule = CALayer.plain()
    var ruled = true { didSet { rule.isHidden = !ruled } }
    /// How far along something is, from nothing to one, as a lit line along the foot of the row. Nil is no line.
    var progress: Double? { didSet { if progress != oldValue { placeBar(moving: oldValue != nil) } } }
    private let bar = CALayer.plain()

    static let height: CGFloat = 46

    init(_ title: String, detail: String = "", control: NSView? = nil) {
        name = Make.label(title, size: 13, color: Look.label)
        self.control = control
        super.init(frame: .zero)
        wantsLayer = true
        self.detail.stringValue = detail
        addSubview(name)
        addSubview(self.detail)
        if let control { addSubview(control) }
        rule.backgroundColor = RGB.white.cg(0.06)
        layer?.addSublayer(rule)
        bar.anchorPoint = .zero
        bar.cornerRadius = 1
        bar.isHidden = true
        layer?.addSublayer(bar)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func placeBar(moving: Bool) {
        let size = CGSize(width: ((bounds.width - 32) * min(max(progress ?? 0, 0), 1)).rounded(), height: 2)
        withoutAnimation {
            bar.isHidden = progress == nil
            bar.backgroundColor = Look.accent.cg()
            bar.position = CGPoint(x: 16, y: bounds.height - 2)
        }
        if moving, progress != nil {
            bar.glide("bounds", to: NSValue(rect: CGRect(origin: .zero, size: size)), over: 0.3)
        } else {
            withoutAnimation {
                bar.removeAnimation(forKey: "glide.bounds")
                bar.bounds = CGRect(origin: .zero, size: size)
            }
        }
    }

    override func layout() {
        super.layout()
        placeBar(moving: false)
        var right = bounds.width - 16
        if let control {
            let size = (control as? MenuButton).map { CGSize(width: min($0.fitting, bounds.width * 0.55), height: MenuButton.height) }
                ?? (control as? QuietButton).map { CGSize(width: $0.fitting, height: QuietButton.height) }
                ?? control.frame.size
            control.frame = CGRect(x: right - size.width, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            right = control.frame.minX - 12
        }
        let hasDetail = !detail.stringValue.isEmpty
        detail.isHidden = !hasDetail
        name.frame = CGRect(x: 16, y: hasDetail ? 7 : 14, width: max(right - 16, 40), height: 17)
        detail.frame = CGRect(x: 16, y: 25, width: max(right - 16, 40), height: 15)
        withoutAnimation { rule.frame = CGRect(x: 16, y: bounds.height - 1, width: bounds.width - 32, height: 1) }
    }
}

/// The buttons at the end of a model's row: what can be done with it now.
final class ModelButtons: FlippedView {
    let use = QuietButton("Use")
    let act = QuietButton("Download")

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: QuietButton.height))
        addSubview(use)
        addSubview(act)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(use shows: Bool, act title: String, enabled: Bool) {
        use.isHidden = !shows
        act.title = title
        act.isEnabled = enabled
        let lead = shows ? use.fitting + 8 : 0
        setFrameSize(CGSize(width: lead + act.fitting, height: QuietButton.height))
        use.frame = CGRect(x: 0, y: 0, width: use.fitting, height: QuietButton.height)
        act.frame = CGRect(x: lead, y: 0, width: act.fitting, height: QuietButton.height)
    }
}

/// The end of the microphone test's row: the dots that show what is heard while it runs, and its button.
final class MicTestControl: FlippedView {
    let meter = MeterView()
    let button = QuietButton("Test")

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: QuietButton.height))
        addSubview(meter)
        addSubview(button)
        show(running: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(running: Bool) {
        meter.isHidden = !running
        if !running { meter.rest() }
        button.title = running ? "Stop" : "Test"
        let lead = running ? meter.size.width + 12 : 0
        setFrameSize(CGSize(width: lead + button.fitting, height: QuietButton.height))
        meter.frame = CGRect(origin: CGPoint(x: 0, y: ((QuietButton.height - meter.size.height) / 2).rounded()), size: meter.size)
        button.frame = CGRect(x: lead, y: 0, width: button.fitting, height: QuietButton.height)
    }
}

/// Everything that can be chosen, in cards.
@MainActor
final class SettingsPane: FlippedView {
    private let title = Make.label("Settings", size: 20, weight: .semibold, color: Look.text)
    private let version = Make.label(size: 12.5, color: Look.secondary)
    private let scroll = NSScrollView()
    private let page = FlippedView()
    private var groups: [(heading: NSTextField, card: CardView, rows: [SettingRow], side: Int)] = []

    let hold = MenuButton("fn")
    let field = ShortcutField()
    let fixField = ShortcutField(.fix)
    private var fixRow: SettingRow?
    let engine = MenuButton("Mac's Own")
    let language = MenuButton("Mac's Language")
    let microphone = MenuButton("Mac's Choice")
    let cleans = DotSwitch(help: "Tidy what was heard")
    let commands = DotSwitch(help: "Spoken punctuation")
    let spaces = DotSwitch(help: "Space before the text")
    let keep = MenuButton("200")
    let clearAll = QuietButton("Clear History")
    let micAccess = PermissionControl(.microphone)
    let keyAccess = PermissionControl(.accessibility)
    let globe = PermissionControl(.globe)
    let bottom = DotSwitch(help: "Pill at the bottom")
    let words = DotSwitch(help: "Words as you speak")
    let login = DotSwitch(help: "Open at login")
    let updates = DotSwitch(help: "Look for updates daily")
    let check = QuietButton("Check Now")
    let intro = QuietButton("Show Again")
    let serve = DotSwitch(help: "Local server")
    let copy = MenuButton("Copy")
    let clock = QuietButton("Download")
    let tidier = QuietButton("Download")
    let rests = MenuButton("5 minutes")
    private var restsRow: SettingRow?
    private var microphoneRow: SettingRow?
    let micTest = MicTestControl()
    private var micTestRow: SettingRow?
    let polish = DotSwitch(help: "Tidy with a model")
    let tone = MenuButton("By App")
    private var toneRow: SettingRow?
    let edits = DotSwitch(help: "Speak to edit")
    private var editsRow: SettingRow?
    private var serveRow: SettingRow?
    private var copyRow: SettingRow?
    private var clockRow: SettingRow?
    private var tidierRow: SettingRow?
    private var polishRow: SettingRow?
    private var holdRow: SettingRow?
    private var engineRow: SettingRow?
    private var languageRow: SettingRow?
    private var shortcutRow: SettingRow?
    private var historyRow: SettingRow?
    private var globeRow: SettingRow?
    private var loginRow: SettingRow?
    private var colours: [Accent: Swatchlike] = [:]
    private(set) var modelRows: [Engine: SettingRow] = [:]
    private(set) var modelButtons: [Engine: ModelButtons] = [:]

    /// What the button at the end of a model's row does.
    enum ModelMove: String {
        case download = "Download"
        case stop = "Stop"
        case remove = "Remove"
        case folder = "Show Folder"
    }

    /// A round patch of one of the colours the app is lit in.
    final class Swatchlike: NSView {
        var action: (() -> Void)?
        let accent: Accent
        var isOn = false {
            didSet {
                guard isOn != oldValue else { return }
                layer?.glide("borderColor", to: isOn ? Look.text.cg() : RGB.white.cg(0), over: 0.2)
                guard isOn, Motion.on else { return }
                // The chosen colour jumps a little as it is taken.
                let pop = Motion.spring("transform.scale", stiffness: 520, damping: 18)
                pop.fromValue = 0.7
                pop.toValue = 1
                disc.add(pop, forKey: "pop")
            }
        }
        private let disc = CALayer.plain()

        init(_ accent: Accent) {
            self.accent = accent
            super.init(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
            wantsLayer = true
            layer?.addSublayer(disc)
            toolTip = accent.title
            setAccessibilityRole(.radioButton)
            setAccessibilityLabel(accent.title)
        }

        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) { action?() }
        override func accessibilityPerformPress() -> Bool { action?(); return true }

        override func layout() {
            super.layout()
            withoutAnimation {
                layer?.cornerRadius = bounds.height / 2
                layer?.borderWidth = 2
                if layer?.animation(forKey: "glide.borderColor") == nil { layer?.borderColor = isOn ? Look.text.cg() : RGB.white.cg(0) }
                disc.frame = bounds.insetBy(dx: 4, dy: 4)
                disc.cornerRadius = disc.bounds.height / 2
                disc.backgroundColor = accent.rgb.cg()
            }
        }
    }

    /// How many dictations are kept, as the button says it.
    static func keepWords(_ count: Int) -> String {
        count == 0 ? "None" : "\(count) dictations"
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = page
        scroll.automaticallyAdjustsContentInsets = false
        for view in [title, version, scroll] as [NSView] { addSubview(view) }
        version.stringValue = "\(App.name) \(App.version)"

        hold.action = { [weak self] button in
            Make.popUp(HoldKey.allCases.map { key in
                ActionItem(key.title, checked: Preferences.shared.holdKey == key) { self?.choose(key) }
            }, under: button)
        }
        let holdLine = SettingRow("Hold to dictate", control: hold)
        let shortcutLine = SettingRow("Shortcut", control: field)
        holdRow = holdLine
        shortcutRow = shortcutLine
        let fixLine = SettingRow("Fix the last dictation", control: fixField)
        fixRow = fixLine
        add("Keys", [holdLine, shortcutLine, fixLine], side: 0)

        language.action = { [weak self] button in
            Make.popUp(self?.languageItems() ?? [], under: button)
        }
        microphone.action = { [weak self] button in
            let chosen = Preferences.shared.microphone
            var items: [NSMenuItem] = [ActionItem(Mics.title(for: nil), checked: chosen == nil) {
                MicTest.shared.stop()
                Preferences.shared.microphone = nil
                self?.refresh()
            }, .separator()]
            items += Mics.all().map { mic in
                ActionItem(mic.name, checked: chosen == mic.uid) {
                    MicTest.shared.stop()
                    Preferences.shared.microphone = mic.uid
                    self?.refresh()
                }
            }
            Make.popUp(items, under: button)
        }
        engine.action = { [weak self] button in
            guard let self else { return }
            Make.popUp(self.engineItems(), under: button)
        }
        let engineLine = SettingRow("Written down by", control: engine)
        engineRow = engineLine
        let languageLine = SettingRow("Language", detail: "Written down on this Mac", control: language)
        let microphoneLine = SettingRow("Microphone", control: microphone)
        microphoneRow = microphoneLine
        languageRow = languageLine
        let micTestLine = SettingRow("Microphone test", detail: MicTest.words(.idle), control: micTest)
        micTestRow = micTestLine
        micTest.button.action = { MicTest.shared.toggle() }
        MicTest.shared.onChange = { [weak self] in self?.showMicTest() }
        MicTest.shared.onLevel = { [weak self] level in self?.micTest.meter.push(level) }
        add("Speech", [
            engineLine,
            languageLine,
            microphoneLine,
            micTestLine,
        ], side: 0)

        // The models, each with what can be done about it: got, used, stopped, removed.
        var lines: [SettingRow] = []
        for model in Engine.allCases where model != .mac {
            let buttons = ModelButtons()
            buttons.use.action = { [weak self] in self?.choose(model) }
            buttons.act.action = { [weak self] in self?.move(model) }
            let line = SettingRow(model.title, control: buttons)
            modelRows[model] = line
            modelButtons[model] = buttons
            lines.append(line)
        }
        // And the one that writes nothing down: it tidies what the others wrote.
        tidier.action = { [weak self] in self?.moveTidier() }
        let tidierLine = SettingRow(CleanupFiles.title, control: tidier)
        tidierRow = tidierLine
        lines.append(tidierLine)
        // How long they stay in memory when nothing is dictated.
        rests.action = { [weak self] button in
            Make.popUp(Rest.choices.map { seconds in
                ActionItem(Rest.words(seconds), checked: Preferences.shared.restsAfter == seconds) {
                    Preferences.shared.restsAfter = seconds
                    // Let go already, they are loaded again when they are to stay.
                    if seconds == 0 { Rest.wake() } else { Rest.used() }
                    self?.refresh()
                }
            }, under: button)
        }
        let restsLine = SettingRow("Keep in memory", detail: Rest.detail(Preferences.shared.restsAfter), control: rests)
        restsRow = restsLine
        lines.append(restsLine)
        add("Models", lines, side: 0)

        cleans.onChange = { [weak self] on in
            Preferences.shared.cleansUp = on
            self?.usePolish()
        }
        polish.onChange = { [weak self] on in
            Preferences.shared.polishes = on
            self?.usePolish()
        }
        let polishLine = SettingRow("Tidy with a model", control: polish)
        polishRow = polishLine
        tone.action = { [weak self] button in
            Make.popUp(Polish.Tone.allCases.map { tone in
                ActionItem(tone.title, checked: Preferences.shared.tone == tone) {
                    Preferences.shared.tone = tone
                    self?.refresh()
                }
            }, under: button)
        }
        let toneLine = SettingRow("Tone", control: tone)
        toneRow = toneLine
        edits.onChange = { [weak self] on in
            Preferences.shared.editsBySpeech = on
            if on { Editor.warm() }
            self?.refresh()
        }
        let editsLine = SettingRow("Speak to edit", control: edits)
        editsRow = editsLine
        commands.onChange = { Preferences.shared.obeysCommands = $0 }
        spaces.onChange = { Preferences.shared.spacesBefore = $0 }
        add("Text", [
            SettingRow("Tidy what was heard", detail: "No “um”, capitals and spaces put right", control: cleans),
            polishLine,
            toneLine,
            SettingRow("Spoken punctuation", detail: "“comma”, “new line”, “scratch that”", control: commands),
            SettingRow("Space before the text", detail: "When the cursor sits right after a word", control: spaces),
            editsLine,
        ], side: 0)

        keep.action = { [weak self] button in
            Make.popUp(Preferences.historyChoices.map { count in
                ActionItem(Self.keepWords(count), checked: Preferences.shared.historyLimit == count) {
                    Preferences.shared.historyLimit = count
                    History.shared.trim()
                    // Recordings follow: with nothing kept, their words stay only until the app is quit.
                    Recordings.shared.save()
                    NotificationCenter.default.post(name: History.changed, object: nil)
                    self?.refresh()
                }
            }, under: button)
        }
        clearAll.action = { [weak self] in
            MainWindow.shared.root.history.confirmClear()
            self?.refresh()
        }
        let space = SettingRow("On this Mac", control: clearAll)
        historyRow = space
        add("History", [SettingRow("Keep the last", detail: "Words only, no sound", control: keep), space], side: 1)

        // What macOS has been asked, and what it said. Each button asks only when pressed.
        let globeLine = SettingRow("The 🌐 key", detail: "What macOS does when it is pressed", control: globe)
        globeRow = globeLine
        add("Permissions", [
            SettingRow("Microphone", detail: "To hear you", control: micAccess),
            SettingRow("Accessibility", detail: "For the held key and for typing", control: keyAccess),
            globeLine,
        ], side: 1)
        for control in [micAccess, keyAccess, globe] { control.onChange = { [weak self] in self?.refresh() } }

        bottom.onChange = { Preferences.shared.panelAtBottom = $0 }
        words.onChange = { Preferences.shared.showsWords = $0 }
        login.onChange = { [weak self] on in
            if LoginItem.state == .needsApproval { LoginItem.openSystemSettings() } else { LoginItem.set(on) }
            self?.refresh()
        }
        updates.onChange = { Preferences.shared.checksForUpdates = $0 }
        check.action = { Updates.check(byHand: true) }
        intro.action = { MainWindow.shared.root.showIntroduction() }
        let strip = FlippedView(frame: CGRect(x: 0, y: 0, width: CGFloat(Accent.allCases.count) * 26 - 4, height: 22))
        for (index, accent) in Accent.allCases.enumerated() {
            let swatch = Swatchlike(accent)
            swatch.frame.origin = CGPoint(x: CGFloat(index) * 26, y: 0)
            swatch.action = { [weak self] in
                AppMenu.choose(accent)
                self?.refresh()
            }
            colours[accent] = swatch
            strip.addSubview(swatch)
        }
        let loginLine = SettingRow("Open at login", control: login)
        loginRow = loginLine
        add("Dotspeak", [
            SettingRow("Pill at the bottom", detail: "Off puts it under the menu bar", control: bottom),
            SettingRow("Words as you speak", detail: "A panel with the words, not the pill", control: words),
            loginLine,
            SettingRow("Colour", control: strip),
            SettingRow("Look for updates daily", control: updates),
            SettingRow("Updates", control: check),
            SettingRow("Introduction", control: intro),
        ], side: 1)

        // The door for other programs: shut until it is switched on here.
        serve.onChange = { [weak self] on in
            Preferences.shared.servesApps = on
            LocalServer.shared.apply()
            self?.refresh()
        }
        copy.action = { [weak self] button in
            guard let port = LocalServer.shared.port else { return }
            let token = LocalServer.shared.token
            var items: [NSMenuItem] = LocalServer.Handout.allCases.map { handout in
                ActionItem(handout.rawValue) { Typist.copy(handout.text(port: port, token: token)) }
            }
            items.insert(.separator(), at: 2)
            items.append(.separator())
            items.append(ActionItem("Make a New Token") {
                LocalServer.shared.renewToken()
                self?.refresh()
            })
            Make.popUp(items, under: button)
        }
        let serveLine = SettingRow("Local server", control: serve)
        let copyLine = SettingRow("Set up a tool", detail: "Address, token, ready commands", control: copy)
        clock.action = { [weak self] in self?.moveClock() }
        let clockLine = SettingRow("Word times", control: clock)
        serveRow = serveLine
        copyRow = copyLine
        clockRow = clockLine
        add("Other apps", [serveLine, copyLine, clockLine], side: 1)

        for name in [Notification.Name.shortcutsChanged, .trustChanged, History.changed, Models.changed, LocalServer.changed] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.isHidden == false { self?.refresh() } }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func add(_ heading: String, _ rows: [SettingRow], side: Int) {
        let label = Make.label(heading.uppercased(), size: 10, weight: .semibold, color: Look.tertiary)
        let card = CardView()
        rows.forEach { card.addSubview($0) }
        page.addSubview(label)
        page.addSubview(card)
        groups.append((label, card, rows, side))
    }

    func choose(_ key: HoldKey) {
        Preferences.shared.holdKey = key
        KeyWatcher.shared.forget()
        NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
        refresh()
    }

    /// The menu of what can write the words down: each model, with what choosing it does.
    func engineItems() -> [NSMenuItem] {
        let chosen = Preferences.shared.engine
        let models = Models.shared
        models.lookAgain()
        var items: [NSMenuItem] = []
        var extras: [NSMenuItem] = []
        for engine in Engine.allCases {
            if models.has(engine) {
                items.append(ActionItem(engine.title, checked: chosen == engine) { [weak self] in self?.choose(engine) })
                if engine != .mac {
                    extras.append(ActionItem("Remove \(engine.title) (\(engine.size))") { [weak self] in
                        if Preferences.shared.engine == engine { Preferences.shared.engine = .mac }
                        Models.shared.remove(engine)
                        self?.refresh()
                    })
                }
            } else if models.isFetching(engine) {
                items.append(ActionItem("\(engine.title), downloading", enabled: false) {})
                extras.append(ActionItem("Stop Downloading \(engine.title)") { Models.shared.stop(engine) })
            } else if models.canFetch(engine) {
                items.append(ActionItem("\(engine.title)… Download \(engine.size)") { [weak self] in self?.choose(engine) })
            } else {
                items.append(ActionItem("\(engine.title), not here yet", enabled: false) {})
            }
        }
        extras.append(ActionItem("Show Models Folder") { Models.shared.showFolder() })
        return items + [.separator()] + extras
    }

    /// Chooses what writes the words down. A model that is not on this Mac is fetched first and takes over
    /// when it has arrived whole.
    func choose(_ engine: Engine) {
        Models.shared.take(engine) { [weak self] in self?.refresh() }
        refresh()
    }

    /// What a model's row says and offers. `share` is how far its download has come, if one is running.
    static func modelWords(_ model: Engine, here: Bool, chosen: Bool, share: Double?, canFetch: Bool, problem: String?)
        -> (words: String, warns: Bool, move: ModelMove, enabled: Bool, canUse: Bool) {
        let languages = Words.count(model.languages?.count ?? 0, "language", "languages")
        if let share { return ("Downloading: \(Int((share * 100).rounded(.down))) % of \(model.size)", false, .stop, true, false) }
        if here { return ("\(languages) · \(chosen ? "in use" : "on this Mac")", false, .remove, true, !chosen) }
        if model.source == nil { return ("\(languages) · not published yet", false, .folder, true, false) }
        if let problem { return (problem, true, .download, canFetch, false) }
        return ("\(languages) · \(model.size)", false, .download, canFetch, false)
    }

    /// Does what the button at the end of a model's row says.
    func move(_ model: Engine) {
        let models = Models.shared
        if models.isFetching(model) {
            models.stop(model)
        } else if models.has(model) {
            if Preferences.shared.engine == model { Preferences.shared.engine = .mac }
            models.remove(model)
        } else if model.source == nil {
            models.showFolder()
        } else {
            choose(model)
        }
        refresh()
    }

    enum ClockMove: String {
        case download = "Download"
        case stop = "Stop"
        case remove = "Remove"
    }

    /// What the row about word times says and offers. Parakeet times its own words; the Transcribe models
    /// need files of their own for it. `wanted` is whether one of them is on this Mac, `share` how far the
    /// download has come if one is running. Nil when there is nothing to say: the row is not shown.
    static func clockWords(wanted: Bool, here: Bool, share: Double?, canFetch: Bool, problem: String?) -> (words: String, warns: Bool, move: ClockMove)? {
        if let share { return ("Downloading: \(Int((share * 100).rounded(.down))) % of \(WordFiles.size)", false, .stop) }
        if here { return ("The Transcribe models time each word", false, .remove) }
        guard wanted, canFetch else { return nil }
        if let problem { return (problem, true, .download) }
        return ("For the Transcribe models · \(WordFiles.size)", false, .download)
    }

    /// What the row of the model that tidies says and offers. `share` is how far its download has come, if
    /// one is running.
    static func tidierWords(here: Bool, share: Double?, loading: Bool, used: Bool, problem: String?) -> (words: String, warns: Bool, move: ClockMove) {
        let size = Extra.cleanup.size
        if let share { return ("Downloading: \(Int((share * 100).rounded(.down))) % of \(size)", false, .stop) }
        let languages = Words.count(Polish.languages.count, "language", "languages")
        if here { return (loading ? "Getting ready…" : "\(languages) · \(used ? "in use" : "on this Mac")", false, .remove) }
        if let problem { return (problem, true, .download) }
        return ("Tidies what was heard · \(size)", false, .download)
    }

    /// What the line under "Tidy with a model" says, and whether it is a warning.
    static func polishWords(here: Bool, language: String?) -> (words: String, warns: Bool) {
        guard here else { return ("Needs \(CleanupFiles.title), under Models", false) }
        if let language, language != Preferences.anyLanguage, !Polish.knows(language) { return ("Not for this language", true) }
        return ("Takes out repeats and corrections", false)
    }

    /// What the line under "Speak to edit" says, and whether it is a warning: the model that does it is
    /// macOS's own, and is there only with Apple Intelligence switched on.
    static func editWords(_ standing: Editor.Standing) -> (words: String, warns: Bool) {
        switch standing {
        case .ready: return ("Select text, then say what to change", false)
        case .off: return ("Needs Apple Intelligence switched on", true)
        case .fetching: return ("macOS is still fetching its model", true)
        case .none: return ("This Mac has no Apple Intelligence", true)
        }
    }

    /// Does what the button at the end of the tidying model's row says.
    func moveTidier() {
        let models = Models.shared
        if models.isFetching(.cleanup) {
            models.stop(.cleanup)
        } else if models.has(.cleanup) {
            models.remove(.cleanup)
        } else {
            models.fetch(.cleanup) { [weak self] _ in self?.refresh() }
        }
        refresh()
    }

    /// Loads the model that tidies when it has come into use, and lets it go when it has gone out of it.
    func usePolish() {
        if Polisher.wanted { Polisher.shared.prepare() } else { Polisher.shared.forget() }
        Rest.used()
        refresh()
    }

    /// Does what the button at the end of the word times row says.
    func moveClock() {
        let models = Models.shared
        if models.isFetchingWordFiles {
            models.stopWordFiles()
        } else if models.hasWordFiles {
            models.removeWordFiles()
        } else {
            models.fetchWordFiles { [weak self] _ in self?.refresh() }
        }
        refresh()
    }

    /// What the line under "Written down by" says, and whether it is a warning.
    static func engineWords(chosen: Engine, language: String?, fetching: (engine: Engine, share: Double)?, problem: String?) -> (words: String, warns: Bool) {
        if let fetching {
            return ("Downloading \(fetching.engine.title): \(Int((fetching.share * 100).rounded(.down))) % of \(fetching.engine.size)", false)
        }
        if let problem { return (problem, true) }
        switch chosen {
        case .mac:
            return ("macOS's own recognition", false)
        case .parakeet, .nano, .transcribe:
            if !chosen.writes(language) { return ("Not for this language: the Mac's own is used", true) }
            return (Words.count(chosen.languages?.count ?? 0, "language", "languages"), false)
        }
    }

    /// What the line under "Language" says, and whether it is a warning. Only a model can tell languages apart.
    /// What the server's row says under its name.
    static func serverWords(_ state: LocalServer.State, wanted: Bool, models: Int) -> (words: String, warns: Bool) {
        switch state {
        case .failed(let why): return (why, true)
        case .starting: return ("Starting…", false)
        case .on(let port):
            if models == 0 { return ("Download a model first", true) }
            return ("This Mac only, at 127.0.0.1:\(port)", false)
        case .off: return (wanted ? "Starting…" : "For tools and agents on this Mac", false)
        }
    }

    static func languageWords(_ language: String?, writer: Engine) -> (words: String, warns: Bool) {
        guard language == Preferences.anyLanguage else {
            let count = writer.languages?.count
            return (count.map { "\(writer.title) knows \(Words.count($0, "language", "languages"))" } ?? "Written down on this Mac", false)
        }
        if writer == .mac { return ("Needs a model: until then, the Mac's language", true) }
        return ("\(writer.title) tells which one is spoken", false)
    }

    /// The menu of languages: only those that what writes the words down knows. Telling which one is spoken
    /// is a model's to offer, and the Mac's own language is there when it is one of them.
    func languageItems() -> [NSMenuItem] {
        let chosen = Preferences.shared.language
        let writer = Preferences.shared.writer
        let any = Preferences.anyLanguage
        var items: [NSMenuItem] = []
        if writer.offers(any, mac: Listener.languages) {
            items.append(ActionItem(Listener.languageName(any), checked: chosen == any) { [weak self] in self?.choose(language: any) })
        }
        if writer.offers(nil, mac: Listener.languages) {
            items.append(ActionItem(Listener.languageName(nil), checked: chosen == nil) { [weak self] in self?.choose(language: nil) })
        }
        if !items.isEmpty { items.append(.separator()) }
        items += writer.offered(from: Listener.languages).map { id in
            ActionItem(Listener.languageName(id), checked: chosen == id) { [weak self] in self?.choose(language: id) }
        }
        return items
    }

    func choose(language id: String?) {
        Preferences.shared.language = id
        if MicPermission.state == .granted { Listener.warmUp(language: Preferences.shared.heardLanguage) }
        // A model that does not know the Mac's language can still be the one that tells.
        Scribes.shared.prepare(Scribes.current(language: id))
        Rest.used()
        refresh()
    }

    /// The microphone test as it stands: its words, and the dots while it runs.
    private func showMicTest() {
        let test = MicTest.shared
        micTestRow?.detail.stringValue = MicTest.words(test.state)
        micTest.show(running: test.isRunning)
        micTestRow?.needsLayout = true
    }

    /// Another pane is shown: nothing goes on listening behind it.
    override func viewDidHide() {
        super.viewDidHide()
        MicTest.shared.stop()
    }

    func refresh() {
        let preferences = Preferences.shared
        let key = preferences.holdKey
        hold.title = key.title
        if key == .none {
            holdRow?.detail.stringValue = "Only the shortcut dictates"
            holdRow?.detail.textColor = Look.secondary.ns()
        } else if !Trust.granted {
            holdRow?.detail.stringValue = "Needs Accessibility to be allowed"
            holdRow?.detail.textColor = Look.red.ns()
        } else {
            holdRow?.detail.stringValue = "Tap twice to go on with nothing held"
            holdRow?.detail.textColor = Look.secondary.ns()
        }
        field.redraw()
        let taken = Hotkeys.standing == .taken
        shortcutRow?.detail.stringValue = taken ? "Taken by another app" : "Needs no permission"
        shortcutRow?.detail.textColor = (taken ? Look.red : Look.secondary).ns()
        fixField.redraw()
        let fixTaken = Hotkeys.fixStanding == .taken
        let same = preferences.fixShortcut != nil && preferences.fixShortcut == preferences.shortcut
        fixRow?.detail.stringValue = fixTaken ? "Taken by another app" : (same ? "Same as the shortcut" : "Learns your changes")
        fixRow?.detail.textColor = (fixTaken || same ? Look.red : Look.secondary).ns()
        let models = Models.shared
        if !Engine.allCases.contains(where: { models.isFetching($0) }) { models.lookAgain() }
        for (model, row) in modelRows {
            let said = Self.modelWords(model, here: models.has(model), chosen: preferences.engine == model,
                                       share: models.isFetching(model) ? models.progress[model] ?? 0 : nil,
                                       canFetch: models.canFetch(model), problem: models.problems[model])
            row.detail.stringValue = said.words
            row.detail.textColor = (said.warns ? Look.red : Look.secondary).ns()
            row.progress = models.isFetching(model) ? models.progress[model] ?? 0 : nil
            modelButtons[model]?.show(use: said.canUse, act: said.move.rawValue, enabled: said.enabled)
        }
        // A model that was chosen and has since gone from this Mac leaves the work to the Mac's own.
        let chosen = models.has(preferences.engine) ? preferences.engine : .mac
        engine.title = chosen.title
        let fetching = Engine.allCases.first { models.isFetching($0) }.map { (engine: $0, share: models.progress[$0] ?? 0) }
        let problem = Engine.allCases.compactMap { models.problems[$0] }.first
        let said = Self.engineWords(chosen: chosen, language: preferences.language, fetching: fetching, problem: problem)
        engineRow?.detail.stringValue = said.words
        engineRow?.detail.textColor = (said.warns ? Look.red : Look.secondary).ns()
        language.title = Listener.languageName(preferences.language)
        let tells = Self.languageWords(preferences.language, writer: Scribes.current(language: preferences.language))
        languageRow?.detail.stringValue = tells.words
        languageRow?.detail.textColor = (tells.warns ? Look.red : Look.secondary).ns()
        microphone.title = Mics.title(for: preferences.microphone)
        showMicTest()
        microphoneRow?.detail.stringValue = Mics.words(wireless: Mics.isWireless(preferences.microphone))
        cleans.isOn = preferences.cleansUp
        commands.isOn = preferences.obeysCommands
        commands.isEnabled = preferences.cleansUp
        let tidies = models.has(.cleanup)
        let tidying = Self.tidierWords(here: tidies, share: models.isFetching(.cleanup) ? models.extraProgress[.cleanup] ?? 0 : nil,
                                       loading: Polisher.shared.isLoading, used: Polisher.wanted, problem: models.extraProblems[.cleanup])
        tidierRow?.detail.stringValue = tidying.words
        tidierRow?.detail.textColor = (tidying.warns ? Look.red : Look.secondary).ns()
        tidierRow?.progress = models.isFetching(.cleanup) ? models.extraProgress[.cleanup] ?? 0 : nil
        tidier.title = tidying.move.rawValue
        tidier.isEnabled = tidies || models.isFetching(.cleanup) || models.canFetch(.cleanup)
        rests.title = Rest.words(preferences.restsAfter)
        restsRow?.detail.stringValue = Rest.detail(preferences.restsAfter)
        restsRow?.isHidden = !tidies && !Engine.allCases.contains { $0 != .mac && models.has($0) }
        let polished = Self.polishWords(here: tidies, language: preferences.language)
        polish.isOn = tidies && preferences.polishes
        polish.isEnabled = tidies && preferences.cleansUp
        polishRow?.detail.stringValue = polished.words
        polishRow?.detail.textColor = (polished.warns ? Look.red : Look.secondary).ns()
        let editing = Self.editWords(Editor.standing)
        edits.isEnabled = !editing.warns
        edits.isOn = preferences.editsBySpeech && !editing.warns
        editsRow?.detail.stringValue = editing.words
        editsRow?.detail.textColor = (editing.warns ? Look.red : Look.secondary).ns()
        tone.title = preferences.tone.title
        tone.isEnabled = polish.isOn && polish.isEnabled
        toneRow?.detail.stringValue = tone.isEnabled ? preferences.tone.words : "For Tidy with a model"
        spaces.isOn = preferences.spacesBefore
        keep.title = Self.keepWords(preferences.historyLimit)
        let count = History.shared.entries.count
        historyRow?.name.stringValue = count == 0 ? "Nothing kept yet" : Words.count(count, "dictation", "dictations")
        clearAll.isEnabled = count > 0
        micAccess.refresh()
        keyAccess.refresh()
        globe.refresh()
        globeRow?.isHidden = key != .fn
        bottom.isOn = preferences.panelAtBottom
        words.isOn = preferences.showsWords
        let state = LoginItem.state
        login.isOn = state != .off
        loginRow?.detail.stringValue = state == .needsApproval ? "Waiting to be allowed in System Settings" : ""
        updates.isOn = preferences.checksForUpdates
        let served = Self.serverWords(LocalServer.shared.state, wanted: preferences.servesApps, models: Engine.allCases.filter { $0 != .mac && models.has($0) }.count)
        serve.isOn = preferences.servesApps
        serveRow?.detail.stringValue = served.words
        serveRow?.detail.textColor = (served.warns ? Look.red : Look.secondary).ns()
        copyRow?.isHidden = LocalServer.shared.port == nil
        let timing = Self.clockWords(wanted: Engine.allCases.contains { $0.wantsWordFiles && models.has($0) && !$0.timesWords }, here: models.hasWordFiles,
                                     share: models.isFetchingWordFiles ? models.wordsProgress ?? 0 : nil,
                                     canFetch: models.canFetchWordFiles, problem: models.wordsProblem)
        clockRow?.isHidden = timing == nil
        clockRow?.detail.stringValue = timing?.words ?? ""
        clockRow?.detail.textColor = ((timing?.warns ?? false) ? Look.red : Look.secondary).ns()
        clockRow?.progress = models.isFetchingWordFiles ? models.wordsProgress ?? 0 : nil
        clock.title = (timing?.move ?? .download).rawValue
        for (accent, swatch) in colours { swatch.isOn = preferences.accent == accent }
        groups.forEach { group in group.rows.forEach { $0.needsLayout = true } }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 24
        title.frame = CGRect(x: inset + 4, y: 14, width: 300, height: 26)
        version.frame = CGRect(x: inset + 5, y: 43, width: 300, height: 17)
        scroll.frame = CGRect(x: 0, y: 76, width: bounds.width, height: max(bounds.height - 76, 0))
        // Two columns of cards where there is room, one where there is not.
        let two = bounds.width >= 680
        let gap: CGFloat = 16
        let column = two ? ((bounds.width - inset * 2 - gap) / 2).rounded(.down) : bounds.width - inset * 2
        var heights: [CGFloat] = [0, 0]
        for group in groups {
            let side = two ? group.side : 0
            let x = inset + CGFloat(side) * (column + gap)
            var y = heights[side]
            group.heading.frame = CGRect(x: x + 6, y: y + 4, width: column - 12, height: 13)
            y += 24
            let shown = group.rows.filter { !$0.isHidden }
            let tall = CGFloat(shown.count) * SettingRow.height
            group.card.frame = CGRect(x: x, y: y, width: column, height: tall)
            for (line, row) in shown.enumerated() {
                row.frame = CGRect(x: 0, y: CGFloat(line) * SettingRow.height, width: column, height: SettingRow.height)
                row.ruled = line < shown.count - 1
            }
            heights[side] = y + tall + 22
        }
        page.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(heights.max() ?? 0, scroll.frame.height))
    }
}
