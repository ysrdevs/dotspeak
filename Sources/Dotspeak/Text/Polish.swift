import CoreML
import Foundation

/// The tidying a model does after the rules have done theirs: words said twice, a thing said and then put
/// right, numbers as digits. What goes to the model, and what is taken back from it.
enum Polish {
    /// The languages Cleanup 1 was taught.
    static let languages: Set<String> = ["en", "de", "es", "fr", "zh", "ru", "ja"]
    /// A line longer than this many pieces is given to the model a stretch at a time. It takes four times
    /// as much, but it tidies best what is about as long as what it was taught on: given 200 pieces at once
    /// it left in repeats that it took out of the same sentences given 120 at a time.
    static let stretch = 120
    /// Fewer words than this are left as they are: there is little to tidy, and a few words on their own
    /// are as often part of a sentence as one.
    static let fewest = 4

    static func knows(_ language: String) -> Bool {
        languages.contains(Locale(identifier: language).language.languageCode?.identifier ?? "")
    }

    /// Whether a text is one for the model. A saved text is typed exactly as it was saved, so a dictation
    /// that has one in it is left alone. A few words are the model's too when it has been told where they
    /// go: they may be the rest of a sentence, or a message that wants no full stop.
    static func wants(_ text: String, language: String, snippets: [Snippet] = [], hint: Hint = Hint()) -> Bool {
        knows(language) && Rules.wordCount(text) >= (hint.isEmpty ? fewest : 1) && !snippets.contains { !$0.text.isEmpty && text.contains($0.text) }
    }

    /// What the model is given: it writes the tidy text after "out:".
    static func prompt(_ text: String, hint: Hint = Hint()) -> String {
        var lines: [String] = []
        if hint.tone != nil || hint.before != nil {
            if !hint.app.isEmpty { lines.append("app: \(oneLine(hint.app))") }
            if let site = hint.site, !site.isEmpty { lines.append("site: \(oneLine(site))") }
        }
        if let tone = hint.tone { lines.append("tone: \(tone)") }
        if let before = hint.before { lines.append("before: \(before)") }
        return (lines + ["text: \(text)", "out:"]).joined(separator: "\n")
    }

    private static func oneLine(_ text: String) -> String {
        String(text.map { $0.isNewline ? " " : $0 })
    }

    /// How the text should read: as the app it goes to asks for, or one way everywhere.
    enum Tone: String, CaseIterable {
        case byApp = "app"
        case formal
        case casual
        case veryCasual = "very casual"

        var title: String {
            switch self {
            case .byApp: return "By App"
            case .formal: return "Formal"
            case .casual: return "Casual"
            case .veryCasual: return "Very Casual"
            }
        }

        /// What the line under the setting says.
        var words: String {
            switch self {
            case .byApp: return "No full stop at the end in chat apps"
            case .formal: return "Capitals and a full stop, everywhere"
            case .casual: return "No full stop at the end, anywhere"
            case .veryCasual: return "Small letters and no full stop, anywhere"
            }
        }
    }

    /// Where a dictation is going, as far as the Mac says.
    struct Place: Equatable, Sendable {
        /// "Slack"
        var app = ""
        /// "com.tinyspeck.slackmacgap"
        var bundle = ""
        /// The host of the page in front, when the app is a browser: "app.slack.com".
        var site: String?
        /// What stands before the cursor.
        var before = ""
    }

    /// What the model is told about where the text goes. Empty, it is told nothing.
    struct Hint: Equatable, Sendable {
        var app = ""
        var site: String?
        /// "formal", "casual" or "very casual", as the model knows them.
        var tone: String?
        /// The end of the sentence the text carries on.
        var before: String?

        var isEmpty: Bool { tone == nil && before == nil }

        /// The same with nothing before the cursor: for every part of a text after its first.
        var later: Hint { Hint(app: app, site: site, tone: tone, before: nil) }
    }

