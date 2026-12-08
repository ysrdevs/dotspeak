import CoreML
import Foundation

/// Cohere's Transcribe 2 and Transcribe 2 Nano, as Core ML files made for Dotspeak (Scripts/convert says how):
/// 14 languages. The two are built alike and differ only in size, so one class reads either folder.
///
/// Three models in a row. One turns sound into a picture of it, one reads the picture, and one writes the
/// text a piece of a word at a time, each piece chosen in the light of those before it.
final class Nano: Scribe {
    /// The reader is quickest on the graphics processor. The writer, with its 8-bit weights, is not.
    static let fastest = MLComputeUnits.cpuAndGPU
    /// Thirty-five seconds: what the models take at once.
    static let window = 560_000
    /// Anything shorter than this is not a word, and the model would make one up.
    static let shortest = 4800
    /// How every text begins, before the two marks that say how to write and in which language.
    static let opening = [13764, 7, 4, 5]
    static let asSaid = 221
    static let tidied = 222
    static let anyLanguage = 21
    static let end = 3
    /// The most pieces a text may have, the opening included.
    static let most = 512
    /// How loud the noise put under the sound is.
    static let dither: Float = 1e-5
    static let languages = [
        "ar": 28, "de": 76, "el": 77, "en": 62, "es": 169, "fr": 69, "it": 97, "ja": 98, "ko": 110, "nl": 60, "pl": 148, "pt": 149, "vi": 194, "zh": 50,
    ]

    private let picture: MLModel
    private let reader: MLModel
    private let writer: MLModel
    /// Each piece of a word as the bytes it stands for.
    private let pieces: [[UInt8]]

    init(folder: URL, units: MLComputeUnits) throws {
        picture = try Tensors.model(folder, "Frontend", .cpuOnly)
        reader = try Tensors.model(folder, "Encoder8", units)
        writer = try Tensors.model(folder, "Decoder8", .cpuOnly)
        let listed = try JSONDecoder().decode([String].self, from: Data(contentsOf: folder.appendingPathComponent("vocab.json")))
        guard listed.count > 510 else { throw ScribeProblem.missing("vocab.json") }
        pieces = listed.enumerated().map { number, piece in
            // The first 255 are marks and not words; the next 256 are the single bytes.
            if number < 255 { return [] }
            if number < 511 { return [UInt8(number - 255)] }
            return Array(piece.replacingOccurrences(of: "▁", with: " ").utf8)
        }
    }

    func write(_ samples: [Float], language: String?, tidy: Bool) throws -> String {
        guard samples.count >= Self.shortest else { return "" }
        let code = language.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        let opening = Self.opening + [tidy ? Self.tidied : Self.asSaid, code.flatMap { Self.languages[$0] } ?? Self.anyLanguage]
        let parts = Cuts.parts(samples, longest: Self.window)
        let texts = try parts.map { try hear(samples[$0.range], opening: opening) }
        // Chinese and Japanese are written with no spaces between the parts.
        let letters = texts.joined().unicodeScalars.filter { $0.properties.isAlphabetic }
        let unspaced = letters.filter { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }.count * 2 > letters.count
        return unspaced ? texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined() : Cuts.join(texts, parts)
    }

    /// The text of one stretch of sound of up to thirty-five seconds.
    private func hear(_ sound: ArraySlice<Float>, opening: [Int]) throws -> String {
        guard sound.count >= Self.shortest else { return "" }
        let audio = try Tensors.floats([1, Self.window])
        Tensors.zero(audio)
        let count = min(sound.count, Self.window)
        audio.withUnsafeMutableBufferPointer(ofType: Float.self) { to, _ in
            sound.withUnsafeBufferPointer { from in
                to.baseAddress!.update(from: from.baseAddress!, count: count)
            }
            // A breath of noise under the sound, as the model was taught with: without it, a stretch of
            // perfect silence makes it write words that were never said. The noise is the same for the same
            // length of sound, so the same sound always gives the same text.
            var state = UInt64(count) &+ 0x9E3779B97F4A7C15
            func unit() -> Float {
                state = state &+ 0x9E3779B97F4A7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
                z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
                z ^= z >> 31
                return (Float(z >> 40) + 0.5) / Float(1 << 24)
            }
            var at = 0
            while at < count {
                let radius = (-2 * log(unit())).squareRoot() * Self.dither
                let angle = 2 * Float.pi * unit()
                to[at] += radius * cos(angle)
                if at + 1 < count { to[at + 1] += radius * sin(angle) }
                at += 2
            }
        }
        let length = try Tensors.ints([1])
        length[0] = NSNumber(value: count)
        let seen = try picture.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": audio, "audio_length": length]))
        let read = try reader.prediction(from: seen)
        guard let keys = read.featureValue(for: "cross_k"), let values = read.featureValue(for: "cross_v"), let mask = read.featureValue(for: "cross_mask") else {
            throw ScribeProblem.missing("cross_k")
        }

        // What the writer remembers of the pieces so far is kept by Core ML between one step and the next.
        let memory = writer.makeState()
        let token = try Tensors.ints([1, 1])
        let position = try Tensors.ints([1])
        var tokens = opening
        var at = 0
        while tokens.count < Self.most {
            token[0] = NSNumber(value: tokens[at])
            position[0] = NSNumber(value: at)
            let out = try writer.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "token": token, "position": position, "cross_k": keys, "cross_v": values, "cross_mask": mask,
            ]), using: memory)
            at += 1
            // The opening is only handed over: what the writer says in answer is not wanted yet.
            if at < tokens.count { continue }
            let next = try Tensors.array(out, "next_token")[0].intValue
            if next == Self.end { break }
            tokens.append(next)
        }

        var bytes: [UInt8] = []
        for token in tokens.dropFirst(opening.count) where pieces.indices.contains(token) { bytes += pieces[token] }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
