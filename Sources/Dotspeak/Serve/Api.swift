import AVFoundation
import Foundation

/// Why a request was turned down, as the status to answer with and words for whoever asked.
struct Refusal: Error {
    var status: Int
    var code: String
    var message: String

    var response: HTTPResponse { .refusal(status, code, message) }
}

/// One recording to write down, however it was asked for.
struct Ask {
    var file: URL
    /// A model by name, or nil for the one the app would choose.
    var model: String?
    var language: String?
    /// As it was said, "um"s and all, where the model can do that.
    var verbatim = false
    /// With the time of each word.
    var words = false
    /// Handed over in the window. There is never more than one at a time, and it does not wait: only what
    /// other programs send takes turns.
    var byHand = false
}

extension Engine {
    /// The name other programs call a model by.
    var apiName: String {
        switch self {
        case .mac: return "mac"
        case .parakeet: return "parakeet-v3"
        case .nano: return "transcribe-2-nano"
        case .transcribe: return "transcribe-2"
        }
    }

    /// Whether the model's files on this Mac can say when each word was spoken.
    var timesWords: Bool {
        switch self {
        case .mac: return false
        case .parakeet: return true
        case .nano, .transcribe: return Nano.canTime(Models.folder(self))
        }
    }

    static func named(_ name: String) -> Engine? {
        let name = name.lowercased().replacingOccurrences(of: "_", with: "-")
        return Engine.allCases.first { $0 != .mac && ($0.apiName == name || $0.folderName == name || $0.rawValue.lowercased() == name) }
            ?? ["parakeet": .parakeet, "nano": .nano, "transcribe2": .transcribe][name]
    }
}

/// Lets a few do something at a time, in the order they came. Nothing is handed out that could get lost: whoever
/// is among the first in the line has a turn, and is out of the line when the work is over, however it ended.
final class Turns: @unchecked Sendable {
    private let most: Int
    private let lock = NSLock()
    private var line: [Int] = []
    private var last = 0

    init(_ most: Int) { self.most = most }

    /// Whoever is stopped while waiting has had no turn. Nobody tells when they stop, so they are asked.
    func take<T>(stopped: () -> Bool, _ work: () async throws -> T) async throws -> T {
        let me = lock.withLock {
            last += 1
            line.append(last)
            return last
        }
        defer { lock.withLock { line.removeAll { $0 == me } } }
        while !lock.withLock({ line.prefix(most).contains(me) }) {
            guard !stopped(), (try? await Task.sleep(nanoseconds: 20_000_000)) != nil else { throw TranscriptProblem.stopped }
        }
        return try await work()
    }
}

/// The work both doors share: the transcription API and MCP ask for the same thing in two ways.
enum Desk {
    /// The models on this Mac, the one used when none is named first.
    @MainActor
    static func here() -> [Engine] {
        Models.shared.lookAgain()
        let chosen = Preferences.shared.engine
        let order = [chosen, .nano, .parakeet, .transcribe].filter { $0 != .mac }
        var seen: [Engine] = []
        for engine in order where Models.shared.has(engine) && !seen.contains(engine) { seen.append(engine) }
        return seen
    }

    @MainActor
    static func engine(for name: String?) -> Result<Engine, Refusal> {
        let here = here()
        guard let first = here.first else {
            return .failure(Refusal(status: 503, code: "no_model", message: "No model is on this Mac yet. Download one in Dotspeak's Settings."))
        }
        // A name that is none of Dotspeak's, such as another service's model, gets the usual model.
        guard let name, let named = Engine.named(name) else { return .success(first) }
        guard here.contains(named) else {
            return .failure(Refusal(status: 404, code: "model_not_found", message: "\(named.title) is not on this Mac. Download it in Dotspeak's Settings."))
        }
        return .success(named)
    }

    /// A language as its two letters, or nil for whichever is spoken.
    static func code(_ language: String?) -> String? {
        guard let language = language?.trimmingCharacters(in: .whitespaces).lowercased(), !language.isEmpty, language != "auto" else { return nil }
        return Locale(identifier: language).language.languageCode?.identifier ?? language
    }

    static func describe(_ engine: Engine) -> [String: Any] {
        var facts: [String: Any] = [
            "id": engine.apiName, "object": "model", "owned_by": "dotspeak", "created": 0,
            "name": engine.title, "word_timestamps": engine.timesWords,
        ]
        if let languages = engine.languages { facts["languages"] = languages.sorted() }
        return facts
    }

    private static let left = Refusal(status: 499, code: "stopped", message: "Whoever asked went away.")

