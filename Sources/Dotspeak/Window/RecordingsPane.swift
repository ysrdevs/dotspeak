import AppKit

/// The top of the recordings page: where a file is dropped or chosen, and how far the one being written is.
@MainActor
final class DropCard: CardView {
    static let height: CGFloat = 92

    /// What the card says and offers, as things stand.
    struct Face: Equatable {
        var title: String
        var detail: String
        var button: String
        var warns = false
        /// How much is written, when something is being.
        var share: Double?
        var working = false
    }

    enum Move { case choose, stop, settings }

    static let invitation = "Drop a recording or a video here"

    private let glyph = GlyphView(Dots.wave, pitch: 3)
    let title = Make.label(size: 14, weight: .semibold, color: Look.text)
    let detail = Make.label(size: 12, color: Look.secondary)
    let button = QuietButton("Choose a File…")
    private let track = CALayer.plain()
    private let bar = CALayer.plain()
    private(set) var face = Face(title: "", detail: "", button: "")
    private(set) var move = Move.choose
    /// Lit while a file is held over the window.
    var lit = false { didSet { if lit != oldValue { paint() } } }
    /// Debug: the model a picture says writes recordings down, where none is on the made-up Mac.
    static var pretendedWriter: Engine?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // In a narrow window the line under the headline takes a second line and is not cut short.
        detail.maximumNumberOfLines = 2
        detail.lineBreakMode = .byWordWrapping
        detail.cell?.wraps = true
        detail.cell?.truncatesLastVisibleLine = true
        track.backgroundColor = RGB.white.cg(0.08)
        track.cornerRadius = 1.5
        bar.cornerRadius = 1.5
        layer?.addSublayer(track)
        layer?.addSublayer(bar)
        for view in [glyph, title, detail, button] as [NSView] { addSubview(view) }
        button.action = { [weak self] in self?.press() }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.paint() }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What the card says: of the one being written, of what went wrong, or how to begin.
    static func face(work: Recordings.Work?, waiting: Int, problem: String?, writer: Engine?, language: String?) -> (face: Face, move: Move) {
        if let work {
            let more = waiting > 0 ? " · \(Words.count(waiting, "more waits", "more wait"))" : ""
            if work.stopping { return (Face(title: work.name, detail: "Stopping", button: "Stop", working: true), .stop) }
            guard let share = work.share else {
                return (Face(title: work.name, detail: "Reading the file" + more, button: "Stop", share: 0, working: true), .stop)
            }
            return (Face(title: work.name, detail: "Writing it down: \(Int((share * 100).rounded())) %" + more, button: "Stop", share: share, working: true), .stop)
        }
        guard let writer else {
            return (Face(title: Self.invitation, detail: Recordings.words(for: "no_model", name: ""), button: "Open Settings", warns: true), .settings)
        }
        if let problem { return (Face(title: Self.invitation, detail: problem, button: "Choose a File…", warns: true), .choose) }
        let tongue = language.map { ", in \(Listener.languageName($0))" } ?? ""
        return (Face(title: Self.invitation, detail: "\(writer.title) writes down what is said, on this Mac\(tongue).", button: "Choose a File…"), .choose)
    }

    func refresh() {
        let recordings = Recordings.shared
        let writer = Self.pretendedWriter ?? Desk.here().first
        let next = Self.face(work: recordings.work, waiting: recordings.waiting.count, problem: recordings.problem, writer: writer,
                             language: writer.flatMap { Recordings.language(for: $0) })
        move = next.move
        guard next.face != face else { return }
        face = next.face
        title.stringValue = face.title
        detail.stringValue = face.detail
        detail.textColor = (face.warns ? Look.red : Look.secondary).ns()
        button.title = face.button
        button.isEnabled = !(recordings.work?.stopping ?? false)
        setAccessibilityLabel("\(face.title). \(face.detail)")
        needsLayout = true
        paint()
    }

    func press() {
        switch move {
        case .choose: Recordings.shared.choose()
        case .stop: Recordings.shared.stop()
        case .settings: MainWindow.shared.show(.settings)
        }
    }

    private func paint() {
        layer?.glide("borderColor", to: lit ? Look.accent.cg(0.9) : RGB.white.cg(0.07))
        layer?.glide("backgroundColor", to: (lit ? Look.cardTop.mixed(with: Look.accent, 0.08) : Look.cardTop).cg())
        withoutAnimation {
            track.isHidden = !face.working
            bar.isHidden = !face.working
            bar.backgroundColor = Look.accent.cg()
        }
        placeBar()
    }

    private func placeBar() {
        let left = title.frame.minX
        let wide = max(button.frame.minX - 24 - left, 40)
        withoutAnimation { track.frame = CGRect(x: left, y: bounds.height - 22, width: wide, height: 3) }
        let lit = CGRect(x: left, y: bounds.height - 22, width: (wide * CGFloat(min(max(face.share ?? 0, 0), 1))).rounded(), height: 3)
        if Motion.on, !bar.isHidden, bar.frame.width > 0, lit.width > bar.frame.width {
            bar.glide("bounds", to: NSValue(rect: CGRect(origin: .zero, size: lit.size)), over: 0.3)
            bar.glide("position", to: NSValue(point: lit.center), over: 0.3)
        } else {
            withoutAnimation { bar.frame = lit }
        }
    }

    override func layout() {
        super.layout()
        let size = glyph.frame.size
        glyph.frame = CGRect(x: 24, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
        let wide = button.fitting
        button.frame = CGRect(x: bounds.width - 20 - wide, y: ((bounds.height - QuietButton.height) / 2).rounded(), width: wide, height: QuietButton.height)
        let left = glyph.frame.maxX + 20
        let room = max(button.frame.minX - 20 - left, 60)
        let needed = detail.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: room, height: 200)).height ?? 16
        let tall: CGFloat = needed > 22 && !face.working ? 32 : 16
        // With the bar under them the words sit a little higher.
        let top: CGFloat = face.working ? 20 : ((bounds.height - 18 - 4 - tall) / 2).rounded()
        title.frame = CGRect(x: left, y: top, width: room, height: 18)
        detail.frame = CGRect(x: left, y: top + 22, width: room, height: tall)
        placeBar()
    }
}

