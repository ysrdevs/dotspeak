import AVFoundation
import Foundation

/// One word and when it was said, in seconds from the start of the sound.
struct Word: Equatable {
    var text: String
    var start: Double
    var end: Double
}

/// Kept in a file as three values in a row, to the hundredth of a second: a long recording has thousands.
extension Word: Codable {
    init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        text = try row.decode(String.self)
        start = try row.decode(Double.self)
        end = try row.decode(Double.self)
    }

    func encode(to encoder: Encoder) throws {
        var row = encoder.unkeyedContainer()
        try row.encode(text)
        try row.encode((start * 100).rounded() / 100)
        try row.encode((end * 100).rounded() / 100)
    }
}

/// What one stretch of sound was heard as. The words are there only when they were asked for and the model
/// can time them.
struct Heard {
    var text: String
    var words: [Word] = []
}

/// A run of words that belong together: a sentence, or a line of a subtitle.
struct Passage: Equatable, Codable {
    var start: Double
    var end: Double
    var text: String
}

/// A whole recording written down.
struct Transcript {
    var text: String
    /// Empty when the words were not asked for, or the model cannot time them.
    var words: [Word]
    var passages: [Passage]
    /// How long the sound is, in seconds.
    var duration: Double
    var engine: Engine
    /// The language asked for, if one was.
    var language: String?
}

enum TranscriptProblem: Error, Equatable {
    /// The model's files are not on this Mac, or could not be loaded.
    case noModel
    case stopped
}

/// Writes down a recording of any length. It goes to the model a stretch at a time, so a dictation that ends
/// meanwhile waits for one stretch at the most and not for the whole recording.
enum Transcriber {
    static let rate = 16000
    /// A stretch quieter than this has nobody speaking in it, and a model handed one makes words up.
    static let silence: Float = 1e-4

    /// Sound that is all in memory already.
    static func write(_ samples: [Float], with engine: Engine, language: String?, tidy: Bool, timed: Bool, inTurn: Bool = false,
                      stopped: @escaping @Sendable () -> Bool = { false },
                      progress: (@Sendable (Double) -> Void)? = nil) async throws -> Transcript {
        try await write(Tape(samples), with: engine, language: language, tidy: tidy, timed: timed, inTurn: inTurn, stopped: stopped, progress: progress)
    }

    /// The sound is read as it is written: no more of it is in memory than the stretches the model is hearing
    /// and the one that comes next. `progress` is told how much of the recording has been written, from 0 to
    /// 1, as it goes. What is wrong with the file is thrown as the tape throws it, before what is wrong with
    /// the model. `inTurn` is for recordings that can come by the dozen: their stretches take turns at the
    /// model with one another's.
    static func write(_ tape: Tape, with engine: Engine, language: String?, tidy: Bool, timed: Bool, inTurn: Bool = false,
                      stopped: @escaping @Sendable () -> Bool = { false },
                      progress: (@Sendable (Double) -> Void)? = nil) async throws -> Transcript {
        guard let scribe = await Scribes.shared.scribe(for: engine) else {
            try await Sound.aside { while try tape.next() != nil {} }
            throw TranscriptProblem.noModel
        }
        let facts = (longest: scribe.longest, timesWords: scribe.timesWords, atOnce: scribe.atOnce)
        let stretches = Stretches(tape, longest: facts.longest)
        let ears = Ears(scribe)
        let share = Share(of: tape.expected, tell: progress)
        var parts: [Cuts.Part] = []
        var heard: [Heard?] = []
        var failed = false

        try await withThrowingTaskGroup(of: (Int, Heard?).self) { group in
            var busy = 0
            func take(_ index: Int, _ one: Heard?) {
                busy -= 1
                heard[index] = one
                if one == nil { failed = true }
            }
            // The next stretch is read while the model is busy with those before it.
            while let (sound, part) = try await Sound.aside({ try stretches.next() }) {
                let index = parts.count
                parts.append(part)
                heard.append(nil)
                share.read(sound.count)
                // A stretch with nobody speaking in it needs no model.
                var power: Float = 0
                for sample in sound { power += sample * sample }
                if sound.isEmpty || (power / Float(sound.count)).squareRoot() < silence {
                    heard[index] = Heard(text: "")
                    share.wrote(sound.count)
                    continue
                }
                if busy >= max(facts.atOnce, 1), let (done, one) = try await group.next() { take(done, one) }
                // The model failed: only whether the file is whole is still wanted.
                if failed { continue }
                // Several stretches at a time, each on a thread of its own. A new one is begun only when no
                // dictation is waiting to be written: the model is the same one, and a dictation comes first.
                await Scribes.shared.turn()
                if stopped() { throw TranscriptProblem.stopped }
                busy += 1
                group.addTask {
                    // A model that hears one at a time is asked through the queue, and never hears a dictation meanwhile.
                    func hear() async -> Heard? {
                        facts.atOnce > 1 ? await ears.hear(sound[...], language: language, tidy: tidy, timed: timed)
                            : await Scribes.shared.hear(sound, with: engine, language: language, tidy: tidy, timed: timed)
                    }
                    let one = inTurn ? try? await Ears.turns.take(stopped: stopped, hear) : await hear()
                    if one != nil { share.wrote(sound.count) }
                    return (index, one)
                }
            }
            share.readAll()
            for try await (index, one) in group { take(index, one) }
        }
        if stopped() { throw TranscriptProblem.stopped }
        if failed { throw TranscriptProblem.noModel }
        let duration = Double(parts.last?.range.upperBound ?? 0) / Double(rate)
        return join(heard.map { $0 ?? Heard(text: "") }, parts, duration: duration, engine: engine, language: language, timed: timed && facts.timesWords)
    }