    static func write(_ ask: Ask, gone: @escaping @Sendable () -> Bool, progress: (@Sendable (Double) -> Void)? = nil) async -> Result<Transcript, Refusal> {
        let picked = await MainActor.run { engine(for: ask.model) }
        guard case .success(let engine) = picked else {
            if case .failure(let refusal) = picked { return .failure(refusal) }
            return .failure(Refusal(status: 500, code: "error", message: "Something went wrong."))
        }
        let language = code(ask.language)
        if let language, let known = engine.languages, !known.contains(language) {
            return .failure(Refusal(status: 400, code: "unsupported_language",
                                    message: "\(engine.title) does not write “\(language)”. It writes: \(known.sorted().joined(separator: ", "))."))
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: ask.file.path, isDirectory: &isFolder), !isFolder.boolValue else {
            return .failure(Refusal(status: 400, code: "no_file", message: "There is no file at \(ask.file.path)."))
        }
        guard !ask.byHand else { return await written(ask, with: engine, language: language, gone: gone, progress: progress) }
        // A file that never opens, like a pipe that nobody writes to, is waited for here, where it keeps no turn.
        _ = try? await AVURLAsset(url: ask.file).loadTracks(withMediaType: .audio)
        let result = try? await turns.take(stopped: gone) { await written(ask, with: engine, language: language, gone: gone, progress: progress) }
        return result ?? .failure(left)
    }

    /// Reading a file holds up one of Swift's threads, of which there is one to a core, and each stretch being
    /// written holds up one of the five to a core that macOS gives. With all of either held up nothing ends any
    /// more. Half as many recordings as cores, of six stretches at the most, leave enough of both.
    static let turns = Turns(max(ProcessInfo.processInfo.activeProcessorCount / 2, 1))

    private static func written(_ ask: Ask, with engine: Engine, language: String?, gone: @escaping @Sendable () -> Bool,
                                progress: (@Sendable (Double) -> Void)?) async -> Result<Transcript, Refusal> {
        let samples: [Float]
        do {
            samples = try await Sound.samples(of: ask.file, stopped: gone)
        } catch TranscriptProblem.stopped {
            return .failure(left)
        } catch Sound.Problem.tooLong {
            return .failure(Refusal(status: 413, code: "too_long", message: "The recording is longer than four hours. Send it in parts."))
        } catch Sound.Problem.silent {
            return .failure(Refusal(status: 400, code: "no_sound", message: "The file has no sound in it."))
        } catch {
            return .failure(Refusal(status: 400, code: "unreadable",
                                    message: "Dotspeak could not read sound from this file. It reads what macOS reads: m4a, mp3, wav, aiff, caf, flac, mp4 and mov."))
        }
        await MainActor.run { Rest.hold() }
        do {
            let transcript = try await Transcriber.write(samples, with: engine, language: language, tidy: !ask.verbatim, timed: ask.words, stopped: gone, progress: progress)
            await MainActor.run {
                Rest.release()
                LocalServer.shared.restLater()
            }
            return .success(transcript)
        } catch TranscriptProblem.stopped {
            await MainActor.run {
                Rest.release()
                LocalServer.shared.restLater()
            }
            return .failure(left)
        } catch {
            await MainActor.run { Rest.release() }
            return .failure(Refusal(status: 503, code: "model_failed", message: "\(engine.title) could not be loaded."))
        }
    }

    /// A transcript as JSON: the text, how long the sound is, its sentences, and the words when they were timed.
    static func json(_ transcript: Transcript, words: Bool) -> [String: Any] {
        func round3(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
        var out: [String: Any] = [
            "task": "transcribe",
            "text": transcript.text,
            "duration": round3(transcript.duration),
            "model": transcript.engine.apiName,
            "segments": transcript.passages.enumerated().map { index, passage in
                ["id": index, "start": round3(passage.start), "end": round3(passage.end), "text": passage.text] as [String: Any]
            },
        ]
        if let language = transcript.language { out["language"] = language }
        if words {
            // A piece of Chinese or Japanese keeps the space before it, to join back into the text. Sent out, it does not.
            out["words"] = transcript.words.map {
                ["word": $0.text.trimmingCharacters(in: .whitespaces), "start": round3($0.start), "end": round3($0.end)] as [String: Any]
            }
        }
        return out
    }
}

/// The transcription API, in the shape of OpenAI's, so that programs written for that one work with this.
enum Api {
    static func models() async -> HTTPResponse {
        let here = await MainActor.run { Desk.here() }
        return .json(["object": "list", "data": here.map(Desk.describe)])
    }

    static func model(_ name: String) async -> HTTPResponse {
        let here = await MainActor.run { Desk.here() }
        guard let engine = Engine.named(name), here.contains(engine) else {
            return .refusal(404, "model_not_found", "No model called \(name) is on this Mac.")
        }
        return .json(Desk.describe(engine))
    }

