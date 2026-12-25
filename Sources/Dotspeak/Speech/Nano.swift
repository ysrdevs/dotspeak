import CoreML
import Foundation

/// Cohere's Transcribe 2 and Transcribe 2 Nano, as Core ML files made for Dotspeak (Scripts/convert says how):
/// 14 languages. The two are built alike and differ only in size, so one class reads either folder.
///
/// Three models in a row. One turns sound into a picture of it, one reads the picture, and one writes the
/// text a piece of a word at a time, each piece chosen in the light of those before it.
final class Nano: Scribe {
    /// The reader is quickest on the graphics processor. The writer, with its 8-bit weights, is not.
    /// Debug: DOTSPEAK_UNITS=cpu, gpu, chip or all picks where the model reads the sound.
    static let fastest: MLComputeUnits = {
        switch App.environment["DOTSPEAK_UNITS"] {
        case "cpu": return .cpuOnly
        case "chip": return .cpuAndNeuralEngine
        case "all": return .all
        default: return .cpuAndGPU
        }
    }()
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
    /// Writers not in use. Each stretch being written has one to itself; another is loaded when all are out.
    private var writers: [MLModel]
    /// One thread at a time may make the picture, read it, or take a writer.
    private let picturing = NSLock()
    private let reading = NSLock()
    private let lending = NSLock()
    private let clocking = NSLock()
    /// Each piece of a word as the bytes it stands for.
    private let pieces: [[UInt8]]
    private let folder: URL
    /// What times the words: loaded the first time the times are asked for, if its files are here.
    private var clock: WordClock?
    private var clockFailed = false

    init(folder: URL, units: MLComputeUnits) throws {
        self.folder = folder
        picture = try Tensors.model(folder, "Frontend", .cpuOnly)
        reader = try Tensors.model(folder, "Encoder8", units)
        writers = [try Tensors.model(folder, "Decoder8", .cpuOnly)]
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
        try write(samples, language: language, tidy: tidy, wanted: { true })
    }

    func write(_ samples: [Float], language: String?, tidy: Bool, wanted: () -> Bool) throws -> String {
        guard samples.count >= Self.shortest else { return "" }
        let opening = opening(language: language, tidy: tidy)
        let parts = Cuts.parts(samples, longest: Self.window)
        let texts = try parts.map { try hear(samples[$0.range], opening: opening, wanted: wanted).text }
        // Chinese and Japanese are written with no spaces between the parts.
        return Self.unspaced(texts.joined()) ? texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined() : Cuts.join(texts, parts)
    }

    var longest: Int { Self.window }

    /// The writing is most of the work, and is done on the processor a piece of a word at a time: a Mac has
    /// cores for several stretches at once. Debug: DOTSPEAK_AT_ONCE=<n>.
    var atOnce: Int {
        if let asked = App.environment["DOTSPEAK_AT_ONCE"].flatMap({ Int($0) }) { return max(asked, 1) }
        return Self.streams
    }

    static let streams: Int = {
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        // The fast cores: the slow ones would hold a stretch back.
        if sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) != 0 || cores < 1 { cores = Int32(ProcessInfo.processInfo.activeProcessorCount / 2) }
        // Half of them, and six at the most: more than that gains nothing, each stretch being slower for the company.
        return min(max(Int(cores) / 2, 1), 6)
    }()

    private func borrow() throws -> MLModel {
        lending.lock()
        let spare = writers.popLast()
        lending.unlock()
        return try spare ?? Tensors.model(folder, "Decoder8", .cpuOnly)
    }

    private func giveBack(_ writer: MLModel) {
        lending.lock()
        if writers.count < Self.streams { writers.append(writer) }
        lending.unlock()
    }
    var timesWords: Bool { WordClock.place(for: folder) != nil }

    /// Whether the files that time a model's words are on this Mac.
    static func canTime(_ folder: URL) -> Bool { WordClock.place(for: folder) != nil }

    var holdsWordTimes: Bool {
        clocking.lock()
        defer { clocking.unlock() }
        return clock != nil
    }

    /// Only the local server asks for the times, so this is called when it is switched off. A stretch being
    /// timed keeps what it was given until it is done.
    func forgetWordTimes() {
        clocking.lock()
        clock = nil
        clockFailed = false
        clocking.unlock()
    }

    func hear(_ sound: ArraySlice<Float>, language: String?, tidy: Bool, timed: Bool) throws -> Heard {
        var mine: WordClock?
        if timed {
            clocking.lock()
            defer { clocking.unlock() }
            // Looked for each time: the files may have come, or gone, since the model was loaded.
            if let place = WordClock.place(for: folder) {
                if clock == nil, !clockFailed {
                    clock = try? WordClock(folder: place, spelling: folder)
                    clockFailed = clock == nil
                }
            } else {
                clock = nil
                clockFailed = false
            }
            mine = clock
        }
        let known = Self.code(language).flatMap { Self.languages[$0] == nil ? nil : $0 }
        return try hear(sound, opening: opening(language: language, tidy: tidy), clock: mine, language: known)
    }

    /// A language as two letters.
    private static func code(_ language: String?) -> String? {
        language.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
    }

    /// The marks every text begins with: how to write, and in which language.
    private func opening(language: String?, tidy: Bool) -> [Int] {
        Self.opening + [tidy ? Self.tidied : Self.asSaid, Self.code(language).flatMap { Self.languages[$0] } ?? Self.anyLanguage]
    }

    /// Whether a text is written with no spaces between its words, as Chinese and Japanese are.
    static func unspaced(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }
        return letters.filter { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }.count * 2 > letters.count
    }

    /// The text of one stretch of sound of up to thirty-five seconds, and with a clock, when each word was said.
    private func hear(_ sound: ArraySlice<Float>, opening: [Int], clock: WordClock? = nil, language: String? = nil, wanted: () -> Bool = { true }) throws -> Heard {
        guard sound.count >= Self.shortest else { return Heard(text: "") }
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
        let seen = try picturing.withLock { try picture.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": audio, "audio_length": length])) }
        let read = try reading.withLock { try reader.prediction(from: seen) }
        guard let keys = read.featureValue(for: "cross_k"), let values = read.featureValue(for: "cross_v"), let mask = read.featureValue(for: "cross_mask") else {
            throw ScribeProblem.missing("cross_k")
        }

        // What the writer remembers of the pieces so far is kept by Core ML between one step and the next.
        let writer = try borrow()
        defer { giveBack(writer) }
        let memory = writer.makeState()
        let token = try Tensors.ints([1, 1])
        let position = try Tensors.ints([1])
        var tokens = opening
        var at = 0
        while tokens.count < Self.most {
            guard wanted() else { throw ScribeProblem.unwanted }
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
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // The clock looks at the same picture of the sound. Where it cannot place the words, the text stands
        // without them.
        let words = try? clock?.words(of: text, language: language, seen: seen, samples: count)
        return Heard(text: text, words: words ?? [])
    }
}
