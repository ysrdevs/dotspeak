import Foundation
import os

/// A word the app writes the user's way.
struct Term: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    /// How it is written.
    var write: String
    /// What the Mac tends to hear in its place, each on its own. May be empty: then only the capitals are put right.
    var heard: [String] = []
}

/// A saved text that a spoken phrase drops in.
struct Snippet: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    /// What is said: "my address".
    var trigger: String
    /// What is typed for it.
    var text: String
}

/// What was heard, made into what would have been typed. Fixed rules and nothing else: the same words in always
/// give the same text out, and no word is ever made up.
enum Rules {
    struct Options {
        /// Off leaves the text exactly as it was heard.
        var cleanUp = true
        /// Whether "comma", "new paragraph" and the rest are typed as what they name.
        var commands = true
        /// The language being spoken, as "en-US". Spoken commands and fillers are English.
        var language = "en"
        var terms: [Term] = []
        var snippets: [Snippet] = []
    }

    /// One thing a spoken phrase turns into.
    struct Mark: Equatable {
        var text: String
        var spaceBefore = false
        var spaceAfter = true
        /// The next word starts a sentence.
        var ends = false
        /// What the Mac itself put next to the phrase is dropped: "you? Question mark." is one question mark.
        var replaces = true
    }

    /// What can be said, longest first within each first word. The table the README lists.
    static let commands: [(said: [String], mark: Mark)] = {
        let closer = { (text: String, ends: Bool) in Mark(text: text, ends: ends) }
        let table: [(String, Mark)] = [
            ("new paragraph", Mark(text: "\n\n", spaceAfter: false, ends: true, replaces: false)),
            ("new line", Mark(text: "\n", spaceAfter: false, ends: true, replaces: false)),
            ("newline", Mark(text: "\n", spaceAfter: false, ends: true, replaces: false)),
            ("full stop", closer(".", true)),
            ("period", closer(".", true)),
            ("comma", closer(",", false)),
            ("question mark", closer("?", true)),
            ("exclamation mark", closer("!", true)),
            ("exclamation point", closer("!", true)),
            ("semicolon", closer(";", false)),
            ("semi colon", closer(";", false)),
            ("colon", closer(":", false)),
            ("ellipsis", closer("…", false)),
            ("dot dot dot", closer("…", false)),
            ("open parenthesis", Mark(text: "(", spaceBefore: true, spaceAfter: false)),
            ("open paren", Mark(text: "(", spaceBefore: true, spaceAfter: false)),
            ("close parenthesis", Mark(text: ")")),
            ("close paren", Mark(text: ")")),
            ("open bracket", Mark(text: "[", spaceBefore: true, spaceAfter: false)),
            ("close bracket", Mark(text: "]")),
            ("open quote", Mark(text: "“", spaceBefore: true, spaceAfter: false)),
            ("close quote", Mark(text: "”")),
            ("end quote", Mark(text: "”")),
            ("unquote", Mark(text: "”")),
            ("hyphen", Mark(text: "-", spaceAfter: false)),
            ("dash", Mark(text: "—", spaceBefore: true)),
            ("forward slash", Mark(text: "/", spaceAfter: false)),
            ("slash", Mark(text: "/", spaceAfter: false)),
            ("backslash", Mark(text: "\\", spaceAfter: false)),
            ("ampersand", Mark(text: "&", spaceBefore: true)),
            ("at sign", Mark(text: "@", spaceAfter: false)),
            ("hashtag", Mark(text: "#", spaceBefore: true, spaceAfter: false)),
            ("hash sign", Mark(text: "#", spaceBefore: true, spaceAfter: false)),
            ("dollar sign", Mark(text: "$", spaceBefore: true, spaceAfter: false)),
            ("percent sign", Mark(text: "%")),
            ("asterisk", Mark(text: "*", spaceBefore: true, spaceAfter: false)),
            ("underscore", Mark(text: "_", spaceAfter: false)),
            ("equals sign", Mark(text: "=", spaceBefore: true)),
            ("plus sign", Mark(text: "+", spaceBefore: true)),
            ("bullet point", Mark(text: "\n• ", spaceAfter: false, ends: true, replaces: false)),
        ]
        return table.map { (said: $0.0.split(separator: " ").map(String.init), mark: $0.1) }
            .sorted { $0.said.count > $1.said.count }
    }()