/// One recording in the list: how it begins, and a line of facts about it.
@MainActor
final class RecordingRow: HoverView {
    static let height: CGFloat = 64

    let text = Make.label(size: 13, color: Look.label)
    let facts = Make.label(size: 11.5, color: Look.tertiary)
    let copy = RoundButton(symbol: "doc.on.doc", help: "Copy")
    let save = RoundButton(symbol: "square.and.arrow.down", help: "Save As…")
    let delete = RoundButton(symbol: "trash", help: "Delete")
    private let rule = CALayer.plain()
    private(set) var recording: Recording?
    var onOpen: (Recording) -> Void = { _ in }
    var onMenu: (Recording, NSEvent, NSView) -> Void = { _, _, _ in }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        text.maximumNumberOfLines = 2
        text.lineBreakMode = .byWordWrapping
        text.cell?.wraps = true
        text.cell?.truncatesLastVisibleLine = true
        rule.backgroundColor = RGB.white.cg(0.06)
        layer?.addSublayer(rule)
        for view in [text, facts, copy, save, delete] as [NSView] { addSubview(view) }
        for button in [copy, save, delete] { button.isHidden = true }
        copy.action = { [weak self] in
            guard let self, let recording = self.recording else { return }
            Typist.copy(recording.text)
            self.copy.confirm()
        }
        save.action = { [weak self] in
            guard let self, let recording = self.recording else { return }
            Make.popUp(Recordings.shared.saveItems(for: recording) { [weak self] in self?.window }, under: self.save)
        }
        delete.action = { [weak self] in
            if let recording = self?.recording { Recordings.shared.remove(recording.id) }
        }
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The small line under a recording: when, which file, how much and how long.
    static func facts(for recording: Recording, now: Date = Date()) -> String {
        [Words.when(recording.date, now: now), recording.name, Words.count(recording.words, "word", "words"), Words.length(recording.seconds)].joined(separator: " · ")
    }

