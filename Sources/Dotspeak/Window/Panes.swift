import AppKit

/// A text field that says when typing in it starts.
final class FocusField: NSTextField {
    var onFocus: () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus() }
        return took
    }
}

/// A place to type a line or a few. Its edge is brighter while it is typed in, and its cursor is lit.
final class FieldBox: FlippedView, NSTextFieldDelegate {
    let field = FocusField()
    private(set) var focused = false {
        didSet {
            guard focused != oldValue else { return }
            layer?.glide("borderColor", to: focused ? RGB.white.cg(0.34) : Look.off.cg(), over: Motion.smooth)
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
        layer?.cornerRadius = 7
        layer?.borderWidth = 1
        layer?.borderColor = Look.off.cg()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Look.font(13)
        field.textColor = Look.text.ns()
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: Look.font(13), .foregroundColor: Look.tertiary.ns()])
        field.delegate = self
        field.onFocus = { [weak self] in
            self?.focused = true
            // The cursor is a lit thing.
            DispatchQueue.main.async { MainActor.assumeIsolated { (self?.field.currentEditor() as? NSTextView)?.insertionPointColor = Look.accent.ns() } }
        }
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
        field.frame = lines > 1 ? bounds.insetBy(dx: 9, dy: 6) : CGRect(x: 9, y: ((bounds.height - 18) / 2).rounded(), width: bounds.width - 18, height: 18)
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

/// A word to click, set as small as a heading: for something a list offers that is not its point.
final class TextButton: HoverView {
    var action: (() -> Void)?
    let title: String
    private let label = Make.label(size: 11, weight: .semibold, color: Look.tertiary)

    static let height: CGFloat = 16

    init(_ title: String, action: (() -> Void)? = nil) {
        self.title = title
        self.action = action
        super.init(frame: .zero)
        label.attributedStringValue = Make.caps(title)
        addSubview(label)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The width the word needs.
    var fitting: CGFloat { ceil(label.attributedStringValue.size().width) + 8 }

    override var mouseDownCanMoveWindow: Bool { false }
    override func hoverChanged() {
        label.attributedStringValue = Make.caps(title, color: hovering ? Look.text : Look.tertiary)
        label.alignment = .right
    }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }

    override func accessibilityPerformPress() -> Bool {
        action?()
        return true
    }

    override func layout() {
        super.layout()
        label.alignment = .right
        label.frame = CGRect(x: 0, y: ((bounds.height - 14) / 2).rounded(), width: bounds.width + 2, height: 14)
    }
}

/// One dictation in the history: when, what was typed, and where it went.
@MainActor
final class HistoryRow: HoverView {
    nonisolated static let height: CGFloat = 41

    let time = Make.label(size: 12, color: Look.tertiary)
    let text = Make.label(size: 14, color: Look.text)
    let app = Make.label(size: 12, color: Look.tertiary)
    let copy = RoundButton(symbol: "doc.on.doc", help: "Copy")
    let delete = RoundButton(symbol: "trash", help: "Delete")
    private let rule = Make.rule()
    private(set) var entry: Entry?
    var onMenu: (Entry, NSEvent, NSView) -> Void = { _, _, _ in }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        app.alignment = .right
        app.wantsLayer = true
        layer?.addSublayer(rule)
        for view in [time, text, app, copy, delete] as [NSView] { addSubview(view) }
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

    /// Everything about a dictation in one line: at what time, where, how much and how long. Its day is the
    /// heading it is listed under.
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
        time.stringValue = Words.time(entry.date)
        text.stringValue = entry.text.replacingOccurrences(of: "\n\n", with: " ¶ ").replacingOccurrences(of: "\n", with: " ↵ ")
        app.stringValue = entry.copied ? (entry.app.isEmpty ? "Copied" : "\(entry.app), copied") : entry.app
        let facts = Self.facts(for: entry)
        toolTip = facts
        setAccessibilityLabel("\(entry.text). \(facts)")
    }

    override func hoverChanged() {
        Motion.fade(copy, shown: hovering)
        Motion.fade(delete, shown: hovering)
        Motion.fade(app, shown: !hovering)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let entry { onMenu(entry, event, self) }
    }

    override func layout() {
        super.layout()
        let right = bounds.width - Look.edge
        let middle = ((bounds.height - 1 - 22) / 2).rounded()
        delete.frame = CGRect(x: right - 22, y: middle, width: 22, height: 22)
        copy.frame = CGRect(x: right - 22 - 6 - 22, y: middle, width: 22, height: 22)
        let wide = min(max(ceil(app.attributedStringValue.size().width) + 4, 50), 160)
        app.frame = CGRect(x: right - wide, y: 13, width: wide, height: 15)
        time.frame = CGRect(x: Look.edge, y: 13, width: Look.column - Look.edge - 4, height: 15)
        text.frame = CGRect(x: Look.column, y: 11, width: max(right - wide - 16 - Look.column, 60), height: 18)
        withoutAnimation { rule.frame = CGRect(x: Look.column, y: bounds.height - 1, width: max(right - Look.column, 0), height: 1) }
    }
}