    /// The apps people write messages in, by the names macOS knows them by, and the pages that do the same
    /// in a browser. A message ends with no full stop.
    static let chats: Set<String> = [
        "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram",
        "org.telegram.desktop", "com.microsoft.teams2", "com.microsoft.teams", "org.whispersystems.signal-desktop",
        "com.facebook.archon", "com.facebook.archon.developerID", "com.tencent.xinWeChat", "jp.naver.line.mac", "com.viber.osx",
    ]
    static let chatSites: Set<String> = [
        "app.slack.com", "discord.com", "web.whatsapp.com", "web.telegram.org", "www.messenger.com", "messenger.com",
        "teams.microsoft.com", "teams.live.com", "chat.google.com", "messages.google.com",
    ]
    /// The browsers whose page is asked after.
    static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.microsoft.edgemac", "com.brave.Browser", "org.mozilla.firefox", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.kagi.kagimacOS",
    ]

    /// The tone the model is asked for, in its own words. Nil leaves it to the model.
    static func tone(_ chosen: Tone, in place: Place) -> String? {
        switch chosen {
        case .byApp: return chats.contains(place.bundle) || place.site.map(chatSites.contains) == true ? Tone.casual.rawValue : nil
        case .formal, .casual, .veryCasual: return chosen.rawValue
        }
    }

    /// The most of what stands before the cursor that the model is shown.
    static let most = 160

    /// The end of what stands before the cursor, when the text will carry a sentence on: nil at the start of
    /// a line and after a sentence's end, where the text begins one of its own.
    static func carriesOn(_ before: String) -> String? {
        guard let last = before.last, !last.isNewline else { return nil }
        let line = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let end = trimmed.last, !enders.contains(end), !wide.contains(end) else { return nil }
        guard trimmed.count > most else { return trimmed }
        // Whole words only: what is cut is cut at a space.
        let tail = trimmed.suffix(most)
        guard let space = tail.firstIndex(of: " ") else { return String(tail) }
        return String(tail[tail.index(after: space)...])
    }

    /// What the model is told for a dictation going to `place`.
    static func hint(_ chosen: Tone, in place: Place) -> Hint {
        Hint(app: place.app, site: place.site, tone: tone(chosen, in: place), before: carriesOn(place.before))
    }

    /// Whether what the model wrote can begin the text: told what stands before the cursor, it has been seen
    /// to finish that with a mark of its own before starting on the text.
    static func begins(_ tidy: String, like text: String) -> Bool {
        guard let first = text.first, let written = tidy.first else { return false }
        return !(first.isLetter || first.isNumber) || written.isLetter || written.isNumber || "$€£¥\"“‘'(".contains(written)
    }

    /// A stretch that is not the last of its line keeps the mark it ended with: a casual tone takes the
    /// full stop off the end, and the end of a stretch is not the end of the text.
    static func ended(_ tidy: String, like text: String) -> String {
        guard let end = text.last, enders.contains(end) || wide.contains(end), let written = tidy.last,
              !enders.contains(written), !wide.contains(written) else { return tidy }
        return tidy + String(end)
    }

    /// A text in parts that put together are the text again: each line on its own, and a long line in
    /// stretches of whole sentences where it has them. `measure` says how many pieces a part comes to.
    static func parts(_ text: String, limit: Int = stretch, measure: (String) -> Int) -> [String] {
        var result: [String] = []
        var line = ""
        func close() {
            if !line.isEmpty { result += stretches(line, limit: limit, measure: measure) }
            line = ""
        }
        var breaks = ""
        for character in text {
            if character.isNewline {
                close()
                breaks.append(character)
            } else {
                if !breaks.isEmpty { result.append(breaks) }
                breaks = ""
                line.append(character)
            }
        }
        close()
        if !breaks.isEmpty { result.append(breaks) }
        return result
    }

    private static let enders: Set<Character> = [".", "!", "?", "…"]
    /// The marks that end a sentence with no space after them.
    private static let wide: Set<Character> = ["。", "！", "？"]

    private static func stretches(_ line: String, limit: Int, measure: (String) -> Int) -> [String] {
        guard measure(line) > limit else { return [line] }
        // Sentences, each with the space after it.
        var sentences: [String] = []
        var current = ""
        // A full stop ends a sentence when a space follows it: "3.5" and "example.com" are not two.
        var marked = false
        var over = false
        for character in line {
            let mark = enders.contains(character) || wide.contains(character)
            if over, !character.isWhitespace, !mark {
                sentences.append(current)
                current = ""
                over = false
            }
            current.append(character)
            if wide.contains(character) || (marked && character.isWhitespace) { over = true }
            marked = mark || (marked && character.isWhitespace)
        }
        if !current.isEmpty { sentences.append(current) }
        return pack(sentences.flatMap { sentence -> [String] in
            guard measure(sentence) > limit else { return [sentence] }
            // A sentence too long by itself goes word by word, and a word too long, letter by letter.
            var words: [String] = []
            var word = ""
            for character in sentence {
                if !character.isWhitespace, word.last?.isWhitespace == true {
                    words.append(word)
                    word = ""
                }
                word.append(character)
            }
            if !word.isEmpty { words.append(word) }
            return pack(words.flatMap { word -> [String] in
                guard measure(word) > limit else { return [word] }
                let letters = Array(word)
                let size = max(limit / 4, 1)
                return stride(from: 0, to: letters.count, by: size).map { String(letters[$0..<min($0 + size, letters.count)]) }
            }, limit: limit, measure: measure)
        }, limit: limit, measure: measure)
    }

    /// Puts neighbours together for as long as they stay within the limit.
    private static func pack(_ pieces: [String], limit: Int, measure: (String) -> Int) -> [String] {
        var result: [String] = []
        var size = 0
        for piece in pieces {
            let more = measure(piece)
            if !result.isEmpty, size + more <= limit {
                result[result.count - 1] += piece
                size += more
            } else {
                result.append(piece)
                size = more
            }
        }
        return result
    }

    /// Whether what the model wrote can stand in for what it was given. It is meant to take things out and
    /// put them right, so a text that came back longer, or all but gone, is not one to trust.
    static func accepts(_ written: String, for given: String) -> Bool {
        let before = Rules.wordCount(given), after = Rules.wordCount(written)
        guard after > 0 else { return false }
        if after > before + max(before / 5, 2) { return false }
        // Numbers said as words come back much shorter, so only a text that is nearly gone is refused.
        if given.count >= 60, written.count * 5 < given.count { return false }
        return true
    }
}

