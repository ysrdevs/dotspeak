import CoreML
import Foundation

/// Something that writes down a whole piece of sound at once, on this Mac.
protocol Scribe: AnyObject {
    /// `samples` is one channel at 16 kHz. `language` is "en-US" or nil for whatever is spoken; `tidy` asks for
    /// the "um"s to be left out where the model can do that itself.
    func write(_ samples: [Float], language: String?, tidy: Bool) throws -> String
    /// The same for a text that may no longer be wanted before it is written. A model that takes long asks as
    /// it goes, and breaks off with an error when the answer is no.
    func write(_ samples: [Float], language: String?, tidy: Bool, wanted: () -> Bool) throws -> String
    /// How much sound the model takes at once, in samples.
    var longest: Int { get }
    /// Whether the model can say when each word was spoken.
    var timesWords: Bool { get }
    /// One stretch of sound no longer than `longest`. With `timed`, and a model that can, each word comes
    /// with when it was said, counted in seconds from the start of the stretch.
    func hear(_ sound: ArraySlice<Float>, language: String?, tidy: Bool, timed: Bool) throws -> Heard
    /// How many stretches it can hear at the same time, from as many threads. One is one after another.
    var atOnce: Int { get }
    /// Whether something loaded apart from the model, only to time its words, is in memory.
    var holdsWordTimes: Bool { get }
    /// Lets go of that. It is loaded again the next time the times are asked for.
    func forgetWordTimes()
}

extension Scribe {
    var atOnce: Int { 1 }
    var holdsWordTimes: Bool { false }
    func forgetWordTimes() {}
    /// A quick model is done sooner than it is worth asking.
    func write(_ samples: [Float], language: String?, tidy: Bool, wanted: () -> Bool) throws -> String {
        try write(samples, language: language, tidy: tidy)
    }
}

enum ScribeProblem: Error {
    case missing(String)
    case shape(String)
    case unwanted
}

/// A few things every model needs from Core ML.
enum Tensors {
    static func floats(_ shape: [Int]) throws -> MLMultiArray {
        try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
    }

    static func ints(_ shape: [Int]) throws -> MLMultiArray {
        try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .int32)
    }

    static func zero(_ array: MLMultiArray) {
        array.withUnsafeMutableBytes { bytes, _ in
            if let base = bytes.baseAddress { memset(base, 0, bytes.count) }
        }
    }

    /// An array's numbers in reading order, whatever it is kept as.
    static func numbers(_ array: MLMultiArray) -> [Float] {
        switch array.dataType {
        case .float32:
            return MLShapedArray<Float>(array).scalars
        case .float16:
            return MLShapedArray<Float16>(array).scalars.map { Float($0) }
        case .int32:
            return MLShapedArray<Int32>(array).scalars.map { Float($0) }
        default:
            return (0..<array.count).map { array[$0].floatValue }
        }
    }

    static func model(_ folder: URL, _ name: String, _ units: MLComputeUnits) throws -> MLModel {
        let file = folder.appendingPathComponent(name + ".mlmodelc", isDirectory: true)
        guard FileManager.default.fileExists(atPath: file.path) else { throw ScribeProblem.missing(name) }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        return try MLModel(contentsOf: file, configuration: configuration)
    }

    static func array(_ output: MLFeatureProvider, _ name: String) throws -> MLMultiArray {
        guard let array = output.featureValue(for: name)?.multiArrayValue else { throw ScribeProblem.missing(name) }
        return array
    }
}

/// Where a long piece of sound is cut so that each part fits what a model takes at once: in a pause near the
/// end of each stretch, or failing that at its quietest moment, which is between two words far more often
/// than not.
enum Cuts {
    struct Part {
        var range: Range<Int>
        /// The sound before this part ended in a pause, so this part starts a phrase of its own.
        var afterPause: Bool
    }

