import AVFoundation
import AudioToolbox
import Foundation
import Speech

/// Hears one dictation: opens the microphone, hands the sound to the Mac's own speech recognition, and says
/// what was heard as it goes. Everything happens on this Mac. The first time a language is used, macOS fetches
/// what it needs for it from Apple.
///
/// In a scratch home nothing is listened to and macOS is asked nothing: a made-up sentence stands in.
final class Listener: @unchecked Sendable {
    /// What is heard so far, on the main thread.
    var onHeard: ((String) -> Void)?
    /// How loud the voice is right now, from 0 to 1, on the main thread.
    var onLevel: ((Float) -> Void)?
    /// The voice in finer pieces than `onLevel`: the levels of one buffer of sound in order, and how many
    /// seconds each of them lasts. A meter that follows these moves with the voice, and not a buffer at a time.
    var onVoice: (([Float], Double) -> Void)?
    /// How things stand, in a few words, on the main thread: "Fetching English from Apple".
    var onNote: ((String) -> Void)?
    /// Something went wrong, in a few words, on the main thread. The dictation is over.
    var onProblem: ((String) -> Void)?
    /// The microphone has started: the first sound of this dictation has come from it.
    var onFirstSound: (() -> Void)?

    nonisolated(unsafe) static var real = App.scratchHome == nil
    /// Debug: what a made-up dictation hears.
    nonisolated(unsafe) static var madeUp = App.environment["DOTSPEAK_SAY"] ?? "hello comma this is a made up sentence period"

    /// For checks: with a model writing the words down, the Mac's own recognition, which only shows them as
    /// they come, can be left out.
    nonisolated(unsafe) static var showsWords = true
    /// Whether a model that is loaded writes a dictation while it is spoken. Its words are then the ones shown.
    nonisolated(unsafe) static var glimpses = App.environment["DOTSPEAK_GLIMPSES"] != "off"
    /// For checks: stands in for the model that writes a piece of sound down.
    nonisolated(unsafe) static var writer: (@Sendable (_ sound: [Float], _ engine: Engine, _ language: String?, _ tidy: Bool, _ wanted: @escaping @Sendable () -> Bool, _ done: @escaping @Sendable (String?) -> Void) -> Void)?

    /// The languages speech can be written down in, as locales' names. Filled in a moment after launch.
    nonisolated(unsafe) private(set) static var languages: [String] = []

    static func learnLanguages() {
        guard real else {
            languages = ["de-DE", "en-GB", "en-US", "es-ES", "fr-FR", "hi-IN", "ja-JP"]
            return
        }
        Task.detached {
            var found = Set(await SpeechTranscriber.supportedLocales.map(\.identifier))
            found.formUnion(await DictationTranscriber.supportedLocales.map(\.identifier))
            let sorted = found.sorted { languageName($0).localizedCaseInsensitiveCompare(languageName($1)) == .orderedAscending }
            await MainActor.run {
                languages = sorted
                Preferences.shared.settleLanguage()
            }
        }
    }

    /// A language's name for a button: "English (United States)", or the Mac's own when none is chosen.
    static func languageName(_ language: String?) -> String {
        guard let language else { return "Mac's Language" }
        if language == Preferences.anyLanguage { return "Automatic" }
        return Locale.current.localizedString(forIdentifier: language) ?? language
    }

    private let queue = DispatchQueue(label: "com.ysr.dotspeak.listener", qos: .userInitiated)
    private let microphone = Microphone()
    private var rate: Double = 0
    /// Sound that came in before the speech recognition was ready for it. Nothing said is lost while it warms up.
    private var waiting: [AVAudioPCMBuffer] = []
    private var feed: ((AVAudioPCMBuffer) -> Void)?
    private var close: ((@escaping () -> Void) -> Void)?
    private var ended = false
    private var hears = false
    /// The speech recognition is being got ready and has not taken any sound yet.
    private var starting = false
    private var whenReady: (() -> Void)?
    private var finals = ""
    private var passing = ""
    private var lastLevel = Date.distantPast
    /// What writes this dictation down. With a model, the Mac's own recognition only shows words as they come.
    private var scribe = Engine.mac
    private var spoken: String?
    private var tidy = true
    /// The dictation as a model writes it while it is spoken.
    private var running: Running?
    /// The model is loaded and shows its own words from the start, so the Mac's recognition is not needed.
    private var modelShows = false
    private var resampler: AVAudioConverter?
    private var pretendTimer: DispatchSourceTimer?

