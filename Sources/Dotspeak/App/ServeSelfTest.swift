import AVFoundation
import Foundation

/// A check of the door for other programs: who is let in, and what comes back.
///
/// The parts are checked by themselves first. Then the server is started in the scratch home on a port of its
/// own and asked over HTTP, as another program would. With models to hand, the Mac's voice speaks into a
/// file, with nothing played and no microphone, and each model writes the file down through the API and MCP.
///
///     DOTSPEAK_HOME=<scratch> DOTSPEAK_MODELS=<folder of models> Dotspeak --self-test serve
@MainActor
enum ServeSelfTest {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }
    private static func note(_ what: String) { print("     \(what)") }

    private static func json(_ response: HTTPResponse) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:]
    }

    private static func request(_ method: String, _ path: String, token: String?, port: Int = 5000, headers: [String: String] = [:], body: Data = Data()) -> HTTPRequest {
        var all = ["host": "127.0.0.1:\(port)"]
        if let token { all["authorization"] = "Bearer \(token)" }
        for (name, value) in headers { all[name.lowercased()] = value }
        return HTTPRequest(method: method, path: path, headers: all, body: body)
    }

    /// Sound as a WAV file of 16-bit numbers.
    static func wav(_ samples: [Float], rate: Int = 16000) -> Data {
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8))
        put(UInt32(36 + samples.count * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        put(UInt32(samples.count * 2))
        var numbers = [Int16](repeating: 0, count: samples.count)
        for index in samples.indices { numbers[index] = Int16(max(-1, min(1, samples[index])) * 32767) }
        numbers.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// A film with a picture and the sound given, to check that what is said in a video is read. Returns
    /// whether it was written.
    static func film(_ samples: [Float], rate: Int = 16000, to url: URL) async -> Bool {
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }
        let side = 64
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: side, AVVideoHeightKey: side])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side,
        ])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1])
        guard writer.canAdd(picture), writer.canAdd(sound) else { return false }
        writer.add(picture)
        writer.add(sound)
        var shape = AudioStreamBasicDescription(mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        var kind: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &shape, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &kind)
        guard let kind, writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        func ready(_ input: AVAssetWriterInput) async -> Bool {
            for _ in 0..<500 where !input.isReadyForMoreMediaData { try? await Task.sleep(nanoseconds: 10_000_000) }
            return input.isReadyForMoreMediaData
        }
        // A second of picture, then the second of sound that goes with it.
        var second = 0
        while second * rate < samples.count {
            var frame: CVPixelBuffer?
            CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, nil, &frame)
            guard let frame, await ready(picture), frames.append(frame, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1)) else { return false }
            let piece = Array(samples[(second * rate)..<min((second + 1) * rate, samples.count)])
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: piece.count * 4, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                               dataLength: piece.count * 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard let block else { return false }
            piece.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: piece.count * 4) }
            var buffer: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: kind, sampleCount: piece.count,
                                                                 presentationTimeStamp: CMTime(value: CMTimeValue(second * rate), timescale: CMTimeScale(rate)), packetDescriptions: nil, sampleBufferOut: &buffer)
            guard let buffer, await ready(sound), sound.append(buffer) else { return false }
            second += 1
        }
        picture.markAsFinished()
        sound.markAsFinished()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in writer.finishWriting { done.resume() } }
        return writer.status == .completed
    }

    private static func form(_ fields: [(String, String)], file: (name: String, data: Data)?) -> (type: String, body: Data) {
        let boundary = "----dotspeak\(UUID().uuidString)"
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        if let file {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(file.name)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            body.append(file.data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return ("multipart/form-data; boundary=\(boundary)", body)
    }

    /// Asks the running server, as another program would.
    private static func ask(_ method: String, _ path: String, port: Int, token: String?, type: String? = nil, body: Data? = nil, headers: [String: String] = [:]) async -> (status: Int, body: Data) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        request.timeoutInterval = 600
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body
        let session = URLSession(configuration: .ephemeral)
        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return (0, Data()) }
        return (http.statusCode, data)
    }

    private static func object(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }

    static func run() async -> Int {
        guard App.scratchHome != nil else {
            print("needs DOTSPEAK_HOME=<scratch>")
            return 1
        }
        parts()
        await stretches()
        await router()
        await stopping()
        await crowd()
        await live()
        return SelfTest.finish()
    }

    // MARK: - The parts by themselves

    private static func parts() {
        check(Secret.same("abc", "abc") && !Secret.same("abc", "abd") && !Secret.same("abc", "abcd") && !Secret.same("", "a"), "serve: two tokens are the same only when every letter is")
        let first = Secret.token()
        check(first.hasPrefix("dsk_") && first.count == 52 && Secret.token() == first, "serve: the token is made once and kept")
        let second = Secret.renew()
        check(second != first && Secret.token() == second, "serve: a new token takes the old one's place")

        let head = HTTPConnection.head("POST /v1/audio/transcriptions?x=1 HTTP/1.1\r\nHost: 127.0.0.1:1\r\nContent-Type: a/b\r\nX-Two:  spaced ")
        check(head?.method == "POST" && head?.path == "/v1/audio/transcriptions" && head?.headers["content-type"] == "a/b" && head?.headers["x-two"] == "spaced", "serve: a request's first line and headers are read")
        check(HTTPConnection.head("hello") == nil && HTTPConnection.head("GET / SPDY/3\r\n") == nil, "serve: and what is not HTTP is not")

        check(Form.boundary("multipart/form-data; boundary=abc") == "abc" && Form.boundary("multipart/form-data; charset=x; boundary=\"a b\"") == "a b" && Form.boundary("multipart/form-data") == nil, "serve: a form's boundary is found")
        check(Form.value("filename", in: "form-data; name=\"file\"; filename=\"my \\\"best\\\" take.m4a\"") == "my \"best\" take.m4a" && Form.value("name", in: "form-data; name=file") == "file", "serve: names in a form are read, quoted or not")
        let sent = form([("model", "parakeet-v3"), ("timestamp_granularities[]", "word"), ("language", " en ")], file: ("a b.wav", Data([0, 1, 13, 10, 45, 45, 255])))
        let read = Form.parts(sent.body, boundary: Form.boundary(sent.type) ?? "")
        check(read.count == 4 && read[0].name == "model" && read[0].text == "parakeet-v3" && read[2].text == "en", "serve: a form's fields are read")
        check(read.last?.name == "file" && read.last?.filename == "a b.wav" && read.last?.data == Data([0, 1, 13, 10, 45, 45, 255]), "serve: and its file comes through byte for byte")
        check(Form.parts(Data("nothing".utf8), boundary: "x").isEmpty, "serve: what is no form has no parts")

        check(Engine.named("parakeet-v3") == .parakeet && Engine.named("Transcribe-2-Nano") == .nano && Engine.named("transcribe2") == .transcribe && Engine.named("whisper-1") == nil && Engine.named("mac") == nil, "serve: models are known by their names, and other services' are not")
        check(Desk.code("en-US") == "en" && Desk.code("FR") == "fr" && Desk.code("auto") == nil && Desk.code(" ") == nil && Desk.code(nil) == nil, "serve: a language is taken as its two letters")

        // Joining the stretches of a long recording.
        let cut = [Cuts.Part(range: 0..<160_000, afterPause: true), Cuts.Part(range: 160_000..<320_000, afterPause: false), Cuts.Part(range: 320_000..<400_000, afterPause: true)]
        let texts = ["We met on Monday.", "The plan is good.", "Thank you."]
        let stitched = Cuts.stitch(texts, cut)
        check(stitched.whole == Cuts.join(texts, cut) && stitched.whole == "We met on Monday the plan is good. Thank you.", "serve: stretches cut in mid-phrase are joined as one sentence")
        check(stitched.mends.map(\.stop) == [false, true, false] && stitched.mends.map(\.small) == [false, true, false], "serve: and what was mended is told")
        func words(_ text: String, from start: Double) -> [Word] {
            text.split(separator: " ").enumerated().map { Word(text: String($1), start: start + Double($0) * 0.5, end: start + Double($0) * 0.5 + 0.4) }
        }
        let heard = [Heard(text: texts[0], words: words(texts[0], from: 1)), Heard(text: texts[1], words: words(texts[1], from: 0.5)), Heard(text: texts[2], words: words(texts[2], from: 0))]
        let joined = Transcriber.join(heard, cut, duration: 25, engine: .parakeet, language: "en", timed: true)
        check(joined.text == stitched.whole && joined.words.map(\.text).joined(separator: " ") == joined.text, "serve: the words of a recording, put together, are its text")
        check(joined.words.count == 10 && joined.words[4].text == "the" && abs(joined.words[4].start - 10.5) < 1e-9 && abs(joined.words[8].start - 20) < 1e-9, "serve: each word's time is counted from the start of the recording")
        check(joined.passages.map(\.text) == ["We met on Monday", "the plan is good.", "Thank you."] && joined.passages[1].start == 10.5 && joined.passages[2].start == 20, "serve: and the words are gathered into sentences, a pause or a full stop ending each")
        let untimed = Transcriber.join(heard.map { Heard(text: $0.text) }, cut, duration: 25, engine: .nano, language: nil, timed: false)
        check(untimed.words.isEmpty && untimed.passages.map(\.text) == ["We met on Monday", "the plan is good.", "Thank you."] && untimed.passages[1].start == 10 && untimed.passages[2].end == 25, "serve: a model that times no words still says where each stretch's sentences are")
        let japanese = Transcriber.join([Heard(text: "こんにちは。"), Heard(text: "ありがとう。")], Array(cut.prefix(2)), duration: 20, engine: .nano, language: "ja", timed: false)
        check(japanese.text == "こんにちは。ありがとう。", "serve: Japanese is joined with no spaces")

        let holed = Transcriber.join([heard[0], Heard(text: texts[1]), heard[2]], cut, duration: 25, engine: .nano, language: "en", timed: true)
        check(holed.words.count == 10 && holed.words.map(\.text).joined(separator: " ") == holed.text && holed.words[4] == Word(text: "the", start: 10, end: 12.14) && holed.words[7].end == 20,
              "serve: a stretch whose words could not be placed shares its time out among them")
        let guess = Transcriber.guessed("はい。そう", from: 0, to: 2.5, spaced: false)
        check(guess == [Word(text: "は", start: 0, end: 0.5), Word(text: "い。", start: 0.5, end: 1.5), Word(text: "そ", start: 1.5, end: 2), Word(text: "う", start: 2, end: 2.5)], "serve: and in Japanese a letter at a time, a mark staying with its letter")

        // Words placed in the sound by what a model hears there, moment by moment. Answer 0 is nothing heard.
        let moments: [[Float]] = [[0, -9, -9], [-9, 0, -9], [-9, 0, -9], [0, -9, -9], [-9, -9, 0], [-9, -9, 0]]
        let path = WordClock.align(frames: 6, labels: [1, 2], blank: 0) { moments[$0][$1] }
        check(path == [0, 1, 1, 0, 2, 2] && WordClock.spans(path, blank: 0).map { [$0.from, $0.to] } == [[1, 3], [4, 6]], "serve: a text is laid over what was heard, moment by moment")
        let laid = [WordClock.Part(text: Array("Hi".unicodeScalars), labels: [1]), WordClock.Part(text: Array("\u{2014}".unicodeScalars), labels: []), WordClock.Part(text: Array("there.".unicodeScalars), labels: [2])]
        let placed = WordClock.times(laid, columns: 48, blank: 0) { moments[$0][$1] } ?? []
        check(placed.map { $0.map { [$0.start, $0.end] } } == [[0.08, 0.24], nil, [0.32, 0.48]], "serve: a word begins with its first piece and ends with its last")
        check(WordClock.words(laid, placed, spaced: true) == [Word(text: "Hi \u{2014}", start: 0.08, end: 0.24), Word(text: "there.", start: 0.32, end: 0.48)], "serve: a dash has no time of its own and goes with the word before it")
        let alike = [WordClock.Part(text: ["a"], labels: [1, 1, 1])]
        let twice = WordClock.times(alike, columns: 24, blank: 0) { _, answer in answer == 1 ? -1 : -2 }
        check(twice?.count == 1 && twice?[0]?.start == 0 && WordClock.times(alike, columns: 16, blank: 0) { _, _ in -1 } == nil, "serve: too few moments are each used twice, and far too few give no times")
        let pieces = [Word(text: "東京", start: 0, end: 0.4), Word(text: "は", start: 0.4, end: 0.5), Word(text: " iPhone", start: 0.6, end: 1), Word(text: " 15", start: 1, end: 1.3)]
        check(WordClock.gathered(pieces) == [Word(text: "東京は", start: 0, end: 0.5), Word(text: "iPhone", start: 0.6, end: 1), Word(text: "15", start: 1, end: 1.3)], "serve: pieces are put together into the words between the spaces")
        let spelling = WordClock.Spelling(pieces: ["a", "b", "ab", "c", nil, "abc"], merges: [[0, 1, 2], [2, 3, 5]], firstByte: 100)
        let spelled = spelling.spell(Array("abc\u{E9} ab".unicodeScalars))
        check(spelled.ids == [5, 295, 269, 132, 2] && spelled.from == [0, 3, 3, 4, 5], "serve: a text is spelled in a model's pieces, and a letter it does not know in its bytes")

        let spread = Passages.spread("One. Two two? Three three three!", from: 10, to: 20)
        check(spread.map(\.text) == ["One.", "Two two?", "Three three three!"] && spread[0].start == 10 && abs((spread.last?.end ?? 0) - 20) < 1e-9 && spread[1].end - spread[1].start > spread[0].end - spread[0].start, "serve: sentences share out a stretch's time by their length")

        let long = (0..<40).map { Word(text: $0 % 9 == 8 ? "word\($0)." : "word\($0)", start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3) }
        let lines = Passages.captions(long, spaced: true)
        check(lines.allSatisfy { $0.text.count <= 84 && $0.end - $0.start <= 6.5 } && lines.map(\.text).joined(separator: " ") == long.map(\.text).joined(separator: " "), "serve: subtitle lines are short, and leave no word out")
        let paused = Passages.captions([Word(text: "Hello", start: 0, end: 0.4), Word(text: "there", start: 0.5, end: 0.9), Word(text: "again", start: 3, end: 3.4)], spaced: true)
        check(paused.map(\.text) == ["Hello there", "again"], "serve: a pause starts a new line")
        let small = Transcript(text: "Hello there. Bye.", words: [Word(text: "Hello", start: 0, end: 0.4), Word(text: "there.", start: 0.5, end: 1), Word(text: "Bye.", start: 3661.5, end: 3661.6)],
                               passages: [], duration: 3670, engine: .parakeet, language: nil)
        check(Subtitles.srt(small) == "1\n00:00:00,000 --> 00:00:01,000\nHello there.\n\n2\n01:01:01,500 --> 01:01:02,100\nBye.\n", "serve: subtitles as SRT, with a short line kept on screen long enough to read")
        check(Subtitles.vtt(small).hasPrefix("WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHello there.\n\n01:01:01.500 --> "), "serve: and as WebVTT")
        check(SettingsPane.serverWords(.off, wanted: false, models: 1).words == "For tools and agents on this Mac" && SettingsPane.serverWords(.on(5000), wanted: true, models: 2) == ("This Mac only, at 127.0.0.1:5000", false), "serve: Settings says where the server is, and that it is this Mac's alone")
        check(SettingsPane.serverWords(.on(5000), wanted: true, models: 0) == ("Download a model first", true) && SettingsPane.serverWords(.failed("The server could not start"), wanted: true, models: 1).warns, "serve: and when it has no model, or could not start")
        let offered = SettingsPane.clockWords(wanted: true, here: false, share: nil, canFetch: true, problem: nil)
        check(offered?.move == .download && offered?.words == "For the Transcribe models · \(WordFiles.size)" && SettingsPane.clockWords(wanted: false, here: false, share: nil, canFetch: true, problem: nil) == nil
            && SettingsPane.clockWords(wanted: true, here: false, share: nil, canFetch: false, problem: nil) == nil, "serve: Settings offers the word times when a Transcribe model is here and they can be fetched")
        check(SettingsPane.clockWords(wanted: true, here: true, share: nil, canFetch: false, problem: nil)?.move == .remove && SettingsPane.clockWords(wanted: true, here: false, share: 0.5, canFetch: true, problem: nil)?.move == .stop
            && SettingsPane.clockWords(wanted: true, here: false, share: nil, canFetch: true, problem: "The download stopped")?.warns == true, "serve: and says when they are here, coming, or did not come")
        let handed = Dictionary(uniqueKeysWithValues: LocalServer.Handout.allCases.map { ($0, $0.text(port: 5000, token: "dsk_x")) })
        check(handed[.address] == "http://127.0.0.1:5000" && handed[.token] == "dsk_x" && handed[.claude] == "claude mcp add --transport http dotspeak http://127.0.0.1:5000/mcp --header \"Authorization: Bearer dsk_x\"", "serve: the address, the token and the command for an agent can be copied")
        check((try? JSONSerialization.jsonObject(with: Data((handed[.mcp] ?? "").utf8))) != nil && handed[.curl]?.contains("-F file=@recording.m4a") == true, "serve: and settings for an MCP client that are good JSON")
        check(Mcp.length(12.4) == "12 s" && Mcp.length(185) == "3 min 5 s" && Mcp.length(3725) == "1 h 2 min", "serve: a length is said in hours, minutes and seconds")
    }

    // MARK: - A recording read a stretch at a time

    /// Sound handed out in pieces, and how much of it was asked for so far.
    private final class Reel: @unchecked Sendable {
        private let sound: [Float]
        private let piece: Int
        /// Where the sound breaks off, if it does.
        private let breaks: Int?
        private(set) var given = 0
        var onAsk: () -> Void = {}

        init(_ sound: [Float], piece: Int, breaks: Int? = nil) { (self.sound, self.piece, self.breaks) = (sound, piece, breaks) }

        func tape(expected: Int?) -> Tape {
            Tape(expected: expected) { [self] in
                onAsk()
                if let breaks, given >= breaks { throw Sound.Problem.unreadable }
                guard given < sound.count else { return nil }
                let end = min(given + piece, sound.count)
                defer { given = end }
                return Array(sound[given..<end])
            }
        }
    }

    /// A long recording is never in memory as a whole. It must be cut where the whole would be.
    private static func stretches() async {
        let longest = 48000
        let lengths = [0, 1, longest - 1, longest, longest + 1, 2 * longest - 1, 2 * longest, 2 * longest + 1, 3 * longest, 5 * longest + 12345, 11 * longest]
        var state: UInt64 = 7
        func chance() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 24)
        }
        var talk: [Float] = []
        while talk.count < 11 * longest {
            for i in 0..<Int(4000 + chance() * 26000) { talk.append((0.1 + 0.2 * chance()) * sin(Float(i) * 0.3)) }
            talk += [Float](repeating: 0, count: Int(chance() * 6000))
        }
        let sounds: [(name: String, sound: [Float])] = [
            ("speech with pauses", talk),
            ("silence", [Float](repeating: 0, count: 11 * longest)),
            ("a tone without a pause", (0..<11 * longest).map { 0.3 * sin(Float($0) * 0.3) }),
            ("noise without a pause", (0..<11 * longest).map { _ in chance() - 0.5 }),
        ]
        for (name, sound) in sounds {
            var same = true, held = 0
            for length in lengths {
                let whole = Array(sound[..<length])
                let parts = Cuts.parts(whole, longest: longest)
                for piece in [997, 8192, longest, 3 * longest + 5, 11 * longest] {
                    let reel = Reel(whole, piece: piece)
                    let stretches = Stretches(reel.tape(expected: nil), longest: longest)
                    var cut: [Cuts.Part] = [], given: [Float] = []
                    while let (sound, part) = try? stretches.next() {
                        if piece == 997 { held = max(held, reel.given - given.count) }
                        cut.append(part)
                        given += sound
                    }
                    if cut.map(\.range) != parts.map(\.range) || cut.map(\.afterPause) != parts.map(\.afterPause) || given != whole { same = false }
                }
            }
            check(same, "recordings: \(name), read a piece at a time, is cut where the whole would be, at \(lengths.count) lengths")
            check(held > 0 && held <= longest + 997, "recordings: and no more of it is read ahead than one stretch")
        }

        let reel = Reel(talk, piece: 1000, breaks: 200_000)
        let broken = Stretches(reel.tape(expected: talk.count), longest: longest)
        var whole = 0, problem: Error?
        do { while try broken.next() != nil { whole += 1 } } catch { problem = error }
        check(whole >= 3 && problem as? Sound.Problem == .unreadable, "recordings: a file that breaks off is unreadable, however much of it was read")
        // The Mac's own recognition is no model that writes recordings: it stands for one that cannot be loaded.
        func failing(_ tape: Tape) async -> Error? {
            do { _ = try await Transcriber.write(tape, with: .mac, language: nil, tidy: true, timed: false) } catch { return error }
            return nil
        }
        let torn = await failing(Reel(talk, piece: 8192, breaks: 200_000).tape(expected: nil))
        let sound = await failing(Reel(talk, piece: 8192).tape(expected: nil))
        check(torn as? Sound.Problem == .unreadable && sound as? TranscriptProblem == .noModel, "recordings: what is wrong with the file is said before what is wrong with the model")

        let scratch = App.home.appendingPathComponent("stretch-check", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let quiet = scratch.appendingPathComponent("nothing.wav"), junk = scratch.appendingPathComponent("junk.wav"), good = scratch.appendingPathComponent("good.wav")
        try? wav([]).write(to: quiet)
        try? Data("this is not sound".utf8).write(to: junk)
        try? wav(talk).write(to: good)
        func opening(_ url: URL) async -> Error? {
            do { _ = try await Sound.open(url) } catch { return error }
            return nil
        }
        let empty = await opening(quiet), unread = await opening(junk)
        check(empty is Sound.Problem && unread as? Sound.Problem == .unreadable, "recordings: a file with no sound in it, or that is none, is turned down before any model is asked")
        let tape = try? await Sound.open(good)
        let read = (try? await Sound.samples(of: good)) ?? []
        check(tape?.expected == talk.count && read.count == talk.count && zip(read, talk).allSatisfy { abs($0 - $1) < 0.001 }, "recordings: a file says how long it is before it is read, and is read whole")
    }

    /// With a model: read a piece at a time, from a file whose length is right, wrong or not known, a
    /// recording is written as it is when all of it is in memory.
    private static func streamed(_ long: [Float], with engine: Engine, scribe: Scribe) async {
        final class Seen: @unchecked Sendable {
            private let lock = NSLock()
            private var all: [Double] = []
            func add(_ share: Double) { lock.withLock { all.append(share) } }
            var shares: [Double] { lock.withLock { all } }
        }
        let timed = engine.timesWords, name = engine.apiName
        let parts = Cuts.parts(long, longest: scribe.longest)
        let heard = parts.map { (try? scribe.hear(long[$0.range], language: "en", tidy: true, timed: timed)) ?? Heard(text: "") }
        let expected = Transcriber.join(heard, parts, duration: Double(long.count) / 16000, engine: engine, language: "en", timed: timed)
        var same = true, steady = true
        for length in [long.count, nil, long.count / 7, long.count * 9] {
            let reel = Reel(long, piece: 8192), seen = Seen()
            let got = try? await Transcriber.write(reel.tape(expected: length), with: engine, language: "en", tidy: true, timed: timed, progress: { seen.add($0) })
            if got?.text != expected.text || got?.words != expected.words || got?.passages != expected.passages || got?.duration != expected.duration { same = false }
            let shares = seen.shares
            if shares.first != 0 || shares.last != 1 || zip(shares, shares.dropFirst()).contains(where: { $1 <= $0 }) { steady = false }
        }
        check(same && !expected.text.isEmpty, "\(name): a recording read as it is written has the same text, words, sentences and length as one in memory")
        check(steady, "\(name): and it is told how far it is from 0 to 1, never back, when the file's own length is wrong or missing too")
        // As many as it hears at once, the next one, and the one being read. What was read and is not yet told
        // as written is all that can be in memory.
        let most = (scribe.atOnce + 2) * scribe.longest
        var longer = long
        while longer.count < most * 2 { longer += long }
        let reel = Reel(longer, piece: 8192), seen = Seen(), total = Double(longer.count)
        var ahead = 0
        reel.onAsk = { ahead = max(ahead, reel.given - Int((seen.shares.last ?? 0) * total)) }
        _ = try? await Transcriber.write(reel.tape(expected: longer.count), with: engine, language: "en", tidy: true, timed: false, progress: { seen.add($0) })
        check(ahead > 0 && ahead <= most, "\(name): of which no more is in memory than the stretches in hand (\(ahead / 16000) s of \(longer.count / 16000) s)")

        let torn = Reel(long, piece: 8192, breaks: long.count * 3 / 4)
        var problem: Error?
        do { _ = try await Transcriber.write(torn.tape(expected: long.count), with: engine, language: "en", tidy: true, timed: timed) } catch { problem = error }
        check(problem as? Sound.Problem == .unreadable, "\(name): a file that breaks off is unreadable, not half a text")
        let halted = Reel(long, piece: 8192)
        problem = nil
        do { _ = try await Transcriber.write(halted.tape(expected: long.count), with: engine, language: "en", tidy: true, timed: timed, stopped: { halted.given > long.count / 3 }) } catch { problem = error }
        check(problem as? TranscriptProblem == .stopped && halted.given <= long.count / 3 + scribe.longest + 8192, "\(name): and one that is stopped is read no further")
    }

    /// With a model: more recordings at once than this Mac has cores, each read while it is written, and every
    /// third of them left in the middle. Reading and writing both take turns, and neither may wait for the other.
    private static func jammed(_ file: URL, with engine: Engine) async {
        let name = engine.apiName, many = ProcessInfo.processInfo.activeProcessorCount + 8
        let over = Tally()
        // Held up, nothing in the process would end it.
        Thread.detachNewThread {
            for _ in 0..<1800 where over.count == 0 { Thread.sleep(forTimeInterval: 0.1) }
            guard over.count == 0 else { return }
            print("FAILED \(name): many recordings at once hold each other up for good")
            exit(1)
        }
        let ask = Ask(file: file, model: name, language: "en", words: engine.timesWords)
        guard case .success(let alone) = await Desk.write(ask, gone: { false }) else { return check(false, "\(name): one recording is written") }
        let same = Tally(), left = Tally(), other = Tally()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<many {
                group.addTask {
                    let until = Date().addingTimeInterval(Double(index) * 0.03)
                    let result = await Desk.write(ask, gone: { index % 3 == 0 && Date() > until })
                    if case .success(let one) = result, one.text == alone.text, one.words == alone.words, one.passages == alone.passages { same.add(1) }
                    else if index % 3 == 0, case .failure(let why) = result, why.code == "stopped" { left.add(1) } else { other.add(1) }
                }
            }
        }
        over.add(1)
        check(other.count == 0 && left.count > 0 && same.count + left.count == many, "\(name): of \(many) recordings at once, those that stay are all written as one alone (\(same.count)), and \(left.count) leave")
    }

    // MARK: - Who is let in

    private static func router() async {
        let token = Secret.token()
        func status(_ request: HTTPRequest) async -> Int { await Router.answer(request, token: token, port: 5000).status }
        check(await status(request("GET", "/", token: token)) == 200, "serve: the token opens the door")
        let shut = await Router.answer(request("GET", "/", token: nil), token: token, port: 5000)
        check(shut.status == 401 && shut.headers["WWW-Authenticate"] == "Bearer" && (json(shut)["error"] as? [String: Any])?["code"] as? String == "invalid_api_key", "serve: no token, no answer")
        let got1 = await status(request("GET", "/", token: token + "x"))
        let got2 = await status(request("GET", "/", token: ""))
        check(got1 == 401 && got2 == 401, "serve: nor with a wrong one")
        check(await Router.answer(request("GET", "/", token: ""), token: "", port: 5000).status == 401, "serve: and a server without a token lets nobody in")
        let got3 = await status(request("GET", "/", token: token, headers: ["Origin": "https://example.com"]))
        let got4 = await status(request("POST", "/v1/audio/transcriptions", token: token, headers: ["Origin": "null"]))
        check(got3 == 403 && got4 == 403, "serve: a web page is turned away, token or not")
        check(await status(request("OPTIONS", "/v1/models", token: token)) == 403, "serve: and so is a browser asking whether it may")
        let got5 = await status(request("GET", "/", token: token, headers: ["Host": "evil.example:5000"]))
        let got6 = await status(request("GET", "/", token: token, headers: ["Host": "127.0.0.1:5001"]))
        check(got5 == 403 && got6 == 403, "serve: a name made to point at this Mac is turned away")
        let got7 = await status(request("GET", "/", token: token, headers: ["Host": "localhost:5000"]))
        let got8 = await status(request("GET", "/", token: token, headers: ["Host": "[::1]:5000"]))
        check(got7 == 200 && got8 == 200, "serve: this Mac's own names are let in")
        let got9 = await status(request("GET", "/nowhere", token: token))
        let got10 = await status(request("GET", "/v1/audio/transcriptions", token: token))
        check(got9 == 404 && got10 == 404, "serve: what is not there is said not to be")
        let get = await Router.answer(request("GET", "/mcp", token: token), token: token, port: 5000)
        check(get.status == 405 && get.headers["Allow"] == "POST", "serve: MCP is spoken with POST alone")
        check(await status(request("POST", "/v1/audio/transcriptions", token: token, headers: ["Content-Type": "text/plain"])) == 415, "serve: a recording comes as a form or as a path")

        func mcp(_ message: Any) async -> HTTPResponse {
            let body = (try? JSONSerialization.data(withJSONObject: message)) ?? Data()
            return await Router.answer(request("POST", "/mcp", token: token, headers: ["Content-Type": "application/json"], body: body), token: token, port: 5000)
        }
        let hello = json(await mcp(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-03-26", "capabilities": [:] as [String: Any], "clientInfo": ["name": "check", "version": "1"]]]))
        let helloResult = hello["result"] as? [String: Any]
        check(hello["id"] as? Int == 1 && helloResult?["protocolVersion"] as? String == "2025-03-26" && (helloResult?["serverInfo"] as? [String: Any])?["name"] as? String == "dotspeak" && (helloResult?["capabilities"] as? [String: Any])?["tools"] != nil, "serve: MCP greets in the version it was greeted in")
        let newer = json(await mcp(["jsonrpc": "2.0", "id": "a", "method": "initialize", "params": ["protocolVersion": "2099-01-01"]]))
        check((newer["result"] as? [String: Any])?["protocolVersion"] as? String == Mcp.versions[0] && newer["id"] as? String == "a", "serve: and in its own newest when it does not know that one")
        check(await mcp(["jsonrpc": "2.0", "method": "notifications/initialized"]).status == 202, "serve: a notice gets no answer")
        let listed = ((json(await mcp(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        check(listed.map { $0["name"] as? String } == ["transcribe", "list_models"] && listed.allSatisfy { ($0["inputSchema"] as? [String: Any])?["type"] as? String == "object" }, "serve: MCP lists its two tools")
        check(((listed.first?["inputSchema"] as? [String: Any])?["required"] as? [String]) == ["path"], "serve: and transcribe needs only a path")
        check((json(await mcp(["jsonrpc": "2.0", "id": 3, "method": "resources/list"]))["error"] as? [String: Any])?["code"] as? Int == -32601, "serve: what MCP does not know, it says so")
        check((json(await mcp(["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "nothing"]]))["error"] as? [String: Any])?["code"] as? Int == -32602, "serve: and a tool it does not have")
        let relative = (json(await mcp(["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "transcribe", "arguments": ["path": "clip.wav"]]]))["result"] as? [String: Any])
        check(relative?["isError"] as? Bool == true, "serve: transcribe wants a full path")
        check(json(await mcp(["jsonrpc": "2.0", "id": 6, "method": "ping"]))["result"] != nil, "serve: MCP answers a ping")
        let bad = await Router.answer(request("POST", "/mcp", token: token, body: Data("{".utf8)), token: token, port: 5000)
        check(bad.status == 400 && (json(bad)["error"] as? [String: Any])?["code"] as? Int == -32700, "serve: and says when a message is not JSON")
    }

    // MARK: - Stopping while the file is still read

    /// Four hours take seconds to read. Whoever stops meanwhile does not wait for the rest.
    private static func stopping() async {
        let scratch = App.home.appendingPathComponent("stop-check", isDirectory: true)
        let dropped = Recordings.inbox.appendingPathComponent("one", isDirectory: true)
        for folder in [scratch, dropped] { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: scratch) }
        let minute = scratch.appendingPathComponent("minute.wav")
        try? wav((0..<960_000).map { 0.2 * sin(Float($0) * 0.3) }).write(to: minute)

        // Stopped the moment it is asked for the n-th time whether it was.
        func read(stoppedAt last: Int) async -> (asked: Int, count: Int, problem: Error?) {
            var asked = 0
            do {
                let samples = try await Sound.samples(of: minute, stopped: { asked += 1; return asked >= last })
                return (asked, samples.count, nil)
            } catch { return (asked, 0, error) }
        }
        let whole = await read(stoppedAt: .max)
        check(whole.asked > 10 && whole.count == 960_000 && whole.problem == nil, "stopping: a file that nobody stops is read whole")
        var right = true
        for last in [1, 2, whole.asked / 2, whole.asked - 2, whole.asked - 1, whole.asked] {
            let got = await read(stoppedAt: last)
            // The same file does not come in the same number of pieces every time: it can be over before the stop.
            let stopped = got.problem as? TranscriptProblem == .stopped
            if stopped ? got.asked > last + 1 : got.problem != nil || got.asked >= last { right = false }
        }
        check(right, "stopping: stopped before the first of it, in the middle or at the last of it, it is read no further")

        let borrowed = App.environment["DOTSPEAK_MODELS"] == nil && !Models.shared.has(.parakeet)
        if borrowed { pretendModel() }
        defer { if borrowed { Models.shared.remove(.parakeet) } }

        // Four hours of silence, which take no room on the disk.
        var head = wav([])
        let bytes = 4 * 3600 * 32000
        head.replaceSubrange(4..<8, with: withUnsafeBytes(of: UInt32(36 + bytes).littleEndian) { Data($0) })
        head.replaceSubrange(40..<44, with: withUnsafeBytes(of: UInt32(bytes).littleEndian) { Data($0) })
        let long = dropped.appendingPathComponent("long.wav"), next = scratch.appendingPathComponent("next.wav")
        for file in [long, next] {
            try? head.write(to: file)
            truncate(file.path, off_t(head.count + bytes))
        }

        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var up = false
            func raise() { lock.withLock { up = true } }
            var isUp: Bool { lock.withLock { up } }
        }
        let flag = Flag()
        async let going = Desk.write(Ask(file: next), gone: { flag.isUp })
        try? await Task.sleep(nanoseconds: 100_000_000)
        flag.raise()
        var refusal: Refusal?
        if case .failure(let why) = await going { refusal = why }
        check(refusal?.code == "stopped" && refusal?.status == 499, "stopping: whoever goes away while the file is read is answered as one who goes away later")

        let store = Recordings.shared
        store.clear()
        store.take([long], borrowed: true)
        try? await Task.sleep(nanoseconds: 100_000_000)
        check(store.work?.name == "long.wav", "stopping: a dropped file is being read")
        store.stop()
        store.take([next])
        for _ in 0..<400 where store.work?.name == "long.wav" { try? await Task.sleep(nanoseconds: 5_000_000) }
        check(store.work?.name == "next.wav" && store.problem == nil && store.entries.isEmpty, "stopping: stopped, nothing is said to be wrong with it, and the file handed over since is begun")
        check(!FileManager.default.fileExists(atPath: dropped.path), "stopping: a file that was made for the drop is deleted")
        store.stop()
        for _ in 0..<400 where store.work != nil { try? await Task.sleep(nanoseconds: 5_000_000) }
        check(store.work == nil && store.problem == nil && FileManager.default.fileExists(atPath: next.path), "stopping: and one that was not is left where it is")
    }

    /// Files as long as a model's and with nothing in them: enough to be asked, and never loaded here.
    private static func pretendModel() {
        for file in Engine.parakeet.files {
            let place = Models.folder(.parakeet).appendingPathComponent(file.path)
            try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: place.path, contents: nil)
            truncate(place.path, off_t(file.size))
        }
        Models.shared.lookAgain()
    }

    // MARK: - Many files at once

    /// Without turns, or with files read on Swift's own threads, so many at once hold up everything in the
    /// process for good. So this is checked in a second one, which is ended when it takes too long.
    private static func crowd() async {
        let home = App.home.appendingPathComponent("crowd-check", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let second = Process(), said = Pipe()
        second.executableURL = Bundle.main.executableURL
        second.arguments = ["--self-test", "crowd"]
        second.environment = App.environment.merging(["DOTSPEAK_HOME": home.path]) { $1 }
        second.environment?["DOTSPEAK_MODELS"] = nil
        second.standardOutput = said
        second.standardError = FileHandle.nullDevice
        let late = DispatchWorkItem { kill(second.processIdentifier, SIGKILL) }
        let began: Bool = await withCheckedContinuation { over in
            second.terminationHandler = { _ in over.resume(returning: true) }
            guard (try? second.run()) != nil else { return over.resume(returning: false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: late)
        }
        late.cancel()
        guard began else { return check(false, "crowd: a second process is started") }
        for line in String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n") {
            if line.hasPrefix("ok   ") { check(true, String(line.dropFirst(5))) } else if line.hasPrefix("FAILED ") { check(false, String(line.dropFirst(7))) }
        }
        check(second.terminationReason == .exit && second.terminationStatus == 0, "crowd: and none of it holds up the rest")
    }

    private final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0
        private var highest = 0
        func add(_ count: Int) { lock.withLock { now += count; highest = max(highest, now) } }
        var count: Int { lock.withLock { now } }
        var most: Int { lock.withLock { highest } }
    }

    /// What the second process checks.
    static func crowded() async -> Int {
        guard App.scratchHome != nil else { return 1 }
        // Each line is wanted even if this never comes to its end.
        setvbuf(stdout, nil, _IOLBF, 0)

        // A thousand come for three turns. Some fail, and some are stopped while they wait or work.
        let turns = Turns(3), busy = Tally(), done = Tally(), left = Tally()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<1000 {
                group.addTask {
                    let until = Date().addingTimeInterval(Double(index % 7) * 0.02)
                    do {
                        try await turns.take(stopped: { index % 3 == 0 && Date() > until }) {
                            busy.add(1)
                            defer { busy.add(-1) }
                            try await Task.sleep(nanoseconds: UInt64(index % 5) * 200_000)
                            if index % 4 == 0 { throw Sound.Problem.unreadable }
                        }
                        done.add(1)
                    } catch TranscriptProblem.stopped { left.add(1) } catch { done.add(1) }
                }
            }
        }
        check(done.count + left.count == 1000 && done.count >= 666 && left.count > 0 && busy.most == 3, "crowd: of a thousand, three at a time have their turn, and whoever stops leaves the line (\(left.count) did)")
        let back = Tally()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    try? await turns.take(stopped: { false }) {
                        back.add(1)
                        while back.count < 3 { try await Task.sleep(nanoseconds: 1_000_000) }
                    }
                }
            }
        }
        check(back.count == 3, "crowd: and every turn was given back")

        let minute = App.home.appendingPathComponent("minute.wav")
        try? wav((0..<960_000).map { 0.2 * sin(Float($0) * 0.3) }).write(to: minute)
        func whole(of many: Int, _ read: @escaping @Sendable () async throws -> [Float]) async -> Bool {
            await withTaskGroup(of: Bool.self) { group in
                for _ in 0..<many { group.addTask { (try? await read())?.count == 960_000 } }
                return await group.reduce(true) { $0 && $1 }
            }
        }
        // Read on Swift's own threads, as many files as there are cores are enough to hold everything up.
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let few = await whole(of: cores * 2) { try await Sound.samples(of: minute) }
        check(few, "crowd: twice as many files as this Mac has cores are read at once")
        let pieces = Tally()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<cores * 2 {
                group.addTask {
                    guard let tape = try? await Sound.open(minute) else { return }
                    // There is no model here: it is read to its end, and only then turned down.
                    do { _ = try await Transcriber.write(tape, with: .mac, language: nil, tidy: true, timed: false) } catch TranscriptProblem.noModel { pieces.add(1) } catch {}
                }
            }
        }
        check(pieces.count == cores * 2, "crowd: and so they are when they are read as they are written")
        // On other threads five times as many are, which is all that macOS gives for work that waits.
        let many = cores * 6
        let all = await whole(of: many) { try await Sound.turns.take(stopped: { false }) { try await Sound.samples(of: minute) } }
        check(all, "crowd: and six times as many when they take turns")

        // With every turn taken: what a program sends waits, and what is dropped on the window does not.
        pretendModel()
        let junk = App.home.appendingPathComponent("notes.wav")
        try? Data("this is not sound".utf8).write(to: junk)
        let open = Tally(), held = Tally(), gone = Tally(), answered = Tally()
        @Sendable func outcome(_ result: Result<Transcript, Refusal>) -> String {
            if case .failure(let why) = result { return why.code }
            return "written"
        }
        func until(_ ready: () -> Bool) async { for _ in 0..<400 where !ready() { try? await Task.sleep(nanoseconds: 5_000_000) } }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<many {
                group.addTask {
                    try? await Sound.turns.take(stopped: { open.count > 0 }) {
                        held.add(1)
                        while open.count == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
                    }
                }
            }
            var before = -1
            while held.count == 0 || held.count != before {
                before = held.count
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            async let sent = Desk.write(Ask(file: junk), gone: { gone.count > 0 })
            async let patient: String = {
                let result = await Desk.write(Ask(file: junk), gone: { false })
                answered.add(1)
                return outcome(result)
            }()
            let store = Recordings.shared
            store.take([junk])
            await until { store.work == nil }
            check(store.work == nil && store.problem == Recordings.words(for: "unreadable", name: "notes.wav") && answered.count == 0, "crowd: a file dropped on the window is read at once while those of other programs wait")
            gone.add(1)
            let quit = outcome(await sent)
            check(quit == "stopped" && answered.count == 0, "crowd: a program that goes away while its file waits is let go at once")
            open.add(1)
            let last = await patient
            check(last == "unreadable", "crowd: and one that stays has its turn")
        }
        return SelfTest.finish()
    }

    // MARK: - The server itself

    /// A video handed to the recordings page: its sound is read, and with a model on this Mac it is written
    /// down, kept, and saved in every way.
    private static func recordings(_ spoken: [Float], said: String, length: Double, sound: URL, in scratch: URL, here: [Engine]) async {
        let film = scratch.appendingPathComponent("the plan.mov")
        let made = await Self.film(spoken, to: film)
        let asset = AVURLAsset(url: film)
        let pictures = ((try? await asset.loadTracks(withMediaType: .video)) ?? []).count
        let read = (try? await Sound.samples(of: film)) ?? []
        let loud = read.contains { abs($0) > 0.05 }
        check(made && pictures == 1 && Recordings.takes(film), "recordings: a video with a picture and sound is one to write down")
        check(abs(Double(read.count) / 16000 - length) < 0.5 && loud, String(format: "recordings: and its sound is read (%.1f s of %.1f s)", Double(read.count) / 16000, length))

        let store = Recordings.shared
        store.clear()
        guard !here.isEmpty, case .success(let engine) = Desk.engine(for: nil) else {
            store.take([film])
            check(store.work == nil && store.entries.isEmpty && store.problem == "A model writes recordings down. Download one in Settings.", "recordings: with no model on this Mac, the page says to download one")
            return
        }
        // How far the card says it is, each time it says so.
        final class Seen: @unchecked Sendable { var shares: [Double] = [] }
        let seen = Seen()
        let watch = NotificationCenter.default.addObserver(forName: Recordings.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if let share = Recordings.shared.work?.share { seen.shares.append(share) } }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        let began = Date()
        store.take([film, sound])
        check(store.work?.name == "the plan.mov" && store.work?.share == nil && store.waiting.count == 1, "recordings: the first of two is begun, and the other waits")
        for _ in 0..<2400 where store.work != nil || !store.waiting.isEmpty { try? await Task.sleep(nanoseconds: 50_000_000) }
        let kept = store.entries
        let one = kept.last
        note(String(format: "%@: a video and a sound file of %.0f s each written down in %.2f s: %@", engine.apiName, length, Date().timeIntervalSince(began), String((one?.text ?? "").prefix(80))))
        check(kept.map(\.name) == ["the plan.wav", "the plan.mov"] && store.problem == nil, "recordings: both are written down, one after the other, newest first")
        guard let one else { return }
        check(EngineSelfTest.kept(said, in: one.text) >= 0.9 && abs(one.seconds - length) < 0.5 && one.words >= 100 && one.model == engine.title, "recordings: what is said in the video is what is kept (\(one.words) words)")
        check(one.text.contains("\n\n") && !one.lines.isEmpty && one.lines.map(\.start) == one.lines.map(\.start).sorted() && (one.lines.last?.end ?? 99999) <= length + 0.6, "recordings: in paragraphs, with the lines of its subtitles in order and inside the sound")
        // Each of the two goes from none of it to all of it, and never back.
        let falls = zip(seen.shares, seen.shares.dropFirst()).filter { $1 < $0 }
        check(seen.shares.first == 0 && seen.shares.last == 1 && falls.count == 1 && falls.first?.0 == 1 && falls.first?.1 == 0, "recordings: and the card was told how far each was, from none of it to all (\(seen.shares.map { String(Int($0 * 100)) }.joined(separator: " ")))")
        check(FileManager.default.fileExists(atPath: film.path) && FileManager.default.fileExists(atPath: sound.path), "recordings: the files are left where they were")
        let cues = { (text: String) in text.components(separatedBy: " --> ").count - 1 }
        check(cues(Recordings.contents(of: one, as: .lines)) == one.lines.count && cues(Recordings.contents(of: one, as: .webLines)) == one.lines.count && Recordings.contents(of: one, as: .timedText).hasPrefix("[0:00] "), "recordings: it can be saved as subtitles a line at a time, and as text with times")
        if engine.timesWords {
            let each = Subtitles.each(one.timed)
            let apart = zip(each, each.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-6 }
            check(one.timed.count >= 100 && cues(Recordings.contents(of: one, as: .words)) == one.timed.count && apart && each.allSatisfy { $0.end > $0.start }, "recordings: and a word at a time, no word on screen with the next (\(one.timed.count) words)")
        } else {
            check(one.timed.isEmpty && !Recordings.can(one, be: .words), "recordings: \(engine.apiName) times no words here, so a word at a time is not offered")
        }

        store.take([film, sound])
        store.stop()
        for _ in 0..<1200 where store.work != nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        check(store.work == nil && store.waiting.isEmpty && store.entries.count == 2 && store.problem == nil, "recordings: one that is stopped is not kept, and says nothing went wrong")
        store.clear()
    }

    private static func live() async {
        Preferences.shared.servesApps = true
        Preferences.shared.serverPort = 0
        LocalServer.shared.apply()
        for _ in 0..<100 where LocalServer.shared.port == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        guard let port = LocalServer.shared.port else {
            check(false, "serve: the server starts")
            return
        }
        let token = LocalServer.shared.token
        check(port > 1024 && Preferences.shared.serverPort == port && LocalServer.shared.address == "http://127.0.0.1:\(port)", "serve: the server starts on a free port and remembers it")
        let home = await ask("GET", "/", port: port, token: token)
        check(home.status == 200 && object(home.body)["name"] as? String == App.name, "serve: a program with the token is answered")
        let got11 = await ask("GET", "/", port: port, token: nil).status
        let got12 = await ask("GET", "/v1/models", port: port, token: "dsk_wrong").status
        check(got11 == 401 && got12 == 401, "serve: and one without it is not")
        check(await ask("GET", "/v1/models", port: port, token: token, headers: ["Origin": "http://localhost:3000"]).status == 403, "serve: nor a web page")

        let here = Desk.here()
        let listed = (object(await ask("GET", "/v1/models", port: port, token: token).body)["data"] as? [[String: Any]]) ?? []
        check(listed.compactMap { $0["id"] as? String } == here.map(\.apiName), "serve: the models on this Mac are listed (\(here.map(\.apiName).joined(separator: ", ")))")

        let rate = 16000
        var spoken: [Float] = []
        for sentence in EngineSelfTest.sentences {
            spoken += await SpeechSelfTest.speak(sentence, rate: Double(rate))
            spoken += [Float](repeating: 0, count: 6400)
        }
        let said = EngineSelfTest.long
        let brief = await SpeechSelfTest.speak(EngineSelfTest.short, rate: Double(rate))
        let length = Double(spoken.count) / Double(rate)
        let clip = wav(spoken)
        let scratch = App.home.appendingPathComponent("serve-check", isDirectory: true)
        try? FileManager.default.removeItem(at: scratch)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let onDisk = scratch.appendingPathComponent("the plan.wav")
        try? clip.write(to: onDisk)

        await recordings(spoken, said: said, length: length, sound: onDisk, in: scratch, here: here)

        if here.isEmpty {
            note("no models in this home: only what needs none is checked")
            let sent = form([], file: ("clip.wav", clip))
            let none = await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: sent.type, body: sent.body)
            check(none.status == 503 && (object(none.body)["error"] as? [String: Any])?["code"] as? String == "no_model", "serve: with no model on this Mac, it says to download one")
        }

        var heardWords: [Engine: [(word: String, start: Double)]] = [:]
        for engine in here {
            let name = engine.apiName
            let began = Date()
            let sent = form([("model", name), ("language", "en")], file: ("clip.wav", clip))
            let plain = await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: sent.type, body: sent.body)
            let text = object(plain.body)["text"] as? String ?? ""
            note(String(format: "%@: %.0f s of speech written in %.2f s: %@", name, length, Date().timeIntervalSince(began), String(text.prefix(90))))
            check(plain.status == 200 && EngineSelfTest.kept(said, in: text) >= 0.9, "\(name): a recording sent as a form comes back written down")

            let detailed = form([("model", name), ("response_format", "verbose_json"), ("timestamp_granularities[]", "word"), ("timestamp_granularities[]", "segment")], file: ("clip.wav", clip))
            let verbose = object(await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: detailed.type, body: detailed.body).body)
            let segments = verbose["segments"] as? [[String: Any]] ?? []
            let words = verbose["words"] as? [[String: Any]] ?? []
            check(abs((verbose["duration"] as? Double ?? 0) - length) < 0.01 && verbose["model"] as? String == name && segments.count >= 5, "\(name): with its length and its sentences")
            let starts = segments.compactMap { $0["start"] as? Double }
            check(starts == starts.sorted() && (segments.last?["end"] as? Double ?? 99999) <= length + 0.05 && segments.compactMap { $0["text"] as? String }.joined(separator: " ") == verbose["text"] as? String, "\(name): the sentences are in order, end with the sound, and make up the text")
            if engine.timesWords {
                let times = words.compactMap { word -> (Double, Double)? in
                    guard let start = word["start"] as? Double, let end = word["end"] as? Double else { return nil }
                    return (start, end)
                }
                let inOrder = zip(times, times.dropFirst()).allSatisfy { $0.0 <= $1.0 && $0.1 <= $1.0 + 1e-6 }
                check(words.count >= 100 && times.count == words.count && inOrder && times.allSatisfy { $0.0 <= $0.1 && $0.1 <= length + 0.05 }, "\(name): every word has its time, in order and inside the sound (\(words.count) words)")
                check(words.compactMap { $0["word"] as? String }.joined(separator: " ") == verbose["text"] as? String, "\(name): and the words, put together, are the text")
                heardWords[engine] = words.compactMap { word in
                    guard let text = word["word"] as? String, let start = word["start"] as? Double else { return nil }
                    return (text.lowercased().trimmingCharacters(in: .punctuationCharacters), start)
                }
                // Each sentence was spoken after the one before, with a breath between: its first word is heard
                // after the sentence before it began.
                let found = EngineSelfTest.sentences.compactMap { sentence -> Double? in
                    let first = sentence.split(separator: " ")[0].lowercased().trimmingCharacters(in: .punctuationCharacters)
                    let second = sentence.split(separator: " ")[1].lowercased().trimmingCharacters(in: .punctuationCharacters)
                    for index in words.indices.dropLast() {
                        let one = (words[index]["word"] as? String ?? "").lowercased().trimmingCharacters(in: .punctuationCharacters)
                        let two = (words[index + 1]["word"] as? String ?? "").lowercased().trimmingCharacters(in: .punctuationCharacters)
                        if one == first, two == second { return words[index]["start"] as? Double }
                    }
                    return nil
                }
                check(found.count >= 8 && found == found.sorted() && (found.last ?? 0) > length * 0.7, "\(name): the words' times follow the sentences through the recording")
            } else {
                check(words.isEmpty, "\(name): which times no words, and gives none")
            }

            let subtitled = form([("model", name), ("response_format", "srt")], file: ("clip.wav", clip))
            let srt = String(decoding: await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: subtitled.type, body: subtitled.body).body, as: UTF8.self)
            let blocks = srt.components(separatedBy: "\n\n").filter { !$0.isEmpty }
            check(srt.hasPrefix("1\n00:00:0") && blocks.count >= 5 && blocks.allSatisfy { $0.contains(" --> ") }, "\(name): or as subtitles (\(blocks.count) lines)")

            let byPath = (try? JSONSerialization.data(withJSONObject: ["path": onDisk.path, "model": name, "response_format": "text"])) ?? Data()
            let named = await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: "application/json", body: byPath)
            check(named.status == 200 && String(decoding: named.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == text, "\(name): a file named by its path is written down the same")

            if let languages = engine.languages, !languages.contains("sw") {
                let other = form([("model", name), ("language", "sw")], file: ("clip.wav", clip))
                let refused = await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: other.type, body: other.body)
                check(refused.status == 400 && (object(refused.body)["error"] as? [String: Any])?["code"] as? String == "unsupported_language", "\(name): a language it does not write is refused")
            }

            // A long recording goes several stretches at a time. That must change nothing in the text, and a
            // dictation in the middle of it must still be written.
            let long = (0..<6).flatMap { _ in spoken }
            for _ in 0..<3 {
                guard let scribe = await Scribes.shared.scribe(for: engine), scribe.atOnce > 1 else { break }
                let parts = Cuts.parts(long, longest: scribe.longest)
                let slowBegan = Date()
                let oneByOne = parts.map { (try? scribe.hear(long[$0.range], language: "en", tidy: true, timed: false)) ?? Heard(text: "") }
                let slow = Date().timeIntervalSince(slowBegan)
                let expected = Transcriber.join(oneByOne, parts, duration: Double(long.count) / Double(rate), engine: engine, language: "en", timed: false).text
                let fastBegan = Date()
                async let together = Transcriber.write(long, with: engine, language: "en", tidy: true, timed: false)
                try? await Task.sleep(nanoseconds: 150_000_000)
                let dictationBegan = Date()
                let dictated: String? = await withCheckedContinuation { done in
                    Scribes.shared.write(brief, with: engine, language: "en-US", tidy: true) { done.resume(returning: $0) }
                }
                let dictation = Date().timeIntervalSince(dictationBegan)
                let whole = try? await together
                let fast = Date().timeIntervalSince(fastBegan)
                // Parakeet changes chips a few seconds after it is loaded, and the two hear a shade differently.
                guard await Scribes.shared.scribe(for: engine) === scribe else { continue }
                note(String(format: "%@: %.0f s of speech in %d stretches: %.2f s one after another, %.2f s with %d at a time and a dictation in the middle, itself written in %.2f s",
                            name, Double(long.count) / Double(rate), parts.count, slow, fast, scribe.atOnce, dictation))
                check(whole?.text == expected && !expected.isEmpty, "\(name): several stretches at a time give the same text as one after another")
                check(EngineSelfTest.kept(EngineSelfTest.short, in: dictated ?? "") >= 0.9, "\(name): and a dictation in the middle of a recording is written down")
                await streamed(long, with: engine, scribe: scribe)
                await jammed(onDisk, with: engine)
                break
            }
        }

        // Parakeet times its words in its own way and the Transcribe models in another: where both heard the
        // same word, they should have heard it at the same moment.
        if let one = heardWords[.parakeet] {
            for engine in here where engine.wantsWordFiles {
                guard let other = heardWords[engine] else { continue }
                var apart: [Double] = []
                for (index, word) in other.enumerated() {
                    let near = one.indices.filter { abs($0 - index) <= 3 && one[$0].word == word.word }
                    if let nearest = near.map({ abs(one[$0].start - word.start) }).min() { apart.append(nearest) }
                }
                let mean = apart.reduce(0, +) / Double(max(apart.count, 1))
                note(String(format: "%@ and parakeet-v3: %d of %d words the same, %.0f ms apart on average, %.0f ms at the most", engine.apiName, apart.count, other.count, mean * 1000, (apart.max() ?? 0) * 1000))
                check(apart.count * 10 >= other.count * 8 && mean < 0.15 && (apart.max() ?? 9) < 1, "\(engine.apiName): its words are heard where Parakeet hears them")
            }
        }

        if let engine = here.first {
            let name = engine.apiName
            // Other kinds of file, and other ways of asking.
            let other = form([("model", "whisper-1")], file: ("clip.wav", clip))
            let fallback = await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: other.type, body: other.body)
            check(fallback.status == 200 && EngineSelfTest.kept(said, in: object(fallback.body)["text"] as? String ?? "") >= 0.9, "serve: another service's model name gets the usual model")

            let compressed = scratch.appendingPathComponent("clip.m4a")
            let wide = await SpeechSelfTest.speak(EngineSelfTest.short, rate: 44100)
            if let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(wide.count)),
               let file = try? AVAudioFile(forWriting: compressed, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2]) {
                buffer.frameLength = AVAudioFrameCount(wide.count)
                for channel in 0..<2 { wide.withUnsafeBufferPointer { buffer.floatChannelData![channel].update(from: $0.baseAddress!, count: wide.count) } }
                try? file.write(from: buffer)
            }
            let aac = (try? Data(contentsOf: compressed)) ?? Data()
            let squeezed = form([("response_format", "text")], file: ("clip.m4a", aac))
            let fromAAC = await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: squeezed.type, body: squeezed.body)
            check(aac.count > 1000 && fromAAC.status == 200 && EngineSelfTest.kept(EngineSelfTest.short, in: String(decoding: fromAAC.body, as: UTF8.self)) >= 0.9, "serve: a compressed stereo file at another rate is written down too")

            // A long upload is kept in a file while it arrives. Most of this one is silence, which is passed over.
            let padded = wav(spoken + [Float](repeating: 0, count: rate * 300))
            let big = form([("response_format", "verbose_json")], file: ("long.wav", padded))
            let began = Date()
            let answered = await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: big.type, body: big.body)
            let whole = object(answered.body)
            note(String(format: "%.1f MB of sound, %.0f s long, answered in %.2f s", Double(padded.count) / 1_048_576, whole["duration"] as? Double ?? 0, Date().timeIntervalSince(began)))
            check(padded.count > HTTPConnection.inMemory && answered.status == 200 && EngineSelfTest.kept(said, in: whole["text"] as? String ?? "") >= 0.9 && abs((whole["duration"] as? Double ?? 0) - length - 300) < 0.01, "serve: a long upload with five minutes of silence is written down, and nothing is made up for the silence")

            let junk = form([], file: ("notes.wav", Data("this is not sound".utf8)))
            let unread = await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: junk.type, body: junk.body)
            check(unread.status == 400 && (object(unread.body)["error"] as? [String: Any])?["code"] as? String == "unreadable", "serve: a file that is not sound is refused")
            let missing = (try? JSONSerialization.data(withJSONObject: ["path": scratch.appendingPathComponent("gone.wav").path])) ?? Data()
            check(await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: "application/json", body: missing).status == 400, "serve: and so is a path with no file at it")
            let absent = Engine.allCases.first { $0 != .mac && !here.contains($0) }
            if let absent {
                let wanted = form([("model", absent.apiName)], file: ("clip.wav", clip))
                check(await ask("POST", "/v1/audio/transcriptions", port: port, token: token, type: wanted.type, body: wanted.body).status == 404, "serve: a model that is not on this Mac is said not to be")
            }
            let left = (try? FileManager.default.contentsOfDirectory(atPath: LocalServer.inbox.path)) ?? []
            check(left.isEmpty, "serve: no upload is kept once it has been written down")

            // The same through MCP.
            func call(_ tool: String, _ arguments: [String: Any]) async -> (text: String, wrong: Bool) {
                let message: [String: Any] = ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": tool, "arguments": arguments]]
                let body = (try? JSONSerialization.data(withJSONObject: message)) ?? Data()
                let result = object(await ask("POST", "/mcp", port: port, token: token, type: "application/json", body: body).body)["result"] as? [String: Any]
                let content = (result?["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
                return (content, result?["isError"] as? Bool ?? true)
            }
            let models = await call("list_models", [:])
            let told = object(Data(models.text.utf8))
            check(!models.wrong && told["default"] as? String == name && (told["models"] as? [[String: Any]])?.count == here.count, "serve: MCP lists the models, the usual one first")
            let heard = await call("transcribe", ["path": onDisk.path])
            check(!heard.wrong && EngineSelfTest.kept(said, in: heard.text) >= 0.9, "serve: MCP writes down a file given by its path")
            let timed = await call("transcribe", ["path": onDisk.path, "format": "json", "words": true])
            let fields = object(Data(timed.text.utf8))
            check(!timed.wrong && fields["text"] as? String == heard.text && ((fields["words"] as? [[String: Any]])?.isEmpty == false) == engine.timesWords, "serve: or as JSON, with the words' times where the model has them")
            let target = scratch.appendingPathComponent("the plan.vtt")
            let saved = await call("transcribe", ["path": onDisk.path, "format": "vtt", "save_to": target.path])
            let written = (try? String(contentsOf: target, encoding: .utf8)) ?? ""
            check(!saved.wrong && saved.text.contains(target.path) && !saved.text.contains("Monday") && written.hasPrefix("WEBVTT\n\n00:00:0") && written.contains("kitchen"), "serve: or into a file, with only a line about it sent back")
            let again = await call("transcribe", ["path": onDisk.path, "save_to": target.path])
            check(again.wrong && (try? String(contentsOf: target, encoding: .utf8)) == written, "serve: and it will not write over a file that is there")
            let nowhere = await call("transcribe", ["path": onDisk.path, "save_to": scratch.appendingPathComponent("no/such/folder.txt").path])
            check(nowhere.wrong, "serve: nor into a folder that is not")
        }

        Preferences.shared.servesApps = false
        LocalServer.shared.apply()
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(LocalServer.shared.state == .off && LocalServer.shared.address == nil, "serve: switched off, the server stops")
        check(await ask("GET", "/", port: port, token: token).status == 0, "serve: and the door is shut")
        try? FileManager.default.removeItem(at: scratch)
    }
}
