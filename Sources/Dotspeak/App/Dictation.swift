import AppKit
import os

extension Notification.Name {
    /// Posted when a dictation starts, hears something, or ends.
    static let dictationChanged = Notification.Name("DotspeakDictationChanged")
}

/// One dictation from the key going down to the text landing: joins the key, the listening, the rules, the
/// typing and the history.
@MainActor
final class Dictation {
    static let shared = Dictation()

    enum State: Equatable {
        case idle
        /// Listening while the key is held.
        case listening
        /// Listening with nothing held.
        case locked
        /// The key is up and the last words are being written down.
        case writing
    }

    /// A word for the small panel after a dictation, with a line under it.
    struct Message: Equatable {
        var title: String
        var detail: String
        var good: Bool
        /// True when it only says that things went as they were meant to: the pill does not stay for it.
        var routine = false
    }

    private(set) var state = State.idle
    /// What is heard so far.
    private(set) var heard = ""
    /// How things stand, when there is something to say: "Fetching English from Apple".
    private(set) var note = ""
    /// The microphone has started and this dictation is being heard. A Bluetooth microphone takes a moment
    /// to start, and the panel says so by staying unlit until it has.
    private(set) var hearing = false
    /// When the key last went down, and how long after it the microphone was heard. For the log and for checks.
    private var pressed = Date()
    private(set) var lastStart: TimeInterval = 0
    private(set) var message: Message?
    private(set) var began = Date()
    /// How loud the voice is, as it comes in. The panel draws it.
    var onLevel: (Float) -> Void = { _ in }
    /// The same in finer pieces, for a meter that moves with the voice: levels in order, and how long each lasts.
    var onVoice: ([Float], Double) -> Void = { _, _ in }

    private var logic = KeyLogic()
    private let listener = Listener()
    private var pending: DispatchWorkItem?
    private var ticker: Timer?
    private var app = ""
    /// The text that was selected when the dictation began, when what is said is what to do with it.
    private(set) var editing: String?
    /// The app the dictation began in, for what it is and what page it shows.
    private var target: NSRunningApplication?
    /// What is writing this dictation down.
    private(set) var engine = Engine.mac
    /// Counts dictations, so an answer that comes late is not taken for the next one's.
    private var run = 0
    private var shownSecond = -1
    /// How many times the microphone was opened in this run. For checks.
    private(set) var begun = 0
    /// How many dictations ended in words, typed or copied.
    private(set) var written = 0

    /// The key must stay down this long before the microphone opens: fn with an arrow key is not a dictation.
    static var settle: TimeInterval = 0.15
    /// How long the last words may take to be written down before what is there is used.
    static var patience: TimeInterval = 6
    /// A dictation left running with nothing held ends by itself after this long.
    static var longest: TimeInterval = 600
    /// How long a word stays on the panel after a dictation.
    static var linger: TimeInterval = 1.5

    private static let log = Logger(subsystem: "com.ysr.dotspeak", category: "microphone")

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var isListening: Bool { state == .listening || state == .locked }
    var elapsed: TimeInterval { Date().timeIntervalSince(began) }

