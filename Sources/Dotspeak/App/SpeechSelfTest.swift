import AVFoundation
import Foundation
import Speech

/// A check of a whole dictation against the Mac's real speech recognition.
///
/// The Mac's own voice speaks a sentence straight into memory: nothing is played and no microphone is used.
/// The sound is handed to the listener the way a microphone's would be, and what comes back goes through the
/// rules.
///
/// Only for when someone is at the Mac: macOS may have a question to ask, and the first use of a language is
/// a download from Apple, which this check only lets happen when it is run with --fetch.
///
///     DOTSPEAK_HOME=<scratch> Dotspeak --self-test speech [--fetch]
@MainActor
enum SpeechSelfTest {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }
    private static func note(_ what: String) { print("     \(what)") }

    private static var voice: AVSpeechSynthesizer?

    /// A sentence in the Mac's voice, as one channel of sound at a rate.
    static func speak(_ text: String, rate: Double, language: String = "en-US") async -> [Float] {
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { return [] }
        let synthesizer = AVSpeechSynthesizer()
        voice = synthesizer
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        var pieces: [AVAudioPCMBuffer] = []
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var over = false
            synthesizer.write(utterance) { buffer in
                guard !over else { return }
                // The voice hands over its sound in pieces, and an empty piece when it has finished.
                if let piece = buffer as? AVAudioPCMBuffer, piece.frameLength > 0 {
                    pieces.append(piece)
                } else {
                    over = true
                    done.resume()
                }
            }
        }
        voice = nil
        var out: [Float] = []
        var converter: AVAudioConverter?
        for piece in pieces {
            if converter == nil || converter?.inputFormat != piece.format { converter = AVAudioConverter(from: piece.format, to: target) }
            guard let converter else { continue }
            let room = AVAudioFrameCount(Double(piece.frameLength) * rate / piece.format.sampleRate) + 256
            guard let made = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room) else { continue }
            var given = false
            var problem: NSError?
            converter.convert(to: made, error: &problem) { _, status in
                if given {
                    status.pointee = .noDataNow
                    return nil
                }
                given = true
                status.pointee = .haveData
                return piece
            }
            if problem == nil, let data = made.floatChannelData?[0] { out.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(made.frameLength))) }
        }
        return out
    }

    static func run() async -> Int {
        let wanted = Locale(identifier: "en-US")
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            check(false, "speech: English can be written down on this Mac")
            return SelfTest.finish()
        }
        let probe = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        let status = await AssetInventory.status(forModules: [probe])
        note("what English needs is \(status == .installed ? "on this Mac" : "not on this Mac yet (\(status))")")
        if status < .installed, !CommandLine.arguments.contains("--fetch") {
            note("run again with --fetch to let macOS download it from Apple")
            check(false, "speech: what English needs is on this Mac")
            return SelfTest.finish()
        }

        let rate = 48000.0
        let spoken = await speak("Hello, this is a test of dictation. The quick brown fox jumps over the lazy dog.", rate: rate)
        note(String(format: "the Mac's voice made %.1f seconds of sound", Double(spoken.count) / rate))
        check(Double(spoken.count) > rate * 2, "speech: the Mac's voice speaks a sentence into memory, with nothing played")
        guard Double(spoken.count) > rate * 2 else { return SelfTest.finish() }

        Listener.real = true
        let listener = Listener()
        var passing: [String] = []
        var problem: String?
        var loudest: Float = 0
        listener.onHeard = { passing.append($0) }
        listener.onLevel = { loudest = max(loudest, $0) }
        listener.onNote = { note("the listener said: \($0)") }
        listener.onProblem = { problem = $0 }
        let began = Date()
        listener.begin(rate: rate, language: locale.identifier, terms: [])

        // The sound goes in as a microphone's would: a twentieth of a second at a time, with quiet around it.
        let quiet = [Float](repeating: 0, count: Int(rate / 2))
        let whole = quiet + spoken + quiet
        let piece = Int(rate / 20)
        var at = 0
        while at < whole.count, problem == nil {
            let end = min(at + piece, whole.count)
            listener.give(Array(whole[at..<end]), rate: rate)
            at = end
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        check(problem == nil, "speech: the listener takes the sound" + (problem.map { ": \($0)" } ?? ""))
        var said: String?
        listener.end { said = $0 }
        let patience = Date().addingTimeInterval(CommandLine.arguments.contains("--fetch") ? 600 : 30)
        while said == nil, problem == nil, Date() < patience { try? await Task.sleep(nanoseconds: 50_000_000) }
        Listener.real = false
        note(String(format: "the whole dictation took %.1f seconds", Date().timeIntervalSince(began)))
        note("heard: \(said ?? "nothing")")
        let typed = Rules.apply(said ?? "", Rules.Options())
        note("typed: \(typed)")
        let low = typed.lowercased()
        check(said != nil, "speech: the last words come back when the listening ends")
        check(low.contains("test") && low.contains("fox") && low.contains("lazy dog"), "speech: what the Mac's voice said is written down")
        check(!passing.isEmpty, "speech: words are shown while they are still being said")
        check(loudest > 0.2, "speech: the voice moves the meter")
        return SelfTest.finish()
    }
}
