import AppKit
import UniformTypeIdentifiers

extension Notification.Name {
    /// Posted when the user's own words or saved texts change.
    static let entriesChanged = Notification.Name("DotspeakEntriesChanged")
}

/// A view that knows when the pointer is on it.
class HoverView: FlippedView {
    private(set) var hovering = false { didSet { if hovering != oldValue { hoverChanged() } } }
    private var tracking: NSTrackingArea?

    func hoverChanged() {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

/// One place to go in the side bar.
final class NavRow: HoverView {
    let pane: RootView.Pane
    let title: String
    private let symbol: String
    private let glyph = CALayer.plain()
    private let name: NSTextField
    let count = Make.label(size: 11.5, color: Look.tertiary)
    var onClick: () -> Void = {}
    var selected = false {
        didSet {
            guard selected != oldValue else { return }
            if Motion.on {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = Motion.quick
                glyph.add(fade, forKey: "swap")
            }
            redraw()
        }
    }

    static let height: CGFloat = 32

    init(_ pane: RootView.Pane, title: String, symbol: String) {
        self.pane = pane
        self.title = title
        self.symbol = symbol
        name = Make.label(title, size: 13, weight: .medium, color: Look.label)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        glyph.contentsGravity = .center
        layer?.addSublayer(glyph)
        count.alignment = .right
        addSubview(name)
        addSubview(count)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func hoverChanged() { redraw() }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }

    override func layout() {
        super.layout()
        withoutAnimation { glyph.frame = CGRect(x: 8, y: 0, width: 22, height: bounds.height) }
        name.frame = CGRect(x: 36, y: 7, width: bounds.width - 36 - 52, height: 17)
        count.frame = CGRect(x: bounds.width - 54, y: 8, width: 44, height: 15)
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    func redraw() {
        // The one that is chosen is marked by the side bar, with a patch that travels from row to row.
        layer?.glide("backgroundColor", to: Look.button.cg(hovering && !selected ? 0.5 : 0))
        withoutAnimation {
            glyph.contentsScale = dotScale
            glyph.contents = NSImage.symbol(symbol, pointSize: 12, weight: .medium, color: (selected ? Look.accent : Look.secondary).ns(), scale: dotScale)
        }
    }
}

/// The side of the window: where to go. Settings is at its foot.
@MainActor
final class Sidebar: FlippedView {
    static let width: CGFloat = 224
    static let top: CGFloat = 52

    let rows: [NavRow] = [
        NavRow(.history, title: "Home", symbol: "house"),
        NavRow(.recordings, title: "Recordings", symbol: "waveform"),
        NavRow(.dictionary, title: "Dictionary", symbol: "character.book.closed"),
        NavRow(.snippets, title: "Snippets", symbol: "text.quote"),
        NavRow(.settings, title: "Settings", symbol: "gearshape"),
    ]
    let setup = QuietButton("Finish Setup")
    var onChoose: (RootView.Pane) -> Void = { _ in }
    /// The patch behind the row that is chosen.
    private let chosen = CALayer.plain()

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.well.cg()
        chosen.backgroundColor = Look.button.cg()
        chosen.cornerRadius = 8
        chosen.zPosition = -1
        chosen.opacity = 0
        layer?.addSublayer(chosen)
        for row in rows {
            row.onClick = { [weak self] in self?.onChoose(row.pane) }
            addSubview(row)
        }
        setup.action = { [weak self] in self?.onChoose(.welcome) }
        addSubview(setup)
        for name in [History.changed, Recordings.changed, .entriesChanged, .shortcutsChanged, .trustChanged, .lookChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A shortcut as a dot display writes it: the modifier keys as words the dot letters have.
    static func dotWords(_ shortcut: Shortcut) -> String {
        var parts: [String] = []
        if shortcut.modifiers.contains(.control) { parts.append("CTRL") }
        if shortcut.modifiers.contains(.option) { parts.append("OPT") }
        if shortcut.modifiers.contains(.shift) { parts.append("SHIFT") }
        if shortcut.modifiers.contains(.command) { parts.append("CMD") }
        let key = Shortcut.keyName(shortcut.keyCode)
        parts.append(DotFont.rows(key.first ?? " ") == DotFont.rows(" ") && key != "Space" ? "KEY" : key.uppercased())
        return parts.joined(separator: " ")
    }

    /// How to dictate as things stand: the key in dots, a line under it, and the same in a few words.
    static func howTo() -> (dots: String, line: String, short: String) {
        let key = Preferences.shared.holdKey
        if key != .none, Trust.granted { return ("HOLD \(key.dots)", "and speak. Tap it twice to go on with nothing held.", "and speak, in any app") }
        if let shortcut = Hotkeys.shortcut { return (dotWords(shortcut), "Hold it and speak. Tap it twice to go on with nothing held.", "Hold it and speak, in any app") }
        return ("NO KEY SET", "Choose a key in Settings.", "Choose a key in Settings")
    }

    var selected: RootView.Pane? {
        didSet {
            rows.forEach { $0.selected = $0.pane == selected }
            if selected != oldValue { mark(moving: true) }
        }
    }

    /// Puts the patch behind the chosen row: by travelling there when it was behind another, and at once otherwise.
    private func mark(moving: Bool) {
        guard let row = rows.first(where: { $0.pane == selected }), row.frame.width > 0 else {
            chosen.glide("opacity", to: Float(0))
            return
        }
        let place = row.frame
        if moving, chosen.opacity > 0, Motion.on {
            chosen.settle("position", to: NSValue(point: place.center), stiffness: 560, damping: 36)
            chosen.settle("bounds", to: NSValue(rect: CGRect(origin: .zero, size: place.size)))
        } else if chosen.frame != place {
            // Only when it is not there already: laying the side bar out again must not stop it on its way.
            withoutAnimation {
                chosen.removeAnimation(forKey: "settle.position")
                chosen.removeAnimation(forKey: "settle.bounds")
                chosen.frame = place
            }
        }
        chosen.glide("opacity", to: Float(1))
    }

    func refresh() {
        let preferences = Preferences.shared
        for row in rows {
            let number: Int
            switch row.pane {
            case .history: number = History.shared.entries.count
            case .recordings: number = Recordings.shared.entries.count
            case .dictionary: number = preferences.terms.count
            case .snippets: number = preferences.snippets.count
            default: number = 0
            }
            let words = number > 0 ? "\(number)" : ""
            // Told of every step of a recording being written: only a count that changed is drawn again.
            guard row.count.stringValue != words else { continue }
            row.count.stringValue = words
            row.redraw()
        }
        setup.isHidden = !Setup.missing
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // Settings is at the foot, and the rest at the top.
        var index = 0
        for row in rows where row.pane != .settings {
            row.frame = CGRect(x: 10, y: Self.top + CGFloat(index) * (NavRow.height + 2), width: bounds.width - 20, height: NavRow.height)
            index += 1
        }
        var y = bounds.height - 12 - NavRow.height
        rows.first { $0.pane == .settings }?.frame = CGRect(x: 10, y: y, width: bounds.width - 20, height: NavRow.height)
        mark(moving: false)
        if !setup.isHidden {
            y -= 12 + QuietButton.height
            setup.frame = CGRect(x: 18, y: y, width: setup.fitting, height: QuietButton.height)
        }
    }
}

/// The window's whole content: the side bar on the left, one page on the right.
@MainActor
final class RootView: FlippedView {
    enum Pane: Equatable {
        case history, recordings, dictionary, snippets, settings, welcome
    }

    let sidebar = Sidebar()
    let history = HistoryPane()
    let recordings = RecordingsPane()
    let dictionary = EntryPane(.terms)
    let snippets = EntryPane(.snippets)
    let settings = SettingsPane()
    let welcome = WelcomePane()
    private let edge = CALayer.plain()
    /// Lit round the window while a recording is held over it.
    private let dropEdge = CALayer.plain()
    private(set) var pane: Pane = .history

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.card.cg()
        for view in [sidebar, history, recordings, dictionary, snippets, settings, welcome] as [NSView] { addSubview(view) }
        edge.backgroundColor = RGB.white.cg(0.06)
        layer?.addSublayer(edge)
        dropEdge.borderWidth = 2
        dropEdge.cornerRadius = 12
        dropEdge.zPosition = 20
        dropEdge.opacity = 0
        layer?.addSublayer(dropEdge)
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        sidebar.onChoose = { [weak self] in self?.show($0) }
        welcome.onDone = { [weak self] in
            Preferences.shared.welcomed = true
            self?.show(.history)
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    // The window opens with nothing chosen for typing.
    override var acceptsFirstResponder: Bool { true }

    func show(_ pane: Pane) {
        let changed = pane != self.pane
        if changed { window?.makeFirstResponder(self) }
        // The first time it begins at the greeting. The way back to the set-up leads to what is still missing.
        if changed, pane == .welcome {
            welcome.go(to: Preferences.shared.welcomed && Setup.missing ? .access : .hello, moving: false)
        }
        self.pane = pane
        refresh()
        // A page comes up into its place, so that a change of page is seen to be one.
        if changed { Motion.enter(view(for: pane)) }
    }

    /// The introduction from its first page, for somebody who has been through it before.
    func showIntroduction() {
        show(.welcome)
        welcome.go(to: .hello, moving: false)
    }

    func view(for pane: Pane) -> NSView {
        switch pane {
        case .history: return history
        case .recordings: return recordings
        case .dictionary: return dictionary
        case .snippets: return snippets
        case .settings: return settings
        case .welcome: return welcome
        }
    }

    func refresh() {
        sidebar.selected = pane == .welcome ? nil : pane
        // The introduction has the window to itself.
        sidebar.isHidden = pane == .welcome
        needsLayout = true
        history.isHidden = pane != .history
        recordings.isHidden = pane != .recordings
        dictionary.isHidden = pane != .dictionary
        snippets.isHidden = pane != .snippets
        settings.isHidden = pane != .settings
        welcome.isHidden = pane != .welcome
        sidebar.refresh()
        if !history.isHidden { history.refresh() }
        if !recordings.isHidden { recordings.refresh() }
        if !dictionary.isHidden { dictionary.refresh() }
        if !snippets.isHidden { snippets.refresh() }
        if !settings.isHidden { settings.refresh() }
        if !welcome.isHidden { welcome.refresh() }
    }

    override func layout() {
        super.layout()
        sidebar.frame = CGRect(x: 0, y: 0, width: Sidebar.width, height: bounds.height)
        let rest = CGRect(x: Sidebar.width, y: 0, width: bounds.width - Sidebar.width, height: bounds.height)
        for view in [history, recordings, dictionary, snippets, settings] as [NSView] { view.frame = rest }
        welcome.frame = bounds
        withoutAnimation {
            edge.frame = CGRect(x: Sidebar.width - 1, y: 0, width: 1, height: bounds.height)
            edge.zPosition = 10
            edge.isHidden = sidebar.isHidden
            dropEdge.frame = bounds.insetBy(dx: 1, dy: 1)
        }
    }

    // MARK: A recording dropped on the window

    /// Whether what is held over the window is something to write down. A recording dragged out of an app
    /// that has no file for it yet is a promise of one, and is taken on trust.
    static func wanted(_ board: NSPasteboard) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.contains(where: Recordings.takes)
        }
        guard let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] else { return false }
        return promises.contains { promise in
            promise.fileTypes.contains { name in
                guard let type = UTType(name) ?? UTType(filenameExtension: name) else { return false }
                return Recordings.kinds.contains { type.conforms(to: $0) }
            }
        }
    }

    private func held(_ on: Bool) {
        dropEdge.borderColor = Look.accent.cg(0.9)
        dropEdge.glide("opacity", to: Float(on ? 1 : 0))
        recordings.card.lit = on
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // The introduction has the window to itself.
        guard pane != .welcome, Self.wanted(sender.draggingPasteboard) else { return [] }
        held(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        pane != .welcome && Self.wanted(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { held(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { held(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        held(false)
        let board = sender.draggingPasteboard
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            show(.recordings)
            Recordings.shared.take(urls)
            return true
        }
        guard let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty else { return false }
        show(.recordings)
        // The other app writes its file into a folder of Dotspeak's own, which is emptied once it is written down.
        let folder = Recordings.inbox.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Recordings.inbox.path)
        for promise in promises {
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { url, problem in
                MainActor.assumeIsolated {
                    guard problem == nil else { return }
                    Recordings.shared.take([url], borrowed: true)
                }
            }
        }
        return true
    }
}

/// A window that stays where it is put, even far off screen, for runs that must never show on the display.
final class StudioWindow: NSWindow {
    var pinned = false
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        pinned ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// The app's one window: made when first asked for, shown and closed after that.
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    static let shared = MainWindow()

    let window: StudioWindow
    let root = RootView()

    /// In a scratch home the window stays far off screen: pictures come from the views themselves.
    static let offScreen = App.scratchHome != nil

    /// Debug: DOTSPEAK_SIZE=900x620 sets the window's size for a picture.
    static let size: CGSize = {
        let parts = (App.environment["DOTSPEAK_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : CGSize(width: 940, height: 640)
    }()

    /// The smallest the window goes: every page still fits its controls.
    static let smallest = CGSize(width: 760, height: 520)

    override init() {
        window = StudioWindow(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        window.title = App.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = Look.card.ns()
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = Self.smallest
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = root
        window.initialFirstResponder = root
        window.delegate = self
        if Self.offScreen {
            window.pinned = true
            window.setFrameOrigin(CGPoint(x: -30000, y: -30000))
        } else {
            window.center()
            window.setFrameAutosaveName("DotspeakMain")
        }
    }

    var isOpen: Bool { window.isVisible }

    func show(_ pane: RootView.Pane? = nil) {
        if let pane { root.show(pane) } else { root.refresh() }
        if !window.isVisible { window.makeFirstResponder(root) }
        if Self.offScreen {
            window.orderFrontRegardless()
            return
        }
        // The app is in the Dock for as long as its window is open, and only in the menu bar after that.
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard !Self.offScreen else { return }
        NSApp.setActivationPolicy(.accessory)
    }
}
