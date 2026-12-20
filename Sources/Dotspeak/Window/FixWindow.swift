import AppKit

/// Putting a dictation right by hand: the text to change, and the changed words that can go to the dictionary.
@MainActor
final class FixWindow: NSObject, NSWindowDelegate {
    static let shared = FixWindow()

    static let width: CGFloat = 480
    /// How long the app the text was typed in is given to come to the front again before the text is changed there.
    static var settle: TimeInterval = 0.3

    private final class Panel: NSPanel {
        var onCancel: () -> Void = {}
        var onDone: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel() }
        /// Command and Return finishes, from wherever the cursor is.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.type == .keyDown, event.keyCode == 36, event.modifierFlags.contains(.command) {
                onDone()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    /// One changed word, and whether it goes to the dictionary.
    final class LearnRow: FlippedView {
        let change: Fixes.Change
        let words = Make.label(size: 14, color: Look.text)
        let keep: DotSwitch
        private let rule = Make.rule()
        /// The last one has the window's own line under it.
        var ruled = true { didSet { rule.isHidden = !ruled } }

        static let height: CGFloat = Look.rowHeight

        init(_ change: Fixes.Change) {
            self.change = change
            keep = DotSwitch(change.likely, help: "Add to the dictionary")
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(rule)
            // What was heard is quieter than what it is written as.
            let line = NSMutableAttributedString(string: change.heard, attributes: [.foregroundColor: Look.tertiary.ns(), .font: Look.font(14)])
            line.append(NSAttributedString(string: "  →  ", attributes: [.foregroundColor: Look.tertiary.ns(), .font: Look.font(14)]))
            line.append(NSAttributedString(string: change.write, attributes: [.foregroundColor: Look.text.ns(), .font: Look.font(14)]))
            words.attributedStringValue = line
            words.lineBreakMode = .byTruncatingTail
            setAccessibilityLabel("\(change.heard) becomes \(change.write)")
            addSubview(words)
            addSubview(keep)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            keep.frame.origin = CGPoint(x: bounds.width - keep.frame.width, y: ((bounds.height - 1 - keep.frame.height) / 2).rounded())
            words.frame = CGRect(x: 0, y: ((bounds.height - 1 - 18) / 2).rounded(), width: bounds.width - keep.frame.width - 12, height: 18)
            withoutAnimation { rule.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1) }
        }
    }

    private let panel: Panel
    let root = FlippedView()
    /// The window's display: what this is, and the app the words were typed in.
    let board = Board(pitch: 4, rows: 11)
    let facts = Make.label(size: 12, color: Look.secondary)
    let box = FieldBox(placeholder: "The text", lines: 6)
    let heading = Make.heading("Add to the dictionary")
    let hint = Make.label("Written your way from now on", size: 12, color: Look.tertiary)
    private let foot = Make.rule()
    let cancel = QuietButton("Cancel")
    let done = LitButton("Done")
    private(set) var rows: [LearnRow] = []
    private(set) var entry: Entry?
    /// Whether the text is also put right where it was typed: only the last dictation is, and only when
    /// it still stands right before the cursor.
    private var inPlace = false
    private var target: NSRunningApplication?

    private override init() {
        panel = Panel(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 260), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        panel.title = "Fix the Dictation"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = Look.card.ns()
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.contentView = root
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
        panel.onDone = { [weak self] in self?.finish() }
        root.wantsLayer = true
        root.layer?.backgroundColor = Look.card.cg()
        root.layer?.addSublayer(foot)
        board.inset = 11
        for view in [board, facts, box, heading, hint, cancel, done] as [NSView] { root.addSubview(view) }
        hint.alignment = .right
        box.field.font = Look.font(14)
        box.onChange = { [weak self] in self?.reread() }
        cancel.action = { [weak self] in self?.close() }
        done.action = { [weak self] in self?.finish() }
    }

    var isOpen: Bool { panel.isVisible }
    var text: String {
        get { box.text }
        set {
            box.text = newValue
            reread()
        }
    }

    /// Opens on the last dictation, which is put right where it was typed too.
    func fixLast() {
        guard let newest = History.shared.entries.first else {
            Dictation.shared.tell("NOTHING TO FIX", "Dictate something first", good: false)
            return
        }
        open(newest, inPlace: true, target: Dictation.shared.lastTarget)
    }

    /// Opens on a dictation. `target` is the app it was typed in, when it is the one to go back to.
    func open(_ entry: Entry, inPlace: Bool = false, target: NSRunningApplication? = nil) {
        self.entry = entry
        self.inPlace = inPlace
        self.target = inPlace ? (target ?? NSWorkspace.shared.frontmostApplication) : nil
        if self.target?.bundleIdentifier == Bundle.main.bundleIdentifier { self.target = nil }
        board.set("FIX", side: Self.side(for: entry.app))
        facts.stringValue = "Change what is wrong, and it is put right."
        box.text = entry.text
        reread()
        if MainWindow.offScreen {
            panel.setFrameOrigin(CGPoint(x: -30000, y: -30000))
            panel.orderFrontRegardless()
        } else {
            if !panel.isVisible { place() }
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
        panel.makeFirstResponder(box.field)
        box.field.currentEditor()?.selectedRange = NSRange(location: (entry.text as NSString).length, length: 0)
    }

    func close() {
        panel.orderOut(nil)
        entry = nil
        // Back to where the text was being written.
        if !MainWindow.offScreen, !MainWindow.shared.isOpen { target?.activate() }
        target = nil
    }

    /// A third of the way down the screen the pointer is on.
    private func place() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        panel.setFrameOrigin(CGPoint(x: (area.midX - panel.frame.width / 2).rounded(), y: (area.minY + area.height * 0.62 - panel.frame.height / 2).rounded()))
    }

    /// The changed words, as the text now stands. A switch that was moved keeps where it was put.
    private func reread() {
        guard let entry else { return }
        let changes = Fixes.changes(from: entry.text, to: box.text)
        let moved = Dictionary(rows.map { ($0.change.heard + "\n" + $0.change.write, $0.keep.isOn) }, uniquingKeysWith: { first, _ in first })
        rows.forEach { $0.removeFromSuperview() }
        rows = changes.map { change in
            let row = LearnRow(change)
            if let was = moved[change.heard + "\n" + change.write] { row.keep.isOn = was }
            root.addSubview(row)
            return row
        }
        layOut()
    }

    /// The app's name as the display writes it: capitals, and nothing the dots have no shape for.
    static func side(for app: String) -> String {
        let name = app.uppercased().filter { $0 == " " || DotFont.has($0) }
        return name.count > 16 ? "" : name.trimmingCharacters(in: .whitespaces)
    }

    private func layOut() {
        let inset: CGFloat = 22, width = Self.width - inset * 2
        board.frame = CGRect(x: 0, y: 0, width: Self.width, height: board.tall)
        facts.frame = CGRect(x: inset, y: board.tall + 16, width: width, height: 16)
        box.frame = CGRect(x: inset, y: facts.frame.maxY + 12, width: width, height: 118)
        var y = box.frame.maxY + 20
        heading.isHidden = rows.isEmpty
        hint.isHidden = rows.isEmpty
        if !rows.isEmpty {
            heading.frame = CGRect(x: inset, y: y, width: 200, height: 14)
            hint.frame = CGRect(x: inset + 200, y: y - 1, width: width - 200, height: 16)
            y += 14 + 6
            rows.last?.ruled = false
            for row in rows {
                row.frame = CGRect(x: inset, y: y, width: width, height: LearnRow.height)
                y += LearnRow.height
            }
            y += 8
        }
        withoutAnimation { foot.frame = CGRect(x: 0, y: y, width: Self.width, height: 1) }
        y += 1 + 11
        let doneWidth = max(done.fitting, 72), cancelWidth = max(cancel.fitting, 72)
        done.frame = CGRect(x: Self.width - inset - doneWidth, y: y, width: doneWidth, height: LitButton.height)
        cancel.frame = CGRect(x: done.frame.minX - 8 - cancelWidth, y: y, width: cancelWidth, height: QuietButton.height)
        let height = y + LitButton.height + 11
        var frame = panel.frame
        let grown = height - (panel.contentView?.frame.height ?? height)
        frame.size.height += grown
        frame.origin.y -= grown
        panel.setFrame(frame, display: true, animate: false)
        root.needsLayout = true
    }

    /// Keeps the changed text, teaches the dictionary the words that are switched on, and puts the text
    /// right where it was typed, or on the clipboard when it cannot be found there.
    func finish() {
        guard let entry else { return }
        let text = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let learnt = rows.filter(\.keep.isOn).map(\.change)
        let inPlace = inPlace, target = target
        panel.orderOut(nil)
        self.entry = nil
        self.target = nil
        guard !text.isEmpty, text != entry.text || !learnt.isEmpty else {
            if !MainWindow.offScreen, !MainWindow.shared.isOpen { target?.activate() }
            return
        }
        if !learnt.isEmpty {
            Preferences.shared.terms = Fixes.learn(learnt, into: Preferences.shared.terms)
            NotificationCenter.default.post(name: History.changed, object: nil)
        }
        let words = learnt.isEmpty ? "" : (learnt.count == 1 ? "“\(learnt[0].write)” is in the dictionary" : "\(learnt.count) words are in the dictionary")
        guard text != entry.text else {
            if !MainWindow.offScreen, !MainWindow.shared.isOpen { target?.activate() }
            Dictation.shared.tell("LEARNT", words, good: true)
            return
        }
        History.shared.replace(entry.id, text: text)
        guard inPlace else {
            Dictation.shared.tell("FIXED", words.isEmpty ? Dictation.firstLine(text) : words, good: true)
            return
        }
        let change: () -> Void = {
            if Typist.replace(entry.text, with: text) {
                Dictation.shared.tell("FIXED", words.isEmpty ? Dictation.firstLine(text) : words, good: true)
            } else {
                Typist.copy(text)
                Dictation.shared.tell("COPIED", "Paste it with ⌘V", good: true)
            }
        }
        if MainWindow.offScreen {
            change()
        } else {
            target?.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) { MainActor.assumeIsolated { change() } }
        }
    }

    func windowWillClose(_ notification: Notification) {
        entry = nil
    }
}
