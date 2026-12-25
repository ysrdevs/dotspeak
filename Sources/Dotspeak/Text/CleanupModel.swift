import CoreML
import Foundation

/// The pieces of words Cleanup 1 reads and writes, as its tokenizer.json lists them: bytes joined pair by
/// pair, in the order the file gives.
struct Pieces {
    private let ids: [String: Int32]
    private let texts: [Int32: String]
    private let ranks: [String: Int]
    private let split: NSRegularExpression
    private let shown: [String]
    private let bytes: [Character: UInt8]
    /// What the model writes when it has no more to say.
    let end: Int32

    init(file: URL) throws {
        guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
              let model = root["model"] as? [String: Any],
              let vocab = model["vocab"] as? [String: Any],
              let merges = model["merges"] as? [Any],
              let steps = (root["pre_tokenizer"] as? [String: Any])?["pretokenizers"] as? [[String: Any]],
              let pattern = (steps.first?["pattern"] as? [String: Any])?["Regex"] as? String else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var ids: [String: Int32] = [:]
        ids.reserveCapacity(vocab.count)
        for (piece, id) in vocab { ids[piece] = (id as? NSNumber)?.int32Value }
        var ranks: [String: Int] = [:]
        ranks.reserveCapacity(merges.count)
        for (rank, pair) in merges.enumerated() {
            if let two = pair as? [String], two.count == 2 { ranks[two[0] + " " + two[1]] = rank } else if let line = pair as? String { ranks[line] = rank }
        }
        let added = root["added_tokens"] as? [[String: Any]] ?? []
        guard let end = (added.first { $0["content"] as? String == "<|endoftext|>" }?["id"] as? NSNumber)?.int32Value else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.end = end
        self.ids = ids
        self.ranks = ranks
        split = try NSRegularExpression(pattern: pattern)
        var texts: [Int32: String] = [:]
        texts.reserveCapacity(ids.count)
        for (piece, id) in ids { texts[id] = piece }
        self.texts = texts

        // How a byte is written in the list: the ones that print as themselves, the rest moved past 255.
        var printable = Array(UInt32(33)...126) + Array(UInt32(161)...172) + Array(UInt32(174)...255)
        var written = printable
        var moved: UInt32 = 0
        for byte in UInt32(0)..<256 where !printable.contains(byte) {
            printable.append(byte)
            written.append(256 + moved)
            moved += 1
        }
        var shown = [String](repeating: "", count: 256)
        var bytes: [Character: UInt8] = [:]
        for (byte, scalar) in zip(printable, written) {
            guard let scalar = Unicode.Scalar(scalar) else { continue }
            shown[Int(byte)] = String(Character(scalar))
            bytes[Character(scalar)] = UInt8(byte)
        }
        self.shown = shown
        self.bytes = bytes
    }

    func encode(_ text: String) -> [Int32] {
        let whole = text.precomposedStringWithCanonicalMapping as NSString
        var result: [Int32] = []
        var at = 0
        func take(_ range: NSRange) {
            guard range.length > 0 else { return }
            var parts = whole.substring(with: range).utf8.map { shown[Int($0)] }
            while parts.count > 1 {
                var best = Int.max
                var found = -1
                for index in 0..<(parts.count - 1) {
                    if let rank = ranks[parts[index] + " " + parts[index + 1]], rank < best {
                        best = rank
                        found = index
                    }
                }
                guard found >= 0 else { break }
                let first = parts[found], second = parts[found + 1]
                var joined: [String] = []
                joined.reserveCapacity(parts.count)
                var index = 0
                while index < parts.count {
                    if index < parts.count - 1, parts[index] == first, parts[index + 1] == second {
                        joined.append(first + second)
                        index += 2
                    } else {
                        joined.append(parts[index])
                        index += 1
                    }
                }
                parts = joined
            }
            for part in parts { if let id = ids[part] { result.append(id) } }
        }
        for match in split.matches(in: whole as String, range: NSRange(location: 0, length: whole.length)) {
            take(NSRange(location: at, length: match.range.location - at))
            take(match.range)
            at = match.range.location + match.range.length
        }
        take(NSRange(location: at, length: whole.length - at))
        return result
    }

    func decode(_ pieces: [Int32]) -> String {
        var raw: [UInt8] = []
        for id in pieces {
            guard let text = texts[id] else { continue }
            for character in text { if let byte = bytes[character] { raw.append(byte) } }
        }
        return String(decoding: raw, as: UTF8.self)
    }

    /// Whether a piece holds the end of a line.
    func endsLine(_ id: Int32) -> Bool {
        texts[id]?.contains { bytes[$0] == 10 } ?? true
    }
}

/// Spokenly's Cleanup 1 as Core ML: sixteen pieces go in at a call, and the model says what it would write
/// after each. What it has read so far it does not keep itself: its notes on every piece come back from
/// the call and are put into its memory here.
final class CleanupModel {
    static let rows = 16
    /// How many pieces the prompt and the answer may come to together.
    static let window = 512
    private static let layers = 28, heads = 8, width = 128

    private let model: MLModel
    private let ids: MLMultiArray
    private let positions: MLMultiArray
    private let answerRow: MLMultiArray
    private let mask: MLMultiArray
    private let input: MLDictionaryFeatureProvider