    func set(_ recording: Recording, now: Date) {
        guard recording != self.recording else { return }
        self.recording = recording
        // Its beginning is enough to know it by.
        text.stringValue = String(recording.text.prefix(400)).replacingOccurrences(of: "\n\n", with: " ¶ ")
        facts.stringValue = Self.facts(for: recording, now: now)
        setAccessibilityLabel("\(recording.name). \(facts.stringValue)")
        needsLayout = true
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func hoverChanged() {
        for button in [copy, save, delete] { Motion.fade(button, shown: hovering) }
        layer?.glide("backgroundColor", to: Look.button.cg(hovering ? 0.45 : 0))
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)), let recording else { return }
        onOpen(recording)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let recording { onMenu(recording, event, self) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let recording else { return false }
        onOpen(recording)
        return true
    }

    override func layout() {
        super.layout()
        let right = bounds.width - 8
        let middle = ((bounds.height - 22) / 2).rounded()
        for (index, button) in [delete, save, copy].enumerated() {
            button.frame = CGRect(x: right - 22 - CGFloat(index) * 28, y: middle, width: 22, height: 22)
        }
        let wide = max(bounds.width - 16 - 92, 60)
        let needed = text.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: wide, height: 200)).height ?? 17
        let tall: CGFloat = needed > 24 ? 34 : 17
        let top = ((bounds.height - tall - 5 - 15) / 2).rounded()
        text.frame = CGRect(x: 8, y: top, width: wide, height: tall)
        facts.frame = CGRect(x: 8, y: top + tall + 5, width: wide, height: 15)
        withoutAnimation { rule.frame = CGRect(x: 8, y: bounds.height - 1, width: bounds.width - 16, height: 1) }
    }
}

/// The recordings page: a place to drop a sound file or a film, and every one that was written down.
@MainActor
final class RecordingsPane: FlippedView {
    let card = DropCard()
    private let title = Make.label("Recordings", size: 15, weight: .semibold, color: Look.text)
    let facts = Make.label(size: 12.5, color: Look.secondary)
    let clear = QuietButton("Clear")
    private let scroll = NSScrollView()
    private let list = FlippedView()
    let none = Make.label("Nothing written down yet", size: 20, weight: .semibold, color: Look.text)
    let how = Make.label("Drop a sound file or a video anywhere on this window.", size: 13, color: Look.secondary)
    private(set) var rows: [RecordingRow] = []