    static func parts(_ samples: [Float], longest: Int, rate: Int = 16000) -> [Part] {
        var parts: [Part] = []
        var start = 0
        var afterPause = true
        let span = rate / 5
        let step = rate / 20
        while samples.count - start > longest {
            // Looked for in the last 45 % of the stretch, so that no part is short.
            let from = start + longest * 55 / 100
            let to = start + longest - span - rate / 10
            var whole: Float = 0
            var energies: [Float] = []
            samples.withUnsafeBufferPointer { sound in
                for i in start..<(start + longest) { whole += sound[i] * sound[i] }
                var at = from
                while at <= to {
                    var energy: Float = 0
                    for i in at..<(at + span) { energy += sound[i] * sound[i] }
                    energies.append(energy)
                    at += step
                }
            }
            // A pause is a fifth of a second some 20 dB under the stretch as a whole. The last one is taken:
            // the longer the part, the more the model has to go on.
            let pause = whole / Float(longest) * Float(span) * 0.01
            var pick = energies.lastIndex { $0 <= pause }
            let paused = pick != nil
            if pick == nil { pick = energies.indices.min { energies[$0] < energies[$1] } }
            let end = from + (pick ?? 0) * step + span / 2
            parts.append(Part(range: start..<end, afterPause: afterPause))
            afterPause = paused
            start = end
        }
        parts.append(Part(range: start..<samples.count, afterPause: afterPause))
        return parts
    }

    /// The parts' texts as one. A model starts every part with a capital and ends it with a full stop, which
    /// is wrong where the cut fell in the middle of a phrase.
    static func join(_ texts: [String], _ parts: [Part]) -> String { stitch(texts, parts).whole }

    /// What joining did where one part met the one before it: took away the full stop before it, made its
    /// first letter small.
    struct Mend {
        var stop = false
        var small = false
    }

    /// The same, and what was mended at each part, for whoever keeps the words one by one.
    static func stitch(_ texts: [String], _ parts: [Part]) -> (whole: String, mends: [Mend]) {
        var whole = ""
        var mends: [Mend] = []
        for (text, part) in zip(texts, parts) {
            var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var mend = Mend()
            guard !text.isEmpty else {
                mends.append(mend)
                continue
            }
            if !part.afterPause, !whole.isEmpty {
                if whole.hasSuffix("."), !whole.hasSuffix("..") {
                    whole.removeLast()
                    mend.stop = true
                }
                let first = text.prefix { !$0.isWhitespace }
                let letters = Array(first)
                if letters.count > 1, letters[0].isUppercase, letters[1].isLowercase, first != "I" {
                    text = letters[0].lowercased() + text.dropFirst()
                    mend.small = true
                }
            }
            whole += (whole.isEmpty ? "" : " ") + text
            mends.append(mend)
        }
        return (whole, mends)
    }
}

/// NVIDIA's Parakeet TDT 0.6B v3, as Core ML files: 25 European languages, told apart by the model itself.
///
/// Four models in a row. One turns sound into a picture of it, one reads the picture, and two small ones take
/// turns to say which piece of a word comes next and how far along the sound to move.
final class Parakeet: Scribe {
    /// Fifteen seconds: what the models take at once.
    static let window = 240_000
    /// The number that stands for "nothing here", and for the start of a text.
    static let blank = 8192
    /// How far along the sound each kind of answer moves, in steps of 80 ms.
    static let skips = [0, 1, 2, 3, 4]
    static let hidden = 640
    static let width = 1024
    /// Anything shorter than this is not a word.
    static let shortest = 4800

    private let picture: MLModel
    private let reader: MLModel
    /// The two models that choose the pieces of words, a pair to each stretch being heard. Pairs not in use
    /// wait here, and another is loaded when all are out.
    private var hands: [(predictor: MLModel, joint: MLModel)]
    private let folder: URL
    /// One thread at a time may make the picture, read it, or take a pair.
    private let picturing = NSLock()
    private let reading = NSLock()
    private let lending = NSLock()
    private let pieces: [Int: String]

    /// What the word predictor remembers between one piece of a word and the next.
    private struct Memory {
        var h: MLMultiArray
        var c: MLMultiArray
        var predicted: MLMultiArray?
    }