    init(folder: URL, units: MLComputeUnits) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        configuration.functionName = "everyRow\(Self.window)"
        model = try MLModel(contentsOf: folder.appendingPathComponent("CleanupNeuralEngine.mlmodelc"), configuration: configuration)
        ids = try MLMultiArray(shape: [1, NSNumber(value: Self.rows)], dataType: .int32)
        positions = try MLMultiArray(shape: [NSNumber(value: Self.rows)], dataType: .int32)
        answerRow = try MLMultiArray(shape: [1], dataType: .int32)
        mask = try MLMultiArray(shape: [1, 1, 1, NSNumber(value: Self.window)], dataType: .float16)
        input = try MLDictionaryFeatureProvider(dictionary: ["inputIds": ids, "positions": positions, "answerRow": answerRow, "cacheMask": mask])
    }

    /// Puts the notes on the first `rows` pieces of a call into the memory, from `slot` on.
    private func keep(_ rows: Int, of new: MLMultiArray, in state: MLState, named name: String, at slot: Int) {
        let from = new.strides.map(\.intValue)
        new.withUnsafeBytes { source in
            state.withMultiArray(for: name) { memory in
                memory.withUnsafeMutableBytes { target, to in
                    let read = source.bindMemory(to: Float16.self), write = target.bindMemory(to: Float16.self)
                    for layer in 0..<Self.layers {
                        for head in 0..<Self.heads {
                            for row in 0..<rows {
                                let a = layer * from[0] + head * from[1] + row * from[2]
                                let b = layer * to[0] + head * to[1] + (slot + row) * to[2]
                                for x in 0..<Self.width { write[b + x * to[3]] = read[a + x * from[3]] }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Where in the text the answer goes on from: after the pieces written last, the more of them in a row
    /// the better, and of places as good the one nearest to `expected`. One piece alone, a comma or "the",
    /// says little and counts only close by. Only the guesses hang on this, never what is written.
    static func place(after written: [Int32], in text: [Int32], near expected: Int) -> Int {
        var best = min(expected, text.count)
        var longest = 0
        for end in text.indices where text[end] == written.last {
            let away = abs(end + 1 - expected)
            var row = 1
            while row < min(8, written.count, end + 1), text[end - row] == written[written.count - 1 - row] { row += 1 }
            guard row > 1 || away <= 12 else { continue }
            if row > longest || (row == longest && away < abs(best - expected)) {
                best = end + 1
                longest = row
            }
        }
        return best
    }

    /// What the model writes after a prompt, piece by piece, until it says it has done or reaches the end of
    /// a line. `text` is what it was asked to tidy: most of what it writes is what it was given, so each
    /// call carries the next pieces of that as guesses, and those the model agrees with cost no call of
    /// their own. What is written is the same with or without them. Nil when it ran past `limit` pieces or
    /// the room it has, or `stop` said to give up.
    func write(after prompt: [Int32], text: [Int32], limit: Int, end: Int32, endsLine: (Int32) -> Bool, stop: () -> Bool) throws -> [Int32]? {
        guard !prompt.isEmpty, prompt.count < Self.window - Self.rows else { return nil }
        let state = model.makeState()
        var filled = 0
        let masked = mask.dataPointer.bindMemory(to: Float16.self, capacity: Self.window)
        for slot in 0..<Self.window { masked[slot] = -10000 }
        let given = ids.dataPointer.bindMemory(to: Int32.self, capacity: Self.rows)
        let places = positions.dataPointer.bindMemory(to: Int32.self, capacity: Self.rows)

        /// Gives pieces to the model, keeps its notes on the first `kept(after)` of them, and answers what
        /// it would write after each.
        func call(_ pieces: [Int32], kept: ([Int32]) -> Int) throws -> [Int32] {
            for row in 0..<Self.rows {
                given[row] = row < pieces.count ? pieces[row] : 0
                places[row] = Int32(filled + row)
            }
            answerRow[0] = NSNumber(value: pieces.count - 1)
            let output = try model.prediction(from: input, using: state)
            guard let next = output.featureValue(for: "nextTokens")?.multiArrayValue,
                  let keys = output.featureValue(for: "newKeys")?.multiArrayValue,
                  let values = output.featureValue(for: "newValues")?.multiArrayValue else { throw CocoaError(.featureUnsupported) }
            let after = (0..<Self.rows).map { next[$0].int32Value }
            let rows = kept(after)
            keep(rows, of: keys, in: state, named: "keyCache", at: filled)
            keep(rows, of: values, in: state, named: "valueCache", at: filled)
            for slot in filled..<(filled + rows) { masked[slot] = 0 }
            filled += rows
            return after
        }

        var next = end
        var start = 0
        while start < prompt.count {
            if stop() { return nil }
            let rows = min(Self.rows, prompt.count - start)
            next = try call(Array(prompt[start..<(start + rows)])) { _ in rows }[rows - 1]
            start += rows
        }
        var written: [Int32] = []
        // Where in the text the answer is expected to go on from.
        var place = 0
        while next != end, !endsLine(next) {
            guard written.count < limit, filled < Self.window, !stop() else { return nil }
            written.append(next)
            place = Self.place(after: written, in: text, near: place + 1)
            let room = max(min(Self.rows - 1, text.count - place, Self.window - filled - 1, limit - written.count), 0)
            let guesses = Array(text[place..<(place + room)])
            var agreed = 0
            let after = try call([next] + guesses) { after in
                while agreed < guesses.count, after[agreed] == guesses[agreed] { agreed += 1 }
                return 1 + agreed
            }
            written.append(contentsOf: guesses[..<agreed])
            place += agreed
            next = after[agreed]
        }
        return written
    }
}