/// The model that tidies, loaded, and the tidying it does. Loading and tidying wait their turn on one queue.
final class Polisher: @unchecked Sendable {
    static let shared = Polisher()

    private let work = DispatchQueue(label: "com.ysr.dotspeak.polish", qos: .userInitiated)
    private var pieces: Pieces?
    private var model: CleanupModel?
    private let lock = NSLock()
    private var ready = false
    private var loading = false
    /// Counts the times the model was let go, so one that was loading meanwhile is not kept.
    private var released = 0

    /// For checks: stands in for the model. Nil from it is the model having nothing to offer.
    nonisolated(unsafe) static var pretend: (@Sendable (String) -> String?)?
    /// For checks: what the model was told about where the text goes.
    nonisolated(unsafe) static var told: (@Sendable (Polish.Hint) -> Void)?

    /// Whether dictations are tidied by the model: it is asked for, the rules are on, and its files are here.
    @MainActor
    static var wanted: Bool {
        if pretend != nil { return Preferences.shared.cleansUp && Preferences.shared.polishes }
        return Preferences.shared.cleansUp && Preferences.shared.polishes && Models.shared.has(.cleanup)
    }

    /// Whether the model is in memory and can tidy at once.
    var isReady: Bool {
        if Self.pretend != nil { return true }
        lock.lock()
        defer { lock.unlock() }
        return ready
    }

    var isLoading: Bool {
        lock.lock()
        defer { lock.unlock() }
        return loading
    }