    init(folder: URL, units: MLComputeUnits = .cpuAndNeuralEngine, encoder: String = "Encoder_v2") throws {
        picture = try Tensors.model(folder, "Preprocessor", .cpuOnly)
        reader = try Tensors.model(folder, encoder, units)
        self.folder = folder
        hands = [(try Tensors.model(folder, "Decoder", .cpuOnly), try Tensors.model(folder, "JointDecisionv3", .cpuOnly))]
        let data = try Data(contentsOf: folder.appendingPathComponent("parakeet_vocab.json"))
        var pieces: [Int: String] = [:]
        if let named = try? JSONDecoder().decode([String: String].self, from: data) {
            for (number, piece) in named { if let number = Int(number) { pieces[number] = piece } }
        } else if let listed = try? JSONDecoder().decode([String].self, from: data) {
            for (number, piece) in listed.enumerated() { pieces[number] = piece }
        }
        guard pieces.count >= Self.blank else { throw ScribeProblem.missing("parakeet_vocab.json") }
        self.pieces = pieces
    }

    func write(_ samples: [Float], language: String?, tidy: Bool) throws -> String {
        guard samples.count >= Self.shortest else { return "" }
        let parts = Cuts.parts(samples, longest: Self.window)
        // Every part is heard afresh: what the predictor remembers of one part leads it astray in the next.
        let texts = try parts.map { text(try hear(samples[$0.range]).map(\.token)) }
        return Cuts.join(texts, parts)
    }

    var longest: Int { Self.window }
    var timesWords: Bool { true }

    /// Choosing the pieces is done on the processor, a moment of the sound at a time: there are cores for
    /// several stretches at once. Debug: DOTSPEAK_AT_ONCE=<n>.
    var atOnce: Int {
        if let asked = App.environment["DOTSPEAK_AT_ONCE"].flatMap({ Int($0) }) { return max(asked, 1) }
        return Nano.streams
    }

    private func borrow() throws -> (predictor: MLModel, joint: MLModel) {
        lending.lock()
        let spare = hands.popLast()
        lending.unlock()
        return try spare ?? (try Tensors.model(folder, "Decoder", .cpuOnly), try Tensors.model(folder, "JointDecisionv3", .cpuOnly))
    }

    private func giveBack(_ pair: (predictor: MLModel, joint: MLModel)) {
        lending.lock()
        if hands.count < Nano.streams { hands.append(pair) }
        lending.unlock()
    }
    /// How much sound one step of the reader stands for.
    static let step = 0.08

    func hear(_ sound: ArraySlice<Float>, language: String?, tidy: Bool, timed: Bool) throws -> Heard {
        let pieces = try hear(sound)
        let whole = text(pieces.map(\.token))
        return Heard(text: whole, words: timed ? words(pieces, length: Double(sound.count) / 16000) : [])
    }

    /// The words and when each was said. A piece that opens a word starts with a space, and the model says of every piece where in the sound it heard it and how far it then moved on.
    private func words(_ heard: [Piece], length: Double) -> [Word] {
        var words: [Word] = []
        for piece in heard {
            guard let letters = pieces[piece.token], !(letters.hasPrefix("<") && letters.hasSuffix(">") && letters.count > 2) else { continue }
            let start = Double(piece.frame) * Self.step
            let end = min(Double(piece.frame + max(piece.skip, 1)) * Self.step, max(length, start))
            // The vocabulary marks the start of a word with a space, or with the mark some write for one.
            let plain = letters.replacingOccurrences(of: "▁", with: " ")
            if plain.hasPrefix(" ") || words.isEmpty {
                words.append(Word(text: plain.trimmingCharacters(in: .whitespaces), start: min(start, length), end: end))
            } else {
                words[words.count - 1].text += plain
                words[words.count - 1].end = max(words[words.count - 1].end, end)
            }
        }
        for at in words.indices { words[at].text = words[at].text.trimmingCharacters(in: .whitespaces) }
        words.removeAll { $0.text.isEmpty }
        // No word runs on into the next one.
        for at in words.indices.dropLast() where words[at].end > words[at + 1].start { words[at].end = max(words[at].start, words[at + 1].start) }
        return words
    }

