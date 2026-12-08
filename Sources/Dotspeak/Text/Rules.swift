import Foundation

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
        if let whole = options.snippets.first(where: { !core(of: $0.trigger).isEmpty && (core(of: $0.trigger) == said || "insert " + core(of: $0.trigger) == said) }) {
            return whole.text
        }

        var kept: [String] = []
        var text = trimmed
        // "insert my address", anywhere in a sentence.
        for snippet in options.snippets {
            let words = core(of: snippet.trigger).split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            guard !words.isEmpty else { continue }
            let pattern = "(?<![\\p{L}\\p{N}])insert[\\s,]+" + words.joined(separator: "[\\s,.'’-]*") + "(?![\\p{L}\\p{N}])[.,!?]?"
            text = replace(pattern, in: text) { _ in
                kept.append(snippet.text)
                return " \u{E000}\(kept.count - 1)\u{E001} "
            }
        }
        // "literally comma" is the word and not the mark.
        if english, options.commands {
            let phrases = commands.map { $0.said.joined(separator: "\\s+") }.joined(separator: "|")
            text = replace("(?<![\\p{L}\\p{N}])literally[\\s,]+(\(phrases))(?![\\p{L}\\p{N}])", in: text) { groups in
                kept.append(groups[1])
                return "\u{E000}\(kept.count - 1)\u{E001}"
            }
        }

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
    static func spell(_ text: String, _ terms: [Term]) -> String {
        var result = text
        // Longer phrases first, so "git hub actions" is not caught by "git hub".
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

    /// How many words a text has, for the history.
    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).filter { $0.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) }.count
    }
}