/// The strip at the top of the home page: how much was dictated, how fast, how much is kept, and which
/// microphone hears it.
@MainActor
final class HomeHead: FlippedView {
    let words = Readout()
    let speed = Readout()
    /// How much is kept, or that nothing is.
    let kept = Readout()
    let mic = MenuButton("Mac's Choice")
    /// Which key to hold, as the display says it, and what to do with it.
    private(set) var key = ""
    private(set) var hint = ""
    var onChange: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        mic.quiet = true
        mic.toolTip = "Microphone"
        for view in [words, speed, kept, mic] as [NSView] { addSubview(view) }
        mic.action = { [weak self] button in
            Make.popUp(SettingsPane.microphoneItems { self?.refresh() }, under: button)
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

    /// What the strip says of how much is kept: a number and its words, or words alone.
    static func kept(_ count: Int, keeps: Bool) -> (number: String, words: String) {
        if !keeps { return ("", "Nothing is kept. Settings can change that.") }
        return count == 0 ? ("", "What you dictate is kept here, on this Mac.") : ("\(count)", "kept, on this Mac only")
    }

    func refresh() {
        let how = Sidebar.howTo()
        let changed = how.dots != key
        key = how.dots
        hint = how.short
        mic.title = Mics.title(for: Preferences.shared.microphone)
        let history = History.shared
        let total = history.words
        words.set("\(total)", total == 1 ? "word" : "words")
        if let pace = history.speed { speed.set("\(pace)", "a minute") } else { speed.set("", "") }
        speed.isHidden = history.speed == nil
        words.isHidden = total == 0
        let stays = Self.kept(history.entries.count, keeps: Preferences.shared.historyLimit > 0)
        kept.set(stays.number, stays.words)
        setAccessibilityLabel("\(how.dots.capitalized) \(how.short). Microphone: \(mic.title). \(words.stringValue), \(speed.stringValue).")
        needsLayout = true
        if changed { onChange() }
    }

    override func layout() {
        super.layout()
        let wide = min(mic.fitting, bounds.width * 0.4)
        mic.frame = CGRect(x: bounds.width - wide, y: ((bounds.height - MenuButton.height) / 2).rounded(), width: wide, height: MenuButton.height)
        var x: CGFloat = 0
        let y = ((bounds.height - Readout.height) / 2).rounded()
        for readout in [words, speed, kept] where !readout.isHidden {
            let room = max(mic.frame.minX - 16 - x, 0)
            readout.frame = CGRect(x: x, y: y, width: min(readout.fitting, room), height: Readout.height)
            x += readout.fitting + 28
        }
    }
}

/// The home page: how things stand, and everything that was dictated and kept, newest first, a day at a time.
@MainActor
final class HistoryPane: Page {
    let card = HomeHead()
    /// How much is kept, as the strip says it.
    var facts: Readout { card.kept }
    let clear = TextButton("Clear")
    /// Where each dictation and each day's heading goes in the list.
    private(set) var plan = Plan()
    /// The headings that can be seen, by which day they are.
    private(set) var heads: [Int: NSTextField] = [:]

    /// A list laid out a day at a time: a heading for each day, and its rows under it.
    struct Plan: Equatable {
        var rows: [CGFloat] = []
        var days: [Day] = []
        var height: CGFloat = 0

        struct Day: Equatable {
            var y: CGFloat
            var title: String
        }

        static let heading: CGFloat = 32
        /// The room above the first heading.
        static let lead: CGFloat = 14

        init() {}

        init(_ entries: [Entry], now: Date) {
            self.init(dates: entries.map(\.date), row: HistoryRow.height, now: now)
        }

        init(dates: [Date], row: CGFloat, now: Date) {
            let calendar = Calendar.current
            var last: Date?
            for date in dates {
                let day = calendar.startOfDay(for: date)
                if day != last {
                    days.append(Day(y: height, title: Words.day(date, now: now)))
                    height += Self.heading
                    last = day
                }
                rows.append(height)
                height += row
            }
        }
    }

    private let scroll: NSScrollView
    private let list = FlippedView()
    private let none = Make.label("Nothing dictated yet", size: 20, weight: .semibold, color: Look.text)
    private let how = Make.label(size: 13, color: Look.secondary)
    /// Only the rows that can be seen exist: a long history costs nothing to open.
    private(set) var live: [Int: HistoryRow] = [:]
    /// The rows of a moment ago, by the dictation they show: one that is still there keeps its row.
    private var spare: [String: HistoryRow] = [:]
    private var wasEmpty: Bool?

    /// Debug: what counts as now, so a picture says the same on any day.
    static var now: () -> Date = { Date() }

    override var word: String { card.key }
    override var waves: Bool { true }

    override init(frame: CGRect) {
        scroll = Page.scroller(list)
        super.init(frame: frame)
        scroll.contentView.postsBoundsChangedNotifications = true
        none.alignment = .center
        how.alignment = .center
        for view in [card, scroll, none, how] as [NSView] { addSubview(view) }
        list.addSubview(clear)
        card.onChange = { [weak self] in self?.onWord() }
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
        let empty = history.entries.isEmpty
        card.refresh()
        plan = Plan(history.entries, now: Self.now())
        heads.values.forEach { $0.removeFromSuperview() }
        heads = [:]
        clear.isHidden = empty
        scroll.isHidden = empty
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
                Motion.enter(none)
                Motion.enter(how, after: 0.05)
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
                Motion.enter(row, from: row.frame.minY < Plan.heading + Plan.lead + 1 ? -8 : 0, after: 0.1)
            }
        }
    }

    /// Makes the rows that can be seen, and lets go of the ones that cannot.
    private func place() {
        let entries = History.shared.entries
        if plan.rows.count != entries.count { plan = Plan(entries, now: Self.now()) }
        let tall = HistoryRow.height
        let lead = Plan.lead
        // A little more than can be seen, so that nothing has to be made in the middle of a scroll.
        let visible = scroll.contentView.bounds.insetBy(dx: 0, dy: -2 * tall)
        func seen(_ y: CGFloat, _ height: CGFloat) -> Bool { y + lead + height > visible.minY && y + lead < visible.maxY }
        for (index, day) in plan.days.enumerated() {
            guard seen(day.y, Plan.heading) else {
                heads[index]?.removeFromSuperview()
                heads[index] = nil
                continue
            }
            let head = heads[index] ?? {
                let label = Make.heading(day.title)
                list.addSubview(label)
                heads[index] = label
                return label
            }()
            head.frame = CGRect(x: Look.edge, y: lead + day.y + 8, width: list.bounds.width - Look.edge * 2 - 80, height: 14)
        }
        clear.frame = CGRect(x: list.bounds.width - Look.edge - clear.fitting, y: lead + 7, width: clear.fitting, height: TextButton.height)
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
            row.frame = CGRect(x: 0, y: lead + plan.rows[index], width: list.bounds.width, height: tall)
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
        placeHead()
        card.frame = CGRect(x: Look.edge, y: stripTop, width: bounds.width - Look.edge * 2, height: strip)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(Plan.lead + plan.height + 16, scroll.frame.height))
        let y = max(((bounds.height - top - 60) / 2).rounded(), 12) + top
        none.frame = CGRect(x: 0, y: y, width: bounds.width, height: 26)
        how.frame = CGRect(x: 16, y: y + 32, width: bounds.width - 32, height: 18)
        if !scroll.isHidden { place() }
    }
}

/// One of the user's own words, or one saved text, in its list: what it is filed under, its name, and the rest.
@MainActor
final class EntryRow: HoverView {
    static let height: CGFloat = 41

