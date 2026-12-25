import AppKit
import CoreML
import CryptoKit

/// What writes the words down.
enum Engine: String, CaseIterable {
    /// macOS's own speech recognition: nothing to fetch.
    case mac
    /// NVIDIA's Parakeet TDT 0.6B v3.
    case parakeet
    /// Cohere's Transcribe 2 Nano.
    case nano
    /// Cohere's Transcribe 2, the large one.
    case transcribe

    var title: String {
        switch self {
        case .mac: return "Mac's Own"
        case .parakeet: return "Parakeet"
        case .nano: return "Transcribe 2 Nano"
        case .transcribe: return "Transcribe 2"
        }
    }

    /// The folder its files are kept in.
    var folderName: String {
        switch self {
        case .mac: return ""
        case .parakeet: return "parakeet-v3"
        case .nano: return "transcribe2-nano"
        case .transcribe: return "transcribe2"
        }
    }

    /// The languages it writes down, as two letters. Nil is whatever the Mac offers.
    var languages: Set<String>? {
        switch self {
        case .mac: return nil
        case .parakeet: return ["bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk"]
        case .nano, .transcribe: return ["en", "fr", "de", "it", "es", "pt", "el", "nl", "pl", "zh", "ja", "ko", "vi", "ar"]
        }
    }

    var files: [ModelFile] {
        switch self {
        case .mac: return []
        case .parakeet: return Self.parakeetFiles
        case .nano: return Self.nanoFiles
        case .transcribe: return Self.transcribeFiles
        }
    }

    /// Where its files are fetched from, in the order they are tried. Empty when there is nowhere yet.
    /// Debug: DOTSPEAK_MODEL_SOURCE=<address>/ is asked in place of them, for <address>/<folder>/<path>, and
    /// DOTSPEAK_MODEL_MIRROR=<address>/ after it, for <address>/<folder>/<path with __ for />.
    var sources: [ModelSource] {
        if let override = App.environment["DOTSPEAK_MODEL_SOURCE"] {
            let first = URL(string: override + folderName + "/").map { [ModelSource($0)] } ?? []
            let second = App.environment["DOTSPEAK_MODEL_MIRROR"].flatMap { URL(string: $0 + folderName + "/") }.map { [ModelSource($0, flat: true)] } ?? []
            return first + second
        }
        let mirror = URL(string: Self.mirror + folderName + "/").map { [ModelSource($0, flat: true)] } ?? []
        switch self {
        case .mac: return []
        case .parakeet: return URL(string: Self.parakeetSource).map { [ModelSource($0)] } ?? []
        case .nano: return (Self.nanoSource.flatMap { URL(string: $0) }.map { [ModelSource($0)] } ?? []) + mirror
        case .transcribe: return (Self.transcribeSource.flatMap { URL(string: $0) }.map { [ModelSource($0)] } ?? []) + mirror
        }
    }

    /// The first place its files are fetched from. Nil when there is nowhere yet.
    var source: URL? { sources.first?.base }

    var bytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// "632 MB"
    var size: String { Words.megabytes(bytes) }

    /// The two Transcribe models write text and keep no time: their words are timed by files of their own.
    var wantsWordFiles: Bool { self == .nano || self == .transcribe }

    func writes(_ language: String?) -> Bool {
        guard let languages, language != Preferences.anyLanguage else { return true }
        let code = Locale(identifier: language ?? Locale.current.identifier).language.languageCode?.identifier ?? "en"
        return languages.contains(code)
    }

    /// The languages it can be told to listen for: every one the Mac has for its own recognition, and for a
    /// model only its own, each in the forms the Mac has for it and by itself where the Mac has none.
    func offered(from mac: [String]) -> [String] {
        guard let languages else { return mac }
        let code: (String) -> String = { Locale(identifier: $0).language.languageCode?.identifier ?? "" }
        var found = mac.filter { languages.contains(code($0)) }
        found += languages.subtracting(found.map(code))
        return found.sorted { Listener.languageName($0).localizedCaseInsensitiveCompare(Listener.languageName($1)) == .orderedAscending }
    }