    /// How much of a recording is written, told from whichever thread wrote the last of it. How long the
    /// recording is only the file says until it has all been read, and a file can say nothing, or be wrong:
    /// what is told never goes back, and is 1 only when all is written.
    private final class Share: @unchecked Sendable {
        private let lock = NSLock()
        private let tell: (@Sendable (Double) -> Void)?
        private let expected: Int?
        private var reached = 0
        private var written = 0
        private var whole = false
        private var last = 0.0

        init(of expected: Int?, tell: (@Sendable (Double) -> Void)?) {
            self.expected = expected
            self.tell = tell
            tell?(0)
        }

        func read(_ count: Int) { lock.withLock { reached += count } }
        func readAll() { lock.withLock { whole = true; say() } }
        func wrote(_ count: Int) { lock.withLock { written += count; say() } }

        private func say() {
            var now = 0.0
            if whole {
                now = Double(written) / Double(max(reached, 1))
            } else if let expected {
                now = min(Double(written) / Double(max(expected, reached)), 0.99)
            }
            guard now > last else { return }
            last = now
            tell?(now)
        }
    }

    /// A model that hears several stretches at once, each on a thread that may wait while it works.
    private final class Ears: @unchecked Sendable {
        /// Twice as many as one recording has at once: with fewer, many recordings take longer. But each holds
        /// up a thread, of which macOS gives five to a core: with all of them held up the model gets none for
        /// its own work, and none ends.
        static let turns = Turns(Nano.streams * 2)

        private let scribe: Scribe
        private let threads = DispatchQueue(label: "com.ysr.dotspeak.ears", qos: .userInitiated, attributes: .concurrent)

        init(_ scribe: Scribe) { self.scribe = scribe }

        func hear(_ sound: ArraySlice<Float>, language: String?, tidy: Bool, timed: Bool) async -> Heard? {
            await withCheckedContinuation { answer in
                threads.async { answer.resume(returning: try? self.scribe.hear(sound, language: language, tidy: tidy, timed: timed)) }
            }
        }
    }

