import Foundation

/// Measures how much memory one model takes while it is dictated to, with the model that tidies beside it
/// when that is on this Mac.
///
///     DOTSPEAK_HOME=<scratch> DOTSPEAK_MODELS=<folder of models> Dotspeak --bench --memory [--model nano] [--no-tidy] [--seconds 25] [--times 4] [--idle 20]
///
/// The Mac's own voice speaks into memory at the pace of speech, as in a dictation: the model writes along,
/// and what it wrote is tidied when the key would be let go. One model to a run, since the highest figure
/// of a run is kept.
@MainActor
enum MemoryTool {
    /// What Activity Monitor shows as the app's memory, now and at its highest so far, in megabytes.
    nonisolated static func footprint() -> (now: Double, highest: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
    }

    private static func number(_ name: String, _ fallback: Double) -> Double {
        let arguments = CommandLine.arguments
        return arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? Double(arguments[$0 + 1]) : nil } ?? fallback
    }

    /// The processor time this run has used so far, in seconds, all cores added up.
    nonisolated static func worked() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    private static func rest(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    static func run() async -> Int {
        let arguments = CommandLine.arguments
        Models.shared.lookAgain()
        let asked = arguments.firstIndex(of: "--model").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let here = Engine.allCases.filter { $0 != .mac && Models.shared.has($0) }
        guard let engine = asked.flatMap({ name in here.first { $0.rawValue == name } }) ?? (asked == nil ? here.first : nil) else {
            print("No such model in \(Models.root.path). The ones there: \(here.map(\.rawValue).joined(separator: ", ")).")
            return 1
        }
        let tidies = Models.shared.has(.cleanup) && !arguments.contains("--no-tidy")
        let seconds = number("--seconds", 25), times = Int(number("--times", 4)), idle = number("--idle", 20)

        var lines: [String] = []
        var floor = 0.0
        func mark(_ what: String) {
            let memory = footprint()
            let line = String(format: "| %@ | %.0f MB | %.0f MB |", what, memory.now - floor, memory.highest - floor)
            lines.append(line)
            print("     " + line)
        }

        // The voice first: what it takes is no part of a dictation.
        var sound: [Float] = []
        for sample in await BenchTool.spoken() where Double(sound.count) < seconds * 16000 && sample.seconds < 30 {
            sound += sample.sound + [Float](repeating: 0, count: 6400)
        }
        sound = Array(sound.prefix(Int(seconds * 16000)))
        guard !sound.isEmpty else {
            print("The Mac's voice made no sound.")
            return 1
        }
        await rest(1)
        floor = footprint().now
        print(String(format: "     without a model this run takes %.0f MB; the figures below are what comes on top", floor))

        let loading = Date()
        guard await Scribes.shared.scribe(for: engine) != nil else {
            print("\(engine.title) could not be loaded.")
            return 1
        }
        mark("\(engine.title) loaded")
        print(String(format: "     ready in %.2f s", Date().timeIntervalSince(loading)))
        if tidies {
            Polisher.shared.prepare()
            let began = Date()
            while !Polisher.shared.isReady, Date().timeIntervalSince(began) < 300 { await rest(0.05) }
            guard Polisher.shared.isReady else {
                print("The model that tidies could not be loaded.")
                return 1
            }
            mark("and the model that tidies")
            print(String(format: "     ready in %.2f s", Date().timeIntervalSince(began)))
        }

        Listener.real = true
        Listener.showsWords = arguments.contains("--mac-words")
        var texts: [String] = []
        /// One dictation at the pace of speech. `asleep`: the models are not in memory, and are asked for
        /// the moment the key would go down.
        func dictate(_ label: String, asleep: Bool) async {
            let before = worked()
            if asleep {
                Scribes.shared.prepare(engine)
                if tidies { Polisher.shared.prepare() }
            }
            let along = Listener()
            nonisolated(unsafe) var first: Date?
            nonisolated(unsafe) var firstOwn: Date?
            along.onHeard = { _ in if first == nil { first = Date() } }
            let watching = Task.detached {
                while !Task.isCancelled {
                    if firstOwn == nil, Scribes.shared.isReady(engine) { firstOwn = Date() }
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
            }
            along.begin(rate: 16000, language: "en-US", terms: [], engine: engine)
            var given = 0
            let start = Date()
            while given < sound.count {
                let end = min(given + 800, sound.count)
                along.give(Array(sound[given..<end]), rate: 16000)
                given = end
                let due = start.addingTimeInterval(Double(given) / 16000)
                if due > Date() { await rest(due.timeIntervalSinceNow) }
            }
            let letGo = Date()
            nonisolated(unsafe) var written: String?
            along.end { written = $0 }
            while written == nil, Date().timeIntervalSince(letGo) < 60 { await rest(0.005) }
            let waited = Date().timeIntervalSince(letGo)
            var text = written ?? ""
            var tidying = 0.0
            if tidies, !text.isEmpty {
                let began = Date()
                let tidy: String? = await withCheckedContinuation { done in
                    Polisher.shared.tidy(text, within: 20) { done.resume(returning: $0) }
                }
                tidying = Date().timeIntervalSince(began)
                text = tidy ?? text
            }
            watching.cancel()
            mark(label)
            print(String(format: "     the text was there %.2f s after the end%@; %.1f s of processor time", waited, tidies ? String(format: ", and tidied %.2f s after that", tidying) : "", worked() - before))
            if asleep {
                print(String(format: "     begun with nothing in memory: the model was ready %.2f s after the key, the first words were shown after %.2f s", (firstOwn ?? Date()).timeIntervalSince(start), (first ?? Date()).timeIntervalSince(start)))
                print("     \(texts.last == text ? "the text is the same as before, to the letter" : "THE TEXT DIFFERS: \(text)")")
            }
            if texts.isEmpty { print("     wrote: \(text.prefix(110))") }
            texts.append(text)
        }
        for turn in 1...max(times, 1) {
            await dictate(String(format: "dictation %d, %.0f s%@", turn, Double(sound.count) / 16000, tidies ? ", tidied" : ""), asleep: false)
            await rest(2)
        }
        if idle > 0 {
            await rest(idle)
            mark(String(format: "%.0f s later, nothing said", idle))
        }
        if arguments.contains("--rest") {
            Scribes.shared.forget()
            Polisher.shared.forget()
            await Scribes.shared.turn()
            await rest(5)
            mark("the models let go")
            await dictate("a dictation begun with them let go", asleep: true)
            await rest(idle)
            mark(String(format: "%.0f s later, nothing said", idle))
            Scribes.shared.forget()
            Polisher.shared.forget()
            await Scribes.shared.turn()
            await rest(5)
            mark("let go again")
        }

        print("")
        print("Measured with Dotspeak \(App.version), \(engine.title)\(tidies ? " and Tidy with a model" : ""), on top of \(Int(floor.rounded())) MB without them.")
        print("")
        print("| | Memory | Highest so far |")
        print("| --- | --- | --- |")
        lines.forEach { print($0) }
        return 0
    }
}