    /// Whether a choice of language is one it can be given. Only a model tells languages apart, and the
    /// Mac's own language is a choice only where it is one of the model's.
    func offers(_ language: String?, mac: [String]) -> Bool {
        if language == Preferences.anyLanguage { return self != .mac }
        guard let language else { return writes(nil) }
        // Before the Mac has said what it knows, nothing can be ruled out.
        return self == .mac ? mac.isEmpty || mac.contains(language) : writes(language)
    }
}

extension Preferences {
    /// What writes the words down as things stand: the chosen model when its files are on this Mac.
    @MainActor
    var writer: Engine { engine != .mac && Models.shared.has(engine) ? engine : .mac }

    /// A language that what writes the words down does not offer gives way: to whatever is spoken with a
    /// model, which can tell, and to the Mac's own language without one.
    @MainActor
    func settleLanguage() {
        let writer = writer
        guard !writer.offers(language, mac: Listener.languages) else { return }
        language = writer == .mac ? nil : Self.anyLanguage
        NotificationCenter.default.post(name: Models.changed, object: nil)
    }
}

extension App {
    struct Credit: Equatable {
        var name: String
        var by: String
    }

    /// Whose work the models are: their licences ask that it be said.
    static let credited = [
        Credit(name: "Parakeet TDT 0.6B v3", by: "NVIDIA, under CC BY 4.0. Core ML conversion by FluidInference."),
        Credit(name: "Transcribe 2 and Transcribe 2 Nano", by: "Cohere, under Apache 2.0."),
        Credit(name: "Spokenly Cleanup 1", by: "Spokenly, under Apache 2.0. A fine-tune of Alibaba Cloud's Qwen3-0.6B-Base."),
        Credit(name: "Speech recognition and Speak to edit", by: "Apple's own, as part of macOS."),
    ]

    static let website = URL(string: "https://dotspeak.app")!
    static var sourcePage: URL { URL(string: "https://github.com/\(App.repository)")! }

    @MainActor
    static func about() { AboutWindow.shared.open() }
}

/// A place a model's files can be fetched from. A flat one has no folders: a file is named by its path, with
/// two underscores where the path has a slash, as a release on GitHub has to hold it.
struct ModelSource {
    var base: URL
    var flat: Bool

    init(_ base: URL, flat: Bool = false) {
        self.base = base
        self.flat = flat
    }

    func address(of path: String) -> URL {
        base.appendingPathComponent(flat ? path.replacingOccurrences(of: "/", with: "__") : path)
    }
}

struct ModelFile {
    var path: String
    var size: Int64
    var sha256: String

    init(_ path: String, _ size: Int64, _ sha256: String) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }
}

extension Words {
    static func megabytes(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.1f GB", Double(bytes) / 1e9) : "\(Int((Double(bytes) / 1e6).rounded())) MB"
    }
}

/// The models' files on this Mac: whether they are here, fetching them, and taking them away.
@MainActor
final class Models: NSObject {
    static let shared = Models()
    /// Posted when a model arrives, leaves, or its download moves on.
    static let changed = Notification.Name("DotspeakModelsChanged")

    /// Debug: DOTSPEAK_MODELS=<folder> is where the models are looked for and kept.
    nonisolated static let root: URL = App.environment["DOTSPEAK_MODELS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? App.home.appendingPathComponent("Models", isDirectory: true)

    nonisolated static func folder(_ engine: Engine) -> URL { root.appendingPathComponent(engine.folderName, isDirectory: true) }

    /// How far each download has come, from 0 to 1.
    private(set) var progress: [Engine: Double] = [:]
    /// Why the last download of a model stopped, in a few words.
    private(set) var problems: [Engine: String] = [:]
    private var tasks: [Engine: Task<Void, Never>] = [:]
    private var here: [Engine: Bool] = [:]

    /// Every file is there and as long as it should be. What is in them was checked when they arrived.
    /// Looks again for the models that were not here: their files may have been put in the folder by hand.
    func lookAgain() {
        here = here.filter { $0.value }
    }

    /// Opens the folder the models are kept in, making it first.
    func showFolder() {
        guard App.scratchHome == nil else { return }
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.root)
    }

