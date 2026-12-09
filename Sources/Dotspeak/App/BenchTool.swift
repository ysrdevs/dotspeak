import AVFoundation
import Foundation

/// Measures the models on this Mac: how many words each gets wrong, and how long each takes.
///
///     DOTSPEAK_HOME=<scratch> DOTSPEAK_MODELS=<folder of models> Dotspeak --bench [<folder of recordings>] [--out <file.md>]
///
/// With no folder, the Mac's own voice speaks made-up sentences straight into memory: nothing is played, no
/// microphone is used and nothing is fetched, so anyone with a Mac gets the same sound. With a folder, every
/// sound file in it that has a text file of the same name beside it is written down and compared with that text.
@MainActor
enum BenchTool {
    struct Sample {
        var name: String
        var text: String
        /// One channel at 16 kHz.
        var sound: [Float]
        var seconds: Double { Double(sound.count) / 16000 }
    }

    /// What is spoken when no recordings are given. No numbers and no names: how those are written is a
    /// matter of style, and would be counted as mistakes.
    static let sentences = [
        "Thanks for the update, I will take a look after lunch.",
        "Can you send me the photos from the weekend when you get a chance?",
        "The train was late again this morning, so I missed the first meeting.",
        "Please remind me to water the plants before we leave on Friday.",
        "I think the blue one looks better, but the green one is cheaper.",
        "We should talk about the budget before the end of the month.",
        "The kitchen light is still broken and nobody has called the landlord.",
        "Let me know if the new schedule works for you and your team.",
        "She left her umbrella at the restaurant and had to go back for it.",
        "It was raining when we left, but the sun came out by the afternoon.",
        "I read the whole report last night. Most of it is fine, but the summary at the end needs another pass. Could you tighten it up before we send it out?",
        "The garden is finally coming along. We planted tomatoes and beans along the fence, and the herbs are in pots by the kitchen door. If the weather holds, there should be something to pick by the summer.",
        "Here is what I would like to do this week. First, finish the draft and share it with the group. Then collect the comments, and decide which of them to take on board. After that we can book a room and walk everyone through the changes.",
        "Moving house was harder than we expected. The van was too small, so it took three trips, and the piano would not fit through the front door. In the end a neighbor helped us take a window out. We slept on the floor the first night, with boxes all around us, and nobody could find the kettle.",
    ]

    /// A long talk, to see what a recording longer than a model takes at once costs: the sentences one after another.
    static var talk: String { (sentences + sentences).joined(separator: " ") }