    static let top: CGFloat = 20 + DropCard.height + 56

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        scroll.automaticallyAdjustsContentInsets = false
        none.alignment = .center
        how.alignment = .center
        for view in [card, title, facts, clear, scroll, none, how] as [NSView] { addSubview(view) }
        clear.action = { [weak self] in self?.confirmClear() }
        for name in [Recordings.changed, Models.changed] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.isHidden == false { self?.refresh() } }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What the line beside the heading says.
    static func kept(_ count: Int, keeps: Bool) -> String {
        if !keeps { return count == 0 ? "Nothing is kept. Settings can change that." : "Here until Dotspeak is quit: nothing is kept" }
        return count == 0 ? "The words are kept here, and the file is left as it is." : "\(count) kept, on this Mac only"
    }

    func refresh() {
        let recordings = Recordings.shared
        card.refresh()
        let entries = recordings.entries
        let empty = entries.isEmpty
        facts.stringValue = Self.kept(entries.count, keeps: Preferences.shared.historyLimit > 0)
        clear.isHidden = empty
        scroll.isHidden = empty
        none.isHidden = !empty
        how.isHidden = !empty

        // A recording that is still there keeps its row, so that it can travel to its new place.
        let moving = Motion.on && window != nil
        var spare = Dictionary(rows.compactMap { row in row.recording.map { ($0.id, row) } }, uniquingKeysWith: { first, _ in first })
        let was = spare.mapValues(\.frame)
        var fresh: [RecordingRow] = []
        rows = entries.map { recording in
            if let row = spare.removeValue(forKey: recording.id) {
                row.set(recording, now: HistoryPane.now())
                return row
            }
            let row = RecordingRow()
            row.onOpen = { RecordingWindow.shared.open($0) }
            row.onMenu = { [weak self] recording, event, view in
                guard let self else { return }
                NSMenu.popUpContextMenu(self.menu(for: recording), with: event, for: view)
            }
            row.set(recording, now: HistoryPane.now())
            list.addSubview(row)
            fresh.append(row)
            return row
        }
        for row in spare.values {
            if moving { Motion.remove(row) } else { row.removeFromSuperview() }
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        guard moving else { return }
        for row in rows {
            guard let id = row.recording?.id else { continue }
            if let old = was[id] {
                Motion.travel(row, from: old)
            } else if fresh.contains(where: { $0 === row }), !was.isEmpty || entries.count == 1 {
                Motion.enter(row, from: -8, after: 0.1)
            }
        }
    }

    func menu(for recording: Recording) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionItem("Open") { RecordingWindow.shared.open(recording) })
        menu.addItem(ActionItem("Copy") { Typist.copy(recording.text) })
        menu.addItem(.separator())
        let save = NSMenuItem(title: "Save As", action: nil, keyEquivalent: "")
        let kinds = NSMenu()
        kinds.autoenablesItems = false
        Recordings.shared.saveItems(for: recording) { [weak self] in self?.window }.forEach { kinds.addItem($0) }
        save.submenu = kinds
        menu.addItem(save)
        menu.addItem(.separator())
        menu.addItem(ActionItem("Delete") { Recordings.shared.remove(recording.id) })
        return menu
    }

    /// Asks before every recording's words go.
    func confirmClear() {
        guard App.scratchHome == nil else {
            Recordings.shared.clear()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Clear the recordings?"
        alert.informativeText = "The words Dotspeak wrote down from them go. The recordings themselves stay where they are."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let finish: (NSApplication.ModalResponse) -> Void = { answer in
            if answer == .alertFirstButtonReturn { Recordings.shared.clear() }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: finish) } else { finish(alert.runModal()) }
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 24
        let top = Self.top
        card.frame = CGRect(x: inset, y: 20, width: bounds.width - inset * 2, height: DropCard.height)
        let under = card.frame.maxY + 22
        let wide = ceil(title.attributedStringValue.size().width) + 6
        title.frame = CGRect(x: inset, y: under, width: wide, height: 20)
        facts.frame = CGRect(x: inset + wide + 6, y: under + 3, width: max(bounds.width - inset * 2 - wide - 110, 40), height: 16)
        clear.frame = CGRect(x: bounds.width - inset - clear.fitting, y: under - 3, width: clear.fitting, height: QuietButton.height)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        let tall = CGFloat(rows.count) * RecordingRow.height
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(tall + 12, scroll.frame.height))
        for (index, row) in rows.enumerated() {
            row.frame = CGRect(x: 16, y: CGFloat(index) * RecordingRow.height, width: bounds.width - 32, height: RecordingRow.height)
        }
        let y = max(((bounds.height - top - 60) / 2).rounded(), 12) + top
        none.frame = CGRect(x: 0, y: y, width: bounds.width, height: 26)
        how.frame = CGRect(x: 16, y: y + 32, width: bounds.width - 32, height: 18)
    }
}

/// A recording's words in a window of their own, to read, copy and save.
@MainActor
final class RecordingWindow: NSObject, NSWindowDelegate {
    static let shared = RecordingWindow()

    static let size = CGSize(width: 620, height: 560)

