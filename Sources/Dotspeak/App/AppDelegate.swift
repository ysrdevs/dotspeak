import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate?

    /// Whether macOS opened the app at login, and not the user by hand: then no window is put in their way.
    private static var openedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// What the window opens on: the welcome page until it was seen through, then wherever it was.
    static var firstPane: RootView.Pane? { Preferences.shared.welcomed ? nil : .welcome }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        let atLogin = Self.openedAtLogin
        installMainMenu()
        Self.wire()
        if DebugTools.runIfAsked() { return }

        // First of all, so that the answers are there by the time something shows them.
        Setup.look()
        History.shared.load()
        Recordings.shared.load()
        Hotkeys.apply()
        KeyWatcher.shared.start()
        StatusItemController.shared.install()
        Updates.start()
        Listener.learnLanguages()
        // Once the app has been set up, the language is loaded ahead of the first dictation. Nothing is
        // listened to and nothing is fetched for it.
        Rest.start()
        if Preferences.shared.welcomed {
            Listener.warmUp(language: Preferences.shared.heardLanguage)
            // A model that was chosen is loaded too, and the one that tidies if one is in use, so that the
            // first dictation does not wait for them. Opened at login, the Mac has a great deal else to
            // open: they are loaded a moment later, or, told to leave after a time, when the key first
            // goes down.
            let rests = Preferences.shared.restsAfter
            if !atLogin || rests == 0 { Rest.wake() } else if rests < 0 { Rest.wakeSoon() }
            if Preferences.shared.editsBySpeech { Editor.warm() }
        }
        // The door for other programs opens only if it was switched on in Settings.
        LocalServer.shared.apply()
        // The first time, the window says what macOS will ask about and why. Nothing is asked until a button is pressed.
        if !atLogin { MainWindow.shared.show(Self.firstPane) }
        launched = true
        if !opened.isEmpty { write(opened) }
        opened = []
    }

    /// Coming back from System Settings is when an answer has most likely changed.
    func applicationDidBecomeActive(_ notification: Notification) {
        if launched { Setup.look() }
    }

    /// Whether the app has finished starting. Files it was opened with arrive before that.
    private var launched = false
    private var opened: [URL] = []

    /// A sound file or a film opened with Dotspeak, or dropped on its icon, is written down.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard App.scratchHome == nil else { return }
        if launched { write(urls) } else { opened += urls }
    }

    private func write(_ urls: [URL]) {
        // Not before the introduction has been seen through: it has the window to itself.
        guard Preferences.shared.welcomed else { return }
        MainWindow.shared.show(.recordings)
        Recordings.shared.take(urls)
    }

    /// Joins the parts: what the keys do, and the small panel that follows a dictation. The checks run with
    /// the same wiring.
    static func wire() {
        Dictation.wire()
        Hud.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Hotkeys.holdEscape(false)
        Hotkeys.release()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app again while it runs shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindow.shared.show()
        return false
    }

    private func installMainMenu() {
        let main = NSMenu()
        func add(_ menu: NSMenu) {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }

        let app = NSMenu(title: App.name)
        app.addItem(ActionItem("About \(App.name)") { App.about() })
        app.addItem(ActionItem("Check for Updates…") { Updates.check(byHand: true) })
        app.addItem(.separator())
        app.addItem(ActionItem("Settings…", key: ",") { MainWindow.shared.show(.settings) })
        app.addItem(.separator())
        app.addItem(withTitle: "Hide \(App.name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit \(App.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(app)

        let file = NSMenu(title: "File")
        file.addItem(ActionItem("Write Down a Recording…", key: "o") { Recordings.shared.choose() })
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        add(file)

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        add(edit)

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(ActionItem("\(App.name)", key: "0") { MainWindow.shared.show() })
        add(window)
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }
}
