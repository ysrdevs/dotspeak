import AppKit

/// Checks of everything but the updates: the rules, the key, a whole made-up dictation, the clipboard, the
/// history and the window's pages. Nothing here opens the microphone, watches a key, presses one, touches the
/// Mac's clipboard or asks macOS anything.
@MainActor
enum CoreSelfTest {
    private static var pasteCount = 0
    private static var lastPaste: String?

    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }

    private static func wait(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    static func run() async -> Int {
        rules()
        polish()
        keyLogic()
        words()
        panel()
        Typist.onPretendPaste = { text in
            pasteCount += 1
            lastPaste = text
        }
        defer {
            Typist.onPretendPaste = nil
            lastPaste = nil
            pasteCount = 0
        }
        await clipboard()
        await dictation()
        history()
        pages()
        return SelfTest.finish()
    }

    // MARK: What writes the words down

    /// What can be checked with no model on this Mac. The models themselves have a check of their own.
    private static func engines(_ settings: SettingsPane) {
        check(Preferences.shared.engine == .mac && settings.engine.title == "Mac's Own", "engines: the Mac's own recognition writes the words down until something else is chosen")
        check(!Models.shared.has(.parakeet) && !Models.shared.canFetch(.parakeet), "engines: in a test run no model is here and none is fetched")
        let items = settings.engineItems()
        let listed = items.prefix(Engine.allCases.count)
        check(items.count == Engine.allCases.count + 2 && listed[0].state == .on && listed.dropFirst().allSatisfy { !$0.isEnabled }, "engines: the menu lists every one, and only what can be chosen can be")
        check(items[items.count - 2].isSeparatorItem && items.last?.title == "Show Models Folder" && items.last?.isEnabled == true, "engines: and ends with the way to the folder the models are kept in")
        settings.choose(.parakeet)
        check(Preferences.shared.engine == .mac && !Models.shared.isFetching(.parakeet), "engines: choosing a model that cannot be fetched changes nothing")
        Preferences.shared.engine = .parakeet
        settings.refresh()
        check(Scribes.current(language: "en-US") == .mac && settings.engine.title == "Mac's Own", "engines: a model that was chosen and is not here leaves the work to the Mac's own")
        Preferences.shared.engine = .mac
        check(Engine.parakeet.writes("en-US") && Engine.parakeet.writes("uk-UA") && !Engine.parakeet.writes("ja-JP") && Engine.nano.writes("ja-JP") && !Engine.nano.writes("sv-SE") && Engine.mac.writes("th-TH"), "engines: each knows its languages")
        check(Engine.parakeet.files.count == 20 && Engine.parakeet.size == "632 MB" && Engine.parakeet.source?.host == "huggingface.co", "engines: Parakeet is 20 files, 632 MB, from one fixed revision")
        let kept = ModelSource(URL(string: "https://example.com/models/nano/")!, flat: true)
        check(kept.address(of: "Encoder8.mlmodelc/weights/weight.bin").absoluteString == "https://example.com/models/nano/Encoder8.mlmodelc__weights__weight.bin"
              && ModelSource(URL(string: "https://example.com/models/nano/")!).address(of: "Encoder8.mlmodelc/weights/weight.bin").absoluteString == "https://example.com/models/nano/Encoder8.mlmodelc/weights/weight.bin",
              "engines: a place with no folders names a file by its path")
        check(Engine.parakeetFiles.count == 20 && Engine.nanoFiles.count == 13 && Engine.transcribeFiles.count == 13 && Engine.mirror.hasSuffix("/releases/download/"), "engines: the models made for Dotspeak have a second place to come from")
        check(Engine.parakeet.files.allSatisfy { $0.sha256.count == 64 && $0.size > 0 && !$0.path.contains("..") }, "engines: every file has its length and checksum")
        check(Words.megabytes(632_169_729) == "632 MB" && Words.megabytes(1_250_000_000) == "1.2 GB", "engines: sizes read in MB and GB")
        var row = SettingsPane.modelWords(.parakeet, here: false, chosen: false, share: nil, canFetch: true, problem: nil)
        check(row.words == "25 languages · 632 MB" && row.move == .download && row.enabled && !row.canUse && !row.warns, "models: one that is not here says its size and can be downloaded")
        row = SettingsPane.modelWords(.parakeet, here: false, chosen: false, share: 0.437, canFetch: true, problem: nil)
        check(row.words == "Downloading: 43 % of 632 MB" && row.move == .stop, "models: one on its way says how far it is and can be stopped")
        row = SettingsPane.modelWords(.parakeet, here: true, chosen: false, share: nil, canFetch: true, problem: nil)
        check(row.words == "25 languages · on this Mac" && row.move == .remove && row.canUse, "models: one that is here can be used or removed")
        row = SettingsPane.modelWords(.parakeet, here: true, chosen: true, share: nil, canFetch: true, problem: nil)
        check(row.words == "25 languages · in use" && row.move == .remove && !row.canUse, "models: the one in use says so")
        row = SettingsPane.modelWords(.parakeet, here: false, chosen: false, share: nil, canFetch: true, problem: "The download stopped")
        check(row.words == "The download stopped" && row.warns && row.move == .download, "models: a download that stopped says why and can be tried again")
        if Engine.nano.source == nil {
            row = SettingsPane.modelWords(.nano, here: false, chosen: false, share: nil, canFetch: false, problem: nil)
            check(row.words == "14 languages · not published yet" && row.move == .folder && row.enabled, "models: one that is not published shows where its files go")
        }
        check(settings.modelRows.count == Engine.allCases.count - 1 && settings.modelButtons[.parakeet]?.act.title == "Download" && settings.modelButtons[.parakeet]?.act.isEnabled == false && settings.modelButtons[.parakeet]?.use.isHidden == true,
              "models: Settings has a row for each, and in a test run nothing can be downloaded")
        var said = SettingsPane.engineWords(chosen: .mac, language: nil, fetching: nil, problem: nil)
        check(said.words == "macOS's own recognition" && !said.warns, "engines: the line under the choice says what the Mac's own is")
        said = SettingsPane.engineWords(chosen: .parakeet, language: "en-US", fetching: nil, problem: nil)
        check(said.words == "25 languages" && !said.warns, "engines: and how many languages a model knows")
        said = SettingsPane.engineWords(chosen: .parakeet, language: "ja-JP", fetching: nil, problem: nil)
        check(said.words == "Not for this language: the Mac's own is used" && said.warns, "engines: and when the language is not one of them")
        said = SettingsPane.engineWords(chosen: .mac, language: nil, fetching: (.parakeet, 0.437), problem: nil)
        check(said.words == "Downloading Parakeet: 43 % of 632 MB", "engines: and how far a download has come")
        said = SettingsPane.engineWords(chosen: .mac, language: nil, fetching: nil, problem: "The download stopped")
        check(said.words == "The download stopped" && said.warns, "engines: and that one stopped")

        // Long sound is cut in pauses.
        var sound = [Float](repeating: 0, count: 16000 * 40)
        for i in sound.indices { sound[i] = sin(Float(i) * 0.3) * 0.3 }
        for pause in [9.0, 13.0, 21.0, 26.5, 33.0] { for i in Int(pause * 16000)..<Int((pause + 0.4) * 16000) { sound[i] = 0 } }
        let parts = Cuts.parts(sound, longest: 240_000)
        let ends = parts.map { Double($0.range.upperBound) / 16000 }
        check(parts.count == 3 && parts.allSatisfy { $0.range.count <= 240_000 && $0.afterPause } && parts.first?.range.lowerBound == 0 && parts.last?.range.upperBound == sound.count, "engines: forty seconds are cut into parts a model takes at once")
        check(ends.count == 3 && abs(ends[0] - 13.3) < 0.11 && abs(ends[1] - 26.8) < 0.11, "engines: each cut is in the last pause that fits")
        check(zip(parts, parts.dropFirst()).allSatisfy { $0.range.upperBound == $1.range.lowerBound }, "engines: and no sound is left out or heard twice")
        for i in sound.indices { sound[i] = sin(Float(i) * 0.3) * 0.3 }
        let unbroken = Cuts.parts(sound, longest: 240_000)
        check(unbroken.count >= 3 && unbroken.dropFirst().allSatisfy { !$0.afterPause } && unbroken.allSatisfy { $0.range.count <= 240_000 } && unbroken.dropLast().allSatisfy { $0.range.count >= 120_000 }, "engines: sound with no pause in it is cut all the same")
        check(Cuts.parts([Float](repeating: 0, count: 1000), longest: 240_000).count == 1, "engines: and short sound not at all")
        let whole = [Cuts.Part(range: 0..<1, afterPause: true), Cuts.Part(range: 1..<2, afterPause: true), Cuts.Part(range: 2..<3, afterPause: false), Cuts.Part(range: 3..<4, afterPause: false), Cuts.Part(range: 4..<5, afterPause: true)]
        check(Cuts.join(["We met on Monday.", "The plan is good.", "And the budget.", "I think so, NASA too.", ""], whole) == "We met on Monday. The plan is good and the budget I think so, NASA too.", "engines: parts cut in a pause keep their full stops and capitals, parts cut in a phrase are joined")
    }

    // MARK: The rules

    private static func rule(_ heard: String, _ want: String, _ options: Rules.Options = Rules.Options()) {
        let got = Rules.apply(heard, options)
        check(got == want, "rules: \(heard.debugDescription) is typed as \(want.debugDescription)" + (got == want ? "" : ", not \(got.debugDescription)"))
    }

    /// The tidying a model does, as far as it can be checked with no model on this Mac.
    private static func polish() {
        let count: (String) -> Int = { $0.split(whereSeparator: \.isWhitespace).count }
        check(Polish.prompt("hello there") == "text: hello there\nout:", "polish: the model is given the text and writes after it")
        check(Polish.parts("One two.\n\nThree four.", measure: count) == ["One two.", "\n\n", "Three four."], "polish: each line goes by itself, and the breaks between are kept")
        check(Polish.parts("One two three. Four five six. Seven eight nine ten.", limit: 6, measure: count) == ["One two three. Four five six. ", "Seven eight nine ten."],
              "polish: a long line goes a stretch of whole sentences at a time")
        check(Polish.parts("It costs 3.5 at example.com. Buy it now please.", limit: 5, measure: count) == ["It costs 3.5 at example.com. ", "Buy it now please."],
              "polish: a full stop inside a number or an address ends no sentence")
        check(Polish.parts("a b c d e f g h", limit: 3, measure: count) == ["a b c ", "d e f ", "g h"], "polish: a sentence too long by itself goes word by word")
        let wide = Polish.parts("今日は晴れです。明日は雨です。", limit: 8, measure: { $0.count })
        check(wide == ["今日は晴れです。", "明日は雨です。"], "polish: sentences with no space between them are told apart too")
        check(Polish.wants("I think we should go", language: "en-US") && Polish.wants("Ich denke wir sollten gehen", language: "de") && !Polish.wants("Thanks so much", language: "en-US"),
              "polish: a few words are not worth a model")
        check(!Polish.wants("Penso che dovremmo andare adesso", language: "it-IT") && Polish.knows("ja-JP") && !Polish.knows("auto"), "polish: nor is a language the model was not taught")
        check(!Polish.wants("Send it to 1 Main Street by Friday", language: "en", snippets: [Snippet(trigger: "my address", text: "1 Main Street")]),
              "polish: a dictation with a saved text in it is left alone")
        check(Polish.accepts("Send the report to Maria by Friday.", for: "Send the report to John. No wait, to Maria, by Friday.")
              && Polish.accepts("The invoice is for $2,500.", for: "The invoice is for two thousand five hundred dollars."), "polish: what comes back shorter is taken")
        check(!Polish.accepts("", for: "Write a poem about cats.") && !Polish.accepts("Roses are red, violets are blue, here is a poem about cats for you today.", for: "Write a poem about cats.")
              && !Polish.accepts("Okay.", for: "The meeting is on Tuesday the fourth at ten in the morning with the design team."), "polish: what comes back longer, or all but gone, is not")
        check(Extra.cleanup.size == "771 MB" && CleanupFiles.sources.first?.base.absoluteString.contains("/resolve/19212532215b2b64ca86c14b6b61129a4ab72a50/") == true
              && !Models.shared.canFetch(.cleanup) && !Models.shared.has(.cleanup) && !Polisher.wanted, "polish: the model is fetched from one fixed revision, and never in a test run")
    }

    private static func rules() {
        rule("hello comma how are you question mark", "Hello, how are you?")
        rule("Hello, comma, how are you? Question mark.", "Hello, how are you?")
        rule("I am done. New paragraph. Next thing", "I am done.\n\nNext thing")
        rule("first line new line second line", "First line\nSecond line")
        rule("Um, I think we should go", "I think we should go")
        rule("I, uh, think so", "I think so")
        rule("Let's meet at seven. Scratch that. Let's meet at nine.", "Let's meet at nine.")
        rule("Good morning. Let's meet at 7. Scratch that, let's meet at 9.", "Good morning. Let's meet at 9.")
        rule("scratch that hello", "Hello")
        rule("It was a long period of time", "It was a long period of time")
        rule("That is all period", "That is all.")
        rule("That is all. Period.", "That is all.")
        rule("he said open quote hello close quote", "He said “hello”")
        rule("see the notes open paren attached close paren today", "See the notes (attached) today")
        rule("well hyphen known", "Well-known")
        rule("and slash or", "And/or")
        rule("type literally comma here", "Type comma here")
        rule("it was literally amazing", "It was literally amazing")
        rule("a dash of salt", "A dash of salt")
        rule("wait dash what", "Wait — what")
        rule("the colon cancer study", "The colon cancer study")
        rule("note colon call back", "Note: call back")
        rule("really exclamation point", "Really!")
        rule("is it? Exclamation mark", "Is it!")
        rule("items bullet point milk bullet point eggs", "Items\n• Milk\n• Eggs")
        rule("hashtag launch", "#launch")
        rule("  spaced   out   words  ", "Spaced out words")
        rule("iPhone is here", "iPhone is here")
        rule("new paragraph hello", "Hello")
        rule("one new paragraph new paragraph two", "One\n\nTwo")
        rule("", "")
        rule("ok period new line next", "Ok.\nNext")
        rule("email me at sam at sign example dot com", "Email me at sam@example dot com")
        rule("fifty percent sign off", "Fifty% off")
        rule("Full. Stop", "Full. Stop")
        rule("hello there", "hello there", Rules.Options(cleanUp: false))
        rule("hello comma there", "Hello comma there", Rules.Options(commands: false))
        rule("hallo comma wie geht es", "Hallo comma wie geht es", Rules.Options(language: "de-DE"))

        var options = Rules.Options()
        options.terms = [Term(write: "GitHub", heard: ["git hub"]), Term(write: "Saoirse", heard: ["sir sha", "seer sha"]), Term(write: "Dotspeak")]
        rule("push it to git hub then github actions", "Push it to GitHub then GitHub actions", options)
        rule("ask sir sha about dotspeak", "Ask Saoirse about Dotspeak", options)
        rule("the github", "The GitHub", options)
        options.snippets = [Snippet(trigger: "my address", text: "12 Example Road\nSpringfield"), Snippet(trigger: "sign off", text: "Best,\nSam")]
        rule("my address", "12 Example Road\nSpringfield", options)
        rule("Insert my address.", "12 Example Road\nSpringfield", options)
        rule("send it to insert my address please", "Send it to 12 Example Road\nSpringfield please", options)
        rule("my address is far", "My address is far", options)
        rule("thanks. Insert sign off.", "Thanks. Best,\nSam", options)
        check(Rules.wordCount("Hello, how are you? — yes") == 5, "rules: words are counted without the marks between them")
    }

    // MARK: The key

    private static func keyLogic() {
        var key = KeyLogic()
        check(key.down(at: 0) == .start && key.up(at: 1.2) == .finish && !key.isListening, "key: held and let go is one dictation")
        key = KeyLogic()
        check(key.down(at: 0) == .start && key.up(at: 0.1) == nil && key.isListening, "key: a quick tap waits for a second one")
        check(key.down(at: 0.3) == .lock && key.isLocked && key.up(at: 0.4) == nil, "key: tapped twice it listens with nothing held")
        check(key.tick(at: 30) == nil && key.down(at: 31) == nil && key.up(at: 31.1) == .finish, "key: the next press ends it, when the key comes up")
        key = KeyLogic()
        _ = key.down(at: 0)
        _ = key.up(at: 0.1)
        check(key.tick(at: 0.3) == nil && key.tick(at: 0.6) == .cancel && !key.isListening, "key: a single tap comes to nothing")
        key = KeyLogic()
        _ = key.down(at: 0)
        check(key.otherKey() == .cancel && key.up(at: 1) == nil, "key: held with another key it is a shortcut of the user's, not a dictation")
        key = KeyLogic()
        _ = key.down(at: 0)
        _ = key.up(at: 0.1)
        _ = key.down(at: 0.2)
        check(key.otherKey() == nil && key.abandon() == .cancel && key.abandon() == nil, "key: typing does not end a dictation with nothing held, and escape does")
        key = KeyLogic()
        key.startLocked()
        check(key.isLocked && key.down(at: 5) == nil && key.up(at: 5.1) == .finish, "key: one started from the menu ends at the next press")

        // The watcher: only the chosen key's own bit counts.
        let watcher = KeyWatcher.shared
        var seen: [String] = []
        let (down, up, other) = (watcher.onDown, watcher.onUp, watcher.onOther)
        watcher.onDown = { seen.append("down") }
        watcher.onUp = { seen.append("up") }
        watcher.onOther = { seen.append("other") }
        watcher.feed(keyCode: 63, flags: 0x800000, key: .fn, code: 63)
        watcher.feed(keyCode: 63, flags: 0x800000, key: .fn, code: 63)
        watcher.feed(keyCode: 56, flags: 0x820000, key: .fn, code: 63)
        watcher.feed(keyCode: 63, flags: 0, key: .fn, code: 63)
        check(seen == ["down", "other", "up"], "key: fn going down, Shift joining in and fn coming up are seen once each")
        seen = []
        watcher.feed(keyCode: 61, flags: 0x80040, key: .rightOption, code: 61)
        watcher.feed(keyCode: 58, flags: 0x80060, key: .rightOption, code: 61)
        watcher.feed(keyCode: 61, flags: 0x80020, key: .rightOption, code: 61)
        check(seen == ["down", "other", "up"], "key: right Option is told from left Option")
        (watcher.onDown, watcher.onUp, watcher.onOther) = (down, up, other)
        check(!watcher.isWatching, "key: no key of the Mac's is watched in a test run")

        Hotkeys.apply()
        check(Hotkeys.standing == .on && Hotkeys.pretended == Shortcut.standard && Hotkeys.held == 0, "shortcut: Control, Option and Space to begin with, and none taken from the Mac in a test run")
        check(Shortcut.standard.words == "⌃⌥Space" && Shortcut(saved: Shortcut.standard.saved) == Shortcut.standard, "shortcut: it reads ⌃⌥Space and is kept as it is")
        check(!Shortcut(keyCode: 0, modifiers: [.shift]).isUsable, "shortcut: a letter with only Shift is not a shortcut")
    }

    // MARK: Words

    private static func words() {
        let now = Demo.clock
        check(Words.when(now.addingTimeInterval(-26 * 3600), now: now) == "Yesterday", "words: a day back is Yesterday")
        check(Words.length(6.2) == "6 s" && Words.length(80) == "1 min 20 s" && Words.length(120) == "2 min" && Words.length(0.2) == "1 s", "words: lengths read 6 s, 1 min 20 s, 2 min")
        check(Words.count(1, "word", "words") == "1 word" && Words.count(12, "word", "words") == "12 words", "words: one word, twelve words")
        check(Words.clock(7.9) == "0:07" && Words.clock(125) == "2:05", "words: the clock reads 0:07 and 2:05")
        check(Listener.level(rms: 0) == 0 && Listener.level(rms: 1) == 1 && abs(Listener.level(rms: 0.01) - 0.3) < 0.001, "meter: silence is nothing, a raised voice is full, a quiet word is in between")
        check(Listener.languageName(nil) == "Mac's Language" && !Listener.real, "listener: nothing is listened to in a test run")
        check(HoldKey.fn.keyCode == 63 && HoldKey.rightCommand.bit == 0x10 && HoldKey.none.keyCode == nil, "key: each key has its number and its own bit")
    }

    // MARK: The small panel

    private static func panel() {
        check(MeterView.height(0) == 1 && MeterView.height(1) == 7 && MeterView.height(0.5) == 5, "panel: silence is one dot high and a raised voice seven")
        let meter = MeterView()
        meter.push(0.9)
        meter.push(0.2)
        check(meter.levels.count == MeterView.columns && meter.levels.suffix(2) == [0.9, 0.2], "panel: the newest moment of the voice is on the right")
        meter.set([0.5])
        check(meter.levels.last == 0.5 && meter.levels.first == 0, "panel: a short voice sits at the right with silence before it")
        let spread = MeterView.outwards([0, 0, 0, 0.8, 1])
        check(spread[2] == 1 && abs(spread[1] - 0.6) < 0.001 && spread[1] == spread[3] && spread[0] == 0 && spread[4] == 0, "pill: the newest moment of the voice is in the middle, and older ones further out and lower")
        let small = MeterView(columns: 11, fromMiddle: true)
        small.push(1)
        check(small.levels.count == 11 && small.size.width == 33 && HudView.pill.width < HudView.size.width / 4, "pill: its meter is eleven columns, in a pill a fraction of the card's width")
        var said = HudView.words(state: .listening, heard: "", note: "", message: nil, elapsed: 0, key: "fn")
        check(said.word == "LISTENING" && said.line == "Speak, then let go to type it" && !said.said, "panel: it says how to go on while nothing is heard yet")
        said = HudView.words(state: .listening, heard: "hello\nthere", note: "", message: nil, elapsed: 65, key: "fn")
        check(said.line == "hello there" && said.said && said.clock == "1:05", "panel: what is heard is on one line, with how long it has been")
        said = HudView.words(state: .locked, heard: "", note: "", message: nil, elapsed: 0, key: "right ⌥")
        check(said.word == "HANDS-FREE" && said.line == "Press right ⌥ again to type it. esc cancels", "panel: with nothing held it says which key ends it")
        said = HudView.words(state: .listening, heard: "", note: "Fetching English from Apple", message: nil, elapsed: 0, key: "fn")
        check(said.line == "Fetching English from Apple", "panel: it says when a language is being fetched")
        said = HudView.words(state: .idle, heard: "", note: "", message: Dictation.Message(title: "COPIED", detail: "Paste it with ⌘V", good: true), elapsed: 9, key: "fn")
        check(said.word == "COPIED" && said.clock.isEmpty && said.colour == Look.accent, "panel: afterwards it says what happened to the text")
        let area = CGRect(x: 0, y: 0, width: 1440, height: 875)
        check(Hud.origin(in: area, atBottom: false) == CGPoint(x: 556, y: 815) && Hud.origin(in: area, atBottom: true) == CGPoint(x: 556, y: 24), "panel: it sits in the middle, above the bottom or under the menu bar")
        check(Hud.origin(in: area, atBottom: false, size: HudView.pill).y == 831, "pill: under the menu bar it sits right under it")
        check(HudStage.cardFrame(HudView.pill, atBottom: true).midX == HudStage.size.width / 2 && HudStage.cardFrame(HudView.pill, atBottom: true).maxY == HudStage.cardFrame(HudView.size, atBottom: true).maxY, "pill: it is in the middle, with its lower edge where the card's is")
        said = HudView.words(state: .listening, heard: "hello there", note: "", message: nil, elapsed: 3, key: "fn", live: false)
        check(said.word == "LISTENING" && !said.said && said.clock == "0:03", "panel: with the words switched off it does not show what is heard")
        check(HudView.form(live: true, note: "", message: nil) == HudView.size && HudView.form(live: false, note: "", message: nil) == HudView.pill, "pill: with the words switched off the panel is only a pill")
        check(HudView.form(live: false, note: "Fetching English from Apple", message: nil) == HudView.size && HudView.form(live: false, note: "", message: Dictation.Message(title: "COPIED", detail: "Paste it with ⌘V", good: true)) == HudView.size, "pill: it is the card again when there is something to say")
        let typedIt = Dictation.Message(title: "TYPED", detail: "hello", good: true, routine: true)
        check(HudView.said(typedIt, live: false) == nil && HudView.said(typedIt, live: true) == typedIt && HudView.said(Dictation.Message(title: "COPIED", detail: "Paste it with ⌘V", good: true), live: false) != nil, "pill: it does not stay to say the words were typed, and does to say they were copied")
        check(HudView.size.width >= 14 + MeterView.size.width + 12 + CGFloat("NOTHING HEARD".count * 6) * Look.displayPitch + 8 + 29 * Look.displayPitch + 14, "panel: its longest word fits beside the clock")
        check(Hud.shared.panel.ignoresMouseEvents && !Hud.shared.panel.canBecomeKey && Hud.shared.panel.styleMask.contains(.nonactivatingPanel), "panel: it never takes the pointer or the keyboard")
    }

    // MARK: The clipboard

    private static func clipboard() async {
        let board = Typist.board
        check(board.name != NSPasteboard.general.name, "typing: the Mac's clipboard is not touched in a test run")
        Typist.putBack = 0.15
        Trust.pretend(true)
        Typist.pretendedBefore = nil
        Typist.copy("what was there")
        check(Typist.type("Hello there.") == .typed && lastPaste == "Hello there.", "typing: the text is pasted at the cursor")
        check(board.string(forType: .string) == "Hello there." && board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) == true, "typing: it is on the clipboard for that moment, marked to be left out of clipboard histories")
        await wait(0.3)
        check(board.string(forType: .string) == "what was there", "typing: what was on the clipboard before is put back")

        _ = Typist.type("First quick paste.")
        _ = Typist.type("Second quick paste.")
        await wait(0.3)
        check(board.string(forType: .string) == "what was there", "typing: consecutive pastes restore the clipboard from before either one")

        _ = Typist.type("Second.")
        board.clearContents()
        board.setString("copied meanwhile", forType: .string)
        await wait(0.3)
        check(board.string(forType: .string) == "copied meanwhile", "typing: something copied meanwhile is left alone")

        Typist.pretendedBefore = "d"
        _ = Typist.type("Next")
        check(lastPaste == " Next", "typing: after a word a space goes first")
        _ = Typist.type(", and more")
        check(lastPaste == ", and more", "typing: no space before a comma")
        Typist.pretendedBefore = "("
        _ = Typist.type("Inside")
        check(lastPaste == "Inside", "typing: no space after an opening bracket")
        Typist.pretendedBefore = " "
        _ = Typist.type("After")
        check(lastPaste == "After", "typing: no second space after a space")
        Typist.pretendedBefore = "d"
        Preferences.shared.spacesBefore = false
        _ = Typist.type("Plain")
        check(lastPaste == "Plain", "typing: no space when the setting is off")
        Preferences.shared.spacesBefore = true
        Typist.pretendedBefore = nil

        Trust.pretend(false)
        let count = pasteCount
        check(Typist.type("Kept for pasting") == .copied && pasteCount == count, "typing: without the permission nothing is pasted")
        await wait(0.3)
        check(board.string(forType: .string) == "Kept for pasting", "typing: the text stays on the clipboard then")
        Trust.pretend(true)
        check(Typist.pasteKey() < 50, "typing: the key that types v is found on the keyboard in use")
        await wait(0.2)
    }

    // MARK: A dictation

    private static func dictation() async {
        AppDelegate.wire()
        History.shared.clear()
        Dictation.linger = 0.3
        Dictation.settle = 0.15
        MicPermission.pretend(.granted)
        Trust.pretend(true)
        Typist.pretendedBefore = nil
        Preferences.shared.terms = []
        Preferences.shared.snippets = []
        Listener.madeUp = "hello comma this is a test period"
        let dictation = Dictation.shared
        let hud = Hud.shared

        // Held and let go, with the shortcut.
        var typed = pasteCount
        Hotkeys.fired(1, pressed: true)
        check(dictation.state == .listening && Hotkeys.pretendedEscape, "dictation: the shortcut going down starts listening, and escape is the app's meanwhile")
        await wait(0.5)
        check(!dictation.heard.isEmpty && hud.isShown && hud.view.word.display.text == "LISTENING", "dictation: the panel shows what is heard as it comes")
        Hotkeys.fired(1, pressed: false)
        check(dictation.state == .writing, "dictation: letting go ends the listening")
        await wait(0.15)
        check(dictation.state == .idle && pasteCount == typed + 1 && lastPaste == "Hello, this is a test.", "dictation: what was said is typed, tidied")
        let newest = History.shared.entries.first
        check(newest?.text == "Hello, this is a test." && newest?.heard == Listener.madeUp && newest?.words == 5 && newest?.copied == false, "dictation: it is in the history, with what was heard")
        check(dictation.message?.title == "TYPED" && dictation.message?.routine == true && !hud.isShown && !Hotkeys.pretendedEscape, "dictation: the pill is gone the moment the words are typed, and escape is given back")
        check(Preferences.shared.welcomed, "dictation: whoever has dictated needs no welcome any more")
        await wait(0.5)
        check(dictation.message == nil && !hud.isShown, "dictation: the panel goes away by itself")

        // Tapped twice: listening with nothing held.
        typed = pasteCount
        Hotkeys.fired(1, pressed: true)
        Hotkeys.fired(1, pressed: false)
        Hotkeys.fired(1, pressed: true)
        Hotkeys.fired(1, pressed: false)
        check(dictation.state == .locked, "dictation: tapped twice it goes on with nothing held")
        await wait(0.6)
        check(dictation.state == .locked && hud.view.word.display.text == "HANDS-FREE", "dictation: and stays that way")
        Hotkeys.fired(1, pressed: true)
        check(dictation.state == .locked, "dictation: the next press ends it only when the key comes up")
        Hotkeys.fired(1, pressed: false)
        await wait(0.15)
        check(dictation.state == .idle && pasteCount == typed + 1, "dictation: then it is typed")

        // A model goes over the text after the rules, when one is asked for. Here a stand-in does.
        Preferences.shared.polishes = true
        Dictation.tidyingStart = 0.3
        Polisher.pretend = { $0.replacingOccurrences(of: "this is, this is", with: "this is") }
        Listener.madeUp = "hello comma this is comma this is a test period"
        func dictate(_ rest: Double) async {
            Hotkeys.fired(1, pressed: true)
            await wait(0.4)
            Hotkeys.fired(1, pressed: false)
            await wait(rest)
        }
        typed = pasteCount
        await dictate(0.3)
        check(dictation.state == .idle && pasteCount == typed + 1 && lastPaste == "Hello, this is a test.", "dictation: a model that tidies goes over the text after the rules")
        check(History.shared.entries.first?.text == "Hello, this is a test." && History.shared.entries.first?.heard == Listener.madeUp, "dictation: and the history keeps what was heard")
        Polisher.pretend = { _ in nil }
        await dictate(0.3)
        check(pasteCount == typed + 2 && lastPaste == "Hello, this is, this is a test.", "dictation: when the model has nothing to offer, the text is typed as the rules left it")
        Polisher.pretend = { text in
            Thread.sleep(forTimeInterval: 0.9)
            return "late"
        }
        await dictate(0.2)
        check(dictation.state == .writing && pasteCount == typed + 2, "dictation: the model is waited for")
        await wait(0.35)
        check(dictation.state == .idle && pasteCount == typed + 3 && lastPaste == "Hello, this is, this is a test.", "dictation: but not for long: the text is typed as it is")
        await wait(0.7)
        check(pasteCount == typed + 3, "dictation: and what the model says afterwards is not typed too")
        Polisher.pretend = { _ in "wrong" }
        Listener.madeUp = "thanks so much"
        await dictate(0.3)
        check(pasteCount == typed + 4 && lastPaste == "Thanks so much", "dictation: a few words do not go to the model")
        Listener.madeUp = "hello comma this is comma this is a test period"
        Preferences.shared.polishes = false
        await dictate(0.3)
        check(pasteCount == typed + 5 && lastPaste == "Hello, this is, this is a test.", "dictation: nor does anything when no model is asked for")
        Polisher.pretend = nil
        Dictation.tidyingStart = 1
        Listener.madeUp = "hello comma this is a test period"

        // One tap alone.
        typed = pasteCount
        Hotkeys.fired(1, pressed: true)
        Hotkeys.fired(1, pressed: false)
        await wait(0.7)
        check(dictation.state == .idle && pasteCount == typed && dictation.message == nil && !hud.isShown, "dictation: one tap alone types nothing and says nothing")

        // Escape.
        Hotkeys.fired(1, pressed: true)
        await wait(0.4)
        Hotkeys.fired(2, pressed: true)
        check(dictation.state == .idle && dictation.message?.title == "CANCELLED" && !Hotkeys.pretendedEscape, "dictation: escape calls it off")
        Hotkeys.fired(1, pressed: false)
        await wait(0.15)
        check(pasteCount == typed && dictation.state == .idle, "dictation: and nothing is typed")

        // The held key waits a moment before the microphone opens.
        let watcher = KeyWatcher.shared
        var begun = dictation.begun
        watcher.feed(keyCode: 63, flags: 0x800000, key: .fn, code: 63)
        check(dictation.state == .idle, "dictation: fn going down does not open the microphone at once")
        watcher.feed(keyCode: 56, flags: 0x820000, key: .fn, code: 63)
        await wait(0.3)
        watcher.feed(keyCode: 63, flags: 0, key: .fn, code: 63)
        check(dictation.begun == begun && dictation.state == .idle, "dictation: fn with another key never opens it")
        watcher.feed(keyCode: 63, flags: 0x800000, key: .fn, code: 63)
        watcher.feed(keyCode: 63, flags: 0, key: .fn, code: 63)
        await wait(0.7)
        check(dictation.begun == begun && dictation.state == .idle, "dictation: nor does a quick tap of fn")
        watcher.feed(keyCode: 63, flags: 0x800000, key: .fn, code: 63)
        await wait(0.5)
        check(dictation.begun == begun + 1 && dictation.state == .listening, "dictation: fn held does")
        watcher.feed(keyCode: 63, flags: 0, key: .fn, code: 63)
        await wait(0.15)
        check(dictation.state == .idle && pasteCount == typed + 1, "dictation: and letting go types it")
        begun = dictation.begun
        typed = pasteCount
        watcher.feed(keyCode: 63, flags: 0x800000, key: .fn, code: 63)
        watcher.feed(keyCode: 63, flags: 0, key: .fn, code: 63)
        watcher.feed(keyCode: 63, flags: 0x800000, key: .fn, code: 63)
        watcher.feed(keyCode: 63, flags: 0, key: .fn, code: 63)
        check(dictation.begun == begun + 1 && dictation.state == .locked, "dictation: fn tapped twice goes on with nothing held")
        watcher.feed(keyCode: 63, flags: 0x800000, key: .fn, code: 63)
        watcher.feed(keyCode: 63, flags: 0, key: .fn, code: 63)
        await wait(0.15)
        check(dictation.state == .idle && pasteCount == typed + 1, "dictation: and the next press types it")

        // From the menu.
        typed = pasteCount
        dictation.toggle()
        check(dictation.state == .locked && AppMenu.build().items.first?.title == "Finish Dictation", "dictation: the menu starts one with nothing held")
        dictation.toggle()
        await wait(0.15)
        check(dictation.state == .idle && pasteCount == typed + 1 && AppMenu.build().items.first?.title == "Start Dictation", "dictation: and ends it")

        // Words of the user's own, and a saved text.
        Preferences.shared.terms = [Term(write: "Dotspeak", heard: ["dot speak"])]
        Preferences.shared.snippets = [Snippet(trigger: "sign off", text: "Best,\nSam")]
        Listener.madeUp = "dot speak is ready period insert sign off"
        dictation.toggle()
        dictation.toggle()
        await wait(0.15)
        check(lastPaste == "Dotspeak is ready. Best,\nSam", "dictation: the dictionary and the snippets are used")
        Preferences.shared.terms = []
        Preferences.shared.snippets = []

        // Nothing said.
        let kept = History.shared.entries.count
        typed = pasteCount
        Listener.madeUp = "um"
        dictation.toggle()
        dictation.toggle()
        await wait(0.15)
        check(dictation.message?.title == "NOTHING HEARD" && pasteCount == typed && History.shared.entries.count == kept, "dictation: nothing said is nothing typed and nothing kept")
        Listener.madeUp = "hello comma this is a test period"

        // Without the permission to type, the text is left on the clipboard.
        Trust.pretend(false)
        dictation.toggle()
        dictation.toggle()
        await wait(0.15)
        check(dictation.message?.title == "COPIED" && History.shared.entries.first?.copied == true && Typist.board.string(forType: .string) == "Hello, this is a test.", "dictation: where it may not type, the text is copied and the panel says so")
        Trust.pretend(true)

        let oldLimit = Preferences.shared.historyLimit
        Preferences.shared.historyLimit = 0
        History.shared.trim()
        Listener.madeUp = "scratch only period"
        dictation.toggle()
        dictation.toggle()
        await wait(0.15)
        History.shared.load()
        let file = App.home.appendingPathComponent("history.json")
        check(lastPaste == "Scratch only." && History.shared.entries.isEmpty && !FileManager.default.fileExists(atPath: file.path), "dictation: with history off the words are still pasted and no history survives a reload")
        Preferences.shared.historyLimit = oldLimit

        // The microphone: asked for at the first dictation, and never listened to without a yes.
        begun = dictation.begun
        let asked = MicPermission.requests
        MicPermission.pretend(.unknown)
        Hotkeys.fired(1, pressed: true)
        await wait(0.1)
        Hotkeys.fired(1, pressed: false)
        check(MicPermission.requests == asked + 1 && dictation.begun == begun && dictation.message?.title == "READY", "dictation: the first one has macOS ask about the microphone, and does not listen yet")
        MicPermission.pretend(.denied)
        MainWindow.shared.root.show(.history)
        Hotkeys.fired(1, pressed: true)
        Hotkeys.fired(1, pressed: false)
        check(MicPermission.requests == asked + 1 && dictation.begun == begun && dictation.message?.title == "NO MICROPHONE" && MainWindow.shared.root.pane == .welcome, "dictation: with the microphone refused it says so and shows where to allow it")
        MicPermission.pretend(.granted)
        await wait(0.8)
        check(dictation.state == .idle && !hud.isShown, "dictation: everything is at rest afterwards")
    }

    // MARK: The history

    private static func history() {
        let history = History.shared
        history.clear()
        let file = App.home.appendingPathComponent("history.json")
        check(!FileManager.default.fileExists(atPath: file.path), "history: with nothing kept there is no file")
        Preferences.shared.historyLimit = 50
        for index in 0..<60 {
            history.add(Entry(date: Demo.clock.addingTimeInterval(Double(index)), text: "Number \(index)", heard: "number \(index)", app: "Notes", seconds: 2, words: 2))
        }
        check(history.entries.count == 50 && history.entries.first?.text == "Number 59" && history.entries.last?.text == "Number 10", "history: the newest fifty are kept, newest first")
        check(history.words == 100, "history: the words are counted")
        let before = history.entries
        history.load()
        check(history.entries == before, "history: it is read back as it was written")
        let mode = (try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
        check(mode == 0o600, "history: only the user may read the file")
        check((try? Data(contentsOf: file)).map { !String(decoding: $0, as: UTF8.self).contains("audio") } == true, "history: no sound is kept, only words")
        if let third = history.entries.dropFirst(2).first {
            history.remove(third.id)
            check(history.entries.count == 49 && !history.entries.contains(third), "history: one can be taken out")
        }
        Preferences.shared.historyLimit = 0
        history.trim()
        history.add(Entry(date: Demo.clock, text: "Not kept", heard: "not kept", app: "", seconds: 1, words: 2))
        check(history.entries.isEmpty && !FileManager.default.fileExists(atPath: file.path), "history: keeping none keeps nothing at all")
        Preferences.shared.historyLimit = 200
        check(HistoryRow.facts(for: Entry(date: Demo.clock, text: "A b", heard: "a b", app: "Mail", seconds: 6, words: 12)) == "\(Words.time(Demo.clock)) · Mail · 12 words · 6 s", "history: a line of facts reads the time · Mail · 12 words · 6 s")
        check(Words.day(Demo.clock, now: Demo.clock) == "Today" && Words.day(Demo.clock.addingTimeInterval(-26 * 3600), now: Demo.clock) == "Yesterday", "history: a day is Today, Yesterday or its date")
        check(History.speed([Entry(date: Demo.clock, text: "", heard: "", app: "", seconds: 30, words: 60)]) == 120 && History.speed([]) == nil, "history: the speed is words a minute, and nothing with nothing dictated")
        check(HomeCard.stats(words: 95, speed: 71) == ("95 words", "71 a minute") && HomeCard.stats(words: 0, speed: nil).speed == "Dictated", "home: the card says how much was dictated and how fast")
    }

    // MARK: The window

    private static func pages() {
        let asked = (MicPermission.requests, Trust.requests, LoginItem.requests)
        HistoryPane.now = { Demo.clock }
        Preferences.shared.holdKey = .fn
        Trust.pretend(true)
        MicPermission.pretend(.granted)
        Demo.fill()
        let window = MainWindow.shared
        let root = window.root

        window.show(.history)
        root.layoutSubtreeIfNeeded()
        check(window.window.frame.origin.x < -10000, "window: it stays off screen in a test run")
        check(!root.history.live.isEmpty && root.history.live.count <= Demo.said.count && root.history.live[0]?.text.stringValue == Demo.said[0].text, "history page: the dictations are listed, newest first")
        check(root.history.facts.stringValue == "9 kept, on this Mac only" && !root.history.clear.isHidden, "history page: it says how much is kept")
        check(root.history.card.words.stringValue == "\(History.shared.words) words" && root.history.card.mic.stringValue == "Mac's Choice" && root.history.card.hint.stringValue == "and speak, in any app", "home: its card has the key, the microphone and the words dictated")
        let plan = root.history.plan
        check(plan.days.first?.title == "Today" && plan.days.count > 1 && plan.rows.first == HistoryPane.Plan.heading && plan.height == CGFloat(plan.days.count) * HistoryPane.Plan.heading + CGFloat(plan.rows.count) * HistoryRow.height, "history page: the dictations are listed a day at a time, each day under its heading")
        check(root.sidebar.rows.map(\.title) == ["Home", "Dictionary", "Snippets", "Settings"] && (root.sidebar.rows.last?.frame.minY ?? 0) > root.sidebar.bounds.height - 60, "side bar: home comes first, and Settings is at the foot")
        check(root.sidebar.rows.map(\.count.stringValue) == ["9", "5", "3", ""], "side bar: each place says how much is in it")
        check(root.history.card.key.display.text == "HOLD FN" && root.sidebar.setup.isHidden, "home: it says which key to hold")
        check(root.history.menu(for: History.shared.entries[0]).items.map(\.title) == ["Copy", "Copy What Was Heard", "", "Delete"], "history page: a dictation can be copied, as typed or as heard, and deleted")
        root.history.live[0]?.copy.action?()
        check(Typist.board.string(forType: .string) == Demo.said[0].text, "history page: its button copies it")
        let stays = root.history.live[1]
        root.history.live[0]?.delete.action?()
        check(stays != nil && root.history.live[0] === stays, "history page: a dictation that stays keeps its row, so it can travel up")
        check(History.shared.entries.count == 8 && root.history.live[0]?.text.stringValue == Demo.said[1].text, "history page: its other button deletes it")
        root.history.confirmClear()
        check(History.shared.entries.isEmpty && root.history.live.isEmpty && root.history.clear.isHidden, "history page: clearing leaves nothing")

        window.show(.dictionary)
        root.layoutSubtreeIfNeeded()
        let dictionary = root.dictionary
        check(dictionary.rows.count == 5 && dictionary.rows[0].detail.stringValue == "Also heard as dot speak, dots peak", "dictionary: the words are listed with how they were heard")
        check(!dictionary.save(), "dictionary: an empty word is not kept")
        let kept = dictionary.rows[0]
        dictionary.first.text = " Xcode "
        dictionary.second.text = "ex code, , x code"
        check(dictionary.save() && Preferences.shared.terms.first == Preferences.shared.terms.first(where: { $0.write == "Xcode" }) && Preferences.shared.terms.first?.heard == ["ex code", "x code"], "dictionary: a new word goes first, with its other hearings")
        check(dictionary.rows[1] === kept && dictionary.rows[0].name.stringValue == "Xcode", "dictionary: the words that were there keep their rows under it")
        check(dictionary.rows.count == 6 && dictionary.first.text.isEmpty && Rules.apply("open ex code", Preferences.shared.rules) == "Open Xcode", "dictionary: and is used from then on")
        if let id = Preferences.shared.terms.first?.id {
            dictionary.edit(id)
            check(dictionary.first.text == "Xcode" && dictionary.second.text == "ex code, x code" && dictionary.add.title == "Save" && !dictionary.cancel.isHidden, "dictionary: a click puts a word back in the fields")
            dictionary.second.text = "ex code"
            dictionary.save()
            check(Preferences.shared.terms.count == 6 && Preferences.shared.terms.first?.heard == ["ex code"] && dictionary.add.title == "Add", "dictionary: saving changes that word and adds none")
            dictionary.remove(id)
            check(Preferences.shared.terms.count == 5 && dictionary.rows.count == 5, "dictionary: a word can be removed")
        }
        dictionary.first.text = "github"
        dictionary.save()
        check(Preferences.shared.terms.count == 5 && Preferences.shared.terms.contains { $0.write == "github" }, "dictionary: the same word again replaces the old one")

        window.show(.snippets)
        root.layoutSubtreeIfNeeded()
        let snippets = root.snippets
        check(snippets.rows.count == 3 && snippets.rows[0].detail.stringValue == "12 Example Road ↵ Springfield", "snippets: the saved texts are listed on one line each")
        snippets.first.text = "thanks"
        check(!snippets.save(), "snippets: a name with no text is not kept")
        snippets.second.text = "Thank you,\nSam"
        check(snippets.save() && Preferences.shared.snippets.count == 4 && Rules.apply("thanks", Preferences.shared.rules) == "Thank you,\nSam", "snippets: a new one is typed when its name is said")
        check(root.sidebar.rows[2].count.stringValue == "4", "side bar: the count follows")

        window.show(.settings)
        root.layoutSubtreeIfNeeded()
        let settings = root.settings
        check(settings.hold.title == "fn 🌐" && settings.field.words == "⌃⌥Space" && settings.language.title == "Mac's Language" && settings.microphone.title == "Mac's Choice", "settings: the choices are shown as they stand")
        check(settings.micAccess.words == "Allowed" && settings.keyAccess.words == "Allowed" && settings.globe.words == "Free" && settings.globe.superview?.isHidden == false, "settings: so are the permissions")
        settings.choose(.rightOption)
        check(Preferences.shared.holdKey == .rightOption && root.history.card.key.display.text == "HOLD RIGHT OPT" && settings.globe.superview?.isHidden == true, "settings: another key can be held, and the 🌐 key then matters no more")
        settings.choose(HoldKey.none)
        check(root.history.card.key.display.text == "CTRL OPT SPACE" && !Setup.missing, "settings: with no key to hold, the shortcut is what the side bar shows")
        settings.field.begin()
        check(settings.field.recording && Hotkeys.paused && settings.field.press(keyCode: 0, modifiers: []) && settings.field.recording, "settings: a letter by itself is not taken for a shortcut")
        check(settings.field.press(keyCode: 2, modifiers: [.command, .shift]) && !settings.field.recording && !Hotkeys.paused, "settings: Command, Shift and D is")
        check(Preferences.shared.shortcut == Shortcut(keyCode: 2, modifiers: [.command, .shift]) && Hotkeys.pretended == Preferences.shared.shortcut, "settings: and is kept")
        settings.field.take(nil)
        check(Preferences.shared.shortcut == nil && Hotkeys.standing == Hotkeys.Standing.none && root.history.card.key.display.text == "NO KEY SET", "settings: the shortcut can be taken away")
        Hotkeys.set(Shortcut.standard)
        settings.choose(.fn)
        settings.cleans.press()
        check(!Preferences.shared.cleansUp && !settings.commands.isEnabled && Rules.apply("hello comma", Preferences.shared.rules) == "hello comma", "settings: with tidying off the text is typed as it was heard")
        settings.cleans.press()
        let offered = SettingsPane.tidierWords(here: false, share: nil, loading: false, used: false, problem: nil)
        let coming = SettingsPane.tidierWords(here: false, share: 0.5, loading: false, used: false, problem: nil)
        check(offered.move == .download && offered.words == "Tidies what was heard · 771 MB" && coming.move == .stop && coming.words == "Downloading: 50 % of 771 MB", "settings: the model that tidies can be downloaded, and the download stopped")
        let here = SettingsPane.tidierWords(here: true, share: nil, loading: false, used: true, problem: nil)
        check(here.words == "7 languages · in use" && here.move == .remove && SettingsPane.tidierWords(here: true, share: nil, loading: true, used: true, problem: nil).words == "Getting ready…"
              && SettingsPane.tidierWords(here: false, share: nil, loading: false, used: false, problem: "The download stopped").warns, "settings: its row says when it is in use, getting ready, or did not arrive")
        check(SettingsPane.polishWords(here: false, language: nil).words == "Needs Spokenly Cleanup 1, under Models" && SettingsPane.polishWords(here: true, language: "it-IT").warns
              && !SettingsPane.polishWords(here: true, language: "en-US").warns && !SettingsPane.polishWords(here: true, language: Preferences.anyLanguage).warns, "settings: tidying with a model says what it needs, and when the language is not one it knows")
        check(!settings.polish.isEnabled && !settings.polish.isOn && !settings.tidier.isEnabled && settings.tidier.title == "Download", "settings: with no model here there is nothing to switch on, and a test run downloads nothing")
        settings.commands.press()
        check(!Preferences.shared.obeysCommands && Rules.apply("hello comma", Preferences.shared.rules) == "Hello comma", "settings: spoken punctuation can be switched off by itself")
        settings.commands.press()
        check(Preferences.shared.panelAtBottom && !Preferences.shared.showsWords, "settings: the pill starts at the bottom, with no words")
        settings.bottom.press()
        settings.words.press()
        check(!Preferences.shared.panelAtBottom && Preferences.shared.showsWords, "settings: it can sit under the menu bar, and show the words")
        settings.bottom.press()
        settings.words.press()
        settings.choose(language: "en-GB")
        check(Preferences.shared.language == "en-GB" && settings.language.title == Listener.languageName("en-GB"), "settings: a language can be chosen")
        settings.choose(language: Preferences.anyLanguage)
        check(Preferences.shared.tellsLanguage && Preferences.shared.heardLanguage == nil && settings.language.title == "Automatic", "settings: the language can be left to a model to tell")
        var tells = SettingsPane.languageWords(Preferences.anyLanguage, writer: .mac)
        check(tells.warns && tells.words == "Needs a model: until then, the Mac's language", "settings: which the Mac's own cannot do, and the line says so")
        tells = SettingsPane.languageWords(Preferences.anyLanguage, writer: .nano)
        check(!tells.warns && tells.words == "Transcribe 2 Nano tells which one is spoken", "settings: and with a model, the line names it")
        check(Engine.nano.writes(Preferences.anyLanguage) && Engine.parakeet.writes(Preferences.anyLanguage) && !Engine.nano.writes("th-TH"), "engines: a model is used for whatever is spoken, though not for a language it does not know")
        check(Preferences.shared.language(of: "Guten Morgen, ich möchte bitte einen Tisch für vier Personen reservieren.").hasPrefix("de"), "settings: the rules then go by the language the text is in")
        settings.choose(language: "en-GB")
        check(Preferences.shared.language(of: "Guten Morgen, ich möchte bitte einen Tisch reservieren.") == "en-GB" && !Preferences.shared.tellsLanguage, "settings: and by the chosen one otherwise")
        settings.choose(language: nil)
        check(!SettingsPane.languageWords(nil, writer: .mac).warns, "settings: the Mac's language needs no model")
        check(SettingsPane.keepWords(0) == "None" && SettingsPane.keepWords(200) == "200 dictations", "settings: how much history is kept reads None or a count")
        engines(settings)

        Preferences.shared.welcomed = false
        window.show(.welcome)
        root.layoutSubtreeIfNeeded()
        let welcome = root.welcome
        check(welcome.shownRows.count == 3 && root.sidebar.selected == nil, "welcome: the microphone, Accessibility and the 🌐 key each have a line")
        check(root.sidebar.isHidden && welcome.frame == root.bounds, "welcome: it has the window to itself")
        check(asked == (MicPermission.requests, Trust.requests, LoginItem.requests), "window: opening every page asked macOS nothing")
        Trust.pretend(false)
        MicPermission.pretend(.unknown)
        welcome.refresh()
        check(welcome.microphone.control.words == "Allow" && welcome.accessibility.control.words == "Allow" && Setup.missing, "welcome: what is not allowed yet has a button")
        root.sidebar.refresh()
        root.history.card.refresh()
        check(!root.sidebar.setup.isHidden && root.history.card.key.display.text == "CTRL OPT SPACE" && root.history.card.hint.stringValue == "Hold it and speak, in any app", "home: until the key can be seen, it shows the shortcut, and the side bar a way back to the set-up")
        welcome.accessibility.control.press()
        check(Trust.requests == asked.1 + 1 && welcome.accessibility.control.words == "Open System Settings", "welcome: the button asks macOS once, then leads to System Settings")
        welcome.microphone.control.press()
        check(MicPermission.requests == asked.0 + 1, "welcome: the microphone is asked for by its button")
        Preferences.shared.holdKey = .rightCommand
        welcome.refresh()
        check(welcome.shownRows.count == 2, "welcome: the 🌐 key has no line when another key is held")
        Preferences.shared.holdKey = .fn
        check(PermissionControl.globeWords(2) == "Shows emoji" && PermissionControl.globeWords(3) == "Starts macOS dictation", "welcome: it says what macOS does with the 🌐 key")
        check(welcome.step == .hello && welcome.start.title == "Continue" && welcome.back.isHidden, "welcome: it begins with what Dotspeak does, and a way on")
        check(WelcomePane.moment(at: 0.1).heard.isEmpty && WelcomePane.moment(at: 3).state == .listening && !WelcomePane.moment(at: 3).heard.isEmpty
              && WelcomePane.moment(at: 4.5).state == .writing && WelcomePane.moment(at: 6).typed && WelcomePane.moment(at: 7.5).state == .listening,
              "welcome: its panel listens, writes, says Typed and begins again")
        welcome.start.action?()
        check(welcome.step == .access && !welcome.back.isHidden && !Preferences.shared.welcomed, "welcome: then what macOS asks about, with a way back")
        welcome.start.action?()
        check(welcome.step == .models && welcome.start.title == "Continue" && welcome.dots.current == 2, "welcome: then the models")
        welcome.start.action?()
        check(welcome.step == .practice && welcome.start.title == "Skip" && !welcome.tried && welcome.status.stringValue == "Waiting for \(Hud.keyWords)", "welcome: last, a box to try it in, which waits for the key and can be skipped")
        if welcome.status.stringValue != "Waiting for \(Hud.keyWords)" { print("   status:", welcome.status.stringValue, "| title:", welcome.start.title, "| tried:", welcome.tried, "| step:", welcome.step) }
        var practice = WelcomePane.practiceWords(state: .listening, message: nil, tried: false, key: "fn")
        check(practice.words == "Listening. Let go when you are done." && !practice.warns, "welcome: it says so while it listens")
        practice = WelcomePane.practiceWords(state: .idle, message: Dictation.Message(title: "NOTHING HEARD", detail: "Hold the key while you speak", good: false), tried: false, key: "fn")
        check(practice.words == "Hold the key while you speak." && practice.warns, "welcome: and what went wrong when nothing came of it")
        check(WelcomePane.practiceWords(state: .idle, message: nil, tried: true, key: "fn").words == "That is all there is to it.", "welcome: and that this is all, once words have been typed")
        welcome.back.action?()
        check(welcome.step == .models && welcome.start.title == "Continue", "welcome: Back leads to the models again")
        check(welcome.modelRows.map(\.model) == [.nano, .transcribe, .parakeet] && !welcome.modelRows[0].badge.isHidden && welcome.modelRows[1].badge.isHidden,
              "welcome: the two Transcribe models and Parakeet, the Nano one recommended")
        check(ModelIntroRow.about(.nano) == "The fastest. 14 languages." && ModelIntroRow.about(.transcribe) == "Very fast and accurate. 14 languages." && ModelIntroRow.about(.parakeet) == "Fast and accurate. 25 European languages.",
              "welcome: each says what it is good at")
        let nano = welcome.modelRows[0]
        check(nano.words == "Download, 448 MB" && !nano.get.isHidden && nano.bar.isHidden, "welcome: a model that is not here has its size and a button")
        nano.show(.fetching(0.437))
        check(nano.words == "Downloading, 43%" && nano.get.isHidden && !nano.bar.isHidden && !nano.stop.isHidden && nano.percent.display.text == "43%", "welcome: while it arrives, a bar of dots, how far, and a way to stop")
        check(DotBar.lit(0) == 0 && DotBar.lit(0.5) == DotBar.columns / 2 && DotBar.lit(0.999) == DotBar.columns - 1 && DotBar.lit(1) == DotBar.columns, "welcome: the bar is full only when the download is whole")
        nano.show(.here(inUse: true))
        check(nano.words == "In use" && nano.bar.isHidden && nano.use.isHidden, "welcome: and once here, it is in use")
        nano.show(.here(inUse: false))
        check(nano.words == "On this Mac" && !nano.use.isHidden, "welcome: one that is here and not in use can be chosen")
        nano.show(.absent(canFetch: true, problem: "The download stopped"))
        check(nano.about.stringValue == "The download stopped" && nano.get.title == "Try Again", "welcome: a download that stopped says so and can be tried again")
        welcome.refreshModels()
        welcome.back.action?()
        check(welcome.step == .access, "welcome: Back goes back a page")
        welcome.go(to: .practice)
        welcome.start.action?()
        check(Preferences.shared.welcomed && root.pane == .history && !root.sidebar.isHidden, "welcome: the last button leads to the history, and the side bar is back")
        root.showIntroduction()
        check(root.pane == .welcome && root.welcome.step == .hello, "welcome: Settings can show it again from the start")
        root.show(.history)
        Trust.pretend(true)
        MicPermission.pretend(.granted)

        let titles = AppMenu.build().items.map(\.title)
        check(titles.first == "Start Dictation" && titles.contains("Copy Last Dictation") && titles.contains("Settings…") && titles.contains("Quit Dotspeak"), "menu: it starts a dictation and holds the app's own choices")
        check(AppMenu.hint == "Or hold fn in any app and speak", "menu: it says which key to hold")
        check(StatusItemController.shared.item == nil && StatusItemController.icon().isTemplate, "menu: no item is put in the menu bar in a test run")
        check(LoginItem.requests == asked.2, "window: the login items were never touched")
    }
}