    /// A piece of a word, the step of the sound it was heard at, and how many steps the model then moved on.
    private struct Piece {
        var token: Int
        var frame: Int
        var skip: Int
    }

    private func text(_ tokens: [Int]) -> String {
        var text = ""
        // The vocabulary also holds marks that are not words, such as <unk> and <|en|>.
        for token in tokens { if let piece = pieces[token], !(piece.hasPrefix("<") && piece.hasSuffix(">") && piece.count > 2) { text += piece } }
        return text.replacingOccurrences(of: "▁", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The pieces of words in one stretch of sound of up to fifteen seconds.
    private func hear(_ sound: ArraySlice<Float>) throws -> [Piece] {
        guard sound.count >= Self.shortest else { return [] }
        var memory = Memory(h: try Tensors.floats([2, 1, Self.hidden]), c: try Tensors.floats([2, 1, Self.hidden]), predicted: nil)
        Tensors.zero(memory.h)
        Tensors.zero(memory.c)
        let audio = try Tensors.floats([1, Self.window])
        Tensors.zero(audio)
        audio.withUnsafeMutableBufferPointer(ofType: Float.self) { to, _ in
            sound.withUnsafeBufferPointer { from in
                to.baseAddress!.update(from: from.baseAddress!, count: min(from.count, Self.window))
            }
        }
        let length = try Tensors.ints([1])
        length[0] = NSNumber(value: min(sound.count, Self.window))
        let seen = try picturing.withLock { try picture.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio_signal": audio, "audio_length": length])) }
        let read = try reading.withLock {
            try reader.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "mel": try Tensors.array(seen, "mel"), "mel_length": try Tensors.array(seen, "mel_length"),
            ]))
        }
        let pair = try borrow()
        defer { giveBack(pair) }
        let predictor = pair.predictor
        let joint = pair.joint
        let encoded = try Tensors.array(read, "encoder")
        let shape = encoded.shape.map(\.intValue)
        guard shape.count == 3, shape[1] == Self.width else { throw ScribeProblem.shape("encoder") }
        let frames = shape[2]
        let valid = min(frames, max(0, try Tensors.array(read, "encoder_length")[0].intValue))
        let values = Tensors.numbers(encoded)

        let step = try Tensors.floats([1, Self.width, 1])
        let target = try Tensors.ints([1, 1])
        let one = try Tensors.ints([1])
        one[0] = 1

        func predict(after token: Int) throws {
            target[0] = NSNumber(value: token)
            let out = try predictor.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "targets": target, "target_length": one, "h_in": memory.h, "c_in": memory.c,
            ]))
            memory.h = try Tensors.array(out, "h_out")
            memory.c = try Tensors.array(out, "c_out")
            memory.predicted = try Tensors.array(out, "decoder")
        }
        try predict(after: Self.blank)

        var tokens: [Piece] = []
        var at = 0
        var lastFrame = -1
        var here = 0
        while at < valid {
            step.withUnsafeMutableBufferPointer(ofType: Float.self) { to, _ in
                for channel in 0..<Self.width { to[channel] = values[channel * frames + at] }
            }
            let out = try joint.prediction(from: MLDictionaryFeatureProvider(dictionary: ["encoder_step": step, "decoder_step": memory.predicted!]))
            let token = try Tensors.array(out, "token_id")[0].intValue
            let kind = try Tensors.array(out, "duration")[0].intValue
            var skip = Self.skips.indices.contains(kind) ? Self.skips[kind] : 1
            if token == Self.blank || token < 0 || token > Self.blank {
                // Nothing here: on along the sound, by one step at the least.
                if skip == 0 { skip = 1 }
            } else {
                tokens.append(Piece(token: token, frame: at, skip: skip))
                try predict(after: token)
                if at == lastFrame {
                    here += 1
                } else {
                    lastFrame = at
                    here = 1
                }
                // A model stuck on one moment is moved along.
                if skip == 0, here >= 10 { skip = 1 }
            }
            at += skip
        }
        return tokens
    }
}
