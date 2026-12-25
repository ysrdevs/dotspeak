import AppKit
import AVFoundation
import Caught
import CryptoKit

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
        SpellingSelfTest.rules()
        polish()
        keyLogic()
        words()
        formats()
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
        await resting()
        checksums()
        await dictation()
        await fixing()
        await editing()
        await running()
        about()
        history()
        recordings()
        SpellingSelfTest.recordings()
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

    /// Whether a model's file is the one it should be, whatever state it is in, and what it costs to find out.
    private static func checksums() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dotspeak-check-" + UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let url = folder.appendingPathComponent("weight.bin")
        func row(_ data: Data) -> ModelFile {
            ModelFile("weight.bin", Int64(data.count), SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        }
        func matches(_ data: Data, _ file: ModelFile) -> Bool {
            try? data.write(to: url)
            return Models.matches(url, file)
        }
        // A file is read a megabyte at a time: these end inside a piece, at the end of one, and one byte after.
        let megabyte = 1 << 20
        let data = Data((0..<(2 * megabyte + 12345)).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ $0 >> 8) })
        check([1, megabyte, megabyte + 1, 2 * megabyte, data.count].allSatisfy { matches(data.prefix($0), row(data.prefix($0))) }, "checksum: a file as it should be is taken, whatever its length")
        let file = row(data)
        check([0, megabyte, data.count - 1].allSatisfy { at in
            var changed = data
            changed[at] ^= 1
            return !matches(changed, file)
        }, "checksum: one with a byte changed is not, wherever it is")
        check([0, 1, megabyte, 2 * megabyte, data.count - 1].allSatisfy { !matches(data.prefix($0), file) } && !matches(data + [0], file), "checksum: nor an empty one, one cut short or one too long")
        _ = matches(data, file)
        try? fm.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        check(!Models.matches(url, file), "checksum: nor one that may not be read")
        try? fm.removeItem(at: url)
        check(!Models.matches(url, file) && !Models.matches(folder, file), "checksum: nor one that is not there, nor a folder")

        // A pipe that is open and has nothing more to give yet answers a read with an error.
        var ends: [Int32] = [0, 0]
        pipe(&ends)
        _ = fcntl(ends[0], F_SETFL, O_NONBLOCK)
        let some = [UInt8](data.prefix(4096))
        let wrote = write(ends[1], some, some.count)
        check(wrote == some.count && !Models.matches(URL(fileURLWithPath: "/dev/fd/\(ends[0])"), file), "checksum: nor one that fails part of the way through")
        ends.forEach { close($0) }

        // Taken away once it is open, a file can still be read to its end.
        try? data.write(to: url)
        let open = Darwin.open(url.path, O_RDONLY)
        try? fm.removeItem(at: url)
        check(open >= 0 && !fm.fileExists(atPath: url.path) && Models.matches(URL(fileURLWithPath: "/dev/fd/\(open)"), file), "checksum: one deleted while it is read is still read whole")
        close(open)

        // 300 MB of nothing, which takes no room on the disk. What a read leaves behind stays until the pool
        // round the whole check is emptied, so it is still there to be counted.
        let large = ModelFile("weight.bin", 300 << 20, "17a88af83717f68b8bd97873ffcf022c8aed703416fe9b08e0fa9e3287692bf0")
        fm.createFile(atPath: url.path, contents: nil)
        truncate(url.path, off_t(large.size))
        let (right, grew) = autoreleasepool {
            let before = MemoryTool.footprint()
            let right = Models.matches(url, large)
            let after = MemoryTool.footprint()
            return (right, max(after.now, after.highest > before.highest ? after.highest : 0) - before.now)
        }
        check(right && grew < 60, "checksum: a file of 300 MB is checked in a few MB of memory (\(Int(grew.rounded())) MB)")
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
        // The guesses: how many calls the model needs to write an answer, sixteen pieces a call.
        func pieces(_ text: String) -> [Int32] { text.split(separator: " ").map { $0.utf8.reduce(7) { $0 &* 31 &+ Int32($1) } } }
        func calls(_ text: [Int32], _ answer: [Int32]) -> Int {
            var written = 0, place = 0, calls = 0
            while written < answer.count {
                written += 1
                place = CleanupModel.place(after: Array(answer[..<written]), in: text, near: place + 1)
                let agreed = zip(text[place...].prefix(CleanupModel.rows - 1), answer[written...]).prefix { $0 == $1 }.count
                place += agreed
                written += agreed
                calls += 1
            }
            return calls
        }
        let said = pieces("I looked at the numbers this morning and I think we are a bit over budget , so please send me the invoice before noon because I need it for the books and the printer on the second floor is broken again")
        var marked = said
        marked.insert(pieces(",")[0], at: 7)
        check(calls(said, said) == 3 && calls(said, marked) == 5, "polish: a mark the model puts in does not cost the guesses their place (\(calls(said, marked)) calls)")
        check(CleanupModel.place(after: pieces("the"), in: said, near: 24) == 22 && CleanupModel.place(after: pieces("second floor"), in: said, near: 3) == 39,
              "polish: of places as good the nearest is taken, and two pieces in a row count from anywhere")
        check(CleanupModel.place(after: pieces("floor"), in: said, near: 3) == 3 && CleanupModel.place(after: pieces("other"), in: said, near: 90) == said.count
              && CleanupModel.place(after: pieces("other"), in: [], near: 1) == 0, "polish: one piece far away says nothing, and a place is never past the end")
        // Where the text goes.
        let slack = Polish.Place(app: "Slack", bundle: "com.tinyspeck.slackmacgap", before: "ok so the plan is")
        let mail = Polish.Place(app: "Mail", bundle: "com.apple.mail", before: "Hi Nadia,\n\n")
        let web = Polish.Place(app: "Safari", bundle: "com.apple.Safari", site: "web.whatsapp.com")
        check(Polish.tone(.byApp, in: slack) == "casual" && Polish.tone(.byApp, in: web) == "casual" && Polish.tone(.byApp, in: mail) == nil
              && Polish.tone(.formal, in: slack) == "formal" && Polish.tone(.veryCasual, in: mail) == "very casual", "polish: a chat app or page asks for a casual tone, and a chosen tone holds everywhere")
        check(Polish.carriesOn("I think we should") == "I think we should" && Polish.carriesOn("Done.\nThe meeting is at ") == "The meeting is at"
              && Polish.carriesOn("Thanks for the notes,") == "Thanks for the notes,", "polish: a sentence left open before the cursor is carried on")
        check(Polish.carriesOn("") == nil && Polish.carriesOn("Hi Nadia,\n\n") == nil && Polish.carriesOn("It is done. ") == nil && Polish.carriesOn("Really?") == nil && Polish.carriesOn("完了。") == nil,
              "polish: the start of a line and the end of a sentence are not")
        let far = Polish.carriesOn(String(repeating: "word ", count: 80) + "and then") ?? ""
        check(far.count <= Polish.most && far.hasPrefix("word ") && far.hasSuffix("and then"), "polish: of a long line only the end is shown, in whole words")
        check(Polish.prompt("ship it today", hint: Polish.hint(.byApp, in: slack)) == "app: Slack\ntone: casual\nbefore: ok so the plan is\ntext: ship it today\nout:"
              && Polish.prompt("Hello there.", hint: Polish.hint(.byApp, in: mail)) == "text: Hello there.\nout:"
              && Polish.prompt("ok", hint: Polish.hint(.casual, in: web)) == "app: Safari\nsite: web.whatsapp.com\ntone: casual\ntext: ok\nout:", "polish: the model is told the app, the tone and what stands before, in that order, and nothing it has no use for")
        check(Polish.wants("Ship it today", language: "en", hint: Polish.hint(.byApp, in: slack)) && !Polish.wants("Ship it today", language: "en", hint: Polish.hint(.byApp, in: mail))
              && !Polish.wants("Ship it today", language: "it", hint: Polish.hint(.byApp, in: slack)), "polish: told where they go, a few words are the model's too")
        check(Polish.begins("ship it today.", like: "Ship it today.") && Polish.begins("$42.50.", like: "Forty two dollars.") && !Polish.begins("? sounds good", like: "Sounds good.") && !Polish.begins("", like: "Yes."),
              "polish: what begins with a mark the text did not have is not taken")
        check(Polish.ended("we ship on Monday", like: "We ship on Monday.") == "we ship on Monday." && Polish.ended("Are we on?", like: "Are we on?") == "Are we on?" && Polish.ended("ok", like: "ok") == "ok",
              "polish: a stretch in the middle of a line keeps the full stop a casual tone would take")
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

    /// Times, days and counts are written with formatters that are kept: they say what new ones would, wherever
    /// the Mac is and whatever its clock.
    private static func formats() {
        let now = Demo.clock
        let calendar = Calendar.current
        let (region, zone) = (Formats.region, NSTimeZone.default)
        defer { (Formats.region, NSTimeZone.default) = (region, zone) }
        /// What a formatter made for this one thing says.
        func fresh(_ date: Date, _ template: String?) -> String {
            let formatter = DateFormatter()
            formatter.locale = Formats.region()
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            if let template { formatter.setLocalizedDateFormatFromTemplate(template) }
            return formatter.string(from: date)
        }
        let first = calendar.date(from: calendar.dateComponents([.year], from: now))!
        let last = first.addingTimeInterval(-3600)
        func agree() -> Bool {
            let number = NumberFormatter()
            number.locale = Formats.region()
            number.numberStyle = .decimal
            return Words.time(now) == fresh(now, nil) && Words.when(now, now: now) == fresh(now, nil)
                && Words.when(last, now: first.addingTimeInterval(40 * 86400)) == fresh(last, "d MMM y")
                && Words.when(first, now: first.addingTimeInterval(40 * 86400)) == fresh(first, "d MMM")
                && Words.count(12345, "word", "words") == "\(number.string(from: 12345)!) words"
        }
        check(agree() && Formats.now === Formats.now, "words: the formatters are kept, and say what new ones would")
        var said: [String] = []
        for name in ["en_US", "de_DE", "ar_EG", "ja_JP", "en_US@hours=h23", "en_US"] {
            let before = Formats.now
            Formats.region = { Locale(identifier: name) }
            check(agree() && Formats.now !== before && Formats.now === Formats.now, "words: in \(name) they are made again, once")
            said.append(Words.time(now))
        }
        check(said[0] == said[5] && Set(said).count > 2, "words: a time is written the way the region does")
        var clock = Locale.Components(locale: Locale(identifier: "en_US"))
        clock.hourCycle = .zeroToTwentyThree
        let evening = calendar.date(bySettingHour: 21, minute: 41, second: 0, of: now)!
        check(Words.time(evening).hasPrefix("9:41"), "words: a clock of 12 hours says 9:41 in the evening")
        Formats.region = { Locale(components: clock) }
        check(Words.time(evening) == "21:41" && agree(), "words: and one of 24 hours 21:41, in the same region")
        let here = Words.time(evening)
        NSTimeZone.default = TimeZone(secondsFromGMT: zone.secondsFromGMT(for: evening) + (zone.secondsFromGMT(for: evening) > 0 ? -5 : 5) * 3600)!
        check(Words.time(evening) != here && Words.time(evening) == fresh(evening, nil), "words: in another time zone it is another time")
        NSTimeZone.default = zone
        check(Words.time(evening) == here, "words: and back home the one it was")
        let days = [0, 1, 2].map { calendar.date(byAdding: .day, value: $0, to: now)! }
        check(days.map { Words.day(now, now: $0) } == ["Today", "Yesterday", fresh(now, calendar.isDate(now, equalTo: days[2], toGranularity: .year) ? "d MMM" : "d MMM y")], "words: today is yesterday when the day turns, and its date after that")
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
        let small = HudView(frame: CGRect(origin: .zero, size: HudView.pill)).small
        small.push(1)
        check(small.levels.count == HudView.pillColumns && small.levels.count % 2 == 1 && HudView.pill.width < HudView.size.width / 3, "pill: its meter has a middle column, in a pill a fraction of the card's width")
        let edge = (HudView.pill.width - small.size.width) / 2
        check(edge == edge.rounded() && edge <= HudView.pillEdge + 1 && (HudView.pill.height - small.size.height) / 2 == HudView.pillEdge, "pill: its dots reach from one end to the other, on whole points")
        let last = HudView.pillColumns - 1, low = MeterView.rows - 1
        check(HudView.pillHolds(0, MeterView.rows / 2) && HudView.pillHolds(last, MeterView.rows / 2) && !HudView.pillHolds(0, 0) && !HudView.pillHolds(last, low) && HudView.pillHolds(HudView.pillColumns / 2, 0), "pill: its dots are the shape of the pill, with none in the corners of its round ends")
        check((0..<HudView.pillColumns).allSatisfy { column in (0..<MeterView.rows).allSatisfy { HudView.pillHolds(column, $0) == HudView.pillHolds(last - column, low - $0) } }, "pill: and the same at both ends, above and below")
        for (pitch, scale) in [(2.0, 1.0), (3, 1), (2, 2), (3, 2), (6, 1), (6, 2)] as [(CGFloat, CGFloat)] {
            let dot = Dots.diameter(pitch: pitch, scale: scale), inset = Dots.inset(pitch: pitch, diameter: dot, scale: scale)
            check(dot * scale == (dot * scale).rounded() && dot < pitch && inset * scale == (inset * scale).rounded(), "dots: at \(Int(pitch)) points on a \(Int(scale))x screen a dot is whole pixels, starts on one and leaves dark before the next")
        }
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
        check(Hud.origin(in: area, atBottom: false, size: HudView.pill).y == 875 - HudView.pill.height - 10, "pill: under the menu bar it sits right under it")
        let pillFrame = HudStage.cardFrame(HudView.pill, atBottom: true)
        check(abs(pillFrame.midX - HudStage.size.width / 2) <= 0.5 && pillFrame.minX == pillFrame.minX.rounded() && pillFrame.minY == pillFrame.minY.rounded() && pillFrame.maxY == HudStage.cardFrame(HudView.size, atBottom: true).maxY, "pill: it is in the middle on whole points, with its lower edge where the card's is")
        said = HudView.words(state: .listening, heard: "hello there", note: "", message: nil, elapsed: 3, key: "fn", live: false)
        check(said.word == "LISTENING" && !said.said && said.clock == "0:03", "panel: with the words switched off it does not show what is heard")
        check(HudView.form(live: true, note: "", message: nil) == HudView.size && HudView.form(live: false, note: "", message: nil) == HudView.pill, "pill: with the words switched off the panel is only a pill")
        check(HudView.form(live: false, note: "Fetching English from Apple", message: nil) == HudView.size && HudView.form(live: false, note: "", message: Dictation.Message(title: "COPIED", detail: "Paste it with ⌘V", good: true)) == HudView.size, "pill: it is the card again when there is something to say")
        let typedIt = Dictation.Message(title: "TYPED", detail: "hello", good: true, routine: true)
        check(HudView.said(typedIt, live: false) == nil && HudView.said(typedIt, live: true) == typedIt && HudView.said(Dictation.Message(title: "COPIED", detail: "Paste it with ⌘V", good: true), live: false) != nil, "pill: it does not stay to say the words were typed, and does to say they were copied")
        check(HudView.size.width >= 14 + MeterView.size.width + 12 + CGFloat("NOTHING HEARD".count * 6) * Look.displayPitch + 8 + 29 * Look.displayPitch + 14, "panel: its longest word fits beside the clock")
        check(Hud.shared.panel.ignoresMouseEvents && !Hud.shared.panel.canBecomeKey && Hud.shared.panel.styleMask.contains(.nonactivatingPanel), "panel: it never takes the pointer or the keyboard")

        // The meter follows the voice: quickly up, slowly down, a column further along many times a second.
        var track = VoiceTrack(columns: 8)
        track.hear([1], each: 0.5)
        track.step(1.0 / 120)
        let first = track.level
        for _ in 0..<11 { track.step(1.0 / 120) }
        check(first > 0.15 && first < 0.4 && track.level > 0.9 && track.levels.last == track.level, "meter: it is pulled towards the voice a little every frame, and is there in a tenth of a second")
        track.hear([0], each: 0.5)
        for _ in 0..<12 { track.step(1.0 / 120) }
        check(track.level > 0.4 && track.level < 0.6, "meter: and falls more slowly than it rises")
        var along = VoiceTrack(columns: 40), slower = VoiceTrack(columns: 40)
        along.hear([1], each: 1)
        slower.hear([1], each: 1)
        for _ in 0..<60 { along.step(1.0 / 120) }
        for _ in 0..<30 { slower.step(1.0 / 60) }
        let moved = along.levels.filter { $0 > 0 }.count
        check((13...14).contains(moved) && slower.levels.filter { $0 > 0 }.count == moved, "meter: the voice moves along at its own pace, whatever the screen's")
        var flow = VoiceTrack(columns: 4)
        flow.set([0.2, 0.4, 0.6, 0.8])
        check(flow.flowing == flow.levels, "meter: standing still it shows what was heard, column for column")
        flow.hear([0.8], each: 1)
        flow.step(0.5 / VoiceTrack.pace)
        let between = flow.flowing
        check(abs(between[0] - 0.3) < 0.01 && abs(between[1] - 0.5) < 0.01 && between[3] == flow.level, "meter: between two moves each column is part of the way to the next, so the voice flows along")
        flow.step(0.5 / VoiceTrack.pace)
        check(abs(flow.flowing[0] - 0.4) < 0.01 && abs(flow.flowing[1] - 0.6) < 0.01, "meter: and is there when the move comes")
        var quick = VoiceTrack(columns: 40, pace: 40)
        quick.hear([1], each: 1)
        for _ in 0..<60 { quick.step(1.0 / 120) }
        check(quick.levels.filter { $0 > 0 }.count > moved, "meter: the pill's moves along faster, so its ends are never far behind")
        var late = VoiceTrack(columns: 4)
        late.hear([Float](repeating: 1, count: 50) + [0], each: 0.02)
        late.step(VoiceTrack.behind + 0.05)
        check(late.target == 0, "meter: it never falls far behind the voice")
        if let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600) {
            buffer.frameLength = 1600
            if let samples = buffer.floatChannelData?[0] {
                for i in 0..<1600 { samples[i] = i < 800 ? 0 : (i % 2 == 0 ? 0.25 : -0.25) }
            }
            let heard = Listener.levels(buffer)
            check(heard.levels.count == 5 && abs(heard.each - 0.02) < 0.0001 && heard.levels[0] == 0 && heard.levels[4] > 0.9, "meter: a buffer of sound is heard as a level for each fiftieth of a second")
        }
    }

    // MARK: The clipboard

    /// The models leave memory when nothing is dictated for a while.
    private static func resting() async {
        // How long the models stay in memory.
        check(Preferences.shared.restsAfter == Rest.automatic && Rest.choices == [Rest.automatic, 60, 300, 1800, 0], "rest: models stay while the Mac is in use unless told otherwise")
        check(Rest.choices.map(Rest.words) == ["Automatic", "1 minute", "5 minutes", "30 minutes", "Always"] && Rest.detail(Rest.automatic) == "While this Mac is in use"
              && Rest.detail(300) == "After the last dictation" && Rest.detail(0) == "The models stay loaded",
              "rest: Settings says each choice in a word or two")
        Rest.pace = 0.05
        Rest.used()
        let fresh = Rest.resting
        await wait(0.25)
        let rested = Rest.resting
        Rest.wake()
        check(!fresh && rested && !Rest.resting, "rest: left alone that long the models are let go, and the key going down has them back")
        Rest.hold()
        await wait(0.25)
        let held = Rest.resting
        Rest.release()
        await wait(0.25)
        check(!held && Rest.resting, "rest: not while another program's recording is being written, and after it")
        Rest.pace = 0
        Rest.used()
        await wait(0.15)
        check(!Rest.resting, "rest: told to stay always, they stay")
        // Automatic: they stay for as long as somebody is at the Mac.
        let real = (Rest.untouched, Rest.alone, Rest.glance, Rest.brief, Rest.calm)
        let since = Rest.untouched()
        check(since >= 0 && since.isFinite, "rest: macOS says how long ago this Mac was last touched")
        var idle = 0.0
        Rest.untouched = { idle }
        (Rest.alone, Rest.glance, Rest.brief, Rest.calm) = (0.2, 0.05, 0.1, 0.3)
        Rest.pace = Double(Rest.automatic)
        Rest.used()
        await wait(0.35)
        check(!Rest.resting, "rest: automatic, the Mac in use, they stay however long ago the last dictation was")
        idle = 5
        await wait(0.35)
        let alone = Rest.resting && Rest.cause == .away
        idle = 0
        await wait(0.2)
        check(alone && !Rest.resting, "rest: automatic, the Mac left alone they are let go, and are back when it is touched again")
        Recordings.shared.pretend(Recordings.Work(name: "long.m4a", share: 0.2))
        idle = 5
        await wait(0.35)
        let working = !Rest.resting
        Recordings.shared.pretend(nil)
        await wait(0.35)
        let onceWritten = Rest.resting && Rest.cause == .away
        idle = 0
        await wait(0.2)
        check(working && onceWritten && !Rest.resting, "rest: automatic, a recording being written keeps them though the Mac is left alone")
        Rest.memory(short: true)
        let short = Rest.resting && Rest.cause == .pressure
        Rest.memory(short: false)
        await wait(0.15)
        let soon = Rest.resting
        await wait(0.3)
        check(short && soon && !Rest.resting, "rest: automatic, macOS short of memory they are let go, and are back when there is room, though not at once")
        Rest.memory(short: true)
        Rest.wake()
        let borrowed = !Rest.resting
        await wait(0.25)
        let returned = Rest.resting && Rest.cause == .pressure
        Rest.wake()
        Rest.memory(short: false)
        await wait(0.25)
        check(borrowed && returned && !Rest.resting, "rest: automatic and short of memory, the key has them for the dictation and a moment after, and with room again they stay")
        idle = 5
        await wait(0.35)
        Rest.memory(short: true)
        idle = 0
        await wait(0.2)
        let waits = Rest.resting && Rest.cause == .pressure
        Rest.memory(short: false)
        await wait(0.1)
        check(waits && !Rest.resting, "rest: automatic, back at a Mac that is short of memory they wait for room")
        Rest.pace = 300
        Rest.used()
        Rest.memory(short: true)
        let told = !Rest.resting
        Rest.memory(short: false)
        check(told, "rest: told how long, they stay that long whatever memory there is")
        (Rest.untouched, Rest.alone, Rest.glance, Rest.brief, Rest.calm) = real
        Rest.pace = nil
        Rest.used()

        // The microphone takes a moment to start, a Bluetooth one longest. Until it has, the dictation is not heard.
        let dictation = Dictation.shared
        dictation.toggle()
        let before = dictation.hearing
        await wait(0.2)
        let after = dictation.hearing
        dictation.escape()
        await wait(0.1)
        check(!before && after && dictation.lastStart > 0, "microphone: a dictation is heard from the microphone's first sound, not from the key")
        // What the sound system raises when it will not have a tap is caught, and the app goes on. No microphone
        // is opened for this: the tap is on a mixer that plays nothing.
        let mixer = AVAudioMixerNode()
        let sound = AVAudioEngine()
        sound.attach(mixer)
        let first = caught { mixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { _, _ in } }
        let second = caught { mixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { _, _ in } }
        _ = caught { mixer.removeTap(onBus: 0) }
        check(first == nil && second != nil, "microphone: a tap the sound system refuses is caught, and the app goes on")
        check(caught { } == nil && caught { NSException(name: .invalidArgumentException, reason: "refused").raise() }?.reason == "refused", "microphone: what was raised is handed back, and nothing when all went well")
        // The test in Settings: how soon the microphone starts, and what comes from it.
        let test = MicTest.shared
        check(test.state == .idle && MicTest.words(.idle) == "What it hears, and how soon" && MicTest.words(.starting) == "The microphone is starting"
              && MicTest.words(.hearing(after: 0.62)) == "Started in 0.6 s. Say something" && MicTest.words(.done(after: 0.02, heard: true)) == "Started in 0.1 s"
              && MicTest.words(.done(after: 0.62, heard: false)) == "Started in 0.6 s. Only silence came from it", "microphone test: Settings says how it stands in a few words")
        var levels = 0
        let shown = test.onLevel
        test.onLevel = { level in levels += 1; shown?(level) }
        MicTest.length = 0.4
        test.begin()
        let starting = test.state
        await wait(0.2)
        var heardIt = false
        if case .hearing = test.state { heardIt = true }
        check(starting == .starting && heardIt && test.isRunning && levels > 0, "microphone test: it starts, and shows what is heard")
        await wait(0.4)
        var over = false
        if case .done(_, let heard) = test.state { over = heard }
        check(over && !test.isRunning, "microphone test: it ends by itself, and says how soon the microphone started")
        MicTest.length = 10
        test.begin()
        await wait(0.1)
        dictation.toggle()
        let gaveWay = !test.isRunning
        test.begin()
        let refused = !test.isRunning
        dictation.escape()
        await wait(0.1)
        check(gaveWay && refused, "microphone test: a dictation ends it, and none begins during one")
        test.begin()
        test.stop()
        check(test.state == .idle, "microphone test: stopped before any sound, it says nothing of it")
        test.onLevel = shown
        check(Dictation.Message(title: "NO MICROPHONE", detail: "Connect one to dictate", good: false).title.count <= "NOTHING HEARD".count && Microphone.noneFound == "No microphone found", "microphone: a Mac with none says so, and what to do")
        Mics.pretendsWireless = true
        let wireless = Mics.isWireless(nil)
        Mics.pretendsWireless = false
        check(wireless && !Mics.isWireless(nil) && Mics.words(wireless: true) == "Bluetooth: wait for the dots to light" && Mics.words(wireless: false).isEmpty, "microphone: Settings says so of a Bluetooth one")
    }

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

    // MARK: Speaking to edit

    private static func editing() async {
        check(Editor.prompt("make it shorter", "A long text.") == "Instruction: make it shorter\n\nText:\nA long text." && Editor.standing == .none, "editing: the model is given what was said and the text, and is not asked in a test run")
        check(Editor.clean("\"Shorter.\"", for: "A long text.") == "Shorter." && Editor.clean("```\n- milk\n- eggs\n```", for: "milk, eggs") == "- milk\n- eggs"
              && Editor.clean("Shorter.\n", for: " A long text.\n") == " Shorter.\n" && Editor.clean("\"Yes\"", for: "\"No\"") == "\"Yes\"",
              "editing: what the model wrote is typed without the marks it put around it, and with the space the text had")
        check(SettingsPane.editWords(.ready) == ("Select text, then say what to change", false) && SettingsPane.editWords(.off).warns && SettingsPane.editWords(.none).warns, "editing: Settings says when the Mac's own model is not there")

        AppDelegate.wire()
        Polisher.pretend = nil
        Typist.pretendedBefore = nil
        Listener.madeUp = "um make this shorter"
        nonisolated(unsafe) var asked: [(String, String)] = []
        Editor.pretend = { said, text in
            asked.append((said, text))
            return "The photos are in."
        }
        defer {
            Editor.pretend = nil
            Editor.patience = 30
            Typist.pretendedSelection = nil
            Preferences.shared.editsBySpeech = false
            Listener.madeUp = "hello comma this is a test period"
        }
        func dictate(_ rest: Double = 0.3) async {
            Hotkeys.fired(1, pressed: true)
            await wait(0.4)
            Hotkeys.fired(1, pressed: false)
            await wait(rest)
        }
        let dictation = Dictation.shared
        let long = "I just wanted to let you know that the photos from Saturday have arrived."
        Typist.pretendedSelection = long
        var typed = pasteCount
        await dictate()
        check(pasteCount == typed + 1 && lastPaste == "Make this shorter" && asked.isEmpty, "editing: until it is asked for, a dictation over a selection is typed")
        Preferences.shared.editsBySpeech = true
        typed = pasteCount
        Hotkeys.fired(1, pressed: true)
        await wait(0.4)
        check(dictation.editing == long && dictation.note == "Say what to change in the selected text"
              && HudView.words(state: .listening, heard: "", note: dictation.note, message: nil, elapsed: 1, key: "fn", editing: true).word == "EDITING", "editing: with text selected, the panel says that what is said will change it")
        Hotkeys.fired(1, pressed: false)
        await wait(0.15)
        check(asked.count == 1 && asked.first?.0 == "Make this shorter" && asked.first?.1 == long && pasteCount == typed + 1 && lastPaste == "The photos are in.",
              "editing: the model is told what was said, and what it writes is typed over the selection, with no space before it")
        let newest = History.shared.entries.first
        check(newest?.text == "The photos are in." && newest?.before == long && newest?.heard == Listener.madeUp && dictation.message?.title == "CHANGED" && dictation.editing == nil,
              "editing: the history keeps the text as it was beside what it became")
        if let newest {
            check(MainWindow.shared.root.history.menu(for: newest).items.map(\.title) == ["Copy", "Copy What Was Heard", "Copy the Text Before", "Fix…", "", "Delete"], "editing: and its menu copies the text as it was")
        }
        Editor.pretend = { _, _ in nil }
        typed = pasteCount
        await dictate(0.15)
        check(pasteCount == typed && dictation.message?.title == "NOT CHANGED" && dictation.state == .idle, "editing: when the model has nothing to offer, the text is left as it was")
        Editor.patience = 0.2
        Editor.pretend = { _, _ in
            Thread.sleep(forTimeInterval: 0.6)
            return "late"
        }
        await dictate(0.35)
        check(pasteCount == typed && dictation.message?.title == "NOT CHANGED", "editing: and when it takes too long")
        await wait(0.5)
        check(pasteCount == typed, "editing: what it says afterwards is not typed")
        Editor.pretend = { _, _ in "changed" }
        Typist.pretendedSelection = nil
        await dictate()
        check(pasteCount == typed + 1 && lastPaste == "Make this shorter" && dictation.editing == nil, "editing: with nothing selected, a dictation is a dictation")
        await wait(0.4)
    }

    // MARK: A model writing while it is spoken

    /// Stands in for a model: answers at once, or when it is let.
    private final class Stand: @unchecked Sendable {
        var asked: [[Float]] = []
        var holds = false
        var held: [@Sendable (String?) -> Void] = []
        var answer: @Sendable ([Float]) -> String? = { _ in "Hello there." }
        var now: TimeInterval = 0
        func write(_ sound: [Float], _ done: @escaping @Sendable (String?) -> Void) {
            asked.append(sound)
            let text = answer(sound)
            if holds { held.append { _ in done(text) } } else { done(text) }
        }
        func letGo() {
            let waiting = held
            held = []
            waiting.forEach { $0(nil) }
        }
        func running(window: Int = 560_000, ready: Bool = true) -> Running {
            Running(window: window, write: { [self] sound, _, done in write(sound, done) }, hop: { $0() }, join: { Cuts.join($0, $1) }, ready: { ready }, clock: { [self] in now })
        }
        /// Sound in pieces of a twentieth of a second, as a microphone gives it.
        func say(_ running: Running, seconds: Double, loud: Bool) {
            for _ in 0..<Int((seconds * 20).rounded()) {
                now += 0.05
                running.add([Float](repeating: loud ? 0.2 : 0, count: 800), level: loud ? 0.6 : 0)
            }
        }
    }

    /// Stands in for a model that takes long: a queue of its own, a step at a time, and before each step it asks
    /// whether the text is still wanted. It can be held at a step, so that nothing here depends on the clock.
    private final class Slow: @unchecked Sendable {
        static let whole = 40
        private let model = DispatchQueue(label: "check.model")
        private let listener = DispatchQueue(label: "check.listener")
        private let reached = DispatchSemaphore(value: 0)
        private let go = DispatchSemaphore(value: 0)
        /// How many steps each text took, in the order they were asked for.
        private var steps: [Int] = []
        private var now: TimeInterval = 0
        /// Which text is held, and before which step.
        var held = (text: 0, step: 3)
        var fails: Set<Int> = []
        var shown: [String] = []

        static func text(_ count: Int) -> String { "Heard \(count)." }

        func running(window: Int = 560_000, glimpses: Bool = true) -> Running {
            let run = Running(window: window, write: { [self] sound, wanted, done in
                let mine = steps.count
                steps.append(0)
                let count = sound.count
                model.async { [self] in
                    for step in 0...Self.whole {
                        if held == (mine, step) {
                            reached.signal()
                            _ = go.wait(timeout: .now() + 5)
                        }
                        if step == Self.whole { break }
                        guard wanted() else {
                            done(nil)
                            return
                        }
                        listener.async { [self] in steps[mine] += 1 }
                    }
                    done(fails.contains(mine) ? nil : Self.text(count))
                }
            }, hop: { [listener] in listener.async(execute: $0) }, join: { Cuts.join($0, $1) }, clock: { [self] in now })
            run.glimpses = glimpses
            run.onShown = { [self] in shown.append($0) }
            return run
        }

        func say(_ run: Running, seconds: Double, loud: Bool = true) {
            for _ in 0..<Int((seconds * 20).rounded()) {
                listener.sync {
                    now += 0.05
                    run.add([Float](repeating: loud ? 0.2 : 0, count: 800), level: loud ? 0.6 : 0)
                }
            }
        }

        /// Waits until the text that is to be held is.
        func holds() -> Bool { reached.wait(timeout: .now() + 5) == .success }
        func letGo() { go.signal() }
        func stop(_ run: Running) { listener.sync { run.stop() } }

        /// Lets go of the key. `late`: the held text is done first, and its answer comes the instant after.
        func finish(_ run: Running, late: Bool = false) -> Said {
            let said = Said()
            listener.sync {
                if late {
                    letGo()
                    model.sync {}
                }
                run.finish { said.came($0) }
            }
            return said
        }

        /// The steps every text took, when the model has nothing left to do: nil if it never comes to that.
        func done() -> [Int]? {
            let free = DispatchSemaphore(value: 0)
            for _ in 0..<2 {
                model.async { [self] in listener.async { free.signal() } }
                guard free.wait(timeout: .now() + 5) == .success else { return nil }
            }
            return listener.sync { steps }
        }
    }

    /// What a dictation came to, and how often it said so.
    private final class Said: @unchecked Sendable {
        private let here = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var texts: [String?] = []
        func came(_ text: String?) {
            lock.withLock { texts.append(text) }
            here.signal()
        }
        /// The text, or "nothing came".
        var text: String? { here.wait(timeout: .now() + 5) == .success ? lock.withLock { texts[0] } : "nothing came" }
        var times: Int { lock.withLock { texts.count } }
    }

    /// The key let go while the model is busy with a glimpse nobody will read.
    private static func calledOff() {
        let all = Slow.whole
        var slow = Slow()
        var run = slow.running()
        slow.say(run, seconds: 1)
        var held = slow.holds()
        var said = slow.finish(run)
        let again = slow.finish(run)
        slow.letGo()
        check(held && said.text == Slow.text(16000) && slow.done() == [3, all] && slow.shown.isEmpty, "called off: the key let go, a glimpse that has not heard it all is broken off where it is, and the text is written whole")
        check(said.times == 1 && again.times == 0, "called off: let go twice, there is one text")

        // The model is held at the first text, a whole part, and a glimpse waits behind it.
        for glimpses in [true, false] {
            slow = Slow()
            run = slow.running(window: 24000, glimpses: glimpses)
            slow.held.text = glimpses ? 1 : 0
            slow.say(run, seconds: 1)
            if glimpses {
                _ = slow.done()
                slow.say(run, seconds: 1)
            } else {
                slow.say(run, seconds: 1)
            }
            held = slow.holds()
            said = slow.finish(run)
            slow.letGo()
            let text = said.text
            let steps = slow.done() ?? []
            let whole = run.sound.count
            let parts = Cuts.parts(run.sound, longest: 24000)
            let right = Cuts.join(parts.map { Slow.text($0.range.count) }, parts)
            check(held && whole == 32000 && parts.count == 2 && text == right && steps == (glimpses ? [all, all, 0, all] : [all, all]),
                  glimpses ? "called off: a part of the text being written is written to its end, and the glimpse waiting behind it is not begun" : "called off: a part of the text is never called off, shown or not")
        }

        // A glimpse that holds all that was said is the text, and is waited for.
        slow = Slow()
        slow.held.text = 1
        run = slow.running()
        slow.say(run, seconds: 0.5)
        _ = slow.done()
        slow.say(run, seconds: 0.5, loud: false)
        held = slow.holds()
        said = slow.finish(run)
        slow.letGo()
        check(held && said.text == Slow.text(11200) && slow.done() == [all, all], "called off: a glimpse that is to be the text is not")
        slow = Slow()
        slow.held.text = 1
        slow.fails = [1]
        run = slow.running()
        slow.say(run, seconds: 0.5)
        _ = slow.done()
        slow.say(run, seconds: 0.5, loud: false)
        held = slow.holds()
        said = slow.finish(run)
        slow.letGo()
        check(held && said.text == Slow.text(16000) && slow.done() == [all, all, all], "called off: and when the model fails at it, the text is written after all")

        // Escape, and the next dictation begun straight after.
        slow = Slow()
        run = slow.running()
        slow.say(run, seconds: 1)
        held = slow.holds()
        slow.stop(run)
        let next = slow.running()
        slow.say(next, seconds: 0.4)
        said = slow.finish(next)
        slow.letGo()
        check(held && said.text == Slow.text(6400) && slow.done() == [3, all] && slow.shown.isEmpty, "called off: Escape breaks the glimpse off too, and the next dictation is written whole")
        slow = Slow()
        run = slow.running()
        slow.say(run, seconds: 1)
        held = slow.holds()
        said = slow.finish(run)
        let second = slow.running()
        slow.say(second, seconds: 0.6)
        let after = slow.finish(second)
        slow.letGo()
        check(held && said.text == Slow.text(16000) && after.text == Slow.text(9600) && slow.done() == [3, all, 0, all], "called off: one dictation begun while the last is still being written, each has its own text")

        // The glimpse is done the very instant it is called off, before or after.
        for late in [true, false] {
            slow = Slow()
            slow.held.step = all
            run = slow.running()
            slow.say(run, seconds: 1)
            held = slow.holds()
            said = slow.finish(run, late: late)
            if !late { slow.letGo() }
            check(held && said.text == Slow.text(16000) && slow.done() == [all, all] && said.times == 1 && slow.shown.isEmpty,
                  "called off: a glimpse done " + (late ? "the instant before" : "the instant after") + " changes neither the text nor what is shown")
        }

        for (fails, text) in [(0, Slow.text(16000)), (1, nil)] as [(Int, String?)] {
            slow = Slow()
            slow.held.step = all
            slow.fails = [fails]
            run = slow.running()
            slow.say(run, seconds: 1)
            held = slow.holds()
            said = slow.finish(run)
            slow.letGo()
            check(held && said.text == text && slow.done() == [all, all], "called off: " + (text == nil ? "a text the model cannot write is still no text" : "a glimpse the model fails at takes nothing from the text"))
        }
    }

    private static func running() async {
        calledOff()
        var stand = Stand()
        var run = stand.running()
        var shown: [String] = []
        run.onShown = { shown.append($0) }
        stand.say(run, seconds: 0.4, loud: true)
        check(stand.asked.isEmpty, "writing along: the model is not asked before there is half a second to hear")
        stand.say(run, seconds: 0.6, loud: true)
        check(stand.asked.count >= 1 && shown.last == "Hello there", "writing along: the model hears the dictation while it is spoken, and its words are shown with no full stop yet")
        stand.say(run, seconds: 0.6, loud: false)
        let before = stand.asked.count
        check(shown.last == "Hello there.", "writing along: after a pause the sentence has its full stop")
        stand.say(run, seconds: 1, loud: false)
        check(stand.asked.count == before, "writing along: silence is not heard again and again")
        var said: String?? = nil
        run.finish { said = $0 }
        check(said == "Hello there." && stand.asked.count == before, "writing along: with nothing said since, letting go has the text at once and the model is not asked again")

        stand = Stand()
        run = stand.running()
        stand.say(run, seconds: 1, loud: true)
        stand.say(run, seconds: 0.5, loud: false)
        stand.answer = { _ in "Hello there, and more." }
        stand.holds = true
        stand.now += 1
        stand.say(run, seconds: 0.2, loud: true)
        let asked = stand.asked.count
        said = nil
        run.finish { said = $0 }
        check(said == nil && stand.asked.count == asked + 1 && stand.asked.last?.count == run.sound.count, "writing along: with more said since, the whole of it is heard once more")
        stand.letGo()
        check(said == "Hello there, and more.", "writing along: and that is the text")

        stand = Stand()
        run = stand.running()
        stand.say(run, seconds: 1, loud: true)
        stand.holds = true
        stand.now += 1
        stand.say(run, seconds: 0.5, loud: false)
        let flying = stand.asked.count
        said = nil
        run.finish { said = $0 }
        check(said == nil && stand.asked.count == flying && stand.held.count == 1, "writing along: when the model is hearing all of it at that very moment, that is waited for")
        stand.letGo()
        check(said == "Hello there.", "writing along: and is the text")

        stand = Stand()
        run = stand.running(ready: false)
        stand.say(run, seconds: 2, loud: true)
        check(stand.asked.isEmpty, "writing along: a model that is still loading is not asked while it is spoken")
        said = nil
        run.finish { said = $0 }
        check(said == "Hello there." && stand.asked.count == 1, "writing along: but writes it at the end")

        stand = Stand()
        run = stand.running()
        stand.say(run, seconds: 0.2, loud: true)
        said = nil
        run.finish { said = $0 }
        check(said == "" && stand.asked.isEmpty, "writing along: a tap of the key is nothing to write")

        // A dictation longer than the model takes at once: bursts of speech with pauses of different lengths.
        var sound: [Float] = []
        for burst in 0..<24 {
            for i in 0..<(9000 + burst * 700 % 5000) { sound.append(0.3 * sin(Float(i) * 0.3)) }
            sound += [Float](repeating: 0, count: burst % 3 == 0 ? 5000 : 1500)
        }
        let window = 48000
        let parts = Cuts.parts(sound, longest: window)
        let name: @Sendable ([Float]) -> String? = { "Part of \($0.count)." }
        let whole = Cuts.join(parts.map { name(Array(sound[$0.range]))! }, parts)
        for glimpses in [true, false] {
            stand = Stand()
            stand.answer = name
            run = stand.running(window: window)
            run.glimpses = glimpses
            shown = []
            run.onShown = { shown.append($0) }
            var at = 0
            while at < sound.count {
                let end = min(at + 800, sound.count)
                let piece = Array(sound[at..<end])
                stand.now += 0.05
                run.add(piece, level: piece.contains { abs($0) > 0.1 } ? 0.6 : 0)
                at = end
            }
            let settled = parts.dropLast().filter { part in stand.asked.contains { $0.count == part.range.count } }.count
            let asked = stand.asked.count
            said = nil
            run.finish { said = $0 }
            check(parts.count > 3 && settled == parts.count - 1 && said == whole && stand.asked.count <= asked + 1,
                  "writing along: a long dictation is cut where it would be at the end, each part is written when it is whole, and the text is the same" + (glimpses ? "" : ", shown or not"))
            if glimpses {
                check(shown.contains { $0.hasPrefix(String(whole.prefix(20))) && $0.count > 40 }, "writing along: and the panel shows the parts that are written with the one being said")
            } else {
                check(shown.isEmpty && stand.asked.count == parts.count, "writing along: without showing, every part is heard once")
            }
        }

        stand = Stand()
        stand.answer = { $0.count > 40000 ? nil : "Short." }
        run = stand.running(window: window)
        run.glimpses = false
        var at = 0
        while at < sound.count {
            run.add(Array(sound[at..<min(at + 800, sound.count)]), level: 0.6)
            at += 800
        }
        said = "unset"
        run.finish { said = $0 }
        check(said == .some(nil), "writing along: when the model cannot write a part, there is no text, and what was shown is used")

        stand = Stand()
        run = stand.running()
        stand.holds = true
        stand.say(run, seconds: 1, loud: true)
        run.onShown = { _ in check(false, "writing along: a dictation that was called off shows nothing more") }
        run.stop()
        stand.letGo()
        stand.say(run, seconds: 1, loud: true)
        check(stand.asked.count == 1, "writing along: a dictation that was called off asks nothing more")

        // The whole way through the listener, with sound at a microphone's rate and no microphone.
        let listener = Listener()
        nonisolated(unsafe) var heard: [String] = []
        nonisolated(unsafe) var pieces = 0
        listener.onHeard = { heard.append($0) }
        Listener.writer = { sound, _, _, _, _, done in
            pieces += 1
            done("Heard \(sound.count / 1600) tenths.")
        }
        Listener.real = true
        defer {
            Listener.real = false
            Listener.writer = nil
        }
        listener.begin(rate: 48000, language: "en-US", terms: [], engine: .nano)
        let tone = (0..<2400).map { 0.3 * sin(Float($0) * 0.2) }
        for _ in 0..<30 {
            listener.give(tone, rate: 48000)
            await wait(0.02)
        }
        for _ in 0..<12 {
            listener.give([Float](repeating: 0, count: 2400), rate: 48000)
            await wait(0.02)
        }
        await wait(0.2)
        let glimpsed = pieces
        var text: String?
        listener.end { text = $0 }
        await wait(0.2)
        check(glimpsed >= 2 && heard.count >= 2 && heard.first?.hasSuffix(".") == false && text == heard.last && text?.hasSuffix(".") == true && pieces == glimpsed,
              "writing along: the listener shows the model's own words as they come, and they are the text when the key is let go")

        // The key let go in the middle of a word, with a glimpse on its way.
        nonisolated(unsafe) var orders: [(wanted: @Sendable () -> Bool, done: @Sendable (String?) -> Void)] = []
        Listener.writer = { _, _, _, _, wanted, done in orders.append((wanted, done)) }
        heard = []
        text = nil
        listener.begin(rate: 48000, language: "en-US", terms: [], engine: .nano)
        for _ in 0..<12 { listener.give(tone, rate: 48000) }
        await wait(0.2)
        let still = orders.count == 1 && orders[0].wanted()
        listener.end { text = $0 }
        await wait(0.2)
        check(still && orders.count == 2 && !orders[0].wanted() && orders[1].wanted() && text == nil, "called off: the listener tells the model that the glimpse is no longer wanted, and the text is")
        if orders.count == 2 {
            orders[0].done(nil)
            orders[1].done("All of it.")
        }
        await wait(0.2)
        check(text == "All of it." && heard.isEmpty, "called off: and has the text, with nothing shown after the key was let go")
    }

    // MARK: About

    private static func about() {
        let window = AboutWindow.shared
        check(!window.isOpen, "about: closed until it is asked for")
        App.about()
        check(window.isOpen && window.rows.count == App.credited.count && window.rows.first?.name.stringValue == "Parakeet TDT 0.6B v3"
              && window.rows.allSatisfy { !$0.by.stringValue.isEmpty && $0.frame.height >= 44 }, "about: About Dotspeak opens the app's own page, which says whose work every model is")
        check(AboutWindow.versionWords.hasPrefix("Version \(App.version)") && window.version.stringValue == AboutWindow.versionWords && window.licence.stringValue.contains("MIT"),
              "about: with the version and the licence")
        check(App.website.absoluteString == "https://dotspeak.app" && App.sourcePage.absoluteString == "https://github.com/ysrdevs/dotspeak", "about: and where the app and its source are")
        check(window.board.word == App.name.uppercased() && window.board.side == App.version && window.root.subviews.allSatisfy { ($0 === window.board || $0.frame.maxX <= AboutWindow.width - 12) && $0.frame.maxY <= window.root.frame.height }, "about: everything is inside the window")
        window.close()
        check(!window.isOpen, "about: and closes")
    }

    // MARK: Putting a dictation right

    private static func fixing() async {
        func pairs(_ old: String, _ new: String) -> [String] { Fixes.changes(from: old, to: new).map { "\($0.heard)>\($0.write)\($0.likely ? "" : "?")" } }
        check(pairs("Hi pria, thanks for the notes.", "Hi Priya, thanks for the notes.") == ["pria>Priya"], "fixing: a word put right is a word to learn")
        check(pairs("We deploy with cooper netties on git hub.", "We deploy with Kubernetes on GitHub.") == ["cooper netties>Kubernetes", "git hub>GitHub"], "fixing: several words heard for one are learnt as one")
        check(pairs("Push it to github today.", "Push it to GitHub today.") == ["github>GitHub"] && pairs("the build is green.", "The build is green.").isEmpty && pairs("See you on monday.", "See you on Monday.") == ["monday>Monday"],
              "fixing: capitals alone are learnt when they are the word's own, and not at the start of a sentence")
        check(pairs("I left it over their yesterday.", "I left it over there yesterday.") == ["their>there?"] && pairs("Their it is.", "There it is.") == ["their>There?"],
              "fixing: one plain word for another is offered, and not switched on")
        check(pairs("Send it by Friday.", "Please send it to me by Friday at the latest.").isEmpty && pairs("It costs three dollars.", "It costs 3 dollars.").isEmpty
              && pairs("One two three four five six.", "A whole other sentence was written here instead.").isEmpty, "fixing: words added, a number, and a sentence written afresh teach nothing")
        let had = [Term(write: "Priya", heard: ["pria"]), Term(write: "GitHub")]
        let learnt = Fixes.learn([Fixes.Change(heard: "preeya", write: "Priya", likely: true), Fixes.Change(heard: "github", write: "GitHub", likely: true),
                                  Fixes.Change(heard: "sir sha", write: "Saoirse", likely: true), Fixes.Change(heard: "pria", write: "Prea", likely: true)], into: had)
        check(learnt.count == 3 && learnt[0].write == "Saoirse" && learnt[0].heard == ["sir sha"] && learnt[1].heard == ["pria", "preeya"] && learnt[2].heard.isEmpty,
              "fixing: the dictionary gains a word, or another way a word is heard, and what is heard as one thing stays that")

        // The last dictation, put right where it was typed.
        AppDelegate.wire()
        Preferences.shared.terms = []
        Listener.madeUp = "hi pria comma thanks for the notes period"
        Typist.pretendedBefore = nil
        Typist.pretendedText = ""
        var changed: [(String, String)] = []
        Typist.onPretendReplace = { changed.append(($0, $1)) }
        defer {
            Typist.onPretendReplace = nil
            Typist.pretendedText = nil
        }
        func dictate() async {
            Hotkeys.fired(1, pressed: true)
            await wait(0.4)
            Hotkeys.fired(1, pressed: false)
            await wait(0.3)
        }
        await dictate()
        Typist.pretendedText = lastPaste
        let fix = FixWindow.shared
        check(Hotkeys.pretendedFix == Shortcut.fixing && Hotkeys.fixStanding == .on && !fix.isOpen, "fixing: it has keys of its own")
        Hotkeys.fired(3, pressed: true)
        check(fix.isOpen && fix.text == "Hi pria, thanks for the notes." && fix.rows.isEmpty, "fixing: the keys open the last dictation")
        fix.text = "Hi Priya, thanks for the notes."
        check(fix.rows.count == 1 && fix.rows.first?.keep.isOn == true && fix.rows.first?.words.stringValue == "pria  →  Priya" && !fix.heading.isHidden, "fixing: a changed word is offered to the dictionary")
        let typed = pasteCount
        fix.finish()
        check(!fix.isOpen && changed.count == 1 && changed.first?.0 == "Hi pria, thanks for the notes." && pasteCount == typed && Typist.pretendedText == "Hi Priya, thanks for the notes.",
              "fixing: the text is put right where it was typed")
        check(History.shared.entries.first?.text == "Hi Priya, thanks for the notes." && Preferences.shared.terms.first?.write == "Priya" && Preferences.shared.terms.first?.heard == ["pria"]
              && Dictation.shared.message?.title == "FIXED", "fixing: and in the history, and the dictionary has the word")
        Typist.pretendedText = ""
        await dictate()
        check(lastPaste == "Hi Priya, thanks for the notes.", "fixing: the next time it is written that way")

        // Where the text no longer stands before the cursor, nothing there is touched.
        Listener.madeUp = "see you over their period"
        await dictate()
        Typist.pretendedText = "See you over their. And more."
        Hotkeys.fired(3, pressed: true)
        fix.text = "See you over there."
        check(fix.rows.count == 1 && fix.rows.first?.keep.isOn == false, "fixing: a plain word is offered with its switch off")
        fix.finish()
        check(changed.count == 1 && Typist.board.string(forType: .string) == "See you over there." && Dictation.shared.message?.title == "COPIED" && Preferences.shared.terms.count == 1,
              "fixing: text that has moved on is left alone: the fix goes to the clipboard, and nothing is learnt unasked")
        Hotkeys.fired(3, pressed: true)
        fix.close()
        check(!fix.isOpen && History.shared.entries.first?.text == "See you over there.", "fixing: closing it changes nothing")
        let older = History.shared.entries.last
        if let older {
            fix.open(older)
            fix.text = older.text + " Really."
            fix.finish()
            check(History.shared.entries.last?.text == older.text + " Really." && changed.count == 1, "fixing: an older dictation is put right in the history only")
        }
        Hotkeys.setFix(Preferences.shared.shortcut)
        check(Hotkeys.fixStanding == .none, "fixing: keys that are the dictation's stay the dictation's")
        Hotkeys.setFix(Shortcut.fixing)
        Preferences.shared.terms = []
        Listener.madeUp = "hello comma this is a test period"
        await wait(0.4)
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
        // Told where the text goes, they do: they may carry a sentence on.
        nonisolated(unsafe) var told: [Polish.Hint] = []
        Polisher.told = { told.append($0) }
        Polisher.pretend = { _ in "thanks so much" }
        Typist.pretendedText = "I just wanted to say"
        await dictate(0.3)
        check(pasteCount == typed + 5 && lastPaste == " thanks so much" && told.last?.before == "I just wanted to say" && told.last?.tone == nil,
              "dictation: the model is told what stands before the cursor, and a few words carry the sentence on")
        Typist.pretendedText = "All done.\n"
        Preferences.shared.tone = .veryCasual
        await dictate(0.3)
        check(pasteCount == typed + 6 && told.last?.before == nil && told.last?.tone == "very casual", "dictation: and the tone that was chosen, with nothing before it at the start of a line")
        Preferences.shared.tone = .byApp
        Typist.pretendedText = nil
        Polisher.told = nil
        typed += 2
        Polisher.pretend = { _ in "wrong" }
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

    /// The history's rows are used again for other dictations as it is scrolled: each says and looks what one
    /// made for its dictation alone would.
    private static func scrolling(_ page: HistoryPane) {
        let history = History.shared
        guard let scroll = page.subviews.compactMap({ $0 as? NSScrollView }).first, let list = scroll.documentView else {
            check(false, "history rows: the page has a list to scroll")
            return
        }
        let (limit, region) = (Preferences.shared.historyLimit, Formats.region)
        defer {
            Formats.region = region
            Preferences.shared.historyLimit = limit
            history.clear()
        }
        let long = Array(repeating: "Ask whether the upgrade can wait until next week.", count: 200).joined(separator: " ")
        /// Dictations of every kind: long beside short, some in lines, some with no app, some copied.
        func entry(_ index: Int) -> Entry {
            let text = index % 7 == 3 ? "\(index). \(long)" : index % 5 == 2 ? "Number \(index),\n\nand a line\nmore" : "Number \(index)"
            return Entry(date: Demo.clock.addingTimeInterval(-Double(index) * 7000), text: text, heard: text.lowercased(), app: ["Mail", "", "A name of an app that is longer than its place in the row", "Notes"][index % 4], seconds: Double(index % 90), words: Rules.wordCount(text), copied: index % 6 == 1)
        }
        /// Written to the file and read, as when the app is opened: one by one would write the file each time.
        func fill(_ count: Int) {
            Preferences.shared.historyLimit = 1000
            history.clear()
            try? JSONEncoder().encode((0..<count).map(entry)).write(to: App.home.appendingPathComponent("history.json"))
            history.load()
            page.refresh()
            go(0)
        }
        func go(_ y: CGFloat) {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: min(max(y, 0), list.bounds.height - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
            page.layoutSubtreeIfNeeded()
        }
        func look(_ row: HistoryRow) -> Data? { Capture.image(of: row)?.dataProvider?.data as Data? }
        /// Every row there is shows its own dictation, in its place, exactly as a new one does; and none is missing.
        func right(pictures: Bool = false) -> Bool {
            let seen = scroll.contentView.bounds
            let wanted = history.entries.indices.filter { page.plan.rows[$0] + HistoryPane.Plan.lead + HistoryRow.height > seen.minY && page.plan.rows[$0] + HistoryPane.Plan.lead < seen.maxY }
            let shown = list.subviews.compactMap { $0 as? HistoryRow }.filter { !$0.isHidden }
            guard wanted.allSatisfy({ page.live[$0] != nil }), shown.count == page.live.count, shown.allSatisfy({ row in page.live.values.contains { $0 === row } }) else { return false }
            return page.live.allSatisfy { index, row in
                let new = HistoryRow()
                list.addSubview(new)
                defer { new.removeFromSuperview() }
                new.frame = row.frame
                new.set(history.entries[index])
                new.layoutSubtreeIfNeeded()
                row.layoutSubtreeIfNeeded()
                return row.entry == history.entries[index] && row.frame.minY == page.plan.rows[index] + HistoryPane.Plan.lead
                    && [row.time, row.text, row.app].map(\.stringValue) == [new.time, new.text, new.app].map(\.stringValue)
                    && row.toolTip == new.toolTip && row.accessibilityLabel() == new.accessibilityLabel()
                    && row.subviews.map(\.frame) == new.subviews.map(\.frame) && row.subviews.map(\.isHidden) == new.subviews.map(\.isHidden)
                    && row.isAtRest && (!pictures || look(row) == look(new) && look(row) != nil)
            }
        }

        fill(1000)
        check(right(pictures: true), "history rows: a thousand dictations, and the ones in sight are right")
        let most = page.live.count + 6
        var made = HistoryRow.made, fine = true, steps = 0
        for y in stride(from: 0, through: list.bounds.height, by: 200) {
            go(y)
            steps += 1
        }
        check(HistoryRow.made - made <= most && steps > 150, "history rows: scrolled from end to end, no more are made than fit in sight")
        for y in [30000, 30020, 30111, 12, 0, 41000, 700, 0] as [CGFloat] {
            go(y)
            fine = fine && right(pictures: true)
        }
        check(fine, "history rows: there and back, slowly and in leaps, each looks as a new one does")
        made = HistoryRow.made
        for y in stride(from: 5000, to: 6000, by: 20) { go(CGFloat(y)) }
        check(HistoryRow.made - made <= 6 && right(), "history rows: slowly too, hardly any is made")

        // What was going on with a row stays with its dictation, and is not seen on another.
        func used(_ what: String, _ use: (HistoryRow) -> Void) {
            go(5000)
            guard let index = page.live.keys.sorted().dropFirst(4).first, let row = page.live[index] else { return check(false, "history rows: \(what)") }
            use(row)
            go(9000)
            let gone = !page.live.values.contains { $0 === row } && row.superview == nil
            let others = right(pictures: true)
            go(5000)
            check(gone && others && right(pictures: true), "history rows: \(what) is not carried to another dictation")
        }
        let event = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        let press = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        used("the pointer") { $0.mouseEntered(with: event) }
        used("the pointer on a button") { $0.copy.mouseEntered(with: event) }
        used("a button held down") { $0.delete.mouseDown(with: press) }
        used("the tick of a copy") { $0.copy.action?() }
        used("a motion") { row in
            let move = CABasicAnimation(keyPath: "opacity")
            (move.fromValue, move.toValue, move.duration) = (0, 1, 60)
            row.app.layer?.add(move, forKey: "fade")
        }

        // A row's buttons and its menu are for the dictation it shows now.
        go(20000)
        var index = page.live.keys.sorted()[5]
        page.live[index]?.copy.action?()
        check(Typist.board.string(forType: .string) == history.entries[index].text, "history rows: a row's button copies the dictation it shows")
        var before = history.entries
        page.live[index]?.delete.action?()
        before.remove(at: index)
        check(history.entries == before && right(pictures: true), "history rows: and its other one deletes that one, with the list scrolled down")
        history.add(entry(2000))
        check(history.entries.count == 1000 && right(pictures: true), "history rows: one that comes while the list is scrolled down moves the rest on")
        go(0)
        check(right(pictures: true) && page.live[0]?.entry?.text == entry(2000).text, "history rows: and heads the list at its top")
        index = page.live.keys.sorted()[2]
        history.replace(history.entries[index].id, text: long)
        check(page.live[index]?.text.stringValue == long && right(pictures: true), "history rows: one put right is shown as it is now")
        Formats.region = { Locale(identifier: "de_DE") }
        go(20)
        check(right(pictures: true), "history rows: in another region the times in sight change with the next step")
        Formats.region = region
        go(list.bounds.height)
        Preferences.shared.historyLimit = 50
        history.trim()
        check(history.entries.count == 50 && right(pictures: true), "history rows: scrolled to the end when only the newest fifty are kept, the list is right")

        fill(1)
        check(page.live.count == 1 && right(pictures: true), "history rows: one alone")
        go(500)
        go(0)
        check(page.live.count == 1 && right(), "history rows: with nowhere to scroll to it stays")
        history.clear()
        check(page.live.isEmpty && !list.subviews.contains { $0 is HistoryRow }, "history rows: nothing kept leaves no row, in sight or out of it")
    }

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
        check(HomeHead.stats(words: 95, speed: 71) == ("95 words", "71 a minute") && HomeHead.stats(words: 0, speed: nil).speed == "Dictated", "home: the card says how much was dictated and how fast")
    }

    // MARK: Recordings

    /// What can be checked with no model on this Mac: what is taken, what is kept of it, and what the page
    /// says. A recording written down by a model is checked with the models.
    private static func recordings() {
        let store = Recordings.shared
        store.clear()
        let file = App.home.appendingPathComponent("recordings.json")
        check(!FileManager.default.fileExists(atPath: file.path), "recordings: with nothing written down there is no file")
        let taken = ["a.m4a", "b.MP3", "c.wav", "d.aiff", "e.caf", "f.flac", "g.mp4", "h.mov"].allSatisfy { Recordings.takes(URL(fileURLWithPath: "/nowhere/\($0)")) }
        let left = ["notes.txt", "picture.png", "paper.pdf", "nothing", "page.html"].allSatisfy { !Recordings.takes(URL(fileURLWithPath: "/nowhere/\($0)")) }
        check(taken && left && !Recordings.takes(URL(string: "https://example.com/a.m4a")!), "recordings: a sound file or a film on this Mac is taken, and nothing else")

        let passages = [Passage(start: 0, end: 2, text: "One."), Passage(start: 2.2, end: 4, text: " Two. "), Passage(start: 7, end: 9, text: "Three."), Passage(start: 9, end: 9, text: " ")]
        check(Recordings.paragraphs(passages) == "One. Two.\n\nThree.", "recordings: a pause begins a new paragraph")
        check(Recordings.paragraphs(passages.map { Passage(start: 0, end: 0, text: $0.text) }, letters: 8) == "One. Two.\n\nThree.", "recordings: and so does a paragraph that has grown long")
        check(Recordings.paragraphs([Passage(start: 0, end: 1, text: "你好。"), Passage(start: 1, end: 2, text: "再见。")], spaced: false) == "你好。再见。", "recordings: writing that has no spaces is joined with none")

        let transcript = Transcript(text: "Ask nadya. Then go.", words: [Word(text: "Ask", start: 0, end: 0.5), Word(text: "nadya.", start: 0.55, end: 1.2), Word(text: "Then", start: 2.4, end: 2.8), Word(text: "go.", start: 2.9, end: 3.3)], passages: [Passage(start: 0, end: 2, text: "Ask nadya."), Passage(start: 2, end: 4, text: "Then go.")], duration: 4, engine: .nano, language: "en")
        let made = Recordings.recording(from: transcript, name: "memo.m4a", date: Demo.clock, terms: Demo.terms)
        check(made.text == "Ask Nadia. Then go." && made.words == 4 && made.seconds == 4 && made.model == "Transcribe 2 Nano" && made.stem == "memo", "recordings: what is kept is the words, with the dictionary's spellings, and what wrote them")
        check(made.lines == [Passage(start: 0, end: 1.2, text: "Ask Nadia."), Passage(start: 2.4, end: 3.3, text: "Then go.")] && made.timed.map(\.text) == ["Ask", "Nadia.", "Then", "go."] && made.timed[2].start == 2.4, "recordings: and the lines of its subtitles, and every word, each with its time")
        let untimed = Recordings.recording(from: Transcript(text: "Ask nadya. Then go.", words: [], passages: transcript.passages, duration: 4, engine: .nano, language: "en"), name: "memo.m4a", date: Demo.clock, terms: Demo.terms)
        check(untimed.lines == [Passage(start: 0, end: 2, text: "Ask Nadia."), Passage(start: 2, end: 4, text: "Then go.")] && untimed.timed.isEmpty, "recordings: from a model that times no words, the lines are its sentences")
        let silent = Recordings.recording(from: Transcript(text: " ", words: [], passages: [], duration: 9, engine: .parakeet, language: nil), name: "quiet.wav", date: Demo.clock, terms: [])
        check(silent.words == 0 && silent.text.isEmpty, "recordings: one with nobody speaking comes to no words")

        store.add(made)
        let mode = (try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
        let written = (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        check(mode == 0o600 && written.contains("memo.m4a") && written.contains("[\"Then\",2.4,2.8]") && !written.contains("\\/") && !written.contains("audio"), "recordings: only the user may read the file, which holds the name and the words and neither the sound nor where it lies")
        store.load()
        check(store.entries == [made], "recordings: it is read back as it was written")
        let old = Data(#"[{"id":"a","date":0,"name":"old.wav","text":"Two words"}]"#.utf8)
        let read = try? JSONDecoder().decode([Recording].self, from: old)
        check(read?.first?.words == 2 && read?.first?.timed.isEmpty == true && read?.first?.lines.isEmpty == true, "recordings: one kept with less about it is still read")
        check(RecordingRow.facts(for: made, now: Demo.clock) == "\(Words.when(Demo.clock, now: Demo.clock)) · memo.m4a · 4 words · 4 s", "recordings: a line of facts reads the time · the file · 4 words · 4 s")

        let out = App.home.appendingPathComponent("recordings-check", isDirectory: true)
        try? FileManager.default.removeItem(at: out)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var files: [Recordings.Kind: String] = [:]
        for kind in Recordings.Kind.allCases {
            let url = out.appendingPathComponent("memo-\(kind).\(kind.ending)")
            if Recordings.write(made, as: kind, to: url) { files[kind] = try? String(contentsOf: url, encoding: .utf8) }
        }
        check(files[.text] == "Ask Nadia. Then go.\n", "recordings: the words can be saved as a text")
        check(files[.timedText] == "[0:00] Ask Nadia.\n[0:02] Then go.\n" && Recordings.timedText(untimed.lines) == "[0:00] Ask Nadia.\n[0:02] Then go.\n", "recordings: or a sentence to a line, each with the time it begins")
        check(Recordings.stamp(7.9) == "0:07" && Recordings.stamp(760) == "12:40" && Recordings.stamp(3725) == "1:02:05", "recordings: a time reads 0:07, 12:40, 1:02:05")
        check(files[.lines] == "1\n00:00:00,000 --> 00:00:01,200\nAsk Nadia.\n\n2\n00:00:02,400 --> 00:00:03,300\nThen go.\n" && Recordings.contents(of: untimed, as: .lines) == "1\n00:00:00,000 --> 00:00:02,000\nAsk Nadia.\n\n2\n00:00:02,000 --> 00:00:04,000\nThen go.\n", "recordings: or as subtitles, a line at a time")
        check(files[.words] == "1\n00:00:00,000 --> 00:00:00,550\nAsk\n\n2\n00:00:00,550 --> 00:00:01,200\nNadia.\n\n3\n00:00:02,400 --> 00:00:02,900\nThen\n\n4\n00:00:02,900 --> 00:00:03,300\ngo.\n", "recordings: or a word at a time, each word staying until the next when they are close")
        check(files[.webLines] == "WEBVTT\n\n00:00:00.000 --> 00:00:01.200\nAsk Nadia.\n\n00:00:02.400 --> 00:00:03.300\nThen go.\n" && files[.webWords]?.hasPrefix("WEBVTT\n\n00:00:00.000 --> 00:00:00.550\nAsk\n\n00:00:00.550 --> 00:00:01.200\nNadia.\n") == true, "recordings: and both as the web takes them")
        check(Recordings.Kind.allCases.map(\.ending) == ["txt", "txt", "srt", "srt", "vtt", "vtt"], "recordings: each with its own ending")
        check(Recordings.Kind.allCases.allSatisfy { Recordings.can(made, be: $0) } && Recordings.Kind.allCases.filter { Recordings.can(untimed, be: $0) } == [.text, .timedText, .lines, .webLines], "recordings: one whose words were not timed cannot be saved a word at a time")
        let offered = store.saveItems(for: made) { nil }.map { "\($0.title)\($0.isEnabled ? "" : " -")" }
        check(offered == ["Text (.txt) -", "Plain", "With Times", " -", "Subtitles (.srt) -", "A Line at a Time", "A Word at a Time", " -", "Web Subtitles (.vtt) -", "A Line at a Time", "A Word at a Time"], "recordings: the menu offers them under three headings")
        let fewer = store.saveItems(for: untimed) { nil }
        check(fewer.count == 13 && !fewer[6].isEnabled && !fewer[10].isEnabled && fewer[5].isEnabled && fewer[12].title == "No word was timed in this one. Word times in Settings does it for the next.", "recordings: and says why a word at a time cannot be chosen")
        try? FileManager.default.removeItem(at: out)

        Preferences.shared.historyLimit = 0
        store.save()
        check(store.entries == [made] && !FileManager.default.fileExists(atPath: file.path), "recordings: with nothing kept, the words stay until the app is quit and no file is written")
        check(DropHead.kept(1, keeps: false) == ("", "Here until Dotspeak is quit: nothing is kept") && DropHead.kept(3, keeps: true) == ("3", "kept, on this Mac only"), "recordings: and the page says so")
        store.load()
        check(store.entries.isEmpty, "recordings: opened again, they are gone")
        Preferences.shared.historyLimit = 200

        check(Recordings.words(for: "no_sound", name: "a.mp4") == "a.mp4 has no sound in it." && Recordings.words(for: "too_long", name: "a.mp4") == "a.mp4 is longer than four hours."
              && Recordings.words(for: "unreadable", name: "a.mp4") == "Dotspeak could not read sound from a.mp4." && Recordings.words(for: "model_failed", name: "a.mp4", said: "Parakeet could not be loaded.") == "Parakeet could not be loaded.",
              "recordings: one that cannot be written says why")

        let language = Preferences.shared.language
        Preferences.shared.language = "de-DE"
        let german = Recordings.language(for: .nano)
        Preferences.shared.language = "sv-SE"
        let swedish = (Recordings.language(for: .nano), Recordings.language(for: .parakeet))
        Preferences.shared.language = Preferences.anyLanguage
        let any = Recordings.language(for: .nano)
        Preferences.shared.language = language
        check(german == "de" && swedish.0 == nil && swedish.1 == "sv" && any == nil, "recordings: the language is the one chosen where the model knows it, and whichever is spoken otherwise")

        var card = DropHead.face(work: nil, waiting: 0, problem: nil, writer: .nano, language: "en")
        check(card.face.title == "Drop a recording or a video here" && card.face.detail == "Transcribe 2 Nano writes down what is said, on this Mac, in English." && card.face.button == "Choose a File…" && card.move == .choose && !card.face.warns,
              "recordings: the card says what to drop, and what writes it down")
        card = DropHead.face(work: nil, waiting: 0, problem: nil, writer: .parakeet, language: nil)
        check(card.face.detail == "Parakeet writes down what is said, on this Mac.", "recordings: with no language chosen it names none")
        card = DropHead.face(work: nil, waiting: 0, problem: nil, writer: nil, language: nil)
        check(card.face.detail == "A model writes recordings down. Download one in Settings." && card.face.button == "Open Settings" && card.move == .settings && card.face.warns, "recordings: with no model on this Mac it says to download one, and leads to Settings")
        card = DropHead.face(work: Recordings.Work(name: "call.m4a"), waiting: 0, problem: nil, writer: .nano, language: nil)
        check(card.face.title == "call.m4a" && card.face.detail == "Reading the file" && card.face.button == "Stop" && card.move == .stop && card.face.working, "recordings: one being written is named while its file is read")
        card = DropHead.face(work: Recordings.Work(name: "call.m4a", share: 0.416), waiting: 2, problem: "old", writer: .nano, language: nil)
        check(card.face.detail == "Writing it down: 42 % · 2 more wait" && card.face.share == 0.416, "recordings: then it says how far it is, and how many wait")
        card = DropHead.face(work: Recordings.Work(name: "call.m4a", share: 0.9, stopping: true), waiting: 0, problem: nil, writer: .nano, language: nil)
        check(card.face.detail == "Stopping", "recordings: and that it is stopping")
        card = DropHead.face(work: nil, waiting: 0, problem: "a.mp4 has no sound in it.", writer: .nano, language: nil)
        check(card.face.detail == "a.mp4 has no sound in it." && card.face.warns && card.move == .choose, "recordings: what went wrong stays on the card until something else is tried")

        store.take([URL(fileURLWithPath: "/nowhere/notes.txt")])
        check(store.problem == "notes.txt is not a sound file or a video." && store.work == nil && store.waiting.isEmpty, "recordings: a file that is neither is turned away")
        store.take([URL(fileURLWithPath: "/nowhere/call.m4a"), URL(fileURLWithPath: "/nowhere/other.m4a")])
        check(store.problem == "A model writes recordings down. Download one in Settings." && store.work == nil && store.waiting.isEmpty && store.entries.isEmpty, "recordings: with no model, nothing is begun")
        store.pretend(Recordings.Work(name: "call.m4a", share: 0.5), waiting: [URL(fileURLWithPath: "/nowhere/next.m4a")])
        store.stop()
        check(store.work?.stopping == true && store.waiting.isEmpty, "recordings: stopping lets go of the ones that wait")
        store.pretend(nil)
        store.clear()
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
        check(root.history.card.words.stringValue == "\(History.shared.words) words" && root.history.card.mic.title == "Mac's Choice" && root.history.card.hint == "and speak, in any app", "home: its strip has the microphone and the words dictated")
        let plan = root.history.plan
        check(plan.days.first?.title == "Today" && plan.days.count > 1 && plan.rows.first == HistoryPane.Plan.heading && plan.height == CGFloat(plan.days.count) * HistoryPane.Plan.heading + CGFloat(plan.rows.count) * HistoryRow.height, "history page: the dictations are listed a day at a time, each day under its heading")
        check(root.sidebar.rows.map(\.title) == ["Home", "Recordings", "Dictionary", "Snippets", "Settings"] && (root.sidebar.rows.last?.frame.minY ?? 0) > root.sidebar.bounds.height - 60, "side bar: home comes first, and Settings is at the foot")
        check(root.sidebar.rows.map(\.count.stringValue) == ["9", "", "5", "3", ""], "side bar: each place says how much is in it")
        check(root.history.card.key == "HOLD FN" && root.board.word == "HOLD FN" && root.board.waves && root.sidebar.setup.isHidden, "home: the display says which key to hold")
        check(root.history.menu(for: History.shared.entries[0]).items.map(\.title) == ["Copy", "Copy What Was Heard", "Fix…", "", "Delete"], "history page: a dictation can be copied, as typed or as heard, put right, and deleted")
        root.history.live[0]?.copy.action?()
        check(Typist.board.string(forType: .string) == Demo.said[0].text, "history page: its button copies it")
        let stays = root.history.live[1]
        root.history.live[0]?.delete.action?()
        check(stays != nil && root.history.live[0] === stays, "history page: a dictation that stays keeps its row, so it can travel up")
        check(History.shared.entries.count == 8 && root.history.live[0]?.text.stringValue == Demo.said[1].text, "history page: its other button deletes it")
        root.history.confirmClear()
        check(History.shared.entries.isEmpty && root.history.live.isEmpty && root.history.clear.isHidden, "history page: clearing leaves nothing")
        scrolling(root.history)

        Demo.fillRecordings()
        DropHead.pretendedWriter = .nano
        window.show(.recordings)
        root.layoutSubtreeIfNeeded()
        let page = root.recordings
        check(page.rows.count == 3 && page.rows[0].recording?.name == "Planning call.m4a" && page.rows[0].text.stringValue.hasPrefix("Thanks for joining.") && !page.rows[0].text.stringValue.contains("\n"), "recordings page: they are listed, newest first, each by how it begins")
        check(page.facts.stringValue == "3 kept, on this Mac only" && !page.clear.isHidden && page.none.isHidden && root.sidebar.rows[1].count.stringValue == "3", "recordings page: it says how many are kept, and so does the side bar")
        check(page.card.face.title == "Drop a recording or a video here" && page.card.choose.title == "Choose a File…" && !page.card.choose.isHidden && root.board.word == "DROP A FILE" && page.working.isHidden, "recordings page: the display says what to do, and its button chooses one")
        check(page.rows[0].meta.stringValue == "Planning call.m4a · 24 min 5 s" && (page.rows[0].toolTip ?? "").hasSuffix("Planning call.m4a · 3,412 words · 24 min 5 s"), "recordings page: a row says the file and how long it runs, and the rest when pointed at")
        check(page.menu(for: Recordings.shared.entries[0]).items.map(\.title) == ["Open", "Copy", "", "Save As", "", "Delete"] && page.menu(for: Recordings.shared.entries[0]).items[3].submenu?.items.count == 13, "recordings page: one can be opened, copied, saved in every way, and deleted")
        page.rows[1].copy.action?()
        check(Typist.board.string(forType: .string) == Demo.recorded[1].text, "recordings page: its button copies all of it")
        Recordings.shared.pretend(Recordings.Work(name: "Standup.m4a", share: 0.42))
        check(!page.working.isHidden && page.working.name.stringValue == "Standup.m4a" && page.working.detail.stringValue == "Writing it down: 42 %" && !page.card.other.isHidden && page.card.other.title == "Stop" && page.card.choose.isHidden, "recordings page: the one being written heads the list, and the button stops it")
        Recordings.shared.pretend(nil)
        check(page.card.face.title == "Drop a recording or a video here" && page.working.isHidden && !page.card.choose.isHidden, "recordings page: and goes back when it is done")

        let reader = RecordingWindow.shared
        page.rows[0].onOpen(Recordings.shared.entries[0])
        check(reader.isOpen && reader.title.stringValue == "Planning call.m4a" && reader.words.string == Demo.recorded[0].text && reader.save.title == "Save As…", "recording: a click opens its words in a window of their own")
        check(RecordingWindow.starts(of: Recordings.shared.entries[0]) == [0, 6, 12, 18] && reader.words.stamps == ["0:00", "0:06", "0:12", "0:18"] && RecordingWindow.starts(of: Recording(date: Demo.clock, name: "a", text: "One.\n\nTwo.", seconds: 3, words: 2, model: "m")).isEmpty,
              "recording: each paragraph has the time it begins at beside it, where the times are known")
        let ways = reader.saveItems(for: Recordings.shared.entries[0])
        check(ways.count == 13 && ways[1].isEnabled && ways[5].isEnabled && !ways[6].isEnabled, "recording: its Save As offers text and subtitles, and a word at a time only where the words were timed")
        check(reader.saveItems(for: Recordings.shared.entries[2]).count == 11, "recording: as they were in the film")
        check(reader.board.word == "3412 WORDS" && reader.board.side == "24:05" && reader.facts.stringValue.hasSuffix("Written down by Transcribe 2 Nano") && !reader.words.isEditable && reader.words.isSelectable, "recording: its display says how much and how long, with what wrote them, to read and select and not to change")
        reader.copy.action?()
        check(Typist.board.string(forType: .string) == Demo.recorded[0].text, "recording: and its button copies them")
        reader.close()
        check(!reader.isOpen && reader.recording == nil, "recording: it closes")

        let board = NSPasteboard(name: NSPasteboard.Name("com.ysr.dotspeak.check.\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/nowhere/notes.txt") as NSURL, URL(fileURLWithPath: "/nowhere/call.m4a") as NSURL])
        let sound = RootView.wanted(board)
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/nowhere/notes.txt") as NSURL])
        let text = RootView.wanted(board)
        board.clearContents()
        let nothing = RootView.wanted(board)
        board.releaseGlobally()
        check(sound && !text && !nothing, "recordings page: the window takes a drop that has a sound file or a film in it, and no other")

        let lasts = page.rows[2]
        page.rows[0].delete.action?()
        check(Recordings.shared.entries.count == 2 && page.rows.count == 2 && page.rows[1] === lasts, "recordings page: one can be deleted, and the others keep their rows")
        page.confirmClear()
        check(Recordings.shared.entries.isEmpty && page.rows.isEmpty && page.clear.isHidden && !page.none.isHidden && page.facts.stringValue == "The words are kept here, and the file is left as it is.", "recordings page: clearing leaves nothing but the way to begin")
        DropHead.pretendedWriter = nil

        window.show(.dictionary)
        root.layoutSubtreeIfNeeded()
        let dictionary = root.dictionary
        check(dictionary.rows.count == 5 && dictionary.rows[0].detail.stringValue == "dot speak, dots peak", "dictionary: the words are listed with how they were heard")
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
        check(root.sidebar.rows[3].count.stringValue == "4", "side bar: the count follows")

        window.show(.settings)
        root.layoutSubtreeIfNeeded()
        let settings = root.settings
        check(settings.tab == .general && settings.tabs.selected == 0 && settings.tabs.items.map(\.title) == ["General", "Speech", "Models", "Text", "Privacy", "App"]
              && settings.tabs.items[0].selected && !settings.tabs.items[1].selected, "settings: it is in six parts, and opens on the first")
        let keysSheet = settings.hold.superview?.superview, accessSheet = settings.globe.superview?.superview
        check(keysSheet?.isHidden == false && accessSheet?.isHidden == true && settings.tab(of: settings.globe.superview as? SettingRow) == .privacy
              && settings.tab(of: settings.hold.superview as? SettingRow) == .general && settings.tab(of: settings.modelRows[.nano]) == .models, "settings: only the rows of the part that is chosen are shown")
        check(settings.tabs.items[4].accessibilityPerformPress() && settings.tab == .privacy && settings.tabs.selected == 4 && settings.tabs.items[4].selected && !settings.tabs.items[0].selected
              && keysSheet?.isHidden == true && accessSheet?.isHidden == false, "settings: choosing another part shows its rows in their place")
        root.layoutSubtreeIfNeeded()
        check(SettingsPane.Tab.allCases.allSatisfy { settings.height(of: $0) > 0 && settings.height(of: $0) <= settings.bounds.height - settings.top }, "settings: no part is longer than the window")
        settings.go(to: .general)
        check(settings.tab == .general && keysSheet?.isHidden == false && accessSheet?.isHidden == true, "settings: and back")
        check(settings.hold.title == "fn 🌐" && settings.field.words == "⌃⌥Space" && settings.language.title == "Mac's Language" && settings.microphone.title == "Mac's Choice", "settings: the choices are shown as they stand")
        check(settings.micAccess.words == "Allowed" && settings.keyAccess.words == "Allowed" && settings.globe.words == "Free" && settings.globe.superview?.isHidden == false, "settings: so are the permissions")
        settings.choose(.rightOption)
        check(Preferences.shared.holdKey == .rightOption && root.history.card.key == "HOLD RIGHT OPT" && settings.globe.superview?.isHidden == true, "settings: another key can be held, and the 🌐 key then matters no more")
        settings.choose(HoldKey.none)
        check(root.history.card.key == "CTRL OPT SPACE" && !Setup.missing, "settings: with no key to hold, the shortcut is what the side bar shows")
        settings.field.begin()
        check(settings.field.recording && Hotkeys.paused && settings.field.press(keyCode: 0, modifiers: []) && settings.field.recording, "settings: a letter by itself is not taken for a shortcut")
        check(settings.field.press(keyCode: 2, modifiers: [.command, .shift]) && !settings.field.recording && !Hotkeys.paused, "settings: Command, Shift and D is")
        check(Preferences.shared.shortcut == Shortcut(keyCode: 2, modifiers: [.command, .shift]) && Hotkeys.pretended == Preferences.shared.shortcut, "settings: and is kept")
        settings.field.take(nil)
        check(Preferences.shared.shortcut == nil && Hotkeys.standing == Hotkeys.Standing.none && root.history.card.key == "NO KEY SET", "settings: the shortcut can be taken away")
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
        Listener.learnLanguages()
        let known = Listener.languages
        let any = Preferences.anyLanguage
        check(Engine.mac.offered(from: known) == known && !Engine.mac.offers(any, mac: known) && Engine.mac.offers(nil, mac: known) && !Engine.mac.offers("el", mac: known),
              "languages: the Mac's own offers what the Mac knows, and cannot tell one from another")
        let parakeets = Engine.parakeet.offered(from: known)
        check(parakeets.count == 26 && parakeets.contains("en-GB") && parakeets.contains("bg") && !parakeets.contains("hi-IN") && !parakeets.contains("ja-JP"),
              "languages: a model offers only its own, each in the Mac's forms, and by itself where the Mac has none")
        let nanos = Engine.nano.offered(from: known)
        check(nanos.count == 15 && nanos.contains("ja-JP") && nanos.contains("el") && !nanos.contains("hi-IN") && Engine.nano.offers(any, mac: known) && Engine.nano.offers("el", mac: known) && !Engine.nano.offers("hi-IN", mac: known),
              "languages: and it can be left to tell which one is spoken")
        let listed = settings.languageItems().map(\.title)
        check(!listed.contains("Automatic") && listed.first == "Mac's Language" && listed.contains(Listener.languageName("hi-IN")), "languages: the menu holds what the Mac's own knows, with nothing a model would be needed for")
        Preferences.shared.settleLanguage()
        check(Preferences.shared.language == nil, "languages: a choice that what writes the words down does not offer gives way")
        settings.choose(language: any)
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
        check(!root.sidebar.setup.isHidden && root.history.card.key == "CTRL OPT SPACE" && root.history.card.hint == "Hold it and speak, in any app", "home: until the key can be seen, it shows the shortcut, and the side bar a way back to the set-up")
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
        // Under them, the model that tidies what they write.
        let tidy = welcome.tidyRow
        check(tidy.tidies && tidy.name.stringValue == "Spokenly Cleanup 1" && tidy.about.stringValue == "Tidies the text: takes out repeats and corrections." && tidy.badge.stringValue == "OPTIONAL" && !tidy.badge.isHidden,
              "welcome: the model that tidies has a line of its own, says what it is for, and that it can be left")
        check(tidy.words == "Download, \(Extra.cleanup.size)" && !tidy.get.isHidden && tidy.bar.isHidden, "welcome: it has its size and a button")
        tidy.show(.here(inUse: true))
        check(tidy.words == "In use" && tidy.use.isHidden, "welcome: once here it is in use")
        welcome.refreshModels()
        check(tidy.state == .absent(canFetch: Models.shared.canFetch(.cleanup), problem: nil), "welcome: and it shows how things stand on this Mac")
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
        check(titles.first == "Start Dictation" && titles.contains("Copy Last Dictation") && titles.contains("Write Down a Recording…") && titles.contains("Settings…") && titles.contains("Quit Dotspeak"), "menu: it starts a dictation and holds the app's own choices")
        check(AppMenu.hint == "Or hold fn in any app and speak", "menu: it says which key to hold")
        check(StatusItemController.shared.item == nil && StatusItemController.icon().isTemplate, "menu: no item is put in the menu bar in a test run")
        check(LoginItem.requests == asked.2, "window: the login items were never touched")
    }
}