    /// One-word commands that are also everyday words: "a period of time", "a dash of salt".
    private static let everyday: Set<String> = ["period", "colon", "dash", "slash"]
    /// A word before one of those that says it is meant as a word.
    private static let asAWord: Set<String> = [
        "a", "an", "the", "this", "that", "my", "your", "his", "her", "its", "our", "their", "each", "every", "one",
        "any", "some", "no", "time", "trial", "grace", "long", "short", "same", "first", "last", "next", "per",
        "waiting", "notice", "rest", "whole", "entire", "brief", "of", "in", "during", "for",
    ]
    /// A word after one that says the same.
    private static let afterAWord: Set<String> = ["of", "cancer", "cleanse", "health", "board", "cam"]

    private static let fillers: Set<String> = ["um", "uh", "uhm", "umm", "uhh", "erm", "hmm", "mhm"]
    private static let closing = CharacterSet(charactersIn: ",.;:!?…")
    private static let enders = CharacterSet(charactersIn: ".!?")

    /// A word of what was heard, with whatever the Mac put around it.
    private struct Token {
        var text: String
        /// The word alone, in small letters: what a phrase is compared with.
        var core: String
    }

    private enum Piece {
        case word(String)
        case mark(Mark)
        /// A saved text or a phrase kept as words: typed exactly, whatever is around it.
        case kept(String)
    }

    static func apply(_ heard: String, _ options: Options = Options()) -> String {
        let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard options.cleanUp, !trimmed.isEmpty else { return trimmed }
        let english = options.language.lowercased().hasPrefix("en")

        // The whole of what was said being a trigger is the plainest way to ask for a saved text.
        let said = core(of: trimmed)
        let triggers = Triggers.of(options.snippets)
        if let whole = triggers.cores.firstIndex(where: { !$0.isEmpty && ($0 == said || "insert " + $0 == said) }) {
            return triggers.snippets[whole].text
        }

        let (text, kept) = setAside(trimmed, triggers, literally: english && options.commands)
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map { Token(text: String($0), core: core(of: String($0))) }
        var pieces: [Piece] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if let number = placeholder(token.text), kept.indices.contains(number) {
                pieces.append(.kept(kept[number]))
                // What the Mac put after the phrase stays after the saved text.
                if let tail = token.text.components(separatedBy: "\u{E001}").last, !tail.isEmpty { pieces.append(.mark(Mark(text: tail, ends: tail.unicodeScalars.contains(where: enders.contains), replaces: false))) }
                index += 1
                continue
            }
            if english {
                // "Scratch that" takes back the sentence before it.
                if token.core == "scratch", index + 1 < tokens.count, tokens[index + 1].core == "that" {
                    scratch(&pieces)
                    index += 2
                    continue
                }
                if fillers.contains(token.core) {
                    dropFiller(token, from: &pieces)
                    index += 1
                    continue
                }
                if options.commands, let (length, mark) = command(at: index, in: tokens) {
                    if mark.replaces { stripClosing(&pieces) }
                    pieces.append(.mark(mark))
                    index += length
                    continue
                }
            }
            pieces.append(.word(token.text))
            index += 1
        }