    func has(_ engine: Engine) -> Bool {
        if engine == .mac { return true }
        if let known = here[engine] { return known }
        let folder = Self.folder(engine)
        let files = engine.files
        let whole = !files.isEmpty && files.allSatisfy { file in
            let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file.path).path)[.size] as? NSNumber)?.int64Value
            return size == file.size
        }
        here[engine] = whole
        return whole
    }

    func isFetching(_ engine: Engine) -> Bool { tasks[engine] != nil }

    /// Whether there is somewhere to fetch a model from. In a test run the network is never used.
    func canFetch(_ engine: Engine) -> Bool {
        guard let source = engine.source, !engine.files.isEmpty else { return false }
        return App.scratchHome == nil || source.isFileURL
    }

    private func told() { NotificationCenter.default.post(name: Self.changed, object: nil) }

    func fetch(_ engine: Engine, then done: @escaping (Bool) -> Void = { _ in }) {
        let sources = engine.sources
        guard tasks[engine] == nil, !has(engine), canFetch(engine), !sources.isEmpty else {
            done(has(engine))
            return
        }
        problems[engine] = nil
        progress[engine] = 0
        told()
        let files = engine.files
        let total = max(engine.bytes, 1)
        let folder = Self.folder(engine)
        tasks[engine] = Task { [weak self] in
            let problem = await Self.bring(files, from: sources, to: folder) { got in
                Task { @MainActor in
                    guard let self, self.tasks[engine] != nil else { return }
                    let now = min(Double(got) / Double(total), 1)
                    if abs(now - (self.progress[engine] ?? 0)) >= 0.005 || got == total {
                        self.progress[engine] = now
                        self.told()
                    }
                }
            }
            guard let self else { return }
            self.tasks[engine] = nil
            self.progress[engine] = nil
            self.here[engine] = nil
            if let problem, !problem.isEmpty { self.problems[engine] = problem }
            self.told()
            done(problem == nil && self.has(engine))
        }
    }

    /// Fetches files into a folder, each from the first place that sends it whole, saying how many bytes have
    /// come. A file that is already there and right is not fetched twice, so a download can be picked up
    /// again. Answers nil when all are there, a few words when not, and no words when it was stopped.
    nonisolated private static func bring(_ files: [ModelFile], from sources: [ModelSource], to folder: URL,
                                          moved: @escaping @Sendable (Int64) -> Void) async -> String? {
        do {
            var before: Int64 = 0
            for file in files {
                try Task.checkCancellation()
                let to = folder.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                let already = await Task.detached { Self.matches(to, file) }.value
                if !already {
                    let start = before
                    // Each place in turn: the next is asked when one does not answer, or what it sends is
                    // not the file it should be.
                    var arrived: URL?
                    var failure: Error = FetchProblem.wrong
                    for source in sources where arrived == nil {
                        try Task.checkCancellation()
                        do {
                            let fetched = try await Fetch.file(source.address(of: file.path)) { got in moved(start + got) }
                            if await Task.detached(operation: { Self.matches(fetched, file) }).value {
                                arrived = fetched
                            } else {
                                try? FileManager.default.removeItem(at: fetched)
                                failure = FetchProblem.wrong
                            }
                        } catch {
                            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                            failure = error
                        }
                    }
                    guard let arrived else { throw failure }
                    try? FileManager.default.removeItem(at: to)
                    try FileManager.default.moveItem(at: arrived, to: to)
                }
                before += file.size
                moved(before)
            }
            return nil
        } catch is CancellationError {
            return ""
        } catch FetchProblem.wrong {
            return "A file did not arrive whole"
        } catch {
            return (error as? URLError)?.code == .cancelled ? "" : "The download stopped"
        }
    }

    // MARK: - What is fetched apart from the models that write

    nonisolated static func folder(_ extra: Extra) -> URL { root.appendingPathComponent(extra.folderName, isDirectory: true) }

    /// How far each of their downloads has come, from 0 to 1.
    private(set) var extraProgress: [Extra: Double] = [:]
    /// Why the last download of each stopped, in a few words.
    private(set) var extraProblems: [Extra: String] = [:]
    private var extraTasks: [Extra: Task<Void, Never>] = [:]

    /// Every file is there and as long as it should be.
    func has(_ extra: Extra) -> Bool {
        let folder = Self.folder(extra)
        let files = extra.files
        return !files.isEmpty && files.allSatisfy { file in
            let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file.path).path)[.size] as? NSNumber)?.int64Value
            return size == file.size
        }
    }

    func isFetching(_ extra: Extra) -> Bool { extraTasks[extra] != nil }

    /// Whether there is somewhere to fetch them from. In a test run the network is never used.
    func canFetch(_ extra: Extra) -> Bool {
        guard let first = extra.sources.first?.base else { return false }
        return App.scratchHome == nil || first.isFileURL
    }

    func fetch(_ extra: Extra, then done: @escaping (Bool) -> Void = { _ in }) {
        let sources = extra.sources
        guard extraTasks[extra] == nil, !has(extra), canFetch(extra) else {
            done(has(extra))
            return
        }
        extraProblems[extra] = nil
        extraProgress[extra] = 0
        told()
        let files = extra.files
        let total = max(extra.bytes, 1)
        let folder = Self.folder(extra)
        extraTasks[extra] = Task { [weak self] in
            let problem = await Self.bring(files, from: sources, to: folder) { got in
                Task { @MainActor in
                    guard let self, self.extraTasks[extra] != nil else { return }
                    let now = min(Double(got) / Double(total), 1)
                    if abs(now - (self.extraProgress[extra] ?? 0)) >= 0.005 || got == total {
                        self.extraProgress[extra] = now
                        self.told()
                    }
                }
            }
            guard let self else { return }
            self.extraTasks[extra] = nil
            self.extraProgress[extra] = nil
            if let problem, !problem.isEmpty { self.extraProblems[extra] = problem }
            let arrived = problem == nil && self.has(extra)
            // The model that tidies is fetched to be used: it is switched on and loaded when it has come.
            if arrived, extra == .cleanup {
                Preferences.shared.polishes = true
                if Polisher.wanted { Polisher.shared.prepare() }
                Rest.used()
            }
            self.told()
            done(arrived)
        }
    }

    func stop(_ extra: Extra) {
        extraTasks[extra]?.cancel()
    }

    func remove(_ extra: Extra) {
        stop(extra)
        if extra == .cleanup { Polisher.shared.forget() }
        let folder = Self.folder(extra)
        if App.scratchHome != nil || (try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)) == nil {
            try? FileManager.default.removeItem(at: folder)
        }
        extraProblems[extra] = nil
        told()
    }

    // What times the words of the Transcribe models, by the names it had before there were two of these.
    nonisolated static let wordsFolder = folder(.words)
    var wordsProgress: Double? { extraProgress[.words] }
    var wordsProblem: String? { extraProblems[.words] }
    var hasWordFiles: Bool { has(.words) }
    var isFetchingWordFiles: Bool { isFetching(.words) }
    var canFetchWordFiles: Bool { canFetch(.words) }
    func fetchWordFiles(then done: @escaping (Bool) -> Void = { _ in }) { fetch(.words, then: done) }
    func stopWordFiles() { stop(.words) }
    func removeWordFiles() { remove(.words) }

    func stop(_ engine: Engine) {
        tasks[engine]?.cancel()
    }

    /// Makes a model the one that writes the words down. One that is not on this Mac is fetched first and
    /// takes over when it has arrived whole. `done` is called when that is settled either way.
    func take(_ engine: Engine, then done: @escaping () -> Void = {}) {
        if has(engine) {
            Preferences.shared.engine = engine
            Preferences.shared.settleLanguage()
            if engine == .mac { Scribes.shared.forget() } else { Scribes.shared.prepare(engine) }
            Rest.used()
            done()
        } else {
            fetch(engine) { arrived in
                if arrived {
                    Preferences.shared.engine = engine
                    Preferences.shared.settleLanguage()
                    Scribes.shared.prepare(engine)
                    Rest.used()
                }
                done()
            }
        }
    }

    /// Takes a model's files off this Mac.
    func remove(_ engine: Engine) {
        guard engine != .mac else { return }
        stop(engine)
        Scribes.shared.forget(engine)
        // To the Trash, so that a model put here by hand can be had back. A test run's copy is just deleted.
        let folder = Self.folder(engine)
        if App.scratchHome != nil || (try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)) == nil {
            try? FileManager.default.removeItem(at: folder)
        }
        here[engine] = nil
        problems[engine] = nil
        Preferences.shared.settleLanguage()
        // What timed the words of the Transcribe models has no use once the last of them is gone.
        if engine.wantsWordFiles, !Engine.allCases.contains(where: { $0.wantsWordFiles && has($0) }) { removeWordFiles() }
        told()
    }

    nonisolated static func matches(_ url: URL, _ file: ModelFile) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var hash = SHA256()
        var size: Int64 = 0
        while let piece = try? handle.read(upToCount: 1 << 20), !piece.isEmpty {
            hash.update(data: piece)
            size += Int64(piece.count)
        }
        return size == file.size && hash.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
    }
}

