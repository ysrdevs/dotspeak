import AppKit

/// The menu of the menu bar item: a dictation with nothing held, the last one again, and the app's own choices.
@MainActor
enum AppMenu {
    static func build() -> NSMenu {
        let menu = NSMenu()
        fill(menu)
        return menu
    }

    /// How to dictate, as one line.
    static var hint: String {
        let key = Preferences.shared.holdKey
        if key != .none, Trust.granted { return "Or hold \(key.word) in any app and speak" }
        if let shortcut = Hotkeys.shortcut { return "Or hold \(shortcut.words) in any app and speak" }
        return "No key is set for dictating"
    }

    static func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let dictation = Dictation.shared
        let start = ActionItem(dictation.isListening ? "Finish Dictation" : "Start Dictation", enabled: dictation.state != .writing) {
            Dictation.shared.toggle()
        }
        menu.addItem(start)
        menu.addItem(.heading(hint))
        if Setup.missing {
            menu.addItem(ActionItem("Finish Setup…") { MainWindow.shared.show(.welcome) })
        }
        menu.addItem(.separator())
        let newest = History.shared.entries.first
        menu.addItem(ActionItem("Copy Last Dictation", enabled: newest != nil) {
            if let newest { Typist.copy(newest.text) }
        })
        let fix = ActionItem("Fix Last Dictation…", enabled: newest != nil && dictation.state == .idle) { FixWindow.shared.fixLast() }
        if let keys = Hotkeys.fixShortcut, let key = keys.menuKey {
            fix.keyEquivalent = key
            fix.keyEquivalentModifierMask = keys.modifiers
        }
        menu.addItem(fix)
        menu.addItem(ActionItem("Write Down a Recording…", enabled: Preferences.shared.welcomed) { Recordings.shared.choose() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Open \(App.name)") { MainWindow.shared.show() })
        menu.addItem(ActionItem("Settings…", key: ",") { MainWindow.shared.show(.settings) })
        let login = LoginItem.state
        menu.addItem(ActionItem(login == .needsApproval ? "Open at Login (allow it in System Settings)" : "Open at Login", checked: login != .off) {
            if login == .needsApproval { LoginItem.openSystemSettings() } else { LoginItem.set(login == .off) }
        })
        let colour = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        let colours = NSMenu()
        colours.autoenablesItems = false
        for accent in Accent.allCases {
            colours.addItem(ActionItem(accent.title, checked: Preferences.shared.accent == accent) { choose(accent) })
        }
        colour.submenu = colours
        menu.addItem(colour)
        menu.addItem(.separator())
        menu.addItem(ActionItem(Updates.waitingVersion.map { "Update to \($0)…" } ?? "Check for Updates…") {
            Updates.check(byHand: true)
        })
        menu.addItem(.separator())
        menu.addItem(ActionItem("About \(App.name)") {
            App.about()
        })
        menu.addItem(ActionItem("Quit \(App.name)", key: "q") { NSApp.terminate(nil) })
    }

    /// Lights the dots in another colour, everywhere at once.
    static func choose(_ accent: Accent) {
        Preferences.shared.accent = accent
        NotificationCenter.default.post(name: .lookChanged, object: nil)
        Updates.accentChanged()
    }
}

/// The item in the menu bar: a click opens its menu.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    static let shared = StatusItemController()

    private(set) var item: NSStatusItem?
    private let menu = NSMenu()
    /// The menu while it is open.
    private weak var open: NSMenu?

    /// Debug: a scratch home keeps a run out of the menu bar unless DOTSPEAK_MENU=on asks for the item.
    static let disabled = App.environment["DOTSPEAK_MENU"] == "off" || (App.scratchHome != nil && App.environment["DOTSPEAK_MENU"] != "on")

    func install() {
        guard !Self.disabled, item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.icon()
        item.button?.setAccessibilityLabel(App.name)
        item.button?.toolTip = App.name
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        self.item = item
    }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: .trustChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let open = self?.open { AppMenu.fill(open) } }
        }
    }

    /// The menu opens at once with what macOS last said. If that has changed since, it is put right while open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        AppMenu.fill(menu)
        Setup.look()
    }

    func menuWillOpen(_ menu: NSMenu) { open = menu }
    func menuDidClose(_ menu: NSMenu) { open = nil }

    /// How many dots high each bar of the menu bar picture is.
    static let bars = [2, 5, 3, 6, 4]

    /// A voice as bars of dots. A template, so the menu bar inks it itself.
    static func icon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            // The bars stand a little apart, so they read as bars and not as one shape.
            let across: CGFloat = 3.3, pitch: CGFloat = 2.3, dot: CGFloat = 1.9
            let left = (18 - across * CGFloat(bars.count - 1)) / 2
            for (column, tall) in bars.enumerated() {
                let top = 9 - pitch * CGFloat(tall - 1) / 2
                for row in 0..<tall {
                    let x = left + CGFloat(column) * across, y = top + CGFloat(row) * pitch
                    NSBezierPath(ovalIn: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot)).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