    /// What a row says.
    struct Item: Equatable {
        var id: String
        var name: String
        var detail: String
        /// What VoiceOver says of it.
        var says: String
    }

    private var item: Item?
    var id: String { item?.id ?? "" }
    let name = Make.label(size: 14, weight: .semibold, color: Look.text)
    let detail = Make.label(size: 12, color: Look.tertiary)
    let delete = RoundButton(symbol: "xmark", help: "Remove")
    /// The first letter of a word, in dots. A saved text has a plain lamp there.
    private let letter = DotDisplayLayer()
    private let lamp = CALayer.plain()
    private let rule = Make.rule()
    var onClick: () -> Void = {}
    var selected = false { didSet { if selected != oldValue { paint() } } }
    /// What it is filed under: a letter, or nothing.
    private(set) var initial = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        letter.unlit = nil
        letter.align = .left
        letter.columns = DotFont.width
        lamp.cornerRadius = 3
        for sub in [rule, letter, lamp] as [CALayer] { layer?.addSublayer(sub) }
        detail.alignment = .right
        detail.wantsLayer = true
        delete.pointSize = 8
        delete.isHidden = true
        for view in [name, detail, delete] as [NSView] { addSubview(view) }
        setAccessibilityRole(.button)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.paint() }
        }
        paint()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { onClick() }

    func set(_ item: Item, initial: String, selected: Bool) {
        self.selected = selected
        guard item != self.item || letter.contentsScale != dotScale else { return }
        self.item = item
        name.stringValue = item.name
        detail.stringValue = item.detail
        self.initial = initial
        setAccessibilityLabel(item.says)
        needsLayout = true
    }

    override func hoverChanged() {
        Motion.fade(delete, shown: hovering)
        needsLayout = true
    }

    /// The one being changed is lit.
    private func paint() {
        withoutAnimation {
            letter.lit = selected ? Look.accent : Look.tertiary
            lamp.backgroundColor = (selected ? Look.accent : Look.off).cg()
        }
    }

    override func layout() {
        super.layout()
        let right = bounds.width - Look.edge
        delete.frame = CGRect(x: right - 20, y: 10, width: 20, height: 20)
        let end = hovering ? delete.frame.minX - 10 : right
        let nameWide = min(ceil(name.attributedStringValue.size().width) + 6, max(end - Look.column, 60))
        name.frame = CGRect(x: Look.column, y: 11, width: nameWide, height: 18)
        let from = Look.column + nameWide + 20
        detail.frame = CGRect(x: from, y: 13, width: max(end - from, 0), height: 15)
        withoutAnimation {
            let scale = dotScale
            letter.contentsScale = scale
            letter.set(initial)
            letter.isHidden = initial.isEmpty
            lamp.isHidden = !initial.isEmpty
            letter.frame = CGRect(origin: CGPoint(x: Look.edge, y: 13), size: letter.size)
            lamp.frame = CGRect(x: Look.edge, y: 17, width: 6, height: 6)
            rule.frame = CGRect(x: Look.column, y: bounds.height - 1, width: max(right - Look.column, 0), height: 1)
        }
    }
}

/// The list of the words or the saved texts. The Mac asks for more of it than is seen while there is time, so that
/// a scroll finds it there, and is told how much of that there is.
final class EntryList: FlippedView {
    var onPrepare: (CGRect) -> CGRect = { $0 }
    /// Called when an assistive app asks what is in the list.
    var onAsk: () -> Void = {}

    override func prepareContent(in rect: NSRect) {
        super.prepareContent(in: onPrepare(rect))
    }

    /// From top to bottom, whatever order the rows were made in.
    override func accessibilityChildren() -> [Any]? {
        onAsk()
        return NSAccessibility.unignoredChildren(from: subviews.filter { !$0.isHidden }.sorted { $0.frame.minY < $1.frame.minY })
    }
}

/// The user's own words, or their saved texts: a place to type one in, and the ones there are.
@MainActor
final class EntryPane: Page {
    enum Kind {
        /// Words and names to be spelled the user's way.
        case terms
        /// Texts that are typed when their name is said.
        case snippets
    }

    let kind: Kind
    private let line: NSTextField
    let first: FieldBox
    let second: FieldBox
    let add = LitButton("Add")
    let cancel = QuietButton("Cancel")
    private let scroll: NSScrollView
    private let list = EntryList()
    let none: NSTextField
    private var items: [EntryRow.Item] = []
    /// Up to this many, every row stays once it is made, so that a scroll finds them all there. With more than this,
    /// so many rows make a scroll slower than using a few of them again does.
    static let few = 300
    /// Only the rows that can be seen are made at once, by where in the list they are: a long one costs nothing to
    /// open. Those next to them follow while nothing else goes on.
    private(set) var live: [Int: EntryRow] = [:]
    /// The rows of a moment ago, by what they show, while the list is made again.
    private var spare: [String: EntryRow] = [:]
    /// Rows that went out of sight, hidden, for whatever comes into it next.
    private var idle: [EntryRow] = []
    /// Set once an assistive app has asked: from then on every row exists, so that it is told of the whole list.
    private var whole = false
    /// The room above the first row.
    private static let lead: CGFloat = 10
    /// The one being changed, when one is.
    private(set) var editing: String?
    private var drawn = false

    /// What the display says of how many there are.
    static func word(_ kind: Kind, count: Int) -> String {
        switch kind {
        case .terms: return count == 0 ? "DICTIONARY" : (count == 1 ? "1 WORD" : "\(count) WORDS")
        case .snippets: return count == 0 ? "SNIPPETS" : (count == 1 ? "1 SNIPPET" : "\(count) SNIPPETS")
        }
    }

    override var word: String {
        Self.word(kind, count: kind == .terms ? Preferences.shared.terms.count : Preferences.shared.snippets.count)
    }

    /// A saved text has room for a few lines.
    override var strip: CGFloat { kind == .terms ? 54 : 80 }

