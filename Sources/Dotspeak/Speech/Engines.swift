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
    /// The folders taken away while something was still being fetched into them.
    private var cleared: Set<URL> = []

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
            self.sweep(folder)
            self.tasks[engine] = nil
            self.progress[engine] = nil
            self.here[engine] = nil
            if let problem, !problem.isEmpty { self.problems[engine] = problem }
            self.told()
            done(problem == nil && self.has(engine))
        }
    }

    /// Debug: how many times quicker than real a check does its waiting for a line to come back.
    nonisolated(unsafe) static var hurry = 1.0

    /// Fetches files into a folder, each from the first place that sends it whole, saying how many bytes have
    /// come. A file that is already there and right is not fetched twice, and one that came in part goes on
    /// from there, so a download can be picked up again. Answers nil when all are there, a few words when not,
    /// and no words when it was stopped.
    nonisolated static func bring(_ files: [ModelFile], from sources: [ModelSource], to folder: URL,
                                  moved: @escaping @Sendable (Int64) -> Void) async -> String? {
        do {
            var before: Int64 = 0
            var patience = Patience()
            for file in files {
                try Task.checkCancellation()
                let to = folder.appendingPathComponent(file.path)
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                let part = to.appendingPathExtension("part")
                let already = await Task.detached { Self.matches(to, file) }.value
                if already {
                    try? FileManager.default.removeItem(at: part)
                } else {
                    let start = before
                    try await complete(part, of: file, from: sources, patience: &patience) { got in moved(start + got) }
                    try? FileManager.default.removeItem(at: to)
                    try FileManager.default.moveItem(at: part, to: to)
                }
                before += file.size
                moved(before)
            }
            return nil
        } catch where error is CancellationError || Task.isCancelled {
            // Whatever went wrong after it was stopped is no news: its folder may have gone meanwhile.
            return ""
        } catch FetchProblem.wrong, FetchProblem.page {
            return "A file did not arrive whole"
        } catch CocoaError.fileWriteOutOfSpace {
            return "This Mac's disk is full"
        } catch {
            return (error as? URLError)?.code == .cancelled ? "" : "The download stopped"
        }
    }

    /// How long a line that is gone is waited for. It is counted from the last time anything came, on a clock
    /// that stands still while the Mac sleeps.
    private struct Patience {
        private var since: SuspendingClock.Instant?
        private var came = false
        private var rounds = 0

        mutating func begin() { if since == nil { since = .now } }

        mutating func moved() {
            (since, came, rounds) = (.now, true, 0)
        }

        /// How many seconds to wait before asking again: half of one, then twice as long each time up to 15.
        /// Nil when it is time to give up: after five minutes, or five seconds when nothing has come at all,
        /// so that a Mac with no network says so soon.
        mutating func next() -> Double? {
            guard let since, (SuspendingClock.now - since) * Models.hurry < .seconds(came ? 300 : 5) else { return nil }
            rounds += 1
            return min(0.25 * pow(2, Double(rounds)), 15) / Models.hurry
        }
    }

    /// Gets the rest of a file into its part, whatever is there of it already, and leaves it there whole and
    /// right. The places send the same bytes, so one can go on from where another stopped. The checksum has
    /// the last word on that.
    nonisolated private static func complete(_ part: URL, of file: ModelFile, from sources: [ModelSource], patience: inout Patience,
                                             moved: @escaping @Sendable (Int64) -> Void) async throws {
        struct Place {
            let source: ModelSource
            /// What it called the file when it last sent some of it.
            var tag: String?
            /// It is asked for the rest of the file it called that, until it once has none by that name.
            var keepsTag = true
            /// It has not sent the rest when asked for it: only the whole file can be asked of it.
            var wholeOnly = false
            /// How often what was here had to give way to a new beginning from it.
            var restarts = 0
            var wasWrong = false
        }
        var places = sources.map { Place(source: $0) }
        var at = 0
        // The address of whatever sent the last piece of the part, and how many pieces it is made of.
        var sender: URL?
        var pieces = 1
        // Pieces of several places did not make the file once: from then on they are kept apart.
        var apart = false
        var failure: Error = FetchProblem.wrong
        patience.begin()
        while true {
            try Task.checkCancellation()
            var have = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value
            if have != file.size {
                guard !places.isEmpty else { throw failure }
                at %= places.count
                if let some = have, some > file.size { have = nil }
                // One that can go on is asked before one that would have to begin again.
                if have != nil, places[at].wholeOnly, let better = places.firstIndex(where: { !$0.wholeOnly }) { at = better }
                let place = places[at]
                let from = place.wholeOnly || (apart && sender != place.source.base) ? 0 : have ?? 0
                let tag = from > 0 && place.keepsTag ? place.tag : nil
                let restartable = !places.indices.contains { $0 != at && !places[$0].wholeOnly }
                let fetch = Fetch(place.source.address(of: file.path), size: file.size, to: part, from: from, tag: tag, restartable: restartable, progress: moved)
                var problem: Error?
                do { try await fetch.run() } catch { problem = error }
                var isRest = fetch.began == from
                if case FetchProblem.notTheRest? = problem { isRest = false }
                if tag != nil, !isRest { places[at].keepsTag = false }
                if fetch.came > 0 {
                    patience.moved()
                    sender = place.source.base
                    places[at].tag = fetch.tag
                    if fetch.began == 0 {
                        pieces = 1
                        if (have ?? 0) > 0 { places[at].restarts += 1 }
                    } else {
                        pieces += 1
                    }
                }
                if let problem {
                    try Task.checkCancellation()
                    failure = problem
                    switch problem {
                    case FetchProblem.disk(let why):
                        throw why
                    case FetchProblem.notTheRest where from > 0:
                        // Asked by its name, it may have been that alone.
                        if tag == nil { places[at].wholeOnly = true }
                        continue
                    case FetchProblem.notTheRest, FetchProblem.wrong:
                        places.remove(at: at)
                        continue
                    case FetchProblem.answer(let code) where (400..<500).contains(code) && code != 408 && code != 429:
                        places.remove(at: at)
                        continue
                    default:
                        break
                    }
                    if places[at].restarts > 1 {
                        // It can only begin again, and the line does not hold for as long as that takes.
                        places.remove(at: at)
                    } else if fetch.came == 0 {
                        // The next place is asked at once, and only when none has answered is there a wait.
                        at += 1
                        if at < places.count { continue }
                    }
                    guard !places.isEmpty, let wait = patience.next() else { throw failure }
                    try await Task.sleep(for: .seconds(wait))
                    continue
                }
            }
            if await Task.detached(operation: { Self.matches(part, file) }).value { return }
            try FileManager.default.removeItem(at: part)
            failure = FetchProblem.wrong
            // Nobody here sent it: it was left by an earlier run.
            guard let sender, let last = places.firstIndex(where: { $0.source.base == sender }) else { continue }
            // Pieces that do not fit are fetched once more as one. What came in one piece and is wrong is wrong.
            if pieces > 1, !places[last].wasWrong {
                places[last].wasWrong = true
                apart = true
                at = last
            } else {
                places.remove(at: last)
            }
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
            self.sweep(folder)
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
        clear(Self.folder(extra), fetching: isFetching(extra))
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
        clear(Self.folder(engine), fetching: isFetching(engine))
        here[engine] = nil
        problems[engine] = nil
        Preferences.shared.settleLanguage()
        // What timed the words of the Transcribe models has no use once the last of them is gone.
        if engine.wantsWordFiles, !Engine.allCases.contains(where: { $0.wantsWordFiles && has($0) }) { removeWordFiles() }
        told()
    }

    /// To the Trash, so that a model put here by hand can be had back. A test run's copy is just deleted.
    private func clear(_ folder: URL, fetching: Bool) {
        if App.scratchHome != nil || (try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)) == nil {
            try? FileManager.default.removeItem(at: folder)
        }
        if fetching { cleared.insert(folder) }
    }

    /// A download that is stopped because its folder goes may write once more before it ends.
    private func sweep(_ folder: URL) {
        if cleared.remove(folder) != nil { try? FileManager.default.removeItem(at: folder) }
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

enum FetchProblem: Error {
    /// It cannot be the file that was asked for.
    case wrong
    /// A web page came in its place, as from a network that wants a password first.
    case page
    /// What came is not what follows what is here.
    case notTheRest
    case answer(Int)
    case disk(Error)
}

/// One file from the network, or the rest of one, written to the end of what is here of it.
final class Fetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL
    private let size: Int64
    private let part: URL
    private let restartable: Bool
    private let progress: @Sendable (Int64) -> Void
    private var handle: FileHandle?
    private var problem: Error?
    private var told: Int64 = 0
    private var done: CheckedContinuation<Void, Error>?
    private var ended: Result<Void, Error>?
    /// Where in the file the answer began, and how much of it has come.
    private(set) var began: Int64
    private(set) var came: Int64 = 0
    /// What the place calls the file as it is now, when it says so for certain.
    private(set) var tag: String?

    /// `from` is how much of the file is here. A place that sends the whole file when it is asked for the rest
    /// is only listened to when it is `restartable`: what is here is then thrown away.
    init(_ url: URL, size: Int64, to part: URL, from: Int64 = 0, tag: String? = nil, restartable: Bool = true, progress: @escaping @Sendable (Int64) -> Void) {
        self.url = url
        self.size = size
        self.part = part
        began = from
        self.tag = tag
        self.restartable = restartable
        self.progress = progress
    }

    /// Returns when the file is as long as it should be.
    func run() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        // A place that says nothing for this long is as good as gone.
        configuration.timeoutIntervalForRequest = 60 / Models.hurry
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        // Lengths and places in the file are those of the file itself, not of a packed form of it.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if began > 0 {
            request.setValue("bytes=\(began)-", forHTTPHeaderField: "Range")
            if let tag { request.setValue(tag, forHTTPHeaderField: "If-Range") }
        }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // On the queue the answers come on: a task stopped before it began may have ended already.
                session.delegateQueue.addOperation { [self] in
                    if let ended { return continuation.resume(with: ended) }
                    done = continuation
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            try judge(response)
            try open()
            completionHandler(.allow)
        } catch {
            problem = error
            completionHandler(.cancel)
        }
    }

    /// Whether what is about to come is the file, or the rest of it. Nothing here is touched before that is known.
    private func judge(_ response: URLResponse) throws {
        let answer = response as? HTTPURLResponse
        switch answer?.statusCode ?? 200 {
        case 206:
            guard let range = answer?.value(forHTTPHeaderField: "Content-Range"), Self.begins(range, of: size) == began else { throw FetchProblem.notTheRest }
        case 200..<300:
            let packed = answer?.value(forHTTPHeaderField: "Content-Encoding").map { $0.lowercased() != "identity" } ?? false
            let length = packed ? -1 : response.expectedContentLength
            if length != size {
                if response.mimeType == "text/html" { throw FetchProblem.page }
                if length >= 0 { throw FetchProblem.wrong }
            }
            guard began == 0 || restartable else { throw FetchProblem.notTheRest }
            began = 0
        case 416:
            throw FetchProblem.notTheRest
        case let code:
            throw FetchProblem.answer(code)
        }
        // A tag that is only roughly right does not say that two pieces belong together.
        tag = answer?.value(forHTTPHeaderField: "ETag").flatMap { $0.hasPrefix("\"") ? $0 : nil }
    }

    /// Where the bytes of "bytes 100-999/1000" begin, when they are of a file of this length.
    static func begins(_ range: String, of size: Int64) -> Int64? {
        let words = range.split(whereSeparator: { " -/".contains($0) })
        guard words.count == 4, words[0].lowercased() == "bytes", words[3] == "*" || Int64(words[3]) == size else { return nil }
        return Int64(words[1])
    }

    private func open() throws {
        do {
            if !FileManager.default.fileExists(atPath: part.path) { try Data().write(to: part) }
            let handle = try FileHandle(forWritingTo: part)
            self.handle = handle
            try handle.truncate(atOffset: UInt64(began))
        } catch {
            throw FetchProblem.disk(error)
        }
        told = began
        progress(began)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard problem == nil else { return }
        // The line waits for the disk. What came meanwhile would pile up in memory.
        dataTask.suspend()
        defer { dataTask.resume() }
        do {
            try handle?.write(contentsOf: data)
        } catch {
            problem = FetchProblem.disk(error)
            dataTask.cancel()
            return
        }
        came += Int64(data.count)
        let have = began + came
        if have - told >= 1 << 18 {
            told = have
            progress(min(have, size))
        }
        if have > size { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        let result: Result<Void, Error>
        if let problem {
            result = .failure(problem)
        } else if handle != nil, began + came >= size {
            result = .success(())
        } else {
            result = .failure(error ?? URLError(.networkConnectionLost))
        }
        ended = result
        done?.resume(with: result)
        done = nil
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
        let folder = Models.folder(engine)
        switch engine {
        case .mac: return nil
        case .parakeet: return try Parakeet(folder: folder, units: fast ? .cpuAndNeuralEngine : .cpuOnly)
        case .nano, .transcribe: return try Nano(folder: folder, units: fast ? Nano.fastest : .cpuOnly)
        }
    }

    /// Parakeet takes several seconds to be made ready for the chip it is quickest on, every time, so it
    /// starts on the processor. Cohere's models are ready for the graphics processor in a moment, and a
    /// second copy for the processor would only cost time and room.
    private func startsSlow(_ engine: Engine) -> Bool { engine == .parakeet }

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
        // On the processor first, which takes about a second: the model can be used at once. Getting it ready
        // for the chip made for this work takes several seconds more, and it takes over when it is.
        guard let first = try? make(wanted, fast: false) else { return }
        scribe = first
        engine = wanted
        lock.lock()
        ready = wanted
        lock.unlock()
        slow.async { [self] in
            guard let better = try? make(wanted, fast: true) else { return }
            // Once through, so that the first dictation does not pay for it.
            _ = try? better.write([Float](repeating: 0, count: 16000), language: "en-US", tidy: false)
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