    private func main(_ body: @escaping () -> Void) { DispatchQueue.main.async(execute: body) }

    /// Everything heard so far: what is settled, and what may still change.
    private var heard: String {
        let both = finals + passing
        return both.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: A dictation

    /// `tells` leaves it to the model to tell which language is spoken.
    func begin(language: String?, tells: Bool = false, microphone: String?, terms: [String], engine: Engine = .mac, tidy: Bool = true) {
        guard Self.real else {
            pretend()
            return
        }
        queue.async { [self] in
            reset(language: language, tells: tells, engine: engine, tidy: tidy)
            guard openMicrophone(microphone) else { return }
            guard engine == .mac || (Self.showsWords && !modelShows) else { return }
            starting = true
            start(language: language, terms: terms)
        }
    }

    private func reset(language: String?, tells: Bool = false, engine: Engine, tidy: Bool) {
        ended = false
        hears = false
        finals = ""
        passing = ""
        waiting = []
        running?.stop()
        running = nil
        modelShows = false
        resampler = nil
        scribe = engine
        // A model is told the language, the Mac's own when none was chosen, and nothing when it is to tell.
        spoken = tells ? nil : language ?? Locale.current.identifier
        self.tidy = tidy
        guard engine != .mac else { return }
        let spoken = spoken
        let running = Running(window: engine.window, write: { sound, wanted, done in
            if let writer = Self.writer { writer(sound, engine, spoken, tidy, wanted, done) } else { Scribes.shared.write(sound, with: engine, language: spoken, tidy: tidy, wanted: wanted, done: done) }
        }, hop: { [queue] body in queue.async(execute: body) }, join: { engine.join($0, $1) }, ready: { Self.writer != nil || Scribes.shared.isReady(engine) })
        // A model that is loaded shows its own words. One that is still loading leaves that to the Mac's
        // recognition, which is there at once, until it has words of its own to show.
        running.glimpses = Self.glimpses
        modelShows = Self.glimpses && (Self.writer != nil || Scribes.shared.isReady(engine))
        running.onShown = { [weak self] text in
            guard let self else { return }
            self.finals = ""
            self.passing = text
            self.main { self.onHeard?(text) }
        }
        self.running = running
    }

    /// For the speech check: a dictation whose sound is handed over with `give` and not taken from a microphone.
    func begin(rate: Double, language: String?, terms: [String], engine: Engine = .mac, tidy: Bool = true) {
        queue.async { [self] in
            reset(language: language, engine: engine, tidy: tidy)
            self.rate = rate
            guard engine == .mac || (Self.showsWords && !modelShows) else { return }
            starting = true
            start(language: language, terms: terms)
        }
    }

    /// A piece of sound for a dictation begun with a rate: one channel of plain numbers.
    func give(_ samples: [Float], rate: Double) {
        guard !samples.isEmpty, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let to = piece.floatChannelData?[0] else { return }
        samples.withUnsafeBufferPointer { to.update(from: $0.baseAddress!, count: samples.count) }
        piece.frameLength = AVAudioFrameCount(samples.count)
        let level = Self.level(piece)
        queue.async { [self] in take(piece, level: level) }
    }

    /// Stops listening and hands over everything that was said.
    func end(_ done: @escaping (String) -> Void) {
        guard Self.real else {
            pretendTimer?.cancel()
            pretendTimer = nil
            let said = Self.madeUp
            main { done(said) }
            return
        }
        queue.async { [self] in
            closeMicrophone()
            ended = true
            if scribe != .mac, let running {
                // A model writes the dictation: what is left of it to write, when it has been writing all
                // along. What was shown meanwhile is only used if the model cannot.
                let shown = heard
                shutEar()
                running.finish { [self] said in
                    // Only if no other dictation has begun meanwhile: that one has a writer of its own.
                    if self.running === running { self.running = nil }
                    main { done(said ?? shown) }
                }
                return
            }
            let finish: () -> Void = { [self] in
                queue.async { [self] in
                    let said = heard
                    feed = nil
                    close = nil
                    main { done(said) }
                }
            }
            if let close {
                self.close = nil
                close(finish)
            } else if !starting {
                finish()
            } else {
                // The speech recognition is still getting ready: it is handed what was said the moment it is.
                whenReady = { [self] in
                    if let close = self.close {
                        self.close = nil
                        close(finish)
                    } else {
                        finish()
                    }
                }
            }
        }
    }

    /// Stops listening and throws away what was said.
    func cancel() {
        guard Self.real else {
            pretendTimer?.cancel()
            pretendTimer = nil
            return
        }
        queue.async { [self] in
            closeMicrophone()
            ended = true
            running?.stop()
            running = nil
            shutEar()
        }
    }

    /// Ends the Mac's own recognition without waiting for its last words.
    private func shutEar() {
        waiting = []
        feed = nil
        if let close {
            self.close = nil
            whenReady = nil
            close {}
        } else if starting {
            // Still getting ready: it is shut the moment it is.
            whenReady = { [self] in
                let close = self.close
                self.close = nil
                feed = nil
                close? {}
            }
        }
    }

    // MARK: The microphone

    private func openMicrophone(_ uid: String?) -> Bool {
        let opening = microphone.open(uid) { [weak self] buffer in
            guard let self, let mono = Self.mono(buffer) else { return }
            let level = Self.level(mono)
            self.queue.async { self.take(mono, level: level) }
        }
        switch opening {
        case .opened(let rate):
            self.rate = rate
            return true
        case .missing: main { self.onProblem?(Microphone.noneFound) }
        case .refused: main { self.onProblem?(Microphone.wouldNotStart) }
        }
        return false
    }

    private func closeMicrophone() {
        microphone.close()
    }

    /// A piece of sound as one channel of plain numbers, in a buffer of its own.
    static func mono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let from = buffer.floatChannelData,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let to = out.floatChannelData?[0] else { return nil }
        let channels = Int(buffer.format.channelCount)
        if channels == 1 {
            to.update(from: from[0], count: frames)
        } else {
            let scale = 1 / Float(channels)
            for i in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels { sum += from[channel][i] }
                to[i] = sum * scale
            }
        }
        out.frameLength = AVAudioFrameCount(frames)
        return out
    }

    /// How loud a piece is, from 0 for silence to 1 for a raised voice.
    static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        return level(rms: (sum / Float(buffer.frameLength)).squareRoot())
    }

    /// How loud a piece is from moment to moment: a level for about every fiftieth of a second of it, and how
    /// long each of them lasts.
    static func levels(_ buffer: AVAudioPCMBuffer) -> (levels: [Float], each: Double) {
        let frames = Int(buffer.frameLength)
        let rate = buffer.format.sampleRate
        guard let samples = buffer.floatChannelData?[0], frames > 0, rate > 0 else { return ([], 0) }
        let parts = max(Int((Double(frames) / rate * 50).rounded()), 1)
        let size = frames / parts
        guard size > 0 else { return ([level(buffer)], Double(frames) / rate) }
        var levels: [Float] = []
        for part in 0..<parts {
            let from = part * size
            let to = part == parts - 1 ? frames : from + size
            var sum: Float = 0
            for i in from..<to { sum += samples[i] * samples[i] }
            levels.append(level(rms: (sum / Float(to - from)).squareRoot()))
        }
        return (levels, Double(frames) / rate / Double(parts))
    }

    /// From about -52 dB, where a quiet room sits, to -12 dB.
    static func level(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        let decibels = 20 * log10(rms)
        return min(max((decibels + 52) / 40, 0), 1)
    }

    private func take(_ piece: AVAudioPCMBuffer, level: Float) {
        guard !ended else { return }
        if !hears {
            hears = true
            main { self.onFirstSound?() }
        }
        if scribe != .mac { keep(piece, level: level) }
        if let feed { feed(piece) } else if starting, waiting.count < 4000 { waiting.append(piece) }
        let now = Date()
        if now.timeIntervalSince(lastLevel) >= 0.04 {
            lastLevel = now
            main { self.onLevel?(level) }
        }
        let voice = Self.levels(piece)
        main { self.onVoice?(voice.levels, voice.each) }
    }

    private static let plain = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)

    /// Adds a piece to the whole dictation, at the rate the models take.
    private func keep(_ piece: AVAudioPCMBuffer, level: Float) {
        guard let plain = Self.plain, let running else { return }
        if piece.format.sampleRate == 16000, let data = piece.floatChannelData?[0] {
            running.add(Array(UnsafeBufferPointer(start: data, count: Int(piece.frameLength))), level: level)
            return
        }
        if resampler == nil || resampler?.inputFormat != piece.format { resampler = AVAudioConverter(from: piece.format, to: plain) }
        let room = AVAudioFrameCount(Double(piece.frameLength) * 16000 / piece.format.sampleRate) + 64
        guard let resampler, let out = AVAudioPCMBuffer(pcmFormat: plain, frameCapacity: room) else { return }
        var given = false
        var problem: NSError?
        resampler.convert(to: out, error: &problem) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return piece
        }
        if problem == nil, let data = out.floatChannelData?[0] {
            running.add(Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength))), level: level)
        }
    }

    // MARK: Speech

    /// Either of the Mac's two ways of writing speech down, behind the same few things.
    private struct Ear {
        var module: any SpeechModule
        var locale: Locale
        /// Reads what is heard until the sound ends: text, and whether it is settled.
        var read: @Sendable (@escaping @Sendable (String, Bool) -> Void) async throws -> Void
    }

    private static func ear(for wanted: Locale) async -> Ear? {
        if SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            return Ear(module: transcriber, locale: locale) { heard in
                for try await result in transcriber.results { heard(String(result.text.characters), result.isFinal) }
            }
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
            let transcriber = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
            return Ear(module: transcriber, locale: locale) { heard in
                for try await result in transcriber.results { heard(String(result.text.characters), result.isFinal) }
            }
        }
        return nil
    }

    /// Has macOS fetch what a language needs, when it has not yet. Says so while it does.
    private static func ready(_ ear: Ear, note: (String) -> Void) async throws {
        // macOS sets a few languages aside for an app and no more: one more takes the oldest one's place.
        let kept = await AssetInventory.reservedLocales
        if !kept.contains(where: { $0.identifier == ear.locale.identifier }), kept.count >= AssetInventory.maximumReservedLocales, let oldest = kept.first {
            await AssetInventory.release(reservedLocale: oldest)
        }
        guard await AssetInventory.status(forModules: [ear.module]) < .installed else { return }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [ear.module]) {
            note("Fetching \(languageName(ear.locale.identifier)) from Apple")
            try await request.downloadAndInstall()
        } else {
            // Nothing to fetch: the language only has to be set aside for this app.
            _ = try? await AssetInventory.reserve(locale: ear.locale)
        }
    }

    private static let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)

    /// Loads the language into memory ahead of the first dictation, when it is already on this Mac. Fetches
    /// nothing and listens to nothing.
    static func warmUp(language: String?) {
        guard real else { return }
        Task.detached(priority: .utility) {
            let wanted = language.map { Locale(identifier: $0) } ?? Locale.current
            guard let ear = await ear(for: wanted), await AssetInventory.status(forModules: [ear.module]) == .installed else { return }
            let analyzer = SpeechAnalyzer(modules: [ear.module], options: options)
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [ear.module])
            try? await analyzer.prepareToAnalyze(in: format)
            await analyzer.cancelAndFinishNow()
        }
    }

    private func start(language: String?, terms: [String]) {
        let wanted = language.map { Locale(identifier: $0) } ?? Locale.current
        let rate = rate
        Task.detached(priority: .userInitiated) { [self] in
            func fail(_ words: String) {
                queue.async { [self] in
                    starting = false
                    waiting = []
                    whenReady = nil
                    // With a model listening too, only the words on the panel are lost.
                    guard scribe == .mac else { return }
                    closeMicrophone()
                    ended = true
                    main { self.onProblem?(words) }
                }
            }
            guard let ear = await Self.ear(for: wanted) else {
                fail("This language cannot be written down on this Mac")
                return
            }
            do {
                try await Self.ready(ear) { words in main { self.onNote?(words) } }
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [ear.module]),
                      let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
                      let converter = AVAudioConverter(from: from, to: format) else {
                    fail("This microphone cannot be listened to")
                    return
                }
                let analyzer = SpeechAnalyzer(modules: [ear.module], options: Self.options)
                if !terms.isEmpty {
                    // The user's own words, as a hint to the recognition where it takes one.
                    let context = AnalysisContext()
                    context.contextualStrings[.general] = terms
                    try? await analyzer.setContext(context)
                }
                let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
                try await analyzer.start(inputSequence: stream)

                let reading = Task { [self] in
                    do {
                        try await ear.read { [self] text, settled in
                            queue.async { [self] in
                                if running?.shown == true { return }
                                if settled {
                                    finals += text
                                    passing = ""
                                } else {
                                    passing = text
                                }
                                let all = heard
                                main { self.onHeard?(all) }
                            }
                        }
                    } catch {
                        self.main { self.onNote?("Speech recognition stopped") }
                    }
                }

                let ratio = format.sampleRate / rate
                queue.async { [self] in
                    let give: (AVAudioPCMBuffer) -> Void = { piece in
                        let room = AVAudioFrameCount(Double(piece.frameLength) * ratio) + 64
                        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
                        var given = false
                        var problem: NSError?
                        converter.convert(to: out, error: &problem) { _, status in
                            if given {
                                status.pointee = .noDataNow
                                return nil
                            }
                            given = true
                            status.pointee = .haveData
                            return piece
                        }
                        if problem == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
                    }
                    starting = false
                    waiting.forEach(give)
                    waiting = []
                    feed = ended ? nil : give
                    close = { done in
                        input.finish()
                        Task.detached {
                            try? await analyzer.finalizeAndFinishThroughEndOfInput()
                            _ = await reading.result
                            done()
                        }
                    }
                    if let whenReady {
                        self.whenReady = nil
                        whenReady()
                    }
                }
            } catch {
                fail("Speech recognition could not start")
            }
        }
    }

    // MARK: A made-up dictation

    /// In a scratch home: the words of a made-up sentence come in one at a time, with a voice that rises and falls.
    private func pretend() {
        let words = Self.madeUp.split(separator: " ").map(String.init)
        var shown = 0
        var beat = 0
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.02, repeating: 0.05)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            beat += 1
            if beat == 1 { self.onFirstSound?() }
            self.onLevel?(0.35 + 0.3 * Float(abs(sin(Double(beat) * 0.9))))
            self.onVoice?([0.35 + 0.3 * Float(abs(sin(Double(beat) * 0.9)))], 0.05)
            if beat % 3 == 0, shown < words.count {
                shown += 1
                self.onHeard?(words.prefix(shown).joined(separator: " "))
            }
        }
        timer.resume()
        pretendTimer = timer
    }
}
