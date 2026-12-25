import Foundation

/// Checks of the dictionary and the snippets at work: that they write what they always wrote, whatever is in
/// them, and that a pattern is made once and not at every word.
enum SpellingSelfTest {
    @MainActor private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }

    // MARK: The plain way

    /// The same work done the plain way, every pattern made each time it is needed: what the app must come to
    /// as well, to the byte.
    private enum Plain {
        static func spell(_ text: String, _ terms: [Term]) -> String {
            var result = text
            let pairs = terms.flatMap { term in ([term.write] + term.heard).map { (said: $0.trimmingCharacters(in: .whitespaces), write: term.write) } }
                .filter { !$0.said.isEmpty && !$0.write.isEmpty }
                .sorted { $0.said.count > $1.said.count }
            for pair in pairs {
                let words = pair.said.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
                let pattern = "(?<![\\p{L}\\p{N}])" + words.joined(separator: "[\\s-]+") + "(?![\\p{L}\\p{N}])"
                result = replace(pattern, in: result) { _ in pair.write }
            }
            return result
        }

        static func setAside(_ trimmed: String, _ snippets: [Snippet], literally: Bool) -> (text: String, kept: [String]) {
            var kept: [String] = []
            var text = trimmed
            for snippet in snippets {
                let words = Rules.core(of: snippet.trigger).split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
                guard !words.isEmpty else { continue }
                let pattern = "(?<![\\p{L}\\p{N}])insert[\\s,]+" + words.joined(separator: "[\\s,.'’-]*") + "(?![\\p{L}\\p{N}])[.,!?]?"
                text = replace(pattern, in: text) { _ in
                    kept.append(snippet.text)
                    return " \u{E000}\(kept.count - 1)\u{E001} "
                }
            }
            if literally {
                let phrases = Rules.commands.map { $0.said.joined(separator: "\\s+") }.joined(separator: "|")
                text = replace("(?<![\\p{L}\\p{N}])literally[\\s,]+(\(phrases))(?![\\p{L}\\p{N}])", in: text) { groups in
                    kept.append(groups[1])
                    return "\u{E000}\(kept.count - 1)\u{E001}"
                }
            }
            return (text, kept)
        }

        private static func replace(_ pattern: String, in text: String, _ body: ([String]) -> String) -> String {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
            let whole = text as NSString
            var result = ""
            var from = 0
            for match in regex.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
                result += whole.substring(with: NSRange(location: from, length: match.range.location - from))
                let groups = (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : whole.substring(with: match.range(at: $0)) }
                result += body(groups)
                from = match.range.location + match.range.length
            }
            result += whole.substring(from: from)
            return result
        }
    }

    // MARK: Made-up words

    /// The same made-up texts at every run.
    private struct Chance: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Words that have caught programs out: letters whose capitals are longer, or are other letters, accents
    /// put together in two ways, writing with no spaces, signs that mean something in a pattern.
    private static let pieces = [
        "git", "hub", "hubs", "a", "ss", "s", "straße", "STRASSE", "strasse", "STRAẞE", "ß", "ẞ", "ſ", "ſt", "ﬁn", "fin", "ﬀ", "i", "I", "İ", "ı", "istanbul", "İstanbul", "ISTANBUL", "ısı",
        "caf\u{E9}", "cafe\u{301}", "CAF\u{C9}", "cafe", "\u{E9}", "e\u{301}", "\u{301}", "n\u{303}o", "\u{F1}o", "\u{212A}elvin", "kelvin", "\u{212B}", "\u{E5}", "ŉ", "ΐ", "ǆ", "ǅ", "σοφος", "σοφός", "ΣΟΦΟΣ", "ς", "Σ", "σ", "Москва", "МОСКВА", "йод", "и\u{306}од",
        "محمد", "مُحَمَّد", "北京", "北", "你好", "東京", "とうきょう", "トウキョウ", "が", "か\u{3099}", "한국", "हिन्दी", "ไทย",
        "c++", "C#", ".net", "node.js", "a.b", "a*b", "(x)", "[y", "y]", "{2}", "^", "$", "$1", "\\", "\\1", "\\b", "|", "?", "x|y", "\\E", "\\Q", "-", "--", "a-b", "'", "o’neil", "o'neil", "1", "2x", "٣", "½", "²", "_", "_a",
        "🙂", "👩‍👩‍👧", "🇨🇦", "👍🏽", "\u{200D}", "\u{200B}", "\u{FE0F}", "\u{0}", "insert", "insert a", "literally", "comma", "new line",
    ]
    private static let gaps = [" ", " ", " ", " ", " ", "  ", "-", " - ", "\t", "\n", "\r\n", "\u{A0}", "\u{3000}", ", ", ". ", ".", "'", "", ""]

    private static func phrase(_ chance: inout Chance, _ words: ClosedRange<Int>) -> String {
        var text = ""
        for index in 0..<Int.random(in: words, using: &chance) {
            if index > 0 { text += Bool.random(using: &chance) ? " " : gaps.randomElement(using: &chance)! }
            text += pieces.randomElement(using: &chance)!
        }
        switch Int.random(in: 0..<12, using: &chance) {
        case 0: return " " + text
        case 1: return text + "\t "
        case 2: return text.uppercased()
        case 3: return text.lowercased()
        case 4: return text.decomposedStringWithCanonicalMapping
        case 5: return text.precomposedStringWithCanonicalMapping
        case 6: return ["", " ", "\u{A0}", "\n"].randomElement(using: &chance)!
        default: return text
        }
    }

    /// A dictionary, some snippets, and a text that has a good many of their words in it.
    private static func made(_ seed: Int) -> (text: String, terms: [Term], snippets: [Snippet]) {
        var chance = Chance(state: UInt64(seed))
        var terms = (0..<Int.random(in: 0...5, using: &chance)).map { _ in
            Term(write: phrase(&chance, 1...2), heard: (0..<Int.random(in: 0...2, using: &chance)).map { _ in phrase(&chance, 1...3) })
        }
        // What one is written as, another is heard as.
        if terms.count > 1, Bool.random(using: &chance) { terms[0].heard.append(terms[1].write) }
        let snippets = (0..<Int.random(in: 0...3, using: &chance)).map { _ in Snippet(trigger: phrase(&chance, 1...2), text: phrase(&chance, 0...3)) }
        let known = terms.flatMap { [$0.write] + $0.heard } + snippets.map { "insert " + $0.trigger }
        var text = ""
        for _ in 0..<Int.random(in: 0...14, using: &chance) {
            var next = known.isEmpty || Int.random(in: 0..<3, using: &chance) == 0 ? pieces.randomElement(using: &chance)! : known.randomElement(using: &chance)!
            switch Int.random(in: 0..<6, using: &chance) {
            case 0: next = next.uppercased()
            case 1: next = next.lowercased()
            case 2: next = next.replacingOccurrences(of: " ", with: gaps.randomElement(using: &chance)!)
            default: break
            }
            text += next + gaps.randomElement(using: &chance)!
        }
        return (text, terms, snippets)
    }

    private static func same(_ one: String, _ other: String) -> Bool { Array(one.utf8) == Array(other.utf8) }

    /// Terms as people have them: a name, and two ways it is misheard, one of them two words long.
    private static func names(_ count: Int) -> [Term] {
        (0..<count).map { Term(write: "Name\($0)X", heard: ["heard\($0)", "two part\($0)"]) }
    }

    /// Speech of so many words, no word twice but for a name now and then.
    private static func speech(_ count: Int, names: Int) -> Transcript {
        let words = (0..<count).map { Word(text: $0 % 9 == 4 ? "heard\($0 % names)," : "word\($0)", start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3) }
        let passages = stride(from: 0, to: count, by: 12).map { from in
            Passage(start: words[from].start, end: words[min(from + 12, count) - 1].end, text: words[from..<min(from + 12, count)].map(\.text).joined(separator: " ") + ".")
        }
        return Transcript(text: passages.map(\.text).joined(separator: " "), words: words, passages: passages, duration: Double(count) * 0.4, engine: .nano, language: "en")
    }

    // MARK: The checks

    @MainActor
    static func rules() {
        /// Whatever went wrong, from any thread.
        final class Wrong: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var all: [String] = []
            private(set) var changed = 0
            func add(_ what: String) { lock.withLock { all.append(what) } }
            func count() { lock.withLock { changed += 1 } }
        }
        // Side by side, each with a dictionary of its own: no thread may be answered from another's.
        let wrong = Wrong()
        let cases = 1500
        DispatchQueue.concurrentPerform(iterations: cases) { seed in
            let (text, terms, snippets) = made(seed)
            let spelled = Rules.spell(text, terms), want = Plain.spell(text, terms)
            if !same(spelled, want) { wrong.add("spell \(text.debugDescription) \(terms.map { [$0.write] + $0.heard }): \(spelled.debugDescription), not \(want.debugDescription)") }
            let aside = Rules.setAside(text, snippets, Rules.Triggers.of(snippets), literally: seed % 2 == 0), plain = Plain.setAside(text, snippets, literally: seed % 2 == 0)
            if !same(aside.text, plain.text) || !aside.kept.elementsEqual(plain.kept, by: same) { wrong.add("set aside \(text.debugDescription) \(snippets.map(\.trigger)): \(aside.text.debugDescription), not \(plain.text.debugDescription)") }
            if !same(want, text) || !plain.kept.isEmpty { wrong.count() }
        }
        check(wrong.all.isEmpty && wrong.changed > cases / 3, "spelling: \(cases) made-up texts and dictionaries come out as they do the plain way, \(wrong.changed) of them changed" + (wrong.all.first.map { ": \($0)" } ?? ""))

        let odd: [(String, [Term])] = [
            ("ship it to the STRASSE, Straße and STRAẞE", [Term(write: "Straße", heard: ["strasse"])]),
            ("istanbul ISTANBUL İstanbul ıstanbul", [Term(write: "İstanbul", heard: ["istanbul", "ISTANBUL"])]),
            ("caf\u{E9} cafe\u{301} cafe CAFE\u{301}", [Term(write: "Caf\u{E9}", heard: ["cafe\u{301}"])]),
            ("ο σοφος και ο ΣΟΦΟΣ", [Term(write: "Σοφός", heard: ["σοφοσ"])]),
            ("москва и МОСКВА, москвам", [Term(write: "Москва")]),
            ("قال محمد لمحمد", [Term(write: "مُحَمَّد", heard: ["محمد"])]),
            ("我在北京。北京很大 北京", [Term(write: "BJ", heard: ["北京"])]),
            ("東京 とうきょうへ とうきょう", [Term(write: "東京", heard: ["とうきょう"])]),
            ("use c++ and C++, not xc++ or .NET", [Term(write: "C++"), Term(write: ".NET", heard: [".net", "dot net"])]),
            ("a ----x a - - a --", [Term(write: "dashes", heard: ["a -"]), Term(write: "x")]),
            ("one two three", [Term(write: "", heard: ["one"]), Term(write: "2", heard: ["", "  ", "two"]), Term(write: " "), Term(write: "\u{A0}")]),
            ("git hub actions on git  hub, git-hub and github", [Term(write: "GitHub", heard: ["git hub"]), Term(write: "Actions!", heard: ["git hub actions"])]),
            ("alpha beta", [Term(write: "beta", heard: ["alpha"]), Term(write: "gamma", heard: ["beta"])]),
            ("pay one", [Term(write: "$1 \\0 \\ $0", heard: ["one"])]),
            ("so 🙂 and👩‍👩‍👧 it", [Term(write: "smile", heard: ["🙂"]), Term(write: "🎉", heard: ["👩‍👩‍👧"])]),
            ("", [Term(write: "a")]), (" ", [Term(write: " a ")]), ("nothing", []),
        ]
        let off = odd.filter { !same(Rules.spell($0.0, $0.1), Plain.spell($0.0, $0.1)) }
        check(off.isEmpty, "spelling: so do other alphabets, signs, accents and empty words" + (off.first.map { ": \($0.0.debugDescription)" } ?? ""))

        // To Swift these two dictionaries are equal, and so are the two texts.
        let whole = [Term(id: "a", write: "Coffee", heard: ["caf\u{E9}"])], apart = [Term(id: "a", write: "Coffee", heard: ["cafe\u{301}"])]
        let both = "caf\u{E9} cafe\u{301}"
        check(whole == apart && Rules.spell(both, whole) != Rules.spell(both, apart) && same(Rules.spell(both, whole), Plain.spell(both, whole)) && same(Rules.spell(both, apart), Plain.spell(both, apart)),
              "spelling: an accent put together another way is another spelling")
        check(Rules.spell("heard1", names(3)) == "Name1X" && Rules.spell("heard1", [Term(write: "Other", heard: ["heard1"])]) == "Other" && Rules.spell("heard1", []) == "heard1" && Rules.spell("heard1", names(3)) == "Name1X",
              "spelling: a dictionary that was changed is followed at once")

        let terms = names(300)
        let said = (0..<300).map { "heard\($0)" }.joined(separator: " ")
        let kept = Rules.Speller.of(terms)
        check(kept.spell(said) == (0..<300).map { "Name\($0)X" }.joined(separator: " ") && kept.kept > 0 && kept.kept <= Rules.Phrases.most, "spelling: however many words are spelled, only so many patterns are kept")

        // Making a pattern is what takes the time, so they are counted.
        var options = Rules.Options()
        options.terms = names(200)
        options.snippets = (0..<50).map { Snippet(trigger: "text \($0)", text: "Text") }
        _ = Rules.apply("a first one", options)
        var before = Rules.patternsMade
        _ = Rules.apply("nothing of the user's own is in this one, comma, and it is longer", options)
        check(Rules.patternsMade == before, "spelling: a dictation makes no pattern that was made before")
        _ = Rules.apply("ask heard7 to insert text 3 please", options)
        let more = Rules.patternsMade - before
        _ = Rules.apply("tell heard7 to insert text 3 again", options)
        check(more > 0 && more <= 4 && Rules.patternsMade == before + more, "spelling: a word that is spelled needs a few, once")
        options.terms.append(Term(write: "New"))
        before = Rules.patternsMade
        _ = Rules.apply("a first one", options)
        check(Rules.patternsMade == before + 601, "spelling: a dictionary with a word more is made ready once")
    }

    @MainActor
    static func recordings() async {
        let store = Recordings.shared, terms = Preferences.shared.terms
        store.clear()
        defer {
            Recordings.pretendedWriter = nil
            Preferences.shared.terms = terms
            store.clear()
        }

        let list = names(20), long = speech(1500, names: 20)
        var before = Rules.patternsMade
        _ = Recordings.recording(from: long, name: "a.m4a", date: Demo.clock, terms: list)
        let first = Rules.patternsMade - before
        before = Rules.patternsMade
        _ = Recordings.recording(from: long, name: "a.m4a", date: Demo.clock, terms: list)
        check(first <= 120 && Rules.patternsMade == before, "spelling: a recording of 1500 words makes each pattern once (\(first)), and the next one none")
        let brief = speech(300, names: 5), few = names(5)
        let one = Recordings.recording(from: brief, name: "a.m4a", date: Demo.clock, terms: few)
        check(one.text == Plain.spell(Recordings.paragraphs(brief.passages), few) && one.lines.map(\.text) == Subtitles.lines(brief).map { Plain.spell($0.text, few) }
              && one.timed.map(\.text) == brief.words.map { $0.text.hasPrefix("heard") ? Plain.spell($0.text, few) : $0.text } && one.timed.map(\.start) == brief.words.map(\.start), "spelling: its words, its lines and its text are spelled as they always were")
        let accents = Transcript(text: "caf\u{E9} cafe\u{301}", words: [Word(text: "caf\u{E9}", start: 0, end: 1), Word(text: "cafe\u{301}", start: 1, end: 2)], passages: [], duration: 2, engine: .nano, language: nil)
        check(Recordings.recording(from: accents, name: "a.m4a", date: Demo.clock, terms: [Term(write: "Coffee", heard: ["caf\u{E9}"])]).timed.map { Array($0.text.utf8) } == [Array("Coffee".utf8), Array("cafe\u{301}".utf8)], "spelling: a word is not answered for one that only looks the same")

        // Whole recordings, with no model: what the list and the card show at every change.
        var seen: [String] = []
        let watch = NotificationCenter.default.addObserver(forName: Recordings.changed, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { seen.append("\(store.work?.name ?? "-") \(store.entries.count)") }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        func file(_ name: String) -> URL { URL(fileURLWithPath: "/nowhere/\(name).m4a") }
        func settled() async { for _ in 0..<6000 where store.work != nil || !store.waiting.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) } }
        /// Waits until the words of the one being written are being spelled, which the main thread can only see
        /// when it is not the one that spells them.
        func spelling(since before: Int) async -> Bool {
            for _ in 0..<6000 where Rules.patternsMade == before { try? await Task.sleep(nanoseconds: 1_000_000) }
            return store.work != nil && Rules.patternsMade > before
        }
        Preferences.shared.terms = names(20)
        Recordings.pretendedWriter = { _ in .success(speech(60, names: 20)) }
        store.take([file("a"), file("b")])
        await settled()
        check(store.entries.map(\.name) == ["b.m4a", "a.m4a"] && store.entries.allSatisfy { $0.text.contains("Name4X,") } && store.problem == nil, "spelling: two recordings are spelled, one after the other")
        check(seen == ["a.m4a 0", "- 1", "b.m4a 1", "- 2", "- 2"], "spelling: and the card goes from one to the next with nothing between (\(seen.joined(separator: ", ")))")
        store.clear()

        // Long enough, with a dictionary big enough, to be caught in the middle.
        let slow = speech(6000, names: 250)
        Recordings.pretendedWriter = { url in .success(url.lastPathComponent == "slow.m4a" ? slow : speech(60, names: 20)) }
        Preferences.shared.terms = names(250)
        before = Rules.patternsMade
        store.take([file("slow"), file("after")])
        var caught = await spelling(since: before)
        store.stop()
        let stopping = store.work?.stopping == true
        await settled()
        check(caught && stopping && store.entries.isEmpty && store.problem == nil, "spelling: the app goes on while a recording is spelled, and one stopped then is not kept")

        Preferences.shared.terms = names(251)
        before = Rules.patternsMade
        store.take([file("slow"), file("after")])
        caught = await spelling(since: before)
        Preferences.shared.terms = [Term(write: "Changed", heard: ["heard4"])]
        await settled()
        check(caught && store.entries.count == 2 && store.entries[1].text.contains("Name4X,") && !store.entries[1].text.contains("Changed") && store.entries[0].text.contains("Changed,"), "spelling: a dictionary changed meanwhile holds from the next one on")
        store.clear()

        Preferences.shared.terms = names(252)
        before = Rules.patternsMade
        store.take([file("slow")])
        caught = await spelling(since: before)
        store.pretend(nil)
        store.take([file("after")])
        await settled()
        // As long again as the one that was dropped takes.
        _ = await Task.detached { Recordings.recording(from: slow, name: "a.m4a", date: Demo.clock, terms: names(252)) }.value
        try? await Task.sleep(nanoseconds: 100_000_000)
        check(caught && store.entries.map(\.name) == ["after.m4a"], "spelling: one whose place was taken meanwhile is dropped")
    }
}
