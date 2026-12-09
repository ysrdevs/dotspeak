import AppKit

/// A made-up morning of dictating, for pictures and checks. Nothing of anybody's real words is in it.
@MainActor
enum Demo {
    /// DOTSPEAK_DEMO names the scene: history, empty, dictionary, snippets, settings, welcome, welcome-access,
    /// welcome-models, hud, hud-locked, hud-typed, hud-copied, hud-short.
    static let scene = App.environment["DOTSPEAK_DEMO"] ?? "history"

    /// The time on the made-up Mac's clock, today: pictures taken on different days then say the same.
    nonisolated static var clock: Date { Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date()) ?? Date() }

    static let terms = [
        Term(write: "Dotspeak", heard: ["dot speak", "dots peak"]),
        Term(write: "Nadia", heard: ["nadya"]),
        Term(write: "GitHub", heard: ["git hub"]),
        Term(write: "Kubernetes", heard: ["cooper netties"]),
        Term(write: "Saoirse", heard: ["sir sha", "seer sha"]),
    ]

    static let snippets = [
        Snippet(trigger: "my address", text: "12 Example Road\nSpringfield"),
        Snippet(trigger: "sign off", text: "Best,\nSam"),
        Snippet(trigger: "meeting link", text: "https://example.com/meet/sam"),
    ]

    /// What was dictated, newest first: the text, the app, how long ago in minutes, and for how many seconds.
    static let said: [(text: String, app: String, ago: Double, seconds: Double)] = [
        ("Hi Nadia, the photos from Saturday are in. Pick the ones you like and I'll print them.", "Mail", 2, 7),
        ("Refactor the parser so it reads one line at a time, then add a test for empty input.", "Xcode", 14, 8),
        ("Dinner is at 7:30 on Thursday.", "Messages", 38, 4),
        ("Pick up milk, eggs and coffee on the way home.", "Notes", 61, 5),
        ("The new shelf arrives on Tuesday.\n\nCan you be home between two and four?", "Messages", 95, 9),
        ("Three things for the release: update the screenshots, write the notes, and check the download link.", "Notes", 26 * 60, 11),
        ("Thanks, that works for me.", "Slack", 27 * 60, 2),
        ("Ask Saoirse whether the Kubernetes upgrade can wait until next week.", "Slack", 28 * 60, 7),
        ("Best,\nSam", "Mail", 50 * 60, 2),
    ]

    /// Fills the dictionary, the snippets and the history.
    static func fill(now: Date = Demo.clock) {
        Preferences.shared.terms = terms
        Preferences.shared.snippets = snippets
        History.shared.clear()
        for item in said.reversed() {
            History.shared.add(Entry(date: now.addingTimeInterval(-item.ago * 60), text: item.text, heard: item.text.lowercased(), app: item.app, seconds: item.seconds, words: Rules.wordCount(item.text)))
        }
        NotificationCenter.default.post(name: .entriesChanged, object: nil)
    }

    /// A voice for the small panel's picture: it rises and falls like speech.
    static let voice: [Float] = [0.1, 0.3, 0.55, 0.35, 0.7, 0.95, 0.6, 0.3, 0.12, 0.34, 0.68, 0.4, 0.2, 0.5, 0.9, 0.66, 0.36, 0.7, 0.42, 0.2, 0.36]

    /// Sets the scene and hands back the view to take the picture of.
    static func stage() -> NSView {
        HistoryPane.now = { Demo.clock }
        Editor.pretendedStanding = .ready
        if scene.hasPrefix("hud") { return hud() }
        if scene == "about" {
            AboutWindow.shared.open()
            return AboutWindow.shared.root
        }
        if scene == "fix" {
            fill()
            if let newest = History.shared.entries.first { FixWindow.shared.open(newest) }
            FixWindow.shared.text = said[0].text.replacingOccurrences(of: "Nadia", with: "Nadja")
            return FixWindow.shared.root
        }
        if scene != "empty", !scene.hasPrefix("welcome") { fill() }
        let pane: RootView.Pane
        switch scene {
        case "dictionary": pane = .dictionary
        case "snippets": pane = .snippets
        case "settings", "settings-test": pane = .settings
        case "welcome", "welcome-access", "welcome-models", "welcome-try": pane = .welcome
        default: pane = .history
        }
        if scene == "welcome-models" { pretendModels() }
        MainWindow.shared.show(pane)
        // The microphone test while it runs, with a made-up voice.
        if scene == "settings-test" { MicTest.shared.begin() }
        if scene == "welcome-access" { MainWindow.shared.root.welcome.go(to: .access, moving: false) }
        if scene == "welcome-models" { MainWindow.shared.root.welcome.go(to: .models, moving: false) }
        if scene == "welcome-try" { MainWindow.shared.root.welcome.go(to: .practice, moving: false) }
        return MainWindow.shared.root
    }

    /// The models as a picture shows them: one in use, one on its way, one not asked for.
    static func pretendModels() {
        WelcomePane.pretended = [.nano: .here(inUse: true), .transcribe: .fetching(0.43), .parakeet: .absent(canFetch: true, problem: nil)]
        WelcomePane.pretendedTidier = .absent(canFetch: true, problem: nil)
    }

    private static func hud() -> NSView {
        let hud = Hud.shared
        hud.panel.setFrameOrigin(CGPoint(x: -30000, y: -20000))
        hud.panel.orderFrontRegardless()
        let view = hud.view
        hud.fit(scene == "hud-short" ? HudView.pill : HudView.size)
        switch scene {
        case "hud-short":
            view.show(state: .listening, heard: "Hi Nadia, the photos from Saturday are in.", note: "", message: nil, elapsed: 5, key: "fn", live: false)
            view.small.set(voice)
        case "hud-locked":
            view.show(state: .locked, heard: "", note: "", message: nil, elapsed: 2, key: "fn")
            view.meter.set(Array(voice.suffix(6)))
        case "hud-typed":
            view.show(state: .idle, heard: "", note: "", message: Dictation.Message(title: "TYPED", detail: said[0].text, good: true), elapsed: 0, key: "fn")
        case "hud-copied":
            view.show(state: .idle, heard: "", note: "", message: Dictation.Message(title: "COPIED", detail: "Paste it with ⌘V", good: true), elapsed: 0, key: "fn")
        default:
            view.show(state: .listening, heard: "Hi Nadia, the photos from Saturday are in. Pick the ones you", note: "", message: nil, elapsed: 5, key: "fn")
            view.meter.set(voice)
        }
        return view
    }
}