    init(_ kind: Kind) {
        self.kind = kind
        switch kind {
        case .terms:
            line = Make.label("Names and words are spelled your way, however they were heard.", size: 12, color: Look.tertiary)
            first = FieldBox(placeholder: "Word or name")
            second = FieldBox(placeholder: "Also heard as, with commas between (optional)")
            none = Make.label("No words yet. Add a name that keeps coming out wrong.", size: 13, color: Look.secondary)
        case .snippets:
            line = Make.label("Say a snippet's name by itself, or “insert” and its name, and its text is typed.", size: 12, color: Look.tertiary)
            first = FieldBox(placeholder: "What you say")
            second = FieldBox(placeholder: "What is typed", lines: 3)
            none = Make.label("No snippets yet. An address or a sign-off is a good first one.", size: 13, color: Look.secondary)
        }
        scroll = Page.scroller(list)
        super.init(frame: .zero)
        scroll.contentView.postsBoundsChangedNotifications = true
        list.addSubview(line)
        list.onPrepare = { [weak self] in self?.prepare($0) ?? $0 }
        list.onAsk = { [weak self] in
            guard let self, !self.whole else { return }
            self.whole = true
            self.place()
        }
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
        // Nothing comes between a key and its letter.
        for box in [first, second] { box.onChange = { [weak self] in self?.makeRest() } }
        for view in [first, second, add, cancel, scroll, none] as [NSView] { addSubview(view) }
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
        let old = items
        switch kind {
        case .terms:
            items = preferences.terms.map { term in
                let heard = term.heard.joined(separator: ", ")
                return EntryRow.Item(id: term.id, name: term.write, detail: heard, says: heard.isEmpty ? term.write : "\(term.write). Also heard as \(heard)")
            }
        case .snippets:
            items = preferences.snippets.map { EntryRow.Item(id: $0.id, name: $0.trigger, detail: Self.oneLine($0.text), says: "\($0.trigger). \($0.text)") }
        }
        // One that is still there keeps its row and travels to its place; a new one arrives; one that went fades.
        let moving = Motion.on && window != nil && drawn
        var was: [String: CGRect] = [:]
        for row in live.values {
            spare.updateValue(row, forKey: row.id)?.removeFromSuperview()
            was[row.id] = row.frame
        }
        live = [:]
        if moving { Motion.fade(none, shown: items.isEmpty, over: Motion.smooth) } else { none.isHidden = !items.isEmpty }
        add.title = editing == nil ? "Add" : "Save"
        if moving { Motion.fade(cancel, shown: editing != nil) } else { cancel.isHidden = editing == nil }
        needsLayout = true
        drawn = true
        onWord()
        layoutSubtreeIfNeeded()
        for (id, row) in spare {
            if let index = items.firstIndex(where: { $0.id == id }) {
                // Still there, and out of sight now: it is seen to go, and put aside later.
                guard moving else { rest(row); continue }
                show(row, at: index)
            } else if moving {
                Motion.remove(row)
            } else {
                row.removeFromSuperview()
            }
        }
        spare = [:]
        guard moving else { return }
        let places = Dictionary(old.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let gone = !Set(places.keys).subtracting(items.map(\.id)).isEmpty
        for row in live.values {
            if let index = places[row.id] {
                // Where it was, also when that was too far off to be seen.
                let from = was[row.id] ?? CGRect(x: 0, y: Self.lead + CGFloat(index) * EntryRow.height, width: row.frame.width, height: EntryRow.height)
                Motion.travel(row, from: from, after: gone ? 0.05 : 0)
            } else {
                Motion.enter(row, from: -8, after: old.isEmpty ? 0 : 0.1)
            }
        }
    }

    /// How far above and below what is seen rows are kept, and made while nothing else goes on.
    private var reach: CGFloat { items.count <= Self.few ? list.bounds.height : scroll.contentView.bounds.height }

    /// Which rows lie in a part of the list.
    private func places(in area: CGRect) -> Range<Int> {
        guard !whole else { return items.indices }
        let from = min(max(Int(((area.minY - Self.lead) / EntryRow.height).rounded(.down)), 0), items.count)
        return from..<min(max(Int(((area.maxY - Self.lead) / EntryRow.height).rounded(.up)), from), items.count)
    }

    /// Makes ready some of what the Mac asks for: a few rows at a time, which nobody notices.
    private func prepare(_ wanted: CGRect) -> CGRect {
        let seen = scroll.contentView.bounds
        let ready = list.preparedContentRect.intersects(seen) ? list.preparedContentRect.union(seen) : seen
        let next = wanted.intersection(ready.insetBy(dx: 0, dy: -4 * EntryRow.height)).intersection(seen.insetBy(dx: 0, dy: -reach)).union(seen)
        place(in: next)
        return next
    }

    /// Makes the rows that can be seen, or are about to be, and puts aside the ones far from there.
    private func place(in coming: CGRect? = nil) {
        // A little more than can be seen, and all that was made ready round it.
        var area = scroll.contentView.bounds.insetBy(dx: 0, dy: -2 * EntryRow.height)
        let near = area.insetBy(dx: 0, dy: -reach)
        let ready = coming ?? list.preparedContentRect
        if ready.intersects(area) { area = area.union(ready) }
        let (seen, kept) = (places(in: area), places(in: near.union(area)))
        for (index, row) in live where !kept.contains(index) {
            // One on its way out of sight gets there first.
            guard row.layer?.animation(forKey: "carry.position") == nil else { continue }
            live[index] = nil
            rest(row)
        }
        for index in kept {
            let row = live[index] ?? spare.removeValue(forKey: items[index].id)
            guard row != nil || seen.contains(index) else { continue }
            show(row ?? idle.popLast() ?? make(), at: index)
        }
    }

    private func scrolled() {
        // With every row there, there is nothing to do.
        guard live.count < items.count else { return }
        place()
        makeRest()
    }

    /// Goes on with the rows that are still to be made once the page has been left alone for a moment: not while it is
    /// scrolled, resized or typed in.
    private func makeRest(after seconds: TimeInterval = 0.1) {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(makeNext), object: nil)
        guard live.count < items.count else { return }
        perform(#selector(makeNext), with: nil, afterDelay: seconds, inModes: [.default])
    }

    /// Makes one of the rows next to the ones that are there, the nearest first, and then the next: one at a time, so
    /// that whatever else comes up does not wait.
    @objc private func makeNext() {
        guard !isHidden, window?.isVisible == true else { return }
        let seen = scroll.contentView.bounds
        let middle = Int((seen.midY - Self.lead) / EntryRow.height)
        let missing = places(in: seen.insetBy(dx: 0, dy: -reach)).filter { live[$0] == nil }
        guard let next = missing.min(by: { abs($0 - middle) < abs($1 - middle) }) else { return }
        let row = idle.popLast() ?? make()
        show(row, at: next)
        // Drawn now, and not when it comes into sight.
        row.layoutSubtreeIfNeeded()
        row.displayIfNeeded()
        makeRest(after: 0)
    }

    private func show(_ row: EntryRow, at index: Int) {
        row.frame = CGRect(x: 0, y: Self.lead + CGFloat(index) * EntryRow.height, width: list.bounds.width, height: EntryRow.height)
        guard live[index] == nil else { return }
        live[index] = row
        let item = items[index]
        // A word is filed under its first letter, when the dots have one for it.
        let letter = kind == .terms ? String(item.name.prefix(1)).uppercased() : ""
        let known = letter.first.map { DotFont.rows($0) != DotFont.rows(" ") } == true
        row.set(item, initial: known ? letter : (kind == .terms ? "·" : ""), selected: item.id == editing)
        row.isHidden = false
    }

    /// Puts a row that went out of sight aside. One the pointer is on is let go of.
    private func rest(_ row: EntryRow) {
        guard !row.hovering else { return row.removeFromSuperview() }
        row.layer?.removeAllAnimations()
        row.isHidden = true
        idle.append(row)
    }

    private func make() -> EntryRow {
        let row = EntryRow()
        row.onClick = { [weak self, weak row] in if let row { self?.edit(row.id) } }
        row.delete.action = { [weak self, weak row] in if let row { self?.remove(row.id) } }
        list.addSubview(row)
        return row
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
        placeHead()
        let left = Look.edge
        let right = bounds.width - Look.edge
        let y = stripTop + 12
        let addWide = max(add.fitting, 72)
        add.frame = CGRect(x: right - addWide, y: y + 1, width: addWide, height: LitButton.height)
        cancel.frame = CGRect(x: add.frame.minX - 8 - cancel.fitting, y: y + 1, width: cancel.fitting, height: QuietButton.height)
        let end = (cancel.isHidden ? add.frame.minX : cancel.frame.minX) - 8
        let firstWide = min(max((end - left) * 0.32, 130), 196)
        first.frame = CGRect(x: left, y: y, width: firstWide, height: FieldBox.height)
        let from = first.frame.maxX + 8
        second.frame = CGRect(x: from, y: y, width: max(end - from, 60), height: kind == .terms ? FieldBox.height : strip - 24)
        none.frame = CGRect(x: Look.column, y: top + 24, width: max(right - Look.column, 0), height: 18)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        let under = Self.lead + CGFloat(items.count) * EntryRow.height
        // How they are used, under the last of them.
        line.frame = CGRect(x: Look.column, y: items.isEmpty ? 52 : under + 14, width: max(right - Look.column, 0), height: 16)
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(under + 46, scroll.frame.height))
        place()
        makeRest()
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
        layer?.cornerRadius = 7
        layer?.borderWidth = 1
        layer?.borderColor = Look.off.cg()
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
            label.foregroundColor = (recording ? Look.secondary : (shortcut == nil ? Look.tertiary : (taken ? Look.red : Look.text))).cg()
            layer?.backgroundColor = Look.well.cg()
        }
        layer?.glide("borderColor", to: recording ? RGB.white.cg(0.34) : Look.off.cg(), over: Motion.smooth)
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

/// One line of Settings: what it is, a few words about it, and the control at the end.
final class SettingRow: FlippedView {
    let name: NSTextField
    let detail = Make.label(size: 12, color: Look.tertiary)
    let control: NSView?
    private let rule = Make.rule()
    /// How far along something is, from nothing to one, as a bar of dots and a number before the control.
    /// Nil is no bar.
    var progress: Double? { didSet { if progress != oldValue { showProgress() } } }
    private let bar = DotBar()
    private let percent = DotDisplayLayer()
    /// A lamp where the row begins: 1 lit, a half arriving, 0 dark. Nil is no lamp.
    var lit: Double? { didSet { if lit != oldValue { paint() } } }
    private let lamp = CALayer.plain()
    /// In a narrow window the few words go under the name, and the row is taller.
    var stacked = false { didSet { if stacked != oldValue { needsLayout = true } } }

