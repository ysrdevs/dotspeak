import CoreML
import Foundation

/// When each word was said, for Cohere's Transcribe 2 and Transcribe 2 Nano.
///
/// Those models write text and keep no time. A fourth model, a small one, looks at the same picture of the
/// sound and says for every 80 ms of it which piece of a word it hears there. The text is then laid over its
/// answers: the way of spelling the text out that fits them best says where each word begins and ends. It is
/// how Cohere's own code times words. Scripts/convert has it in Python and says how the model was made.
///
/// Everything here works on Unicode scalars and never on String or Character, because Swift holds two strings
/// equal when they only look alike ("j" + U+030C and U+01F0), and these steps must tell them apart.
final class WordClock {
    typealias Scalars = [Unicode.Scalar]

    static let modelName = "Timing8"
    static let tablesName = "timing.json"
    /// The picture of the sound has a column every 10 ms, which is this many samples.
    static let hop = 160
    /// The model answers once for this many columns.
    static let columns = 8
    private static let space: Unicode.Scalar = " "
    private static let dot: Unicode.Scalar = "."
    /// What the models put where a word begins.
    private static let marker: Unicode.Scalar = "\u{2581}"

    /// Whether a model's folder holds what times its words.
    static func isIn(_ folder: URL) -> Bool {
        let files = FileManager.default
        return files.fileExists(atPath: folder.appendingPathComponent(modelName + ".mlmodelc/weights/weight.bin").path)
            && files.fileExists(atPath: folder.appendingPathComponent(tablesName).path)
    }

    /// Where the files that time a model's words are: its own folder if they were put there, and the one
    /// they are fetched into otherwise. Nil when they are in neither.
    static func place(for folder: URL) -> URL? {
        if isIn(folder) { return folder }
        return isIn(Models.wordsFolder) ? Models.wordsFolder : nil
    }

    private let model: MLModel
    /// One thread at a time may ask the model.
    private let asking = NSLock()
    /// What the model answers when it hears nothing.
    private let blank: Int
    /// The languages written with no spaces, whose text is timed a piece at a time.
    private let pieceByPiece: Set<String>
    private let recompose: [[UInt32]: Scalars]
    /// How the timing model spells, and how the writing model does.
    private let heard: Spelling
    private let written: Spelling
    private let writtenPieces: [String]
    private let writtenBytes: Range<Int>