    private init() {
        listener.onHeard = { [weak self] text in
            MainActor.assumeIsolated {
                guard let self, self.isListening else { return }
                self.heard = text
                self.changed()
            }
        }
        listener.onLevel = { [weak self] level in
            MainActor.assumeIsolated {
                guard let self, self.isListening else { return }
                self.onLevel(level)
            }
        }
        listener.onVoice = { [weak self] levels, each in
            MainActor.assumeIsolated {
                guard let self, self.isListening else { return }
                self.onVoice(levels, each)
            }
        }
        listener.onNote = { [weak self] words in
            MainActor.assumeIsolated {
                guard let self, self.state != .idle else { return }
                self.note = words
                self.changed()
            }
        }
        listener.onProblem = { [weak self] words in
            MainActor.assumeIsolated { self?.fail(words) }
        }
        listener.onFirstSound = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isListening, !self.hearing else { return }
                self.hearing = true
                self.lastStart = Date().timeIntervalSince(self.pressed)
                Self.log.notice("The microphone was heard \(Int((self.lastStart * 1000).rounded()), privacy: .public) ms after the key, \(Int((Date().timeIntervalSince(self.began) * 1000).rounded()), privacy: .public) ms after it was opened")
                self.changed()
            }
        }
    }

    /// Joins the keys to the dictation. The checks run with the same wiring.
    static func wire() {
        KeyWatcher.shared.onDown = { shared.down(held: true) }
        KeyWatcher.shared.onUp = { shared.up() }
        KeyWatcher.shared.onOther = { shared.other() }
        Hotkeys.onDown = { shared.down(held: false) }
        Hotkeys.onUp = { shared.up() }
        Hotkeys.onEscape = { shared.escape() }
        Hotkeys.onFix = { if shared.state == .idle { FixWindow.shared.fixLast() } }
    }

    // MARK: Keys

    /// The dictation key went down. `held` is the fn or modifier key, which waits a moment before it counts.
    func down(held: Bool) {
        if state == .idle { pressed = Date() }
        act(logic.down(at: now), settle: held)
    }

    func up() {
        act(logic.up(at: now))
        // A quick tap never opens the microphone: only its second press does.
        if case .tapped = logic.state, let pending {
            pending.cancel()
            self.pending = nil
        }
    }
    func other() { act(logic.otherKey()) }

    /// Escape: the dictation is called off and nothing is typed.
    func escape() {
        let was = isListening
        act(logic.abandon())
        if was { say("CANCELLED", "Nothing was typed", good: false, routine: true) }
    }

    /// From the menu: starts listening with nothing held, or ends a dictation that is running.
    func toggle() {
        if isListening {
            logic.reset()
            finish()
        } else if state == .idle {
            logic.startLocked()
            begin()
        }
    }

    private func act(_ action: KeyLogic.Action?, settle: Bool = false) {
        switch action {
        case .start:
            startTicking()
            if settle {
                let work = DispatchWorkItem { [weak self] in self?.begin() }
                pending = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle, execute: work)
            } else {
                begin()
            }
        case .lock:
            pending?.cancel()
            if state == .idle {
                begin()
            } else if state == .listening {
                state = .locked
                changed()
            }
        case .finish:
            finish()
        case .cancel:
            cancel()
        case nil:
            break
        }
    }

    private func startTicking() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        act(logic.tick(at: now))
        guard isListening else {
            if !logic.isListening { stopTicking() }
            return
        }
        if elapsed >= Self.longest {
            logic.reset()
            finish()
        } else if Int(elapsed) != shownSecond {
            shownSecond = Int(elapsed)
            changed()
        }
    }

    // MARK: A dictation

    private func begin() {
        pending = nil
        guard state == .idle else { return }
        let mine = run + 1, wrote = written
        switch MicPermission.toListen(gone: { [weak self] in
            // Taken away since macOS last said yes. A dictation that ended in words was heard all the same.
            if let self, self.run == mine, self.written == wrote { self.refused() }
        }) {
        case .granted:
            break
        case .unknown:
            // The first time: macOS puts its question, and the next press dictates.
            logic.reset()
            stopTicking()
            MicPermission.request { [weak self] granted in
                if granted { self?.say("READY", "Hold the key and speak", good: true) } else { self?.say("NO MICROPHONE", "macOS has not allowed it", good: false) }
            }
            return
        case .denied:
            refused()
            return
        }
        MicTest.shared.stop()
        run = mine
        begun += 1
        heard = ""
        note = ""
        hearing = false
        // Begun from the menu, no key went down.
        if Date().timeIntervalSince(pressed) > 1 { pressed = Date() }
        message = nil
        shownSecond = -1
        target = NSWorkspace.shared.frontmostApplication
        app = target?.localizedName ?? ""
        // With text selected, and when it was asked for, what is said is an instruction for that text.
        editing = nil
        if Preferences.shared.editsBySpeech, Editor.standing == .ready, let selected = Typist.selectedText(),
           selected.contains(where: { !$0.isWhitespace }), selected.count <= Editor.longest {
            editing = selected
            note = "Say what to change in the selected text"
        }
        began = Date()
        state = logic.isLocked ? .locked : .listening
        Hotkeys.holdEscape(true)
        startTicking()
        let preferences = Preferences.shared
        engine = Scribes.current(language: preferences.language)
        // Models that were let go are loaded while the first words are said. The microphone does not wait.
        Rest.wake()
        listener.begin(language: preferences.heardLanguage, tells: preferences.tellsLanguage, microphone: preferences.microphone, terms: preferences.terms.map(\.write), engine: engine, tidy: preferences.cleansUp)
        changed()
    }

    private func finish() {
        if let pending {
            // The key came up before the microphone opened.
            pending.cancel()
            self.pending = nil
            stopTicking()
            return
        }
        guard isListening else { return }
        state = .writing
        stopTicking()
        Hotkeys.holdEscape(false)
        let seconds = elapsed
        let mine = run
        var done = false
        let write: (String) -> Void = { [weak self] said in
            guard let self, !done, mine == self.run, self.state == .writing else { return }
            done = true
            self.write(said, seconds: seconds)
        }
        listener.end { said in MainActor.assumeIsolated { write(said) } }
        // Speech recognition that does not answer does not take the words down with it. A model is given
        // longer for a long dictation, and longer still when it has yet to be loaded.
        var patience = Self.patience
        if engine != .mac { patience += seconds * 0.3 + (Scribes.shared.isReady(engine) ? 0 : 30) }
        DispatchQueue.main.asyncAfter(deadline: .now() + patience) { [weak self] in
            guard let self, !done, mine == self.run else { return }
            self.listener.cancel()
            write(self.heard)
        }
        changed()
    }

    /// How long the model that tidies may take over a text before the text is typed as it is: a second,
    /// and more for a long one.
    static func tidyingTime(for text: String) -> TimeInterval { tidyingStart + Double(text.count) * 0.004 }
    static var tidyingStart: TimeInterval = 1

    private func write(_ said: String, seconds: Double) {
        let options = Preferences.shared.rules(for: said)
        let text = Rules.apply(said, options)
        if let selected = editing {
            change(selected, as: text, said: said, seconds: seconds)
            return
        }
        // A model goes over the text when one is asked for, loaded, and knows the language. One that was
        // let go is loading since the key went down, and is waited for as long as a slow one would be: no
        // model holds the words back for longer than that.
        // It is told where the text goes: the app, and the end of the sentence the text carries on.
        let ready = Polisher.wanted && (Polisher.shared.isReady || Polisher.shared.isLoading) && !text.isEmpty
        let hint = ready ? Polish.hint(Preferences.shared.tone, in: place()) : Polish.Hint()
        guard ready, Polish.wants(text, language: options.language, snippets: options.snippets, hint: hint) else {
            land(text, said: said, seconds: seconds)
            return
        }
        let mine = run
        var done = false
        let finish: (String?) -> Void = { [weak self] tidy in
            guard let self, !done, mine == self.run, self.state == .writing else { return }
            done = true
            self.land(tidy.flatMap { $0.isEmpty ? nil : $0 } ?? text, said: said, seconds: seconds)
        }
        let patience = Self.tidyingTime(for: text)
        Polisher.shared.tidy(text, hint: hint, terms: options.terms, within: patience) { tidy in
            DispatchQueue.main.async { MainActor.assumeIsolated { finish(tidy) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + patience + 0.05) { finish(nil) }
    }

    /// What was said is what to do with the selected text: a model changes it, and it is typed over the
    /// selection. When the model has nothing to offer, the text is left as it was.
    private func change(_ selected: String, as instruction: String, said: String, seconds: Double) {
        guard !instruction.isEmpty else {
            state = .idle
            heard = ""
            note = ""
            editing = nil
            say("NOTHING HEARD", "Say what to change", good: false)
            return
        }
        let mine = run
        heard = ""
        note = "Changing the text"
        changed()
        Editor.edit(selected, as: instruction) { [weak self] result in
            guard let self, mine == self.run, self.state == .writing else { return }
            self.state = .idle
            self.note = ""
            self.editing = nil
            guard let result, result != selected else {
                self.say("NOT CHANGED", "The text was left as it was", good: false)
                return
            }
            let outcome = Typist.typeOver(result)
            self.written += 1
            self.lastTarget = self.target
            History.shared.add(Entry(date: Date(), text: result, heard: said, app: self.app, seconds: seconds, words: Rules.wordCount(result), copied: outcome == .copied, before: selected))
            if outcome == .typed {
                self.say("CHANGED", Self.firstLine(result), good: true, routine: true)
            } else {
                self.say("COPIED", "Paste it with ⌘V", good: true)
            }
        }
    }

    /// Where the text is about to go: the app the dictation began in, the page it shows if it is a browser,
    /// and what stands before the cursor. Read on this Mac for the model that tidies, and kept nowhere.
    private func place() -> Polish.Place {
        Polish.Place(app: app, bundle: target?.bundleIdentifier ?? "", site: Typist.site(of: target), before: Typist.textBeforeCursor(Polish.most + 40) ?? "")
    }

    /// The text is ready: it is typed and kept.
    private func land(_ text: String, said: String, seconds: Double) {
        state = .idle
        heard = ""
        note = ""
        guard !text.isEmpty else {
            say("NOTHING HEARD", "Hold the key while you speak", good: false)
            return
        }
        let outcome = Typist.type(text)
        written += 1
        lastTarget = target
        History.shared.add(Entry(date: Date(), text: text, heard: said, app: app, seconds: seconds, words: Rules.wordCount(text), copied: outcome == .copied))
        // Whoever has dictated needs no welcome any more.
        if !Preferences.shared.welcomed { Preferences.shared.welcomed = true }
        if outcome == .typed {
            say("TYPED", Self.firstLine(text), good: true, routine: true)
        } else {
            say("COPIED", Typist.secureInput ? "A password field is open. Paste with ⌘V" : "Paste it with ⌘V", good: true)
        }
    }

    private func cancel() {
        pending?.cancel()
        pending = nil
        stopTicking()
        guard isListening else { return }
        run += 1
        listener.cancel()
        Hotkeys.holdEscape(false)
        state = .idle
        heard = ""
        note = ""
        editing = nil
        changed()
    }

    private func fail(_ words: String) {
        guard state != .idle else { return }
        // A Mac with no microphone of its own, and none connected.
        let none = words == Microphone.noneFound
        drop()
        say(none ? "NO MICROPHONE" : "STOPPED", none ? "Connect one to dictate" : words, good: false)
    }

    /// macOS does not let the microphone be listened to: that is said, and the page shown where it can be allowed.
    private func refused() {
        if state != .idle { listener.cancel() }
        drop()
        say("NO MICROPHONE", "Allow it in System Settings", good: false)
        MainWindow.shared.show(.welcome)
    }

    /// Lets go of the dictation as it stands.
    private func drop() {
        run += 1
        logic.reset()
        stopTicking()
        Hotkeys.holdEscape(false)
        state = .idle
        heard = ""
        note = ""
        editing = nil
    }

    /// The app the last dictation was typed in, for putting it right there.
    private(set) var lastTarget: NSRunningApplication?

    /// Shows a word on the panel for a moment, for something done outside a dictation.
    func tell(_ title: String, _ detail: String, good: Bool) {
        guard state == .idle else { return }
        say(title, detail, good: good)
    }

    /// Shows a word on the panel for a moment.
    private func say(_ title: String, _ detail: String, good: Bool, routine: Bool = false) {
        let next = Message(title: title, detail: detail, good: good, routine: routine)
        message = next
        changed()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.linger) { [weak self] in
            guard let self, self.message == next, self.state == .idle else { return }
            self.message = nil
            self.changed()
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: .dictationChanged, object: nil)
    }

    /// The start of a text, on one line, for the panel.
    static func firstLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
