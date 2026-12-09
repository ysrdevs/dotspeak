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
        let name = Make.label(size: 12.5, weight: .medium, color: Look.label)
        let by = Make.label(size: 11.5, color: Look.secondary)
        private let rule = CALayer.plain()

        init(_ credit: App.Credit, ruled: Bool) {
            super.init(frame: .zero)
            wantsLayer = true
            rule.backgroundColor = RGB.white.cg(0.06)
            rule.isHidden = !ruled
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
            35 + ceil(by.sizeThatFits(CGSize(width: width - Look.inset * 2, height: 100)).height)
        }

        override func layout() {
            super.layout()
            withoutAnimation { rule.frame = CGRect(x: Look.inset, y: 0, width: bounds.width - Look.inset * 2, height: 1) }
            name.frame = CGRect(x: Look.inset, y: 9, width: bounds.width - Look.inset * 2, height: 17)
            by.frame = CGRect(x: Look.inset, y: 27, width: bounds.width - Look.inset * 2, height: bounds.height - 35)
        }
    }

    private let panel: Panel
    let root = FlippedView()
    private let icon = NSImageView()
    let name = DotDisplayView(columns: 47, pitch: 3, align: .left)
    let version = Make.label(size: 12, color: Look.secondary)
    let what = Make.label("Hold a key, speak, and the words are typed where the cursor is.", size: 13, color: Look.label)
    let promise = Make.label("Free and open source. What you say is written down on this Mac, and stays on it.", size: 12, color: Look.secondary)
    let site = QuietButton("Website", symbol: "globe")
    let source = QuietButton("Source Code", symbol: "chevron.left.forwardslash.chevron.right")
    let updates = QuietButton("Check for Updates", symbol: "arrow.down.circle")
    let heading = Make.label("BUILT ON", size: 10, weight: .semibold, color: Look.tertiary)
    private let card = FlippedView()
    private(set) var rows: [CreditRow] = []
    let licence = Make.label(size: 11.5, color: Look.tertiary)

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
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        name.showsGrid = false
        name.set(App.name.uppercased(), lit: Look.accent)
        version.stringValue = Self.versionWords
        for label in [what, promise] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 2
        }
        card.wantsLayer = true
        card.layer?.backgroundColor = Look.well.cg()
        card.layer?.cornerRadius = 12
        rows = App.credited.enumerated().map { CreditRow($1, ruled: $0 > 0) }
        rows.forEach { card.addSubview($0) }
        licence.stringValue = "MIT licence. Made by ysrdevs."
        site.action = { NSWorkspace.shared.open(App.website) }
        source.action = { NSWorkspace.shared.open(App.sourcePage) }
        updates.action = { Updates.check(byHand: true) }
        for view in [icon, name, version, what, promise, site, source, updates, heading, card, licence] as [NSView] { root.addSubview(view) }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.name.set(App.name.uppercased(), lit: Look.accent) }
        }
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
        let inset: CGFloat = 24, width = Self.width - inset * 2
        icon.frame = CGRect(x: inset - 4, y: 40, width: 68, height: 68)
        let beside = icon.frame.maxX + 14
        name.frame.origin = CGPoint(x: beside, y: 54)
        version.frame = CGRect(x: beside, y: name.frame.maxY + 10, width: Self.width - beside - inset, height: 16)
        var y = icon.frame.maxY + 20
        for label in [what, promise] {
            let height = ceil(label.sizeThatFits(CGSize(width: width, height: 200)).height)
            label.frame = CGRect(x: inset, y: y, width: width, height: height)
            y += height + 6
        }
        y += 10
        var x = inset
        for button in [site, source, updates] {
            button.frame = CGRect(x: x, y: y, width: button.fitting, height: QuietButton.height)
            x += button.fitting + 8
        }
        y += QuietButton.height + 24
        heading.frame = CGRect(x: inset, y: y, width: width, height: 13)
        y += 21
        var down: CGFloat = 0
        for row in rows {
            let height = row.height(at: width)
            row.frame = CGRect(x: 0, y: down, width: width, height: height)
            down += height
        }
        card.frame = CGRect(x: inset, y: y, width: width, height: down)
        y = card.frame.maxY + 16
        licence.frame = CGRect(x: inset, y: y, width: width, height: 16)
        y += 16 + inset
        panel.setContentSize(CGSize(width: Self.width, height: y))
        root.frame = CGRect(x: 0, y: 0, width: Self.width, height: y)
    }
}