    static let height: CGFloat = 41
    /// How far from the name the few words about it begin.
    static let aside: CGFloat = 190

    var height: CGFloat { stacked && !detail.stringValue.isEmpty ? 56 : Self.height }

    init(_ title: String, detail: String = "", control: NSView? = nil) {
        name = Make.label(title, size: 14, color: Look.text)
        self.control = control
        super.init(frame: .zero)
        wantsLayer = true
        self.detail.stringValue = detail
        addSubview(name)
        addSubview(self.detail)
        if let control { addSubview(control) }
        bar.isHidden = true
        addSubview(bar)
        percent.unlit = nil
        percent.align = .right
        percent.columns = DotFont.columns("100%")
        percent.pitch = 3
        percent.isHidden = true
        lamp.cornerRadius = 3
        lamp.isHidden = true
        for sub in [rule, lamp, percent] as [CALayer] { layer?.addSublayer(sub) }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.paint() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func showProgress() {
        bar.isHidden = progress == nil
        percent.isHidden = progress == nil
        if let progress {
            bar.share = progress
            percent.lit = Look.accent
            percent.set(ModelIntroRow.percent(progress))
        }
        needsLayout = true
    }

    private func paint() {
        withoutAnimation {
            lamp.isHidden = lit == nil
            let share = lit ?? 0
            lamp.backgroundColor = share > 0 ? Look.accent.cg(share >= 1 ? 1 : 0.45) : Look.off.cg()
            percent.lit = Look.accent
        }
    }

    override func layout() {
        super.layout()
        let right = bounds.width - Look.edge
        let middle = (bounds.height - 1) / 2
        var end = right
        if let control {
            let size = (control as? MenuButton).map { CGSize(width: min($0.fitting, bounds.width * 0.42), height: MenuButton.height) }
                ?? (control as? QuietButton).map { CGSize(width: $0.fitting, height: QuietButton.height) }
                ?? control.frame.size
            control.frame = CGRect(x: end - size.width, y: (middle - size.height / 2).rounded(), width: size.width, height: size.height)
            end = control.frame.minX - 14
        }
        if progress != nil {
            withoutAnimation {
                percent.contentsScale = dotScale
                percent.frame = CGRect(x: end - percent.size.width, y: (middle - percent.size.height / 2).rounded(), width: percent.size.width, height: percent.size.height)
            }
            end = percent.frame.minX - 8
            bar.frame = CGRect(origin: CGPoint(x: end - DotBar.size.width, y: (middle - DotBar.size.height / 2).rounded()), size: DotBar.size)
            end = bar.frame.minX - 14
        }
        let hasDetail = !detail.stringValue.isEmpty
        let under = stacked && hasDetail
        detail.isHidden = !hasDetail
        let room = max(end - Look.column, 40)
        let nameWide = min(ceil(name.attributedStringValue.size().width) + 4, room)
        // The few words begin in a column of their own, unless the name is longer than that.
        let aside = max(Self.aside, nameWide + 16)
        name.frame = CGRect(x: Look.column, y: under ? 9 : 11, width: nameWide, height: 18)
        detail.frame = under ? CGRect(x: Look.column, y: 30, width: room, height: 15) : CGRect(x: Look.column + aside, y: 13, width: max(room - aside, 0), height: 15)
        withoutAnimation {
            lamp.frame = CGRect(x: Look.edge, y: (under ? 9 : 11) + 6, width: 6, height: 6)
            rule.frame = CGRect(x: Look.column, y: bounds.height - 1, width: max(right - Look.column, 0), height: 1)
        }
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
        meter.listens = running
        if !running { meter.rest() }
        button.title = running ? "Stop" : "Test"
        let lead = running ? meter.size.width + 12 : 0
        setFrameSize(CGSize(width: lead + button.fitting, height: QuietButton.height))
        meter.frame = CGRect(origin: CGPoint(x: 0, y: ((QuietButton.height - meter.size.height) / 2).rounded()), size: meter.size)
        button.frame = CGRect(x: lead, y: 0, width: button.fitting, height: QuietButton.height)
    }
}

/// Everything that can be chosen: one column of rows, a group under each heading.
@MainActor
/// One part of a page, named in the strip under the display: a lamp and a word.
final class TabItem: HoverView {
    let title: String
    private let lamp = CALayer.plain()
    private let label = Make.label(size: 11, weight: .semibold, color: Look.tertiary)
    var onClick: () -> Void = {}
    var selected = false { didSet { if selected != oldValue { redraw() } } }

