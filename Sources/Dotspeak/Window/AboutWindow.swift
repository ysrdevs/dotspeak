import AppKit

/// About Dotspeak: what it is, which version, where it lives, and whose work the models are.
@MainActor
final class AboutWindow: NSObject {
    static let shared = AboutWindow()

    static let width: CGFloat = 460

    private final class Panel: NSPanel {
        var onCancel: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel() }
    }

    /// One piece of other people's work: its name, and whose it is and on what terms.
    final class CreditRow: FlippedView {
        let name = Make.label(size: 14, color: Look.text)
        let by = Make.label(size: 12, color: Look.tertiary)
        private let rule = Make.rule()

        init(_ credit: App.Credit) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(rule)
            name.stringValue = credit.name
            by.stringValue = credit.by
            name.lineBreakMode = .byTruncatingTail
            by.lineBreakMode = .byWordWrapping
            by.maximumNumberOfLines = 2
            addSubview(name)
            addSubview(by)
        }

        required init?(coder: NSCoder) { fatalError() }

        /// How tall the row is at a width: whose work it is may take two lines.
        func height(at width: CGFloat) -> CGFloat {
            41 + ceil(by.sizeThatFits(CGSize(width: width, height: 100)).height)
        }

        override func layout() {
            super.layout()
            withoutAnimation { rule.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1) }
            name.frame = CGRect(x: 0, y: 10, width: bounds.width, height: 18)
            by.frame = CGRect(x: 0, y: 30, width: bounds.width, height: bounds.height - 41)
        }
    }

    private let panel: Panel
    let root = FlippedView()
    /// The window's display: the app's name, and which version this is.
    let board = Board(pitch: 4, rows: 11)
    let version = Make.label(size: 12, color: Look.tertiary)
    let what = Make.label("Hold a key, speak, and the words are typed where the cursor is.", size: 14, color: Look.text)
    let promise = Make.label("Free and open source. What you say is written down on this Mac, and stays on it.", size: 12, color: Look.secondary)
    let site = QuietButton("Website", symbol: "globe")
    let source = QuietButton("Source Code", symbol: "chevron.left.forwardslash.chevron.right")
    let updates = QuietButton("Check for Updates", symbol: "arrow.down.circle")
    let heading = Make.heading("Built on")
    private let list = FlippedView()
    private(set) var rows: [CreditRow] = []
    private let foot = Make.rule()
    let licence = Make.label(size: 12, color: Look.tertiary)

    private override init() {
        panel = Panel(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: 480), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        panel.title = "About \(App.name)"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = Look.card.ns()
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.contentView = root
        panel.onCancel = { [weak self] in self?.close() }
        root.wantsLayer = true
        root.layer?.backgroundColor = Look.card.cg()
        root.layer?.addSublayer(foot)
        board.inset = 11
        board.set(App.name.uppercased(), side: App.version)
        version.stringValue = Self.versionWords
        version.alignment = .right
        for label in [what, promise] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 2
        }
        rows = App.credited.map { CreditRow($0) }
        rows.forEach { list.addSubview($0) }
        licence.stringValue = "MIT licence. Made by ysrdevs."
        site.action = { NSWorkspace.shared.open(App.website) }
        source.action = { NSWorkspace.shared.open(App.sourcePage) }
        updates.action = { Updates.check(byHand: true) }
        for view in [board, version, what, promise, site, source, updates, heading, list, licence] as [NSView] { root.addSubview(view) }
        layOut()
    }

    /// "Version 1.4.0 (11)"
    static var versionWords: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return "Version \(App.version)" + (build.map { " (\($0))" } ?? "")
    }

    var isOpen: Bool { panel.isVisible }

    func open() {
        if MainWindow.offScreen {
            panel.setFrameOrigin(CGPoint(x: -30000, y: -30000))
            panel.orderFrontRegardless()
            return
        }
        if !panel.isVisible { panel.center() }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel.orderOut(nil) }

    private func layOut() {
        let inset: CGFloat = 22, width = Self.width - inset * 2
        board.frame = CGRect(x: 0, y: 0, width: Self.width, height: board.tall)
        var y = board.tall + 20
        for label in [what, promise] {
            let height = ceil(label.sizeThatFits(CGSize(width: width, height: 200)).height)
            label.frame = CGRect(x: inset, y: y, width: width, height: height)
            y += height + 6
        }
        y += 12
        var x = inset
        for button in [site, source, updates] {
            button.frame = CGRect(x: x, y: y, width: button.fitting, height: QuietButton.height)
            x += button.fitting + 8
        }
        y += QuietButton.height + 28
        heading.frame = CGRect(x: inset, y: y, width: width, height: 14)
        y += 14 + 4
        var down: CGFloat = 0
        for row in rows {
            let height = row.height(at: width)
            row.frame = CGRect(x: 0, y: down, width: width, height: height)
            down += height
        }
        list.frame = CGRect(x: inset, y: y, width: width, height: down)
        y = list.frame.maxY + 20
        withoutAnimation { foot.frame = CGRect(x: 0, y: y, width: Self.width, height: 1) }
        y += 1 + 14
        licence.frame = CGRect(x: inset, y: y, width: width * 0.6, height: 16)
        version.frame = CGRect(x: inset + width * 0.6, y: y, width: width * 0.4, height: 16)
        y += 16 + 14
        panel.setContentSize(CGSize(width: Self.width, height: y))
        root.frame = CGRect(x: 0, y: 0, width: Self.width, height: y)
    }
}