        var result = assemble(pieces)
        result = spell(result, options.terms)
        return tidy(result)
    }

    // MARK: Patterns

    /// How many patterns were made since the app was opened, for the checks: making them is what takes the time.
    static var patternsMade: Int { tally.withLock { $0 } }
    private static let tally = OSAllocatedUnfairLock(initialState: 0)

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        tally.withLock { $0 += 1 }
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// What finds each of a list of phrases where it stands as words of its own. Made once for the list, and
    /// asked from any thread.
    final class Phrases: @unchecked Sendable {
        /// How many whole patterns are kept: about 20 KB each.
        static let most = 256
        private let bodies: [String?]
        private let tail: String
        /// The same patterns, but only a 0 beside a phrase rules it out, and not every letter and digit there
        /// is: that list takes a hundred times as long to make as all the rest. So these find whatever the
        /// whole ones find and some more, and a whole one is made only when its quick one has found something.
        private let quick: [NSRegularExpression?]
        private let lock = NSLock()
        private var whole: [Int: NSRegularExpression] = [:]
        var kept: Int { lock.withLock { whole.count } }

        /// A body that is nil is never found. `tail` is what a match also takes after the phrase.
        init(_ bodies: [String?], tail: String = "") {
            self.bodies = bodies
            self.tail = tail
            quick = bodies.map { $0.flatMap { Rules.regex(Self.alone($0, "0") + tail) } }
        }

        /// A phrase with none of `letters` right before it or after it.
        private static func alone(_ body: String, _ letters: String) -> String { "(?<!" + letters + ")" + body + "(?!" + letters + ")" }

        /// The pattern of a phrase, or nil when the text does not have it.
        func pattern(_ index: Int, in text: String) -> NSRegularExpression? {
            guard let body = bodies[index] else { return nil }
            if let quick = quick[index], quick.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) == nil { return nil }
            return lock.withLock {
                if let made = whole[index] { return made }
                guard let made = Rules.regex(Self.alone(body, "[\\p{L}\\p{N}]") + tail) else { return nil }
                if whole.count >= Self.most { whole = [:] }
                whole[index] = made
                return made
            }
        }
    }

    /// The last thing that was made from a list, for as long as the list stays the same.
    private final class Last<Made>: @unchecked Sendable {
        private let lock = NSLock()
        private var made: Made?

        func get(_ fits: (Made) -> Bool, _ make: () -> Made) -> Made {
            lock.withLock {
                if let made, fits(made) { return made }
                let new = make()
                made = new
                return new
            }
        }
    }

    /// Whether two texts are the same to a pattern. To Swift an "é" is the same however it is put together.
    private static func same(_ one: String, _ other: String) -> Bool { one.utf8.elementsEqual(other.utf8) }

    /// The dictionary, ready to spell with: longer phrases first, so "git hub actions" is not caught by "git hub".
    final class Speller: Sendable {
        private static let none = Speller([])
        private static let last = Last<Speller>()
        private let terms: [Term]
        private let writes: [String]
        private let phrases: Phrases
        var isEmpty: Bool { writes.isEmpty }
        var kept: Int { phrases.kept }

        static func of(_ terms: [Term]) -> Speller {
            if terms.isEmpty { return none }
            return last.get({ $0.terms.count == terms.count && zip($0.terms, terms).allSatisfy { same($0.write, $1.write) && $0.heard.count == $1.heard.count && zip($0.heard, $1.heard).allSatisfy(same) } }) { Speller(terms) }
        }

        private init(_ terms: [Term]) {
            self.terms = terms
            let pairs = terms.flatMap { term in ([term.write] + term.heard).map { (said: $0.trimmingCharacters(in: .whitespaces), write: term.write) } }
                .filter { !$0.said.isEmpty && !$0.write.isEmpty }
                .sorted { $0.said.count > $1.said.count }
            writes = pairs.map(\.write)
            phrases = Phrases(pairs.map { $0.said.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[\\s-]+") })
        }

        func spell(_ text: String) -> String {
            var result = text
            for index in writes.indices {
                guard let pattern = phrases.pattern(index, in: result) else { continue }
                result = Rules.replace(pattern, in: result) { _ in writes[index] }
            }
            return result
        }
    }

    /// What the snippets are asked for with, ready to look for.
    final class Triggers: Sendable {
        private static let none = Triggers([])
        private static let last = Last<Triggers>()
        let snippets: [Snippet]
        let cores: [String]
        let phrases: Phrases

        static func of(_ snippets: [Snippet]) -> Triggers {
            if snippets.isEmpty { return none }
            return last.get({ $0.snippets.count == snippets.count && zip($0.snippets, snippets).allSatisfy { same($0.trigger, $1.trigger) && same($0.text, $1.text) } }) { Triggers(snippets) }
        }

        private init(_ snippets: [Snippet]) {
            self.snippets = snippets
            cores = snippets.map { core(of: $0.trigger) }
            phrases = Phrases(cores.map { core in
                let words = core.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
                return words.isEmpty ? nil : "insert[\\s,]+" + words.joined(separator: "[\\s,.'’-]*")
            }, tail: "[.,!?]?")
        }
    }

    private static let literal = regex("(?<![\\p{L}\\p{N}])literally[\\s,]+(\(commands.map { $0.said.joined(separator: "\\s+") }.joined(separator: "|")))(?![\\p{L}\\p{N}])")

    /// Takes out what is typed exactly, and leaves a numbered place for each.
    static func setAside(_ text: String, _ triggers: Triggers, literally: Bool) -> (text: String, kept: [String]) {
        var text = text
        var kept: [String] = []
        // "insert my address", anywhere in a sentence.
        for (index, snippet) in triggers.snippets.enumerated() {
            guard let pattern = triggers.phrases.pattern(index, in: text) else { continue }
            text = replace(pattern, in: text) { _ in
                kept.append(snippet.text)
                return " \u{E000}\(kept.count - 1)\u{E001} "
            }
        }
        // "literally comma" is the word and not the mark.
        if literally, let literal {
            text = replace(literal, in: text) { groups in
                kept.append(groups[1])
                return "\u{E000}\(kept.count - 1)\u{E001}"
            }
        }
        return (text, kept)
    }

    // MARK: Parts

    /// A word or phrase with everything but its letters and digits taken off, in small letters.
    static func core(of text: String) -> String {
        let words = text.lowercased().split(whereSeparator: { $0.isWhitespace }).map { word in
            String(word.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" || $0 == "’" || ($0.value >= 0xE000 && $0.value <= 0xE001) })
        }
        return words.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func placeholder(_ text: String) -> Int? {
        guard let start = text.firstIndex(of: "\u{E000}"), let end = text.firstIndex(of: "\u{E001}"), start < end else { return nil }
        return Int(text[text.index(after: start)..<end])
    }

    /// The command that starts at a token, and how many tokens it takes.
    private static func command(at index: Int, in tokens: [Token]) -> (Int, Mark)? {
        for entry in commands {
            let count = entry.said.count
            guard index + count <= tokens.count else { continue }
            guard (0..<count).allSatisfy({ tokens[index + $0].core == entry.said[$0] }) else { continue }
            // A mark the Mac put inside the phrase means it heard two things, not one: "full. Stop".
            if count > 1, (0..<count - 1).contains(where: { tokens[index + $0].text.unicodeScalars.last.map(enders.contains) ?? false }) { continue }
            if count == 1, everyday.contains(entry.said[0]) {
                if index > 0, asAWord.contains(tokens[index - 1].core) { continue }
                if index + 1 < tokens.count, afterAWord.contains(tokens[index + 1].core) { continue }
            }
            return (count, entry.mark)
        }
        return nil
    }

    /// Takes the mark the Mac ended the last word with, so the spoken one stands alone.
    private static func stripClosing(_ pieces: inout [Piece]) {
        guard case .word(let word)? = pieces.last else { return }
        let bare = String(word.unicodeScalars.reversed().drop(while: closing.contains).reversed().map(Character.init))
        guard !bare.isEmpty else { return }
        pieces[pieces.count - 1] = .word(bare)
    }

    private static func endsSentence(_ piece: Piece) -> Bool {
        switch piece {
        case .word(let word): return word.unicodeScalars.last.map(enders.contains) ?? false
        case .mark(let mark): return mark.ends
        case .kept: return false
        }
    }

    private static func scratch(_ pieces: inout [Piece]) {
        // The sentence being taken back may already have its full stop.
        if let last = pieces.last, endsSentence(last) {
            if case .mark(let mark) = last, mark.text.contains("\n") { return }
            pieces.removeLast()
            if case .word(let word) = last {
                let bare = String(word.unicodeScalars.reversed().drop(while: closing.contains).reversed().map(Character.init))
                if !bare.isEmpty { pieces.append(.word(bare)) }
            }
        }
        while let last = pieces.last, !endsSentence(last) { pieces.removeLast() }
    }

    private static func dropFiller(_ token: Token, from pieces: inout [Piece]) {
        guard let tail = token.text.unicodeScalars.last, closing.contains(tail), case .word(let word)? = pieces.last else { return }
        let bare = String(word.unicodeScalars.reversed().drop(while: closing.contains).reversed().map(Character.init))
        guard !bare.isEmpty else { return }
        if enders.contains(tail) {
            // "…and, um. Then": the sentence still ends there.
            pieces[pieces.count - 1] = .word(bare + String(Character(tail)))
        } else if bare != word, word.unicodeScalars.last == "," {
            // "I, uh, think" is "I think".
            pieces[pieces.count - 1] = .word(bare)
        }
    }

    private static func capitalised(_ word: String) -> String {
        guard let first = word.unicodeScalars.firstIndex(where: { CharacterSet.letters.contains($0) }) else { return word }
        // Only the very first sign may be a quote or a bracket: "(hello" becomes "(Hello", "iPhone" stays.
        let lead = word.unicodeScalars[..<first]
        guard lead.allSatisfy({ !CharacterSet.alphanumerics.contains($0) }), lead.count <= 1 else { return word }
        let letter = String(word.unicodeScalars[first])
        guard letter == letter.lowercased(), letter != letter.uppercased() else { return word }
        // A word with a capital further in is written that way on purpose.
        let rest = String(String.UnicodeScalarView(word.unicodeScalars[word.unicodeScalars.index(after: first)...]))
        if rest != rest.lowercased() { return word }
        return String(String.UnicodeScalarView(lead)) + letter.uppercased() + rest
    }

    private static func assemble(_ pieces: [Piece]) -> String {
        var out = ""
        var joined = true
        var capital = true
        for piece in pieces {
            switch piece {
            case .word(let word):
                if !joined { out += " " }
                out += capital ? capitalised(word) : word
                joined = false
                capital = word.unicodeScalars.last.map(enders.contains) ?? false
            case .kept(let text):
                if !joined { out += " " }
                out += text
                joined = false
                capital = false
            case .mark(let mark):
                if mark.text.contains("\n") {
                    while out.hasSuffix(" ") { out.removeLast() }
                    // A break at the very start, or twice running, is nothing.
                    if out.isEmpty || (out.hasSuffix("\n\n") && !mark.text.contains("•")) { capital = true; joined = true; continue }
                    if out.hasSuffix("\n"), mark.text == "\n" { capital = true; joined = true; continue }
                } else if let last = out.unicodeScalars.last, let first = mark.text.unicodeScalars.first, closing.contains(first) {
                    // One mark where two would stand: the later one wins between sentence ends, a comma never doubles.
                    if enders.contains(last), enders.contains(first) { out.removeLast() }
                    else if last == first { joined = !mark.spaceAfter; continue }
                }
                if mark.spaceBefore, !joined { out += " " }
                out += mark.text
                joined = !mark.spaceAfter
                // A word stuck to a sign keeps its small letter: "#launch". After an opening bracket or quote
                // the sentence is still starting.
                if mark.ends { capital = true } else if !mark.spaceAfter, !["(", "[", "“"].contains(mark.text) { capital = false }
            }
        }
        return out
    }

    /// Writes the user's own words their way.
    static func spell(_ text: String, _ terms: [Term]) -> String { Speller.of(terms).spell(text) }

    private static func tidy(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n").map { line -> String in
            var line = line
            while line.contains("  ") { line = line.replacingOccurrences(of: "  ", with: " ") }
            return line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ,", with: ",").replacingOccurrences(of: "( ", with: "(").replacingOccurrences(of: " )", with: ")")
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        // A bullet keeps the space after it.
        return lines.map { $0 == "•" ? "• " : $0 }.joined(separator: "\n")
    }

    /// Replaces every match of a pattern, whatever the capitals, with what `body` makes of its groups.
    private static func replace(_ regex: NSRegularExpression, in text: String, _ body: ([String]) -> String) -> String {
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

    /// How many words a text has, for the history.
    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).filter { $0.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) }.count
    }
}