    private func set(ready: Bool, loading: Bool) {
        lock.lock()
        self.ready = ready
        self.loading = loading
        lock.unlock()
        DispatchQueue.main.async { NotificationCenter.default.post(name: Models.changed, object: nil) }
    }

    /// Loads the model ahead of the first dictation. The first time on a Mac it is made ready for the
    /// chip it runs on, which takes some seconds; after that it is there in a moment.
    func prepare() {
        guard Self.pretend == nil, !isReady, !isLoading else { return }
        lock.lock()
        let mine = released
        lock.unlock()
        set(ready: false, loading: true)
        work.async { [self] in
            let folder = Models.folder(.cleanup)
            let pieces = try? Pieces(file: folder.appendingPathComponent("tokenizer.json"))
            let model = (try? CleanupModel(folder: folder, units: .cpuAndNeuralEngine)) ?? (try? CleanupModel(folder: folder, units: .cpuOnly))
            lock.lock()
            let still = mine == released
            lock.unlock()
            guard still, let pieces, let model else {
                if still { set(ready: false, loading: false) }
                return
            }
            // Once through, so that the first dictation does not pay for it.
            _ = try? model.write(after: pieces.encode(Polish.prompt("hello there")), text: [], limit: 8, end: pieces.end, endsLine: pieces.endsLine, stop: { false })
            self.pieces = pieces
            self.model = model
            set(ready: true, loading: false)
        }
    }

    /// Lets the model go, and the memory it took with it.
    func forget() {
        lock.lock()
        released += 1
        lock.unlock()
        set(ready: false, loading: false)
        work.async { [self] in
            guard !isReady, !isLoading else { return }
            model = nil
            pieces = nil
        }
    }

    /// Tidies a text. Each part is the model's where that can be trusted and the text's own where not.
    /// Nil when the model is not loaded or was not done within `seconds`: the text is then used as it is.
    func tidy(_ text: String, hint: Polish.Hint = Polish.Hint(), terms: [Term] = [], within seconds: Double, done: @escaping @Sendable (String?) -> Void) {
        if let pretend = Self.pretend {
            Self.told?(hint)
            work.async { done(pretend(text)) }
            return
        }
        let until = Date().addingTimeInterval(seconds)
        work.async { [self] in
            guard let pieces, let model else {
                done(nil)
                return
            }
            var result = ""
            let parts = Polish.parts(text, measure: { pieces.encode($0).count })
            // Only the first part carries on from what stands before the cursor.
            var hint = hint
            for (index, part) in parts.enumerated() {
                let core = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard Rules.wordCount(core) >= (hint.isEmpty ? Polish.fewest : 1), let range = part.range(of: core) else {
                    result += part
                    if !core.isEmpty { hint = hint.later }
                    continue
                }
                let given = pieces.encode(" " + core)
                func write(_ hint: Polish.Hint) -> String {
                    let written = try? model.write(after: pieces.encode(Polish.prompt(core, hint: hint)), text: given, limit: given.count + 32,
                                                   end: pieces.end, endsLine: pieces.endsLine, stop: { Date() > until })
                    return written.map { pieces.decode($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                }
                var tidy = write(hint)
                // What does not begin as the text does is asked for again with nothing before it.
                if hint.before != nil, !(Polish.accepts(tidy, for: core) && Polish.begins(tidy, like: core)) { tidy = write(hint.later) }
                if Date() > until {
                    done(nil)
                    return
                }
                // More of the line follows this part when the next one is not a line break.
                if hint.tone != nil, index + 1 < parts.count, parts[index + 1].contains(where: { !$0.isNewline }) { tidy = Polish.ended(tidy, like: core) }
                result += part[..<range.lowerBound] + (Polish.accepts(tidy, for: core) ? tidy : core) + part[range.upperBound...]
                hint = hint.later
            }
            // The model may spell a name its own way: the dictionary has the last word.
            done(Rules.spell(result, terms))
        }
    }
}