    /// The stretches as one text, with every word's time counted from the start of the recording.
    static func join(_ heard: [Heard], _ parts: [Cuts.Part], duration: Double, engine: Engine, language: String?, timed: Bool) -> Transcript {
        let texts = heard.map(\.text)
        let unspaced = Nano.unspaced(texts.joined())
        let stitched = Cuts.stitch(texts, parts)
        let text = unspaced ? texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined() : stitched.whole

        var words: [Word] = []
        // Where each stretch's words end in the list, for the passages of a model that times nothing.
        for (index, part) in parts.enumerated() {
            let offset = Double(part.range.lowerBound) / Double(rate)
            var mine = heard[index].words.map { Word(text: $0.text, start: $0.start + offset, end: $0.end + offset) }
            let own = texts[index].trimmingCharacters(in: .whitespacesAndNewlines)
            let ownUnspaced = Nano.unspaced(own)
            if timed, mine.isEmpty, !own.isEmpty {
                // A stretch whose words could not be placed in its sound: they share out its time by their length.
                mine = guessed(own, from: offset, to: Double(part.range.upperBound) / Double(rate), spaced: !ownUnspaced)
            }
            if unspaced != ownUnspaced, !mine.isEmpty {
                // A stretch in another kind of writing than the whole: its words are made to join as the rest do.
                mine = unspaced ? mine.map { Word(text: " " + $0.text, start: $0.start, end: $0.end) } : WordClock.gathered(mine)
            }
            if !unspaced, !mine.isEmpty {
                // What was mended in the text where two stretches meet is mended in the words too.
                let mend = stitched.mends[index]
                if mend.stop, let last = words.indices.last, words[last].text.hasSuffix(".") { words[last].text.removeLast() }
                if mend.small, let first = mine[0].text.first { mine[0].text = first.lowercased() + mine[0].text.dropFirst() }
            }
            words += mine
        }
        words.removeAll { $0.text.isEmpty }

        let passages: [Passage]
        if timed, !words.isEmpty {
            passages = Passages.sentences(words, spaced: !unspaced)
        } else {
            // Without the words' times, each stretch's sentences share out its time by their length.
            words = []
            var all: [Passage] = []
            let mended = unspaced ? texts : mendedTexts(texts, stitched.mends)
            for (index, part) in parts.enumerated() {
                let start = Double(part.range.lowerBound) / Double(rate)
                let end = Double(part.range.upperBound) / Double(rate)
                all += Passages.spread(mended[index], from: start, to: end)
            }
            passages = all
        }
        return Transcript(text: text, words: timed ? words : [], passages: passages, duration: duration, engine: engine, language: language)
    }

    /// A text's words sharing out a stretch of time by how long each is. Text with no spaces goes a letter
    /// at a time, a mark with the letter before it.
    static func guessed(_ text: String, from: Double, to: Double, spaced: Bool) -> [Word] {
        var pieces: [String] = []
        if spaced {
            pieces = text.split(whereSeparator: \.isWhitespace).map(String.init)
        } else {
            for letter in text {
                if !pieces.isEmpty, !letter.isLetter, !letter.isNumber { pieces[pieces.count - 1].append(letter) } else { pieces.append(String(letter)) }
            }
        }
        let total = max(pieces.reduce(0) { $0 + $1.count }, 1)
        var words: [Word] = []
        var at = from
        for piece in pieces {
            let length = (to - from) * Double(piece.count) / Double(total)
            words.append(Word(text: piece, start: (at * 100).rounded() / 100, end: ((at + length) * 100).rounded() / 100))
            at += length
        }
        return words
    }

    /// Each stretch's text as it stands in the whole.
    private static func mendedTexts(_ texts: [String], _ mends: [Cuts.Mend]) -> [String] {
        var mended = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var last: Int?
        for index in mended.indices where !mended[index].isEmpty {
            if mends[index].stop, let last, mended[last].hasSuffix(".") { mended[last].removeLast() }
            if mends[index].small, let first = mended[index].first { mended[index] = first.lowercased() + mended[index].dropFirst() }
            last = index
        }
        return mended
    }
}

/// Words gathered into sentences, and into lines short enough to read as subtitles.
enum Passages {
    static let enders: Set<Character> = [".", "?", "!", "。", "？", "！", "…"]

    private static func ends(_ word: String) -> Bool {
        var word = Substring(word)
        while let last = word.last, "\"'”’)]»".contains(last) { word = word.dropLast() }
        return word.last.map { enders.contains($0) } ?? false
    }

    /// Sentences: a passage ends at a full stop, at a pause, or when it has grown long.
    static func sentences(_ words: [Word], spaced: Bool) -> [Passage] {
        gather(words, spaced: spaced, letters: 240, seconds: 30, pause: 1.5, softLetters: 0)
    }