    static let height: CGFloat = 26
    /// Room on either side of the word, so there is more to click than the word.
    static let side: CGFloat = 10
    /// Where the lamp's middle is, from the item's left.
    static let lampX: CGFloat = side + 3

    init(_ title: String) {
        self.title = title
        super.init(frame: .zero)
        wantsLayer = true
        lamp.cornerRadius = 3
        lamp.backgroundColor = Look.off.cg()
        layer?.addSublayer(lamp)
        addSubview(label)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The width the lamp and the word need.
    var fitting: CGFloat { Self.side * 2 + 14 + ceil(Make.caps(title).size().width) }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func hoverChanged() { redraw() }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }

    override func layout() {
        super.layout()
        withoutAnimation { lamp.frame = CGRect(x: Self.lampX - 3, y: (bounds.height / 2).rounded() - 3, width: 6, height: 6) }
        label.frame = CGRect(x: Self.side + 14, y: ((bounds.height - 14) / 2).rounded(), width: bounds.width - Self.side - 12, height: 14)
    }

    func redraw() {
        label.attributedStringValue = Make.caps(title, color: selected || hovering ? Look.text : Look.tertiary)
    }
}

/// The parts of a page side by side, as the side bar has the pages: the one that is chosen has the light in
/// its lamp, and the light travels there from the one before.
final class Tabs: FlippedView {
    let items: [TabItem]
    var onChoose: (Int) -> Void = { _ in }
    private let chosen = CALayer.plain()
    private final class Above: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var isFlipped: Bool { true }
    }
    private let above = Above()

    init(_ titles: [String]) {
        items = titles.map { TabItem($0) }
        super.init(frame: .zero)
        chosen.cornerRadius = 3
        chosen.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
        for (index, item) in items.enumerated() {
            item.onClick = { [weak self] in self?.onChoose(index) }
            item.selected = index == 0
            addSubview(item)
        }
        above.wantsLayer = true
        above.layer?.addSublayer(chosen)
        addSubview(above)
    }

    required init?(coder: NSCoder) { fatalError() }

    var selected = 0 {
        didSet {
            for (index, item) in items.enumerated() { item.selected = index == selected }
            if selected != oldValue { mark(moving: true) }
        }
    }

    /// The width all of them need, the room at both ends counted.
    var fitting: CGFloat { items.reduce(0) { $0 + $1.fitting } }

    private func mark(moving: Bool) {
        withoutAnimation { chosen.backgroundColor = Look.accent.cg() }
        guard items.indices.contains(selected), items[selected].frame.width > 0 else { return }
        let item = items[selected]
        let place = CGPoint(x: item.frame.minX + TabItem.lampX, y: item.frame.midY.rounded())
        if moving, Motion.on {
            chosen.settle("position", to: NSValue(point: place), stiffness: 560, damping: 36)
        } else if chosen.position != place {
            withoutAnimation {
                chosen.removeAnimation(forKey: "settle.position")
                chosen.position = place
            }
        }
    }

    /// The colour the dots are lit in has changed.
    func relight() { withoutAnimation { chosen.backgroundColor = Look.accent.cg() } }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for item in items {
            item.frame = CGRect(x: x, y: 0, width: item.fitting, height: bounds.height)
            x += item.fitting
        }
        above.frame = bounds
        mark(moving: false)
    }
}

final class SettingsPane: Page {
    /// The parts Settings is in. One is shown at a time, so no part is longer than the window.
    enum Tab: Int, CaseIterable {
        case general, speech, models, text, privacy, app

        var title: String {
            switch self {
            case .general: return "General"
            case .speech: return "Speech"
            case .models: return "Models"
            case .text: return "Text"
            case .privacy: return "Privacy"
            case .app: return "App"
            }
        }
    }

    let tabs = Tabs(Tab.allCases.map(\.title))
    /// The version, at the strip's right where there is room for it.
    let version = Make.label(size: 12, color: Look.tertiary)
    private let scroll: NSScrollView
    private let page = FlippedView()
    /// One sheet for each part, with its rows on it.
    private var sheets: [Tab: FlippedView] = [:]
    private var groups: [(tab: Tab, heading: NSTextField, rows: [SettingRow])] = []
    /// The part that is shown.
    private(set) var tab: Tab = .general
    private var updatesRow: SettingRow?