    /// `folder` holds the timing model and its tables, `spelling` the writing model's list of pieces.
    init(folder: URL, spelling: URL) throws {
        // On the processor alone it answers the same as the model it was made from, wants little memory, and
        // is ready at once. A stretch of 35 s costs it a twentieth of a second or so.
        model = try Tensors.model(folder, Self.modelName, .cpuOnly)
        let missing = ScribeProblem.missing(Self.tablesName)
        guard let tables = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(Self.tablesName))) as? [String: Any],
              let sound = tables["ctc"] as? [String: Any], let text = tables["text"] as? [String: Any],
              let blank = sound["blank_id"] as? Int, let soundBytes = sound["byte_first_id"] as? Int, let textBytes = text["byte_first_id"] as? Int,
              let pieces = tables["vocab"] as? [Any], let merges = tables["merges"] as? [[Int]], let textMerges = tables["text_merges"] as? [[Int]],
              merges.allSatisfy({ $0.count == 3 }), textMerges.allSatisfy({ $0.count == 3 })
        else { throw missing }
        let listed = try JSONDecoder().decode([String].self, from: Data(contentsOf: spelling.appendingPathComponent("vocab.json")))
        self.blank = blank
        pieceByPiece = Set(sound["token_by_token_languages"] as? [String] ?? ["ja", "zh"])
        var table: [[UInt32]: Scalars] = [:]
        for entry in tables["recompose"] as? [[[Int]]] ?? [] where entry.count == 2 {
            table[entry[0].map { UInt32($0) }] = entry[1].compactMap { Unicode.Scalar(UInt32($0)) }
        }
        recompose = table
        heard = Spelling(pieces: pieces.map { $0 as? String }, merges: merges, firstByte: soundBytes)
        written = Spelling(pieces: listed, merges: textMerges, firstByte: textBytes)
        writtenPieces = listed
        writtenBytes = textBytes..<(textBytes + 256)
    }

    /// One of the models' two ways of cutting text into pieces: each letter is a piece, a letter it does not
    /// know is its bytes, and then pairs of pieces are joined into longer ones by a list of joins.
    struct Spelling {
        private var single: [Unicode.Scalar: Int] = [:]
        private var merges: [UInt64: (rank: Int, id: Int)] = [:]
        private let firstByte: Int

        init(pieces: [String?], merges list: [[Int]], firstByte: Int) {
            self.firstByte = firstByte
            for (id, piece) in pieces.enumerated() {
                if let piece, piece.unicodeScalars.count == 1, let only = piece.unicodeScalars.first { single[only] = id }
            }
            for (rank, join) in list.enumerated() { merges[UInt64(join[0]) << 32 | UInt64(join[1])] = (rank, join[2]) }
        }

        /// The pieces of a text, and for each the place in the text of the first letter it stands for.
        func spell(_ text: Scalars) -> (ids: [Int], from: [Int]) {
            var ids: [Int] = []
            var owner: [Int] = []
            for (place, scalar) in text.enumerated() {
                if let id = single[scalar] {
                    ids.append(id)
                    owner.append(place)
                } else {
                    for byte in String(scalar).utf8 {
                        ids.append(firstByte + Int(byte))
                        owner.append(place)
                    }
                }
            }
            let joined = join(ids)
            return (joined.ids, joined.at.map { owner[$0] })
        }

        /// The joining, as the `tokenizers` library does it: the join earliest in the list goes first, the
        /// leftmost where there are several. One waiting in the queue that is out of date is still done if
        /// the two pieces now at its place join into the same piece.
        private func join(_ ids: [Int]) -> (ids: [Int], at: [Int]) {
            var symbols = ids
            let count = symbols.count
            guard count > 1 else { return (ids, Array(ids.indices)) }
            var previous = Array(-1..<(count - 1))
            var following = Array(1..<(count + 1))
            following[count - 1] = -1
            var alive = [Bool](repeating: true, count: count)
            var queue: [(rank: Int, at: Int, id: Int)] = []
            func merge(_ a: Int, _ b: Int) -> (rank: Int, id: Int)? { merges[UInt64(a) << 32 | UInt64(b)] }
            for i in 0..<(count - 1) {
                if let hit = merge(symbols[i], symbols[i + 1]) { queue.append((hit.rank, i, hit.id)) }
            }
            while !queue.isEmpty {
                var best = 0
                for q in 1..<queue.count where (queue[q].rank, queue[q].at) < (queue[best].rank, queue[best].at) { best = q }
                let top = queue.remove(at: best)
                let at = top.at
                if !alive[at] || following[at] == -1 { continue }
                let right = following[at]
                guard let now = merge(symbols[at], symbols[right]), now.id == top.id else { continue }
                symbols[at] = top.id
                alive[right] = false
                following[at] = following[right]
                if following[at] != -1 { previous[following[at]] = at }
                if previous[at] != -1, let hit = merge(symbols[previous[at]], symbols[at]) { queue.append((hit.rank, previous[at], hit.id)) }
                if following[at] != -1, let hit = merge(symbols[at], symbols[following[at]]) { queue.append((hit.rank, at, hit.id)) }
            }
            let kept = symbols.indices.filter { alive[$0] }
            return (kept.map { symbols[$0] }, kept)
        }
    }

    // MARK: - From text to what the timing model hears

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isWhitespace || (0x1C...0x1F).contains(scalar.value) }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        let kind = scalar.properties.generalCategory
        return kind == .decimalNumber || kind == .otherNumber
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        let kind = scalar.properties.generalCategory
        return kind == .nonspacingMark || kind == .spacingMark || kind == .enclosingMark
    }

    /// Marks, symbols and what cannot be seen: nothing the timing model was taught to hear.
    private static func isDropped(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned,
             .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    /// A word as the timing model spells it: small letters and no marks.
    func plain(_ word: Scalars) -> Scalars {
        var text = String(String.UnicodeScalarView(word))
        // Foundation's compatibility form leaves a few letters in two pieces that belong in one (a halfwidth
        // katakana and its voicing mark). Composing once more mends them.
        text = text.precomposedStringWithCompatibilityMapping.precomposedStringWithCanonicalMapping
        text = text.folding(options: [.caseInsensitive], locale: nil)
        var spaced: Scalars = []
        for scalar in text.unicodeScalars {
            if Self.isSpace(scalar) { if spaced.last != Self.space { spaced.append(Self.space) } } else { spaced.append(scalar) }
        }
        // The Arabic decimal mark between two digits is a point.
        if spaced.count > 2 {
            for i in 1..<(spaced.count - 1) where spaced[i].value == 0x066B && Self.isDigit(spaced[i - 1]) && Self.isDigit(spaced[i + 1]) { spaced[i] = Self.dot }
        }
        var kept: Scalars = []
        for (i, scalar) in spaced.enumerated() {
            if scalar == Self.dot {
                if i > 0, i < spaced.count - 1, Self.isDigit(spaced[i - 1]), Self.isDigit(spaced[i + 1]) { kept.append(scalar) }
            } else if !Self.isDropped(scalar) {
                kept.append(scalar)
            }
        }
        while kept.first == Self.space { kept.removeFirst() }
        while kept.last == Self.space { kept.removeLast() }
        // A letter and the marks on it: a short one is replaced whole by what the shortest of its beginnings
        // in the table stands for.
        var out: Scalars = []
        var i = 0
        while i < kept.count {
            var j = i + 1
            while j < kept.count, Self.isMark(kept[j]) { j += 1 }
            let cluster = Array(kept[i..<j])
            var replaced: Scalars?
            if cluster.reduce(0, { $0 + String($1).utf8.count }) < 6 {
                for length in 1...cluster.count {
                    if let hit = recompose[cluster[0..<length].map(\.value)] {
                        replaced = hit
                        break
                    }
                }
            }
            out += replaced ?? cluster
            i = j
        }
        return out
    }

    /// What the timing model should hear for a word, a piece at a time. Empty for a word of marks alone.
    func labels(_ word: Scalars) -> [Int] {
        let plain = plain(word)
        if plain.isEmpty { return [] }
        return heard.spell([Self.marker] + plain.map { $0 == Self.space ? Self.marker : $0 }).ids.filter { $0 != blank }
    }

    /// Whether most of a text's letters are Chinese characters or kana.
    static func unspaced(_ text: String) -> Bool {
        var letters = 0
        var han = 0
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: break
            default: continue
            }
            letters += 1
            let c = scalar.value
            if (0x4E00...0x9FFF).contains(c) || (0x3400...0x4DBF).contains(c) || (0x20000...0x2A6DF).contains(c) || (0x2A700...0x2B73F).contains(c)
                || (0x2B740...0x2B81F).contains(c) || (0x2B820...0x2CEAF).contains(c) || (0xF900...0xFAFF).contains(c) || (0x2F800...0x2FA1F).contains(c)
                || (0x3040...0x30FF).contains(c) || (0x31F0...0x31FF).contains(c) || (0xFF66...0xFF9F).contains(c) { han += 1 }
        }
        return 2 * han > letters
    }

    /// A stretch of the text to find in the sound: as it is written, and as the timing model hears it.
    struct Part {
        var text: Scalars
        var labels: [Int]
    }

    /// The words of a text written with spaces: what stands between them.
    func spacedParts(_ text: String) -> [Part] {
        Array(text.unicodeScalars).split(separator: Self.space).map { Part(text: Array($0), labels: labels(Array($0))) }
    }

    /// The parts of a text written without spaces: the pieces the writing model cuts it into, each with the
    /// space before it if it has one.
    func pieceParts(_ text: String) -> [Part] {
        let scalars = Array(text.unicodeScalars)
        // One marker goes in front, as the model has it; place 0 is that marker and not a letter of the text.
        let spelled = written.spell([Self.marker] + scalars.map { $0 == Self.space ? Self.marker : $0 })
        var parts: [Part] = []
        var lastByteOf = -1
        for (index, id) in spelled.ids.enumerated() {
            let from = spelled.from[index]
            if writtenBytes.contains(id) {
                // One byte of a letter the model has no piece for. The letter is kept and given no time.
                if from != lastByteOf, from >= 1 { parts.append(Part(text: [scalars[from - 1]], labels: [])) }
                lastByteOf = from
                continue
            }
            let to = index + 1 < spelled.ids.count ? spelled.from[index + 1] : scalars.count + 1
            guard to > max(from, 1) else { continue }
            var said = writtenPieces.indices.contains(id) ? writtenPieces[id].unicodeScalars.map { $0 == Self.marker ? Self.space : $0 } : []
            if said.first == Self.space { said.removeFirst() }
            parts.append(Part(text: Array(scalars[(max(from, 1) - 1)..<(to - 1)]), labels: labels(said)))
        }
        return parts
    }

    // MARK: - From what it hears to times

    /// Which answer each moment stands for, on the best way through the model's answers that spells
    /// `labels` in order. The places are nothing, label 0, nothing, label 1, …, nothing; from one moment to
    /// the next a place is kept, left for the next, or the nothing between two different labels is skipped.
    static func align(frames: Int, labels: [Int], blank: Int, score: (Int, Int) -> Float) -> [Int] {
        guard frames > 0, !labels.isEmpty else { return [] }
        let states = 2 * labels.count + 1
        func answer(_ state: Int) -> Int { state % 2 == 0 ? blank : labels[state / 2] }
        var maySkip = [Bool](repeating: false, count: states)
        for k in 1..<max(labels.count, 1) where labels[k] != labels[k - 1] { maySkip[2 * k + 1] = true }
        var alpha = [Float](repeating: -.infinity, count: states)
        var next = alpha
        alpha[0] = score(0, blank)
        alpha[1] = score(0, labels[0])
        var back = [UInt8](repeating: 0, count: frames * states)
        for t in 1..<max(frames, 1) {
            for s in 0..<states {
                let stay = alpha[s]
                let step = s >= 1 ? alpha[s - 1] : -.infinity
                let skip = s >= 2 && maySkip[s] ? alpha[s - 2] : -.infinity
                var best = stay
                var move: UInt8 = 0
                if skip > step && skip > stay {
                    best = skip
                    move = 2
                } else if step > stay && step > skip {
                    best = step
                    move = 1
                }
                next[s] = best + score(t, answer(s))
                back[t * states + s] = move
            }
            swap(&alpha, &next)
        }
        var state = alpha[states - 1] > alpha[states - 2] ? states - 1 : states - 2
        var path = [Int](repeating: blank, count: frames)
        for t in stride(from: frames - 1, through: 0, by: -1) {
            path[t] = answer(state)
            state = max(state - Int(back[t * states + state]), 0)
        }
        return path
    }

    /// The first moment of every label and the moment after its last: each run of the same answer that is
    /// not nothing.
    static func spans(_ path: [Int], blank: Int) -> [(from: Int, to: Int)] {
        guard !path.isEmpty else { return [] }
        var spans: [(from: Int, to: Int)] = []
        var start = 0
        for t in 1...path.count where t == path.count || path[t] != path[start] {
            if path[start] != blank { spans.append((start, t)) }
            start = t
        }
        return spans
    }

    /// The parts that can be heard, each with its start and end in seconds. `columns` is how many columns of
    /// the picture have sound in them. Nil when there are too few moments for the labels.
    static func times(_ parts: [Part], columns valid: Int, blank: Int, score: (Int, Int) -> Float) -> [(start: Double, end: Double)?]? {
        let labels = parts.flatMap(\.labels)
        guard !labels.isEmpty else { return nil }
        let frames = (valid + Self.columns - 1) / Self.columns
        let repeats = zip(labels, labels.dropFirst()).filter { $0 == $1 }.count
        // Every label needs a moment, and two alike need one more between them. Where there are too few,
        // each moment is used twice.
        guard let split = [1, 2].first(where: { frames * $0 >= labels.count + repeats }) else { return nil }
        let path = align(frames: frames * split, labels: labels, blank: blank) { score($0 / split, $1) }
        let found = spans(path, blank: blank)
        guard found.count == labels.count else { return nil }
        let step = Self.columns / split
        var at = 0
        return parts.map { part in
            guard !part.labels.isEmpty else { return nil }
            let first = found[at]
            let last = found[at + part.labels.count - 1]
            at += part.labels.count
            return (Double(first.from * step) / 100, Double(min(last.to * step, valid)) / 100)
        }
    }

    /// Words from the parts and their times. A part with no time of its own, a dash or a bracket, goes with
    /// the word before it, so that the words still make the whole text.
    static func words(_ parts: [Part], _ times: [(start: Double, end: Double)?], spaced: Bool) -> [Word] {
        var words: [Word] = []
        var waiting = ""
        for (part, time) in zip(parts, times) {
            let said = String(String.UnicodeScalarView(part.text))
            guard let time else {
                if let last = words.indices.last {
                    words[last].text += spaced ? " " + said : said
                } else {
                    waiting += spaced ? said + " " : said
                }
                continue
            }
            words.append(Word(text: waiting + said, start: time.start, end: max(time.end, time.start)))
            waiting = ""
        }
        return words
    }

    /// Pieces put together into the words between the spaces: for text in pieces that is written with spaces
    /// after all.
    static func gathered(_ pieces: [Word]) -> [Word] {
        var words: [Word] = []
        for piece in pieces {
            let text = piece.text.trimmingCharacters(in: .whitespaces)
            if let last = words.indices.last, !(piece.text.first?.isWhitespace ?? false), !(words[last].text.last?.isWhitespace ?? false) {
                words[last].text += piece.text
                words[last].end = piece.end
            } else if !text.isEmpty {
                if let last = words.indices.last { words[last].text = words[last].text.trimmingCharacters(in: .whitespaces) }
                words.append(Word(text: String(piece.text.drop(while: \.isWhitespace)), start: piece.start, end: piece.end))
            }
        }
        if let last = words.indices.last { words[last].text = words[last].text.trimmingCharacters(in: .whitespaces) }
        return words
    }

    /// The words of a stretch's text, timed from the start of the stretch. `seen` is the picture of the
    /// sound, as the reading model is given it. Nil when the words cannot be timed.
    ///
    /// Text written with spaces comes back a word at a time. Chinese and Japanese come back a piece at a
    /// time, each piece with the space before it if the text has one there.
    func words(of text: String, language: String?, seen: MLFeatureProvider, samples: Int) throws -> [Word]? {
        let inPieces = language.map { pieceByPiece.contains($0) } ?? Self.unspaced(text)
        let parts = inPieces ? pieceParts(text) : spacedParts(text)
        guard parts.contains(where: { !$0.labels.isEmpty }) else { return nil }
        let answer = try asking.withLock { try model.prediction(from: seen) }
        guard let scores = answer.featureValue(for: "ctc_logprobs")?.multiArrayValue, scores.dataType == .float32, scores.shape.count == 3 else { return nil }
        let valid = samples / Self.hop
        guard (valid + Self.columns - 1) / Self.columns <= scores.shape[1].intValue else { return nil }
        // The numbers need not lie side by side in memory: the strides say where each is.
        let frameStride = scores.strides[1].intValue
        let classStride = scores.strides[2].intValue
        let times = scores.withUnsafeBufferPointer(ofType: Float.self) { numbers in
            Self.times(parts, columns: valid, blank: blank) { numbers[$0 * frameStride + $1 * classStride] }
        }
        guard let times else { return nil }
        let words = Self.words(parts, times, spaced: !inPieces)
        return inPieces && !Nano.unspaced(text) ? Self.gathered(words) : words
    }
}