enum FetchProblem: Error { case wrong, answer(Int) }

/// One file from the network into a temporary file, saying how much has come.
final class Fetch: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Int64) -> Void
    private var done: CheckedContinuation<URL, Error>?
    private var kept: URL?

    private init(progress: @escaping @Sendable (Int64) -> Void) { self.progress = progress }

    static func file(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let fetch = Fetch(progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: fetch, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                fetch.done = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is gone when this returns, so it is moved somewhere of its own first.
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("dotspeak-" + UUID().uuidString)
        if (try? FileManager.default.moveItem(at: location, to: to)) != nil { kept = to }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let continuation = done
        done = nil
        if let error {
            continuation?.resume(throwing: error)
        } else if let answer = task.response as? HTTPURLResponse, !(200..<300).contains(answer.statusCode) {
            if let kept { try? FileManager.default.removeItem(at: kept) }
            continuation?.resume(throwing: FetchProblem.answer(answer.statusCode))
        } else if let kept {
            continuation?.resume(returning: kept)
        } else {
            continuation?.resume(throwing: FetchProblem.wrong)
        }
    }
}

/// The model that is loaded, and the writing-down it does. Loading and writing wait their turn on one queue,
/// so a dictation that ends while its model is still loading is written down the moment it is ready.
final class Scribes: @unchecked Sendable {
    static let shared = Scribes()