    /// The words of a text as they are compared: small letters, no marks.
    nonisolated static func words(_ text: String) -> [String] {
        let folded = text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "-", with: " ")
        return folded.split(whereSeparator: { $0.isWhitespace }).map { word in
            String(word.filter { $0.isLetter || $0.isNumber || $0 == "'" })
        }.filter { !$0.isEmpty }
    }

    /// How many words must be changed, added or taken out to make one text of the other.
    nonisolated static func mistakes(_ written: String, against text: String) -> (wrong: Int, of: Int) {
        let a = words(text), b = words(written)
        guard !a.isEmpty else { return (b.count, 0) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var last = row[0]
            row[0] = i
            if b.isEmpty { continue }
            for j in 1...b.count {
                let kept = row[j]
                row[j] = a[i - 1] == b[j - 1] ? last : min(last, row[j], row[j - 1]) + 1
                last = kept
            }
        }
        return (row[b.count], a.count)
    }

    static func samples(in folder: URL) async -> [Sample] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
        var result: [Sample] = []
        for file in files where ["wav", "flac", "m4a", "mp3", "aiff", "aif", "caf"].contains(file.pathExtension.lowercased()) {
            guard let text = try? String(contentsOf: file.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8),
                  let sound = try? await Sound.samples(of: file), !sound.isEmpty else { continue }
            result.append(Sample(name: file.lastPathComponent, text: text, sound: sound))
        }
        return result
    }

    static func spoken() async -> [Sample] {
        var result: [Sample] = []
        let breath = [Float](repeating: 0, count: 6400)
        for (index, text) in sentences.enumerated() {
            // A sentence at a time: the voice stops short when it is given a long text at once.
            var sound: [Float] = []
            for sentence in text.components(separatedBy: ". ").map({ $0.hasSuffix(".") || $0.hasSuffix("?") ? $0 : $0 + "." }) {
                let piece = await SpeechSelfTest.speak(sentence, rate: 16000)
                sound += (sound.isEmpty ? [] : breath) + piece
            }
            if !sound.isEmpty { result.append(Sample(name: "spoken \(index + 1)", text: text, sound: sound)) }
        }
        // The long talk is the same sound end to end, with a breath between the pieces.
        let once = result.reduce(into: [Float]()) { $0 += $1.sound + breath }
        if !once.isEmpty { result.append(Sample(name: "the long talk", text: talk, sound: once + once)) }
        return result
    }

    private static func write(_ sound: [Float], with engine: Engine) async -> (text: String?, took: Double) {
        let began = Date()
        let text: String? = await withCheckedContinuation { done in
            Scribes.shared.write(sound, with: engine, language: "en-US", tidy: false) { done.resume(returning: $0) }
        }
        return (text, Date().timeIntervalSince(began))
    }

    private static func chip() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var name = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0)
        return String(cString: name)
    }

    static func run() async -> Int {
        let arguments = CommandLine.arguments
        if arguments.contains("--memory") { return await MemoryTool.run() }
        let at = arguments.firstIndex(of: "--bench") ?? 0
        let folder = arguments.indices.contains(at + 1) && !arguments[at + 1].hasPrefix("--") ? URL(fileURLWithPath: arguments[at + 1], isDirectory: true) : nil
        let out = arguments.firstIndex(of: "--out").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let samples = folder == nil ? await spoken() : await samples(in: folder!)
        guard !samples.isEmpty else {
            print(folder == nil ? "The Mac's voice made no sound." : "No recording with a text beside it was found in \(folder!.path).")
            return 1
        }
        Models.shared.lookAgain()
        let engines = Engine.allCases.filter { $0 != .mac && Models.shared.has($0) }
        guard !engines.isEmpty else {
            print("No model was found in \(Models.root.path). Point DOTSPEAK_MODELS at the folder that holds them.")
            return 1
        }
        let total = samples.reduce(0) { $0 + $1.seconds }
        let short = samples.filter { $0.seconds < 8 }
        let longest = samples.max { $0.seconds < $1.seconds }!
        var lines: [String] = []
        lines.append("Measured with Dotspeak \(App.version) on \(chip()), macOS \(ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: "")).")
        lines.append("")
        lines.append(folder == nil
            ? "\(samples.count) pieces of English, \(Int(total.rounded())) seconds in all, spoken by the Mac's own voice."
            : "\(samples.count) recordings, \(Int(total.rounded())) seconds in all.")
        lines.append("")
        lines.append("| Model | On disk | Words wrong | A short dictation | The longest, \(Int(longest.seconds.rounded())) s | Faster than speech |")
        lines.append("| --- | --- | --- | --- | --- | --- |")
        var steps: [String] = []
        let lengths: [Double] = [2, 5, 10, 20, 30, 60].filter { $0 <= longest.seconds }
        for engine in engines {
            let loading = Date()
            guard await Scribes.shared.scribe(for: engine) != nil else {
                print("\(engine.title) could not be loaded.")
                continue
            }
            let loaded = Date().timeIntervalSince(loading)
            var wrong = 0, of = 0
            var spent = 0.0
            var quick: [Double] = []
            var long = 0.0
            for sample in samples {
                // Twice, and the quicker counts: the first time through pays for things the next does not.
                let first = await write(sample.sound, with: engine)
                let second = await write(sample.sound, with: engine)
                let took = min(first.took, second.took)
                let counted = mistakes(second.text ?? "", against: sample.text)
                wrong += counted.wrong
                of += counted.of
                spent += took
                if sample.seconds < 8 { quick.append(took) }
                if sample.name == longest.name { long = took }
                if App.environment["DOTSPEAK_SHOW"] != nil, counted.wrong > 0 { print("     \(engine.title), \(sample.name): \(counted.wrong) of \(counted.of) wrong\n       said: \(sample.text)\n       wrote: \(second.text ?? "nothing")") }
            }
            quick.sort()
            let middle = quick.isEmpty ? 0 : quick[quick.count / 2]
            lines.append(String(format: "| %@ | %@ | %.1f %% | %@ | %.2f s | %.0f× |", engine.title, engine.size, of == 0 ? 0 : Double(wrong) * 100 / Double(of),
                                short.isEmpty ? "–" : String(format: "%.2f s", middle), long, total / max(spent, 0.001)))
            print(String(format: "     %@ was ready in %.1f s", engine.title, loaded))
            // How long the start of the longest takes, by how much of it there is: what writing while it is
            // still being said costs.
            var row = "| \(engine.title) |"
            for length in lengths {
                let piece = Array(longest.sound.prefix(Int(length * 16000)))
                let first = await write(piece, with: engine)
                let second = await write(piece, with: engine)
                row += String(format: " %.2f s |", min(first.took, second.took))
            }
            steps.append(row)
            Scribes.shared.forget()
            await Scribes.shared.turn()
        }
        lines.append("")
        lines.append("How long the first seconds of a recording take to write:")
        lines.append("")
        lines.append("| Model |" + lengths.map { " \(Int($0)) s |" }.joined())
        lines.append("| --- |" + lengths.map { _ in " --- |" }.joined())
        lines += steps
        let report = lines.joined(separator: "\n") + "\n"
        print(report)
        if let out { try? report.write(toFile: out, atomically: true, encoding: .utf8) }
        return 0
    }
}