    private final class Panel: NSPanel {
        var onCancel: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel() }
    }

    /// The window's content, laid out by hand as the window is resized.
    final class Root: FlippedView {
        var onLayout: () -> Void = {}
        override func layout() {
            super.layout()
            onLayout()
        }
    }

    private let panel: Panel
    let root = Root()
    let title = Make.label(size: 14, weight: .semibold, color: Look.text)
    let facts = Make.label(size: 11.5, color: Look.tertiary)
    private let scroll = NSScrollView()
    let words = NSTextView()
    let save = QuietButton("Save As…", symbol: "square.and.arrow.down")
    let copy = PillButton("Copy")
    private let rule = CALayer.plain()
    private(set) var recording: Recording?

    private override init() {
        panel = Panel(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        panel.title = "Recording"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = Look.card.ns()
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.minSize = CGSize(width: 420, height: 320)
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.contentView = root
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
        root.wantsLayer = true
        rule.backgroundColor = RGB.white.cg(0.07)
        root.layer?.addSublayer(rule)

        words.isEditable = false
        words.isSelectable = true
        words.drawsBackground = false
        words.textContainerInset = NSSize(width: 20, height: 14)
        words.isVerticallyResizable = true
        words.isHorizontallyResizable = false
        words.autoresizingMask = [.width]
        words.textContainer?.widthTracksTextView = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = words
        for view in [title, facts, scroll, save, copy] as [NSView] { root.addSubview(view) }
        root.onLayout = { [weak self] in self?.layOut() }
        copy.action = { [weak self] in
            guard let self, let recording = self.recording else { return }
            Typist.copy(recording.text)
            self.copy.title = "Copied"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                MainActor.assumeIsolated { self?.copy.title = "Copy" }
            }
        }
        save.action = { [weak self] in
            guard let self, let recording = self.recording else { return }
            Make.popUp(self.saveItems(for: recording), under: self.save)
        }
    }

    var isOpen: Bool { panel.isVisible }

    func saveItems(for recording: Recording) -> [NSMenuItem] {
        Recordings.shared.saveItems(for: recording) { [weak self] in self?.panel }
    }

    /// The words as they are shown: easy to read at length.
    static func styled(_ text: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = 2
        return NSAttributedString(string: text, attributes: [.font: Look.font(14), .foregroundColor: Look.label.ns(), .paragraphStyle: style])
    }

    func open(_ recording: Recording) {
        self.recording = recording
        title.stringValue = recording.name
        facts.stringValue = [Words.when(recording.date, now: HistoryPane.now()), Words.count(recording.words, "word", "words"), Words.length(recording.seconds), "Written down by \(recording.model)"].joined(separator: " · ")
        words.textStorage?.setAttributedString(Self.styled(recording.text))
        words.scroll(.zero)
        if MainWindow.offScreen {
            panel.setFrameOrigin(CGPoint(x: -30000, y: -30000))
            panel.orderFrontRegardless()
        } else {
            if !panel.isVisible { place() }
            panel.makeKeyAndOrderFront(nil)
        }
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
    }

    func close() {
        panel.orderOut(nil)
        recording = nil
    }

    /// Beside the middle of the main window's screen.
    private func place() {
        let screen = MainWindow.shared.window.screen ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        panel.setFrameOrigin(CGPoint(x: (area.midX - panel.frame.width / 2).rounded(), y: (area.midY - panel.frame.height / 2).rounded()))
    }

    private func layOut() {
        let bounds = root.bounds
        let inset: CGFloat = 20
        title.frame = CGRect(x: inset, y: 34, width: bounds.width - inset * 2, height: 19)
        facts.frame = CGRect(x: inset, y: 56, width: bounds.width - inset * 2, height: 16)
        let foot = PillButton.height + inset * 2
        scroll.frame = CGRect(x: 0, y: 84, width: bounds.width, height: max(bounds.height - 84 - foot, 40))
        withoutAnimation { rule.frame = CGRect(x: 0, y: scroll.frame.maxY, width: bounds.width, height: 1) }
        let y = bounds.height - inset - PillButton.height
        let wide = max(copy.fitting, 76)
        copy.frame = CGRect(x: bounds.width - inset - wide, y: y, width: wide, height: PillButton.height)
        save.frame = CGRect(x: copy.frame.minX - 8 - save.fitting, y: y, width: save.fitting, height: PillButton.height)
    }

    func windowWillClose(_ notification: Notification) {
        recording = nil
    }
}