    /// Lines for subtitles: two lines of text at the most, on screen for a few seconds.
    static func captions(_ words: [Word], spaced: Bool) -> [Passage] {
        gather(words, spaced: spaced, letters: spaced ? 84 : 40, seconds: 6, pause: 0.7, softLetters: spaced ? 42 : 20)
    }

    private static func gather(_ words: [Word], spaced: Bool, letters: Int, seconds: Double, pause: Double, softLetters: Int) -> [Passage] {
        var passages: [Passage] = []
        var text = ""
        var start = 0.0
        var end = 0.0
        func close() {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { passages.append(Passage(start: start, end: max(end, start), text: trimmed)) }
            text = ""
        }
        for (index, word) in words.enumerated() {
            let piece = spaced && !text.isEmpty ? " " + word.text : word.text
            if !text.isEmpty, text.count + piece.count > letters || word.end - start > seconds || word.start - end > pause { close() }
            if text.isEmpty { start = word.start }
            text += text.isEmpty ? word.text : piece
            end = word.end
            let commas = softLetters > 0 && text.count >= softLetters && (word.text.last.map { ",;:，、；：".contains($0) } ?? false)
            if ends(word.text) || commas || index == words.count - 1 { close() }
        }
        return passages
    }

    /// A text's sentences sharing out a stretch of time by how long each is.
    static func spread(_ text: String, from: Double, to: Double) -> [Passage] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        var sentences: [String] = []
        var now = ""
        for letter in text {
            now.append(letter)
            if enders.contains(letter) {
                sentences.append(now)
                now = ""
            }
        }
        if !now.trimmingCharacters(in: .whitespaces).isEmpty { sentences.append(now) }
        // A closing quote or a second mark belongs to the sentence before it.
        var whole: [String] = []
        for sentence in sentences {
            let trimmed = sentence.trimmingCharacters(in: .whitespaces)
            if trimmed.count <= 2, !whole.isEmpty, !trimmed.contains(where: \.isLetter), !trimmed.contains(where: \.isNumber) {
                whole[whole.count - 1] += trimmed
            } else if !trimmed.isEmpty {
                whole.append(trimmed)
            }
        }
        let total = max(whole.reduce(0) { $0 + $1.count }, 1)
        var passages: [Passage] = []
        var at = from
        for sentence in whole {
            let length = (to - from) * Double(sentence.count) / Double(total)
            passages.append(Passage(start: at, end: at + length, text: sentence))
            at += length
        }
        return passages
    }
}

/// A transcript as the files subtitles are kept in.
enum Subtitles {
    private static func stamp(_ seconds: Double, comma: Bool) -> String {
        let thousandths = Int((max(seconds, 0) * 1000).rounded())
        let (hours, rest) = thousandths.quotientAndRemainder(dividingBy: 3_600_000)
        let (minutes, last) = rest.quotientAndRemainder(dividingBy: 60000)
        return String(format: "%02d:%02d:%02d%@%03d", hours, minutes, last / 1000, comma ? "," : ".", last % 1000)
    }

    /// The lines to show: made from the words when they are timed, and the sentences as they are otherwise.
    static func lines(_ transcript: Transcript) -> [Passage] {
        var lines = transcript.words.isEmpty ? transcript.passages : Passages.captions(transcript.words, spaced: !Nano.unspaced(transcript.text))
        // No line leaves the screen before it could be read, and none stays on into the next.
        for index in lines.indices {
            let next = index + 1 < lines.count ? lines[index + 1].start : transcript.duration
            if lines[index].end - lines[index].start < 0.6 { lines[index].end = min(lines[index].start + 0.6, max(next, lines[index].end)) }
        }
        return lines
    }

    static func srt(_ transcript: Transcript) -> String { srt(lines(transcript)) }

    /// Lines that were made before, as the file.
    static func srt(_ lines: [Passage]) -> String {
        lines.enumerated().map { index, line in
            "\(index + 1)\n\(stamp(line.start, comma: true)) --> \(stamp(line.end, comma: true))\n\(line.text)\n"
        }.joined(separator: "\n")
    }