    static func transcriptions(_ request: HTTPRequest) async -> HTTPResponse {
        let type = request.header("content-type") ?? ""
        var fields: [String: String] = [:]
        var grains: [String] = []
        var upload: URL?
        defer { if let upload { try? FileManager.default.removeItem(at: upload) } }
        var ask: Ask

        if type.lowercased().hasPrefix("multipart/form-data") {
            guard let boundary = Form.boundary(type) else { return .refusal(400, "bad_form", "The form has no boundary.") }
            var sent: FormPart?
            for part in Form.parts(request.body, boundary: boundary) {
                if part.name == "file" {
                    sent = part
                } else if part.name.hasPrefix("timestamp_granularities") {
                    grains.append(part.text.lowercased())
                } else if Self.read.contains(part.name) {
                    fields[part.name] = part.text
                }
            }
            guard let sent, !sent.data.isEmpty else { return .refusal(400, "no_file", "Send the recording as the form's “file”.") }
            // macOS tells what a file is by the end of its name.
            var ending = sent.filename.map { URL(fileURLWithPath: $0).pathExtension.lowercased() } ?? ""
            if ending.isEmpty || ending.count > 5 || !ending.allSatisfy({ $0.isLetter || $0.isNumber }) {
                ending = Self.endings[(sent.type ?? "").lowercased()] ?? "m4a"
            }
            try? FileManager.default.createDirectory(at: LocalServer.inbox, withIntermediateDirectories: true)
            let kept = LocalServer.inbox.appendingPathComponent("upload-\(UUID().uuidString).\(ending)")
            guard (try? sent.data.write(to: kept)) != nil else { return .refusal(500, "no_room", "Dotspeak could not keep the upload.") }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kept.path)
            upload = kept
            ask = Ask(file: kept)
        } else if type.lowercased().hasPrefix("application/json") {
            // Not OpenAI's: a file that is already on this Mac is named, and not sent.
            guard let sent = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any], let path = sent["path"] as? String, path.hasPrefix("/") else {
                return .refusal(400, "no_file", "Send JSON with “path”, the full path of a file on this Mac, or a form with “file”.")
            }
            for (name, value) in sent {
                if let value = value as? String { fields[name] = value } else if let value = value as? Bool { fields[name] = value ? "true" : "false" }
            }
            grains = (sent["timestamp_granularities"] as? [String] ?? []).map { $0.lowercased() }
            ask = Ask(file: URL(fileURLWithPath: path))
        } else {
            return .refusal(415, "bad_type", "Send a multipart form with “file”, or JSON with “path”.")
        }

        let format = (fields["response_format"] ?? "json").lowercased()
        guard ["json", "text", "verbose_json", "srt", "vtt"].contains(format) else {
            return .refusal(400, "bad_format", "response_format is one of json, text, verbose_json, srt and vtt.")
        }
        ask.model = fields["model"]
        ask.language = fields["language"]
        ask.verbatim = fields["verbatim"] == "true"
        let wantsWords = grains.contains("word") || fields["words"] == "true"
        // Subtitles are cut into lines by the words' times.
        ask.words = wantsWords || format == "srt" || format == "vtt"

        switch await Desk.write(ask, gone: request.gone) {
        case .failure(let refusal):
            return refusal.response
        case .success(let transcript):
            switch format {
            case "text": return .text(transcript.text + "\n")
            case "srt": return .text(Subtitles.srt(transcript), type: "application/x-subrip")
            case "vtt": return .text(Subtitles.vtt(transcript), type: "text/vtt")
            case "verbose_json": return .json(Desk.json(transcript, words: wantsWords))
            default: return .json(["text": transcript.text])
            }
        }
    }

    /// The fields of a form that are read. One with any other name is passed over, since it may be the recording,
    /// sent by mistake as something other than “file”, and that much sound made into text would fill memory.
    static let read: Set = ["model", "language", "response_format", "verbatim", "words"]

    /// What to call an upload that came without a name, by what it said it was.
    static let endings = [
        "audio/wav": "wav", "audio/x-wav": "wav", "audio/wave": "wav", "audio/mpeg": "mp3", "audio/mp3": "mp3", "audio/mp4": "m4a",
        "audio/x-m4a": "m4a", "audio/m4a": "m4a", "audio/aac": "aac", "audio/flac": "flac", "audio/x-flac": "flac", "audio/aiff": "aiff",
        "audio/x-aiff": "aiff", "audio/x-caf": "caf", "video/mp4": "mp4", "video/quicktime": "mov",
    ]
}