    private let work = DispatchQueue(label: "com.ysr.dotspeak.scribes", qos: .userInitiated)
    private let slow = DispatchQueue(label: "com.ysr.dotspeak.scribes.slow", qos: .utility)
    private var engine: Engine?
    private var scribe: Scribe?
    private let lock = NSLock()
    private var ready: Engine?
    /// For checks: stands in for loading a model.
    private let maker: ((_ engine: Engine, _ fast: Bool) throws -> Scribe?)?

    init(maker: ((_ engine: Engine, _ fast: Bool) throws -> Scribe?)? = nil) { self.maker = maker }

    /// The engine that writes the next dictation: the chosen one when its files are here and it knows the
    /// language, and the Mac's own otherwise.
    @MainActor
    static func current(language: String?) -> Engine {
        let chosen = Preferences.shared.engine
        return chosen != .mac && Models.shared.has(chosen) && chosen.writes(language) ? chosen : .mac
    }

    /// Whether a model is in memory and can write at once.
    func isReady(_ engine: Engine) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ready == engine
    }

    private func make(_ engine: Engine, fast: Bool) throws -> Scribe? {
        if let maker { return try maker(engine, fast) }
        let folder = Models.folder(engine)
        switch engine {
        case .mac: return nil
        case .parakeet: return try Parakeet(folder: folder, units: fast ? .cpuAndNeuralEngine : .cpuOnly)
        case .nano, .transcribe: return try Nano(folder: folder, units: fast ? Nano.fastest : .cpuOnly)
        }
    }

    /// The first time, macOS takes several seconds to make Parakeet ready for the chip it is quickest on, so
    /// it can start on the processor. Cohere's models are ready for the graphics processor in a moment, and a
    /// second copy for the processor would only cost time and room.
    private func startsSlow(_ engine: Engine) -> Bool { engine == .parakeet }

    /// How long the quick copy is waited for, in seconds, before the one on the processor is used. A dictation
    /// first asks for the model when half a second has been said, so up to there waiting costs it nothing.
    static let patience = 0.5

    private func load(_ wanted: Engine) {
        guard engine != wanted else { return }
        scribe = nil
        engine = nil
        guard startsSlow(wanted) else {
            guard let only = (try? make(wanted, fast: true)) ?? (try? make(wanted, fast: false)) else { return }
            // Once through, so that the first dictation does not pay for it.
            _ = try? only.write([Float](repeating: 0, count: 16000), language: "en-US", tidy: false)
            scribe = only
            engine = wanted
            lock.lock()
            ready = wanted
            lock.unlock()
            return
        }
        // The copy for the processor is there at once, or in about a second the first time, and nothing of it is
        // read before it is used. The quick one takes a tenth of a second when macOS has made it ready before,
        // and is then the one to begin with: a recording stays with the copy it began with, and the two write
        // their full stops and commas a shade differently.
        let began = DispatchTime.now()
        let first = try? make(wanted, fast: false)
        nonisolated(unsafe) var better: Scribe?
        let quick = DispatchWorkItem { [self] in better = try? make(wanted, fast: true) }
        slow.async(execute: quick)
        let inTime = quick.wait(timeout: began + Self.patience) == .success ? better : nil
        guard let now = inTime ?? first else { return }
        scribe = now
        engine = wanted
        lock.lock()
        ready = wanted
        lock.unlock()
        // Once through, so that the first dictation does not pay for it.
        let silence = [Float](repeating: 0, count: 16000)
        if inTime != nil {
            work.async { _ = try? now.write(silence, language: "en-US", tidy: false) }
            return
        }
        // It was not in time: it takes over when it is ready.
        slow.async { [self] in
            guard let better else { return }
            _ = try? better.write(silence, language: "en-US", tidy: false)
            work.async { [self] in
                if engine == wanted { scribe = better }
            }
        }
    }

    /// Loads a model ahead of the first dictation.
    func prepare(_ engine: Engine) {
        guard engine != .mac else { return }
        work.async { [self] in load(engine) }
    }

    func forget(_ engine: Engine? = nil) {
        work.async { [self] in
            guard engine == nil || self.engine == engine else { return }
            scribe = nil
            self.engine = nil
            lock.lock()
            ready = nil
            lock.unlock()
        }
    }

    /// Lets go of what times the words of the model in memory, when dictations waiting to be written have
    /// been. The model itself stays.
    func forgetWordTimes() {
        work.async { [self] in scribe?.forgetWordTimes() }
    }

    /// Whether what times the words of the model in memory is in memory too.
    func holdsWordTimes() async -> Bool {
        await withCheckedContinuation { answer in
            work.async { [self] in answer.resume(returning: scribe?.holdsWordTimes ?? false) }
        }
    }

    /// The model now in memory, if there is one.
    var loaded: Engine? {
        lock.lock()
        defer { lock.unlock() }
        return ready
    }

    /// The model itself, loaded if it was not: for one that hears several stretches at once, which are given
    /// to it straight and not through the queue. Nil when it could not be loaded.
    func scribe(for engine: Engine) async -> Scribe? {
        await withCheckedContinuation { answer in
            work.async { [self] in
                load(engine)
                answer.resume(returning: self.engine == engine ? scribe : nil)
            }
        }
    }

    /// Comes back when every dictation waiting to be written has been: a recording lets them go first.
    func turn() async {
        await withCheckedContinuation { (answer: CheckedContinuation<Void, Never>) in
            work.async { answer.resume() }
        }
    }

    /// One stretch of a recording, no longer than the model takes at once. It waits its turn like a
    /// dictation, so a dictation never waits for more than the stretch in hand.
    func hear(_ sound: [Float], with engine: Engine, language: String?, tidy: Bool, timed: Bool) async -> Heard? {
        await withCheckedContinuation { answer in
            work.async { [self] in
                load(engine)
                guard self.engine == engine, let scribe else {
                    answer.resume(returning: nil)
                    return
                }
                answer.resume(returning: try? scribe.hear(sound[...], language: language, tidy: tidy, timed: timed))
            }
        }
    }

    /// Writes down a piece of sound at 16 kHz. Nil when the model could not.
    func write(_ samples: [Float], with engine: Engine, language: String?, tidy: Bool, done: @escaping @Sendable (String?) -> Void) {
        work.async { [self] in
            load(engine)
            guard self.engine == engine, let scribe else {
                done(nil)
                return
            }
            done(try? scribe.write(samples, language: language, tidy: tidy))
        }
    }
}
