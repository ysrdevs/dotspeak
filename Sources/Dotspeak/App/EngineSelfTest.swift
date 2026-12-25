import AVFoundation
import CoreML
import Foundation

/// A check of the models that can write speech down in place of the Mac's own recognition.
///
/// Each model is fetched the way the app fetches it, but from a folder on this Mac and into the scratch home.
/// Then the Mac's voice speaks into memory, with nothing played and no microphone, and the model writes down
/// what it said. macOS is asked nothing and the network is not used.
///
///     DOTSPEAK_HOME=<scratch> DOTSPEAK_MODEL_SOURCE=file:///<folder of models>/ Dotspeak --self-test engines
///
/// DOTSPEAK_UNITS=cpu|gpu|ne|all picks what the big model runs on, to compare. DOTSPEAK_NANO_CLIPS=<folder>
/// and DOTSPEAK_T2_CLIPS=<folder> name the clips the conversions of Transcribe 2 Nano and Transcribe 2 left,
/// with what the original model wrote for each: the model in the app must write the same.
/// DOTSPEAK_ENGINES=nano,transcribe checks only those.
@MainActor
enum EngineSelfTest {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }
    private static func note(_ what: String) { print("     \(what)") }

    nonisolated static let short = "Hello, this is a test of dictation. The quick brown fox jumps over the lazy dog."
    nonisolated static let sentences = [
        "On Monday the team met to go over the plan for the new kitchen.",
        "The cabinets arrive in three weeks, and the counters a week after that.",
        "Can you send me the measurements for the window above the sink?",
        "I think the old floor has to come up before anything else happens.",
        "We agreed to keep the budget under twenty thousand dollars.",
        "Nobody wants to paint the ceiling, so we will hire someone for that.",
        "Please remind me to call the electrician on Thursday morning.",
        "After lunch we walked through the garden and counted the apple trees.",
        "There were seven of them, and two looked as if they would not last the winter.",
        "That is everything for today. Thank you for listening.",
    ]
    nonisolated static let long = sentences.joined(separator: " ")

    nonisolated static func units(_ engine: Engine) -> MLComputeUnits {
        switch App.environment["DOTSPEAK_UNITS"] {
        case "cpu": return .cpuOnly
        case "gpu": return .cpuAndGPU
        case "ne": return .cpuAndNeuralEngine
        case "all": return .all
        default: return engine == .parakeet ? .cpuAndNeuralEngine : Nano.fastest
        }
    }

    /// What the original model wrote for one clip, in one language and one way of writing.
    private struct Clips: Decodable {
        struct Run: Decodable {
            var language: String
            var mode: String
            var text: String
        }
        struct Clip: Decodable { var runs: [Run] }
        var clips: [String: Clip]
    }

    /// A sound file at 16 kHz as plain numbers.
    nonisolated private static func samples(_ url: URL) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate == 16000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
    }

    /// The app's Transcribe 2 Nano against the original's own words, clip by clip.
    private static func compare(_ name: String, _ folder: URL, clips: URL) async {
        guard let expected = try? JSONDecoder().decode(Clips.self, from: Data(contentsOf: clips.appendingPathComponent("expected.json"))) else {
            check(false, "\(name): the clips' expected texts can be read")
            return
        }
        let unit = units(.nano)
        let result: (same: Int, runs: Int, seconds: Double, took: Double, lines: [String]) = await Task.detached(priority: .userInitiated) {
            guard let nano = try? Nano(folder: folder, units: unit) else { return (0, 0, 0, 0, ["the model did not load"]) }
            var same = 0
            var runs = 0
            var seconds = 0.0
            var lines: [String] = []
            _ = try? nano.write([Float](repeating: 0, count: 16000), language: "en-US", tidy: false)
            let began = Date()
            for (name, clip) in expected.clips.sorted(by: { $0.key < $1.key }) {
                let sound = EngineSelfTest.samples(clips.appendingPathComponent(name))
                guard !sound.isEmpty else {
                    lines.append("\(name): could not be read")
                    runs += clip.runs.count
                    continue
                }
                for run in clip.runs {
                    runs += 1
                    seconds += Double(sound.count) / 16000
                    let got = (try? nano.write(sound, language: run.language == "auto" ? nil : run.language, tidy: run.mode == "clean")) ?? "(failed)"
                    if got == run.text {
                        same += 1
                    } else {
                        lines.append("\(name) \(run.language) \(run.mode)\n       original: \(run.text)\n       here:     \(got)")
                    }
                }
            }
            return (same, runs, seconds, Date().timeIntervalSince(began), lines)
        }.value
        result.lines.forEach(note)
        note(String(format: "%@: %d of %d runs word for word as the original; %.0f s of sound in %.1f s", name, result.same, result.runs, result.seconds, result.took))
        // The 8-bit weights change a mark here and there, and the one clip longer than the model takes at
        // once is cut elsewhere here than in the original.
        check(result.runs >= 40 && result.same >= result.runs - max(4, result.runs / 20), "\(name): the model in the app writes what the original model writes")
    }

    /// How many of a sentence's words are in a text, from 0 to 1.
    nonisolated static func kept(_ said: String, in text: String) -> Double {
        func words(_ text: String) -> [String] {
            text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let wanted = words(said)
        var have: [String: Int] = [:]
        for word in words(text) { have[word, default: 0] += 1 }
        var found = 0
        for word in wanted where (have[word] ?? 0) > 0 {
            have[word]! -= 1
            found += 1
        }
        return wanted.isEmpty ? 1 : Double(found) / Double(wanted.count)
    }

    static func run() async -> Int {
        guard App.scratchHome != nil, App.environment["DOTSPEAK_MODEL_SOURCE"]?.hasPrefix("file://") == true else {
            print("needs DOTSPEAK_HOME=<scratch> and DOTSPEAK_MODEL_SOURCE=file:///<folder of models>/")
            return 1
        }
        let rate = 16000.0
        let brief = await SpeechSelfTest.speak(short, rate: rate)
        // The voice is given one sentence at a time, with a breath between, as a person would speak.
        var whole: [Float] = []
        for sentence in sentences {
            whole += await SpeechSelfTest.speak(sentence, rate: rate)
            whole += [Float](repeating: 0, count: 6400)
        }
        note(String(format: "the Mac's voice made %.1f and %.1f seconds of sound", Double(brief.count) / rate, Double(whole.count) / rate))
        check(brief.count > 32000 && whole.count > 20 * 16000, "engines: the Mac's voice speaks into memory, with nothing played")
        let studio = await SpeechSelfTest.speak(short, rate: 48000)

        let only = App.environment["DOTSPEAK_ENGINES"].map { Set($0.split(separator: ",").map(String.init)) }
        for engine in Engine.allCases where engine != .mac && only?.contains(engine.rawValue) != false {
            let name = engine.rawValue
            guard !engine.files.isEmpty, Models.shared.canFetch(engine) else {
                note("\(name): no files to fetch, not checked")
                continue
            }
            // Fetched as the app fetches it.
            check(!Models.shared.has(engine), "\(name): not here before it is fetched")
            var steps = 0
            let watch = NotificationCenter.default.addObserver(forName: Models.changed, object: nil, queue: .main) { _ in steps += 1 }
            let began = Date()
            let arrived = await withCheckedContinuation { done in Models.shared.fetch(engine) { done.resume(returning: $0) } }
            NotificationCenter.default.removeObserver(watch)
            note(String(format: "%@: %@ fetched and checked in %.1f s", name, engine.size, Date().timeIntervalSince(began)))
            check(arrived && Models.shared.has(engine), "\(name): every file arrives and matches its checksum")
            check(steps >= 3, "\(name): the download says how far it has come")
            check(!Models.shared.isFetching(engine) && Models.shared.progress[engine] == nil, "\(name): and is over when it is done")
            if let small = engine.files.min(by: { $0.size < $1.size }) {
                let file = Models.folder(engine).appendingPathComponent(small.path)
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent("dotspeak-check-" + UUID().uuidString)
                var data = (try? Data(contentsOf: file)) ?? Data()
                check(Models.matches(file, small), "\(name): a file as it should be is taken")
                if !data.isEmpty { data[data.count / 2] ^= 1 }
                try? data.write(to: copy)
                check(!Models.matches(copy, small), "\(name): a file with one bit changed is not")
                try? FileManager.default.removeItem(at: copy)
            }

            let folder = Models.folder(engine)
            let unit = units(engine)
            let clips = App.environment[engine == .nano ? "DOTSPEAK_NANO_CLIPS" : "DOTSPEAK_T2_CLIPS"]
            if engine != .parakeet, let clips {
                await compare(name, folder, clips: URL(fileURLWithPath: clips, isDirectory: true))
            }
            await tryOut(name, brief: brief, whole: whole) {
                switch engine {
                case .nano, .transcribe: return try Nano(folder: folder, units: unit)
                default: return try Parakeet(folder: folder, units: unit, encoder: "Encoder_v2")
                }
            }

            // A whole dictation through the listener, with sound at a microphone's rate.
            Preferences.shared.engine = engine
            check(Scribes.current(language: "en-US") == engine, "\(name): chosen and here, it writes the next dictation")
            check(Scribes.current(language: "th-TH") == .mac, "\(name): but not one in a language it does not know")
            Listener.real = true
            Listener.showsWords = false
            let listener = Listener()
            var problem: String?
            listener.onProblem = { problem = $0 }
            listener.begin(rate: 48000, language: "en-US", terms: [], engine: engine)
            var at = 0
            while at < studio.count {
                let end = min(at + 2400, studio.count)
                listener.give(Array(studio[at..<end]), rate: 48000)
                at = end
            }
            let ended = Date()
            var said: String?
            listener.end { said = $0 }
            while said == nil, problem == nil, Date().timeIntervalSince(ended) < 60 { try? await Task.sleep(nanoseconds: 20_000_000) }
            Listener.real = false
            Listener.showsWords = true
            note(String(format: "%@: a dictation of %.1f s was written down %.2f s after it ended, model loading included", name, Double(studio.count) / 48000, Date().timeIntervalSince(ended)))
            note("heard: \(said ?? "nothing")")
            check(problem == nil && kept(short, in: said ?? "") >= 0.9, "\(name): a dictation heard at 48 kHz comes back written down by the model")
            check(Scribes.shared.isReady(engine), "\(name): and stays loaded for the next one")

            // The same as it is spoken: the sound comes in at the pace of speech, and the model writes along.
            // It ends as a dictation does: a sentence is finished, and the key is let go a moment later.
            var spoken = Array(whole.prefix(22 * 16000))
            if let last = (0..<(spoken.count / 800)).last(where: { piece in spoken[(piece * 800)..<(piece * 800 + 800)].allSatisfy { abs($0) < 0.003 } }) {
                spoken = Array(spoken.prefix(last * 800)) + [Float](repeating: 0, count: 6400)
            }
            let asked = Date()
            let atOnce: String? = await withCheckedContinuation { done in
                Scribes.shared.write(spoken, with: engine, language: "en-US", tidy: true) { done.resume(returning: $0) }
            }
            let once = Date().timeIntervalSince(asked)
            Listener.real = true
            Listener.showsWords = false
            let along = Listener()
            nonisolated(unsafe) var shown: [String] = []
            along.onHeard = { shown.append($0) }
            along.begin(rate: 16000, language: "en-US", terms: [], engine: engine)
            var given = 0
            let start = Date()
            while given < spoken.count {
                let end = min(given + 800, spoken.count)
                along.give(Array(spoken[given..<end]), rate: 16000)
                given = end
                let due = start.addingTimeInterval(Double(given) / 16000)
                if due > Date() { try? await Task.sleep(nanoseconds: UInt64(due.timeIntervalSinceNow * 1_000_000_000)) }
            }
            let let_go = Date()
            var written: String?
            along.end { written = $0 }
            while written == nil, Date().timeIntervalSince(let_go) < 60 { try? await Task.sleep(nanoseconds: 5_000_000) }
            let waited = Date().timeIntervalSince(let_go)
            Listener.real = false
            Listener.showsWords = true
            note(String(format: "%@: spoken for %.0f s, it showed its words %d times and the text was there %.2f s after the end. Written at the end, it takes %.2f s", name, Double(spoken.count) / 16000, shown.count, waited, once))
            note("along: \(written ?? "nothing")")
            check(shown.count >= 8 && kept(String(shown[shown.count / 2].prefix(30)), in: atOnce ?? "") >= 0.8, "\(name): while it is spoken, the model's own words are shown")
            check(kept(atOnce ?? "-", in: written ?? "") >= 0.95 && kept(written ?? "-", in: atOnce ?? "") >= 0.95, "\(name): written along, the text is what it is written at once")
            check(waited < max(0.25, once * 2 + 0.1), "\(name): and it is there no later than it would be written at the end")

            // Left alone for a while the model leaves memory. A dictation begun then loses nothing: the sound
            // is kept from the first moment, and written when the model is back.
            Rest.pace = 0.2
            Rest.used()
            let leaving = Date()
            while Scribes.shared.loaded != nil, Date().timeIntervalSince(leaving) < 10 { try? await Task.sleep(nanoseconds: 20_000_000) }
            check(Rest.resting && Scribes.shared.loaded == nil, "\(name): nothing dictated for a while, it leaves memory")
            Rest.pace = nil
            // Whoever dictates has just touched the Mac, though nobody may have while these checks ran.
            let touched = Rest.untouched
            Rest.untouched = { 0 }
            Listener.real = true
            Listener.showsWords = false
            let woken = Listener()
            Rest.wake()
            woken.begin(rate: 16000, language: "en-US", terms: [], engine: engine)
            var fed = 0
            let waking = Date()
            while fed < spoken.count {
                let end = min(fed + 800, spoken.count)
                woken.give(Array(spoken[fed..<end]), rate: 16000)
                fed = end
                // Four times the pace of speech: the check is of what is kept, not of when.
                let due = waking.addingTimeInterval(Double(fed) / 64000)
                if due > Date() { try? await Task.sleep(nanoseconds: UInt64(due.timeIntervalSinceNow * 1_000_000_000)) }
            }
            let released = Date()
            var whole2: String?
            woken.end { whole2 = $0 }
            while whole2 == nil, Date().timeIntervalSince(released) < 60 { try? await Task.sleep(nanoseconds: 5_000_000) }
            Listener.real = false
            Listener.showsWords = true
            check(whole2 == atOnce && !Rest.resting && Scribes.shared.loaded == engine, "\(name): a dictation begun the moment the key goes down is written whole, from its first word")
            Rest.untouched = touched

            if engine == .parakeet {
                // Made ready for its chip once, it is ready again in a moment. More than one try: on a busy Mac
                // the moment can pass, and then it rightly begins on the processor.
                _ = try? Parakeet(folder: folder, units: .cpuAndNeuralEngine)
                var stays = false, same = false
                for _ in 0..<5 where !(stays && same) {
                    Scribes.shared.forget()
                    let fresh = try? await Transcriber.write(whole, with: engine, language: "en", tidy: true, timed: true)
                    let one = await Scribes.shared.scribe(for: engine)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    let later = await Scribes.shared.scribe(for: engine)
                    let warm = try? await Transcriber.write(whole, with: engine, language: "en", tidy: true, timed: true)
                    stays = one != nil && one === later
                    same = fresh != nil && fresh?.text == warm?.text && fresh?.words == warm?.words
                }
                check(stays, "\(name): loaded again, it begins with the quick copy and stays with it")
                check(same, "\(name): so a recording begun with nothing in memory is written to the letter as it is later")
            }

            if engine.wantsWordFiles, Models.shared.canFetchWordFiles {
                // What times its words is fetched apart from it, and only when asked for.
                check(!engine.timesWords && !Models.shared.hasWordFiles, "\(name): it times no words until the files for that are fetched")
                let came = await withCheckedContinuation { done in Models.shared.fetchWordFiles { done.resume(returning: $0) } }
                check(came && Models.shared.hasWordFiles && engine.timesWords && !Models.shared.isFetchingWordFiles, "\(name): they arrive whole (\(WordFiles.size)), in a folder of their own")
                let timed = try? await Transcriber.write(whole, with: engine, language: "en", tidy: true, timed: true)
                let words = timed?.words ?? []
                check(words.count >= 100 && words.map(\.text).joined(separator: " ") == timed?.text && zip(words, words.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-6 },
                      "\(name): and then every word has its time, without the model being loaded again (\(words.count) words)")
                // Only the local server asks for the times, and switched off it takes what answers with it.
                let held = await Scribes.shared.holdsWordTimes()
                Preferences.shared.servesApps = false
                LocalServer.shared.apply()
                let kept = await Scribes.shared.holdsWordTimes()
                check(held && !kept && Scribes.shared.loaded == engine, "\(name): the local server switched off, what timed the words leaves memory and the model stays")
                let again = try? await Transcriber.write(whole, with: engine, language: "en", tidy: true, timed: true)
                check(again?.words.count == words.count, "\(name): and asked again, the words are timed again")
            }

            Models.shared.remove(engine)
            if engine.wantsWordFiles {
                check(!Models.shared.hasWordFiles && !FileManager.default.fileExists(atPath: Models.wordsFolder.path), "\(name): the last Transcribe model gone, so is what timed its words")
            }
            check(!Models.shared.has(engine) && !FileManager.default.fileExists(atPath: folder.path), "\(name): removed, its files are gone")
            check(Scribes.current(language: "en-US") == .mac, "\(name): and the Mac's own writes the next dictation")
            Preferences.shared.engine = .mac
        }
        // A place that has nothing, then one that has the files under flat names: the second is asked.
        if let source = App.environment["DOTSPEAK_MODEL_SOURCE"], App.environment["DOTSPEAK_MODEL_MIRROR"] != nil, source.contains("nowhere") {
            check(Engine.nano.sources.count == 2 && Engine.nano.sources[1].flat, "mirror: a second place is known")
        }
        // With --network: one small file from where the app really fetches it, to see that the address answers
        // and what comes is what is expected.
        if CommandLine.arguments.contains("--network"), let small = Engine.parakeetFiles.first(where: { $0.path == "parakeet_vocab.json" }), let from = URL(string: Engine.parakeetSource + small.path) {
            do {
                let file = try await Fetch.file(from) { _ in }
                check(Models.matches(file, small), "network: Parakeet's word list comes from Hugging Face as it was when the model was added")
                try? FileManager.default.removeItem(at: file)
            } catch {
                check(false, "network: Parakeet's word list comes from Hugging Face (\(error))")
            }
            // The same for the models kept on GitHub: the smallest and the word list of each.
            for model in [Engine.nano, .transcribe] {
                // The real places, whatever this run was told to use in their stead: every file but the two
                // big ones from Hugging Face, and two small ones from GitHub.
                let first = (model == .nano ? Engine.nanoSource : Engine.transcribeSource).flatMap { URL(string: $0) }.map { ModelSource($0) }
                check(first?.base.host == "huggingface.co", "network: \(model.rawValue) comes from Hugging Face first")
                var right = 0
                var asked = 0
                for file in model.files where file.size < 1_000_000 {
                    guard let first else { break }
                    asked += 1
                    if let fetched = try? await Fetch.file(first.address(of: file.path), progress: { _ in }) {
                        if Models.matches(fetched, file) { right += 1 }
                        try? FileManager.default.removeItem(at: fetched)
                    }
                }
                check(asked >= 8 && right == asked, "network: \(right) of \(asked) small files of \(model.rawValue) come from Hugging Face as the app expects them")
                guard let base = URL(string: Engine.mirror + model.folderName + "/") else { continue }
                let mirror = ModelSource(base, flat: true)
                for file in model.files where file.path == "vocab.json" || file.path == "Decoder8.mlmodelc/analytics/coremldata.bin" {
                    do {
                        let fetched = try await Fetch.file(mirror.address(of: file.path)) { _ in }
                        check(Models.matches(fetched, file), "network: \(model.rawValue)'s \(file.path) comes from GitHub as the app expects it")
                        try? FileManager.default.removeItem(at: fetched)
                    } catch {
                        check(false, "network: \(model.rawValue)'s \(file.path) comes from GitHub (\(error))")
                    }
                }
            }
            // What times the words of the Transcribe models: every file but the big one from Hugging Face, and
            // two from GitHub.
            let wordsFirst = WordFiles.source.flatMap { URL(string: $0) }.map { ModelSource($0) }
            check(wordsFirst?.base.host == "huggingface.co", "network: the word times come from Hugging Face first")
            var timed = 0
            for file in WordFiles.files where file.size < 1_000_000 {
                guard let wordsFirst, let fetched = try? await Fetch.file(wordsFirst.address(of: file.path), progress: { _ in }) else { continue }
                if Models.matches(fetched, file) { timed += 1 }
                try? FileManager.default.removeItem(at: fetched)
            }
            check(timed == 4, "network: \(timed) of 4 small files of the word times come from Hugging Face as the app expects them")
            if let base = URL(string: Engine.mirror + WordFiles.publishedWith + "/") {
                let mirror = ModelSource(base, flat: true)
                for file in WordFiles.files where file.path == "timing.json" || file.path == "Timing8.mlmodelc/model.mil" {
                    do {
                        let fetched = try await Fetch.file(mirror.address(of: file.path)) { _ in }
                        check(Models.matches(fetched, file), "network: the word times' \(file.path) comes from GitHub as the app expects it")
                        try? FileManager.default.removeItem(at: fetched)
                    } catch {
                        check(false, "network: the word times' \(file.path) comes from GitHub (\(error))")
                    }
                }
            }
            do {
                let file = try await Fetch.file(URL(string: Engine.parakeetSource + "no-such-file.bin")!) { _ in }
                try? FileManager.default.removeItem(at: file)
                check(false, "network: a file that is not there is an error")
            } catch {
                check(true, "network: a file that is not there is an error")
            }
        }
        return SelfTest.finish()
    }

    private static func tryOut(_ name: String, brief: [Float], whole: [Float], make: @escaping @Sendable () throws -> Scribe) async {
        let result: (lines: [String], checks: [(Bool, String)]) = await Task.detached(priority: .userInitiated) {
            var lines: [String] = []
            var checks: [(Bool, String)] = []
            func timed<T>(_ body: () throws -> T) rethrows -> (T, Double) {
                let began = Date()
                let value = try body()
                return (value, Date().timeIntervalSince(began))
            }
            do {
                let (scribe, loading) = try timed { try make() }
                lines.append(String(format: "%@ loaded in %.2f s", name, loading))
                let (first, cold) = try timed { try scribe.write(brief, language: "en-US", tidy: false) }
                let (again, warm) = try timed { try scribe.write(brief, language: "en-US", tidy: false) }
                lines.append(String(format: "%.1f s of sound: %.3f s the first time, %.3f s after", Double(brief.count) / 16000, cold, warm))
                lines.append("heard: \(first)")
                checks.append((EngineSelfTest.kept(EngineSelfTest.short, in: first) >= 0.9, "\(name): a sentence is written down"))
                checks.append((first == again, "\(name): the same sound gives the same text"))
                let (longer, took) = try timed { try scribe.write(whole, language: "en-US", tidy: false) }
                lines.append(String(format: "%.1f s of sound in %.3f s", Double(whole.count) / 16000, took))
                lines.append("heard: \(longer)")
                let share = EngineSelfTest.kept(EngineSelfTest.long, in: longer)
                lines.append(String(format: "%.0f %% of the words are there", share * 100))
                checks.append((share >= 0.93, "\(name): a text longer than the model takes at once comes out whole"))
                let quiet = try scribe.write([Float](repeating: 0, count: 48000), language: "en-US", tidy: false)
                checks.append((quiet.isEmpty, "\(name): silence is written down as nothing" + (quiet.isEmpty ? "" : " (got: \(quiet))")))
                let tiny = try scribe.write([Float](repeating: 0, count: 800), language: "en-US", tidy: false)
                checks.append((tiny.isEmpty, "\(name): a twentieth of a second is nothing"))
            } catch {
                checks.append((false, "\(name): runs (\(error))"))
            }
            return (lines, checks)
        }.value
        result.lines.forEach(note)
        result.checks.forEach { check($0.0, $0.1) }
    }
}