    static func vtt(_ transcript: Transcript) -> String { vtt(lines(transcript)) }

    static func vtt(_ lines: [Passage]) -> String {
        "WEBVTT\n\n" + lines.map { line in
            "\(stamp(line.start, comma: false)) --> \(stamp(line.end, comma: false))\n\(line.text)\n"
        }.joined(separator: "\n")
    }

    /// A line for every word, for subtitles that show one word at a time. Each stays until the next begins
    /// when the two are close, so that the screen does not flicker between them.
    static func each(_ words: [Word]) -> [Passage] {
        var lines: [Passage] = []
        for (index, word) in words.enumerated() {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            var end = max(word.end, word.start + 0.12)
            if let next = words[(index + 1)...].first(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
                if next.start - word.end < 0.3 || end > next.start { end = max(next.start, word.start) }
            }
            lines.append(Passage(start: word.start, end: end, text: text))
        }
        return lines
    }
}

/// Lets a few do something at a time. The others wait in the order they came, and hold no thread meanwhile.
final class Turns: @unchecked Sendable {
    private struct Waiter {
        var stopped: () -> Bool
        var answer: CheckedContinuation<Bool, Never>
    }

    private let queue = DispatchQueue(label: "com.ysr.dotspeak.turns")
    private var free: Int
    private var waiting: [Waiter] = []
    private var looking = false

    init(_ most: Int) { free = most }

    /// Does the work when its turn comes. The turn is given back however the work ends. Whoever is stopped
    /// while waiting leaves the line without having had one.
    func take<T>(stopped: @escaping () -> Bool, _ work: () async throws -> T) async throws -> T {
        guard await wait(stopped) else { throw TranscriptProblem.stopped }
        defer { queue.async { self.next() } }
        return try await work()
    }

    private func wait(_ stopped: @escaping () -> Bool) async -> Bool {
        await withCheckedContinuation { answer in
            queue.async { [self] in
                if free > 0 {
                    free -= 1
                    answer.resume(returning: true)
                    return
                }
                waiting.append(Waiter(stopped: stopped, answer: answer))
                if !looking { look() }
            }
        }
    }

    private func next() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().answer.resume(returning: true) }
    }

    /// Nobody says when they stop, they have to be asked: while anyone waits, all are, now and then.
    private func look() {
        looking = true
        queue.asyncAfter(deadline: .now() + 0.05) { [self] in
            var staying: [Waiter] = []
            for one in waiting {
                if one.stopped() { one.answer.resume(returning: false) } else { staying.append(one) }
            }
            waiting = staying
            looking = false
            if !waiting.isEmpty { look() }
        }
    }
}

/// Sound that is read a piece at a time, as it is wanted: one channel at 16 kHz.
struct Tape {
    /// How many samples there will be, as far as that is known before they are read. It can be wrong.
    var expected: Int?
    /// The next piece, of any length, and nil after the last. Throws when the sound breaks off or is stopped.
    var next: () throws -> [Float]?

    init(expected: Int?, next: @escaping () throws -> [Float]?) {
        self.expected = expected
        self.next = next
    }

    init(_ samples: [Float]) {
        var rest: [Float]? = samples
        self.init(expected: samples.count) {
            defer { rest = nil }
            return rest
        }
    }
}

/// Sound cut into stretches while it is still being read, at the places where the whole of it would be cut.
final class Stretches {
    private let tape: Tape
    private let longest: Int
    private var sound: [Float] = []
    /// Where `sound` begins in the whole.
    private var start = 0
    private var afterPause = true
    private var ended = false
    /// Stretches of `sound` that are cut and not handed out yet.
    private var cut: ArraySlice<Cuts.Part> = []

    init(_ tape: Tape, longest: Int) {
        self.tape = tape
        self.longest = longest
    }