    override var word: String { "SETTINGS" }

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

    /// The menu of microphones. `done` is called when one was chosen.
    static func microphoneItems(_ done: @escaping () -> Void) -> [NSMenuItem] {
        let chosen = Preferences.shared.microphone
        let choose: (String?) -> Void = { uid in
            MicTest.shared.stop()
            Preferences.shared.microphone = uid
            done()
        }
        return [ActionItem(Mics.title(for: nil), checked: chosen == nil) { choose(nil) }, .separator()]
            + Mics.all().map { mic in ActionItem(mic.name, checked: chosen == mic.uid) { choose(mic.uid) } }
    }

    /// What the strip says about new versions: only what is known.
    static func updateWords(waiting: String?, current: Bool) -> String {
        if let waiting { return "Version \(waiting) is ready" }
        return current ? "Up to date" : ""
    }

    override init(frame: CGRect) {
        scroll = Page.scroller(page)
        super.init(frame: frame)
        version.alignment = .right
        for view in [tabs, version, scroll] as [NSView] { addSubview(view) }
        version.stringValue = "\(App.name) \(App.version)"
        for tab in Tab.allCases {
            let sheet = FlippedView()
            sheet.isHidden = tab != self.tab
            sheets[tab] = sheet
            page.addSubview(sheet)
        }
        tabs.onChoose = { [weak self] index in
            if let tab = Tab(rawValue: index) { self?.go(to: tab) }
        }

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
        add(.general, "Keys", [holdLine, shortcutLine, fixLine])

        language.action = { [weak self] button in
            Make.popUp(self?.languageItems() ?? [], under: button)
        }
        microphone.action = { [weak self] button in
            Make.popUp(Self.microphoneItems { self?.refresh() }, under: button)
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
        MicTest.shared.onLevel = { [weak self] level in self?.micTest.meter.hear([level], each: 0.06) }
        add(.speech, "Speech", [
            engineLine,
            languageLine,
            microphoneLine,
            micTestLine,
        ])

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
                    if seconds <= 0 { Rest.wake() } else { Rest.used() }
                    self?.refresh()
                }
            }, under: button)
        }
        // What times each word of the Transcribe models: a download as well, offered once one of them is here.
        clock.action = { [weak self] in self?.moveClock() }
        let clockLine = SettingRow("Word times", control: clock)
        clockRow = clockLine
        lines.append(clockLine)
        let restsLine = SettingRow("Keep in memory", detail: Rest.detail(Preferences.shared.restsAfter), control: rests)
        restsRow = restsLine
        lines.append(restsLine)
        add(.models, "Models", lines)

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
        add(.text, "Text", [
            SettingRow("Tidy what was heard", detail: "No “um”, capitals and spaces put right", control: cleans),
            polishLine,
            toneLine,
            SettingRow("Spoken punctuation", detail: "“comma”, “new line”, “scratch that”", control: commands),
            SettingRow("Space before the text", detail: "When the cursor sits right after a word", control: spaces),
            editsLine,
        ])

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
        add(.privacy, "History", [SettingRow("Keep the last", detail: "Words only, no sound", control: keep), space])

        // What macOS has been asked, and what it said. Each button asks only when pressed.
        let globeLine = SettingRow("The 🌐 key", detail: "What macOS does when it is pressed", control: globe)
        globeRow = globeLine
        add(.privacy, "Permissions", [
            SettingRow("Microphone", detail: "To hear you", control: micAccess),
            SettingRow("Accessibility", detail: "For the held key and for typing", control: keyAccess),
            globeLine,
        ])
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
        add(.general, "Look", [
            SettingRow("Pill at the bottom", detail: "Off puts it under the menu bar", control: bottom),
            SettingRow("Words as you speak", detail: "A panel with the words, not the pill", control: words),
            SettingRow("Colour", control: strip),
        ])
        let updatesLine = SettingRow("Updates", detail: version.stringValue, control: check)
        updatesRow = updatesLine
        add(.app, App.name, [
            loginLine,
            SettingRow("Look for updates daily", control: updates),
            updatesLine,
            SettingRow("Introduction", control: intro),
        ])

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
        serveRow = serveLine
        copyRow = copyLine
        add(.app, "Other apps", [serveLine, copyLine])

        for name in [Notification.Name.shortcutsChanged, .trustChanged, History.changed, Models.changed, LocalServer.changed] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.isHidden == false { self?.refresh() } }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func add(_ tab: Tab, _ heading: String, _ rows: [SettingRow]) {
        let label = Make.heading(heading)
        rows.forEach { sheets[tab]?.addSubview($0) }
        sheets[tab]?.addSubview(label)
        groups.append((tab, label, rows))
    }

    /// Shows one part, from its top.
    func go(to tab: Tab) {
        guard tab != self.tab else { return }
        // The microphone test is on one part only: nothing goes on listening behind another.
        if self.tab == .speech { MicTest.shared.stop() }
        self.tab = tab
        tabs.selected = tab.rawValue
        for (other, sheet) in sheets { sheet.isHidden = other != tab }
        needsLayout = true
        layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// How tall a part is, with the rows it has now.
    func height(of tab: Tab) -> CGFloat { sheets[tab]?.frame.height ?? 0 }

    /// The part a row is on.
    func tab(of row: SettingRow?) -> Tab? {
        groups.first { group in group.rows.contains { $0 === row } }?.tab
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
            holdRow?.detail.textColor = Look.tertiary.ns()
        } else if !Trust.granted {
            holdRow?.detail.stringValue = "Needs Accessibility to be allowed"
            holdRow?.detail.textColor = Look.red.ns()
        } else {
            holdRow?.detail.stringValue = "Tap twice to go on with nothing held"
            holdRow?.detail.textColor = Look.tertiary.ns()
        }
        field.redraw()
        let taken = Hotkeys.standing == .taken
        shortcutRow?.detail.stringValue = taken ? "Taken by another app" : "Needs no permission"
        shortcutRow?.detail.textColor = (taken ? Look.red : Look.tertiary).ns()
        fixField.redraw()
        let fixTaken = Hotkeys.fixStanding == .taken
        let same = preferences.fixShortcut != nil && preferences.fixShortcut == preferences.shortcut
        fixRow?.detail.stringValue = fixTaken ? "Taken by another app" : (same ? "Same as the shortcut" : "Learns your changes")
        fixRow?.detail.textColor = (fixTaken || same ? Look.red : Look.tertiary).ns()
        let models = Models.shared
        if !Engine.allCases.contains(where: { models.isFetching($0) }) { models.lookAgain() }
        for (model, row) in modelRows {
            let said = Self.modelWords(model, here: models.has(model), chosen: preferences.engine == model,
                                       share: models.isFetching(model) ? models.progress[model] ?? 0 : nil,
                                       canFetch: models.canFetch(model), problem: models.problems[model])
            row.detail.stringValue = said.words
            row.detail.textColor = (said.warns ? Look.red : Look.tertiary).ns()
            row.progress = models.isFetching(model) ? models.progress[model] ?? 0 : nil
            row.lit = models.isFetching(model) ? 0.5 : (models.has(model) && preferences.engine == model ? 1 : 0)
            modelButtons[model]?.show(use: said.canUse, act: said.move.rawValue, enabled: said.enabled)
        }
        // A model that was chosen and has since gone from this Mac leaves the work to the Mac's own.
        let chosen = models.has(preferences.engine) ? preferences.engine : .mac
        engine.title = chosen.title
        let fetching = Engine.allCases.first { models.isFetching($0) }.map { (engine: $0, share: models.progress[$0] ?? 0) }
        let problem = Engine.allCases.compactMap { models.problems[$0] }.first
        let said = Self.engineWords(chosen: chosen, language: preferences.language, fetching: fetching, problem: problem)
        engineRow?.detail.stringValue = said.words
        engineRow?.detail.textColor = (said.warns ? Look.red : Look.tertiary).ns()
        language.title = Listener.languageName(preferences.language)
        let tells = Self.languageWords(preferences.language, writer: Scribes.current(language: preferences.language))
        languageRow?.detail.stringValue = tells.words
        languageRow?.detail.textColor = (tells.warns ? Look.red : Look.tertiary).ns()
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
        tidierRow?.detail.textColor = (tidying.warns ? Look.red : Look.tertiary).ns()
        tidierRow?.progress = models.isFetching(.cleanup) ? models.extraProgress[.cleanup] ?? 0 : nil
        tidierRow?.lit = models.isFetching(.cleanup) ? 0.5 : (tidies && Polisher.wanted ? 1 : 0)
        tidier.title = tidying.move.rawValue
        tidier.isEnabled = tidies || models.isFetching(.cleanup) || models.canFetch(.cleanup)
        rests.title = Rest.words(preferences.restsAfter)
        restsRow?.detail.stringValue = Rest.detail(preferences.restsAfter)
        restsRow?.isHidden = !tidies && !Engine.allCases.contains { $0 != .mac && models.has($0) }
        let polished = Self.polishWords(here: tidies, language: preferences.language)
        polish.isOn = tidies && preferences.polishes
        polish.isEnabled = tidies && preferences.cleansUp
        polishRow?.detail.stringValue = polished.words
        polishRow?.detail.textColor = (polished.warns ? Look.red : Look.tertiary).ns()
        let editing = Self.editWords(Editor.standing)
        edits.isEnabled = !editing.warns
        edits.isOn = preferences.editsBySpeech && !editing.warns
        editsRow?.detail.stringValue = editing.words
        editsRow?.detail.textColor = (editing.warns ? Look.red : Look.tertiary).ns()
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
        serveRow?.detail.textColor = (served.warns ? Look.red : Look.tertiary).ns()
        copyRow?.isHidden = LocalServer.shared.port == nil
        let timing = Self.clockWords(wanted: Engine.allCases.contains { $0.wantsWordFiles && models.has($0) && !$0.timesWords }, here: models.hasWordFiles,
                                     share: models.isFetchingWordFiles ? models.wordsProgress ?? 0 : nil,
                                     canFetch: models.canFetchWordFiles, problem: models.wordsProblem)
        clockRow?.isHidden = timing == nil
        clockRow?.detail.stringValue = timing?.words ?? ""
        clockRow?.detail.textColor = ((timing?.warns ?? false) ? Look.red : Look.tertiary).ns()
        clockRow?.progress = models.isFetchingWordFiles ? models.wordsProgress ?? 0 : nil
        clock.title = (timing?.move ?? .download).rawValue
        for (accent, swatch) in colours { swatch.isOn = preferences.accent == accent }
        let newest = Self.updateWords(waiting: Updates.waitingVersion, current: Updates.model.phase == .current)
        updatesRow?.detail.stringValue = newest.isEmpty ? version.stringValue : "\(version.stringValue) · \(newest)"
        tabs.relight()
        groups.forEach { group in group.rows.forEach { $0.needsLayout = true } }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        placeHead()
        let right = bounds.width - Look.edge
        // The first lamp stands where the lamps of the rows do.
        let wide = tabs.fitting
        tabs.frame = CGRect(x: Look.edge - TabItem.side, y: inStrip(TabItem.height), width: wide, height: TabItem.height)
        // The version only where it does not crowd them.
        let after = tabs.frame.maxX + 16
        let needs = ceil(version.attributedStringValue.size().width) + 6
        version.isHidden = right - after < needs
        version.frame = CGRect(x: right - needs, y: inStrip(16), width: needs, height: 16)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        // One column. Where there is little room the few words about a row go under its name.
        let stacked = bounds.width < 640
        var tall: CGFloat = 0
        for tab in Tab.allCases {
            let parts = groups.filter { $0.tab == tab }
            var y = HistoryPane.Plan.lead
            for group in parts {
                let shown = group.rows.filter { !$0.isHidden }
                // A part that is one group needs no heading: its name is the lit one above.
                let headed = parts.count > 1 && !shown.isEmpty
                group.heading.isHidden = !headed
                guard !shown.isEmpty else { continue }
                if headed {
                    group.heading.frame = CGRect(x: Look.edge, y: y + 7, width: bounds.width - Look.edge * 2, height: 14)
                    y += 28
                }
                for row in shown {
                    row.stacked = stacked
                    row.frame = CGRect(x: 0, y: y, width: bounds.width, height: row.height)
                    y += row.height
                }
                y += 4
            }
            sheets[tab]?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: y + 20)
            if tab == self.tab { tall = y + 20 }
        }
        page.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(tall, scroll.frame.height))
    }
}