    /// The next stretch and its place in the whole. Nil after the last.
    func next() throws -> (sound: [Float], part: Cuts.Part)? {
        if cut.isEmpty {
            guard !ended else { return nil }
            while sound.count <= longest {
                guard let piece = try tape.next() else {
                    ended = true
                    break
                }
                sound += piece
            }
            // Where a stretch ends depends on nothing that comes after it. So every cut there is now stays,
            // and only what follows the last one can still grow.
            var parts = Cuts.parts(sound, longest: longest)
            parts[0].afterPause = afterPause
            if !ended { afterPause = parts.removeLast().afterPause }
            cut = parts[...]
        }
        let part = cut.removeFirst()
        let piece = Array(sound[part.range])
        let place = (start + part.range.lowerBound)..<(start + part.range.upperBound)
        if cut.isEmpty {
            sound.removeFirst(part.range.upperBound)
            start = place.upperBound
        }
        return (piece, Cuts.Part(range: place, afterPause: part.afterPause))
    }
}

/// A sound file, or the sound of a film, as one channel of plain numbers at 16 kHz: what the models take.
enum Sound {
    enum Problem: Error, Equatable {
        /// Not a file macOS can read sound from.
        case unreadable
        /// A file with no sound in it.
        case silent
        /// Longer than the app will take at once.
        case tooLong
    }

    /// Four hours.
    static let longest = 4.0 * 3600

    /// Of the files that other programs send, a few are open at a time, each until it is written: that bounds
    /// what is in memory of them. A few more than there are stretches written at once, so that short ones keep
    /// the model busy too. Whoever has a turn here may wait for one at the model, and never the other way round.
    static let turns = Turns(Nano.streams * 2 + 4)

    private static let threads = DispatchQueue(label: "com.ysr.dotspeak.reading", qos: .userInitiated, attributes: .concurrent, autoreleaseFrequency: .workItem)

    /// Does what holds a thread up on one that is not Swift's. Swift has one thread to a core, and with all of
    /// them held up macOS starts none for its own slow work either, which reading a file is waiting for.
    static func aside<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { answer in
            threads.async { answer.resume(with: Result { try work() }) }
        }
    }

    /// The whole of a file at once.
    static func samples(of url: URL, stopped: @escaping () -> Bool = { false }) async throws -> [Float] {
        let tape = try await open(url, stopped: stopped)
        return try await aside {
            var samples: [Float] = []
            while let piece = try tape.next() { samples += piece }
            return samples
        }
    }

    /// A file ready to be read. What is no sound file, has no sound in it or says that it is too long is
    /// found out here. One that breaks off, or is longer than it says, only when that place is reached.
    static func open(_ url: URL, stopped: @escaping () -> Bool = { false }) async throws -> Tape {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { throw Problem.unreadable }
        let length = (try? await asset.load(.duration).seconds).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if let length, length > longest { throw Problem.tooLong }
        return try await aside { try start(asset, track, expected: length.map { Int($0 * Double(Transcriber.rate)) }, stopped: stopped) }
    }

    private static func start(_ asset: AVAsset, _ track: AVAssetTrack, expected: Int?, stopped: @escaping () -> Bool) throws -> Tape {
        guard let reader = try? AVAssetReader(asset: asset) else { throw Problem.unreadable }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Transcriber.rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Problem.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw Problem.unreadable }
        let most = Int(longest) * Transcriber.rate
        var count = 0
        func next() throws -> [Float]? {
            while !stopped(), let buffer = autoreleasepool(invoking: { output.copyNextSampleBuffer() }) {
                guard let piece = numbers(buffer) else { continue }
                count += piece.count
                if count > most {
                    reader.cancelReading()
                    throw Problem.tooLong
                }
                return piece
            }
            if stopped() {
                reader.cancelReading()
                throw TranscriptProblem.stopped
            }
            guard reader.status == .completed else { throw Problem.unreadable }
            return nil
        }
        var first = try next()
        guard first != nil else { throw Problem.silent }
        return Tape(expected: expected) {
            guard let piece = first else { return try next() }
            first = nil
            return piece
        }
    }

    private static func numbers(_ buffer: CMSampleBuffer) -> [Float]? {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return nil }
        let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
        guard count > 0 else { return nil }
        var status = kCMBlockBufferNoErr
        let numbers = [Float](unsafeUninitializedCapacity: count) { to, filled in
            status = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: to.baseAddress!)
            filled = status == kCMBlockBufferNoErr ? count : 0
        }
        return status == kCMBlockBufferNoErr ? numbers : nil
    }
}
