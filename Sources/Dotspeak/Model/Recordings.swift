import AppKit
import UniformTypeIdentifiers

/// One recording that was written down. Its file is read where it lies and never copied or kept: only its
/// name and the words.
struct Recording: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var date: Date
    /// The file's name, as it was handed over.
    var name: String
    /// The words, a paragraph at a time.
    var text: String
    /// How long the sound is.
    var seconds: Double
    var words: Int
    /// What wrote it down, by its name.
    var model: String
    /// The lines subtitles are made of, each with its time.
    var lines: [Passage] = []
    /// Every word with its time. Empty when the model that wrote it down times no words.
    var timed: [Word] = []

    init(id: String = UUID().uuidString, date: Date, name: String, text: String, seconds: Double, words: Int, model: String, lines: [Passage] = [], timed: [Word] = []) {
        (self.id, self.date, self.name, self.text, self.seconds, self.words, self.model, self.lines, self.timed) = (id, date, name, text, seconds, words, model, lines, timed)
    }

    /// A file written before something was added to it is still read.
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        date = try fields.decode(Date.self, forKey: .date)
        name = try fields.decode(String.self, forKey: .name)
        text = try fields.decode(String.self, forKey: .text)
        seconds = try fields.decodeIfPresent(Double.self, forKey: .seconds) ?? 0
        words = try fields.decodeIfPresent(Int.self, forKey: .words) ?? Rules.wordCount(text)
        model = try fields.decodeIfPresent(String.self, forKey: .model) ?? ""
        lines = try fields.decodeIfPresent([Passage].self, forKey: .lines) ?? []
        timed = try fields.decodeIfPresent([Word].self, forKey: .timed) ?? []
    }

    /// The name without its ending, for a file saved beside it.
    var stem: String {
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty ? "Recording" : stem
    }
}

/// The recordings that were written down, newest first, and the one being written now. A sound file or a
/// film is handed over by dropping it on the window, choosing it, or opening it with Dotspeak.
@MainActor
final class Recordings {
    static let shared = Recordings()
    /// Posted when the list changes, or how far the one being written is.
    static let changed = Notification.Name("DotspeakRecordingsChanged")

    /// The one being written.
    struct Work: Equatable {
        var name: String
        /// How much of it is written, from 0 to 1. Nil while its file is still being read.
        var share: Double?
        var stopping = false
    }

    /// Says across threads that the work was stopped.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var up = false
        func raise() { lock.withLock { up = true } }
        var isUp: Bool { lock.withLock { up } }
    }

    private(set) var entries: [Recording] = []
    private(set) var work: Work?
    private(set) var waiting: [URL] = []
    /// Why the last one could not be written, until something else is tried.
    private(set) var problem: String?
    private var flag: Flag?
    /// Files that were made for a drop and are Dotspeak's to delete: a recording dragged out of an app that
    /// had no file for it yet.
    private var borrowed: Set<URL> = []
    private let file = App.home.appendingPathComponent("recordings.json")

    /// Where a recording that was dragged out of another app is put while it is written down.
    static let inbox = App.home.appendingPathComponent("dropped", isDirectory: true)

    // MARK: What is kept

    /// With nothing to be kept, what was written stays only until the app is quit.
    private var keeps: Bool { Preferences.shared.historyLimit > 0 }

    func load() {
        // A recording that was dragged in and never finished is not left lying about.
        try? FileManager.default.removeItem(at: Self.inbox)
        guard keeps else {
            entries = []
            try? FileManager.default.removeItem(at: file)
            return
        }
        entries = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Recording].self, from: $0) } ?? []
    }

    func add(_ recording: Recording) {
        entries.insert(recording, at: 0)
        save()
    }

    func remove(_ id: String) {
        entries.removeAll { $0.id == id }
        save()
    }

    func clear() {
        entries = []
        save()
    }

    /// Writes the list as the settings now stand: a history that is switched off takes the file with it.
    func save() {
        if entries.isEmpty || !keeps {
            try? FileManager.default.removeItem(at: file)
        } else if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: file, options: .atomic)
            // The user's own words: nobody else on this Mac may read the file.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        told()
    }

    private func told() { NotificationCenter.default.post(name: Self.changed, object: nil) }

    /// Debug: one being written, for a picture or a check. Nothing is read and no model is asked.
    func pretend(_ work: Work?, waiting: [URL] = [], problem: String? = nil) {
        self.work = work
        self.waiting = waiting
        self.problem = problem
        told()
    }

    /// Checks: what stands in for the model, so that a whole recording can be gone through with none.
    static var pretendedWriter: (@Sendable (URL) async -> Result<Transcript, Refusal>)?

    // MARK: Taking a file

    /// Whether a file is one to write down, by the end of its name: sound, or a film.
    nonisolated static func takes(_ url: URL) -> Bool {
        guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie) || type.conforms(to: .audiovisualContent)
    }

    /// What a drop or an open panel may hold.
    nonisolated static let kinds: [UTType] = [.audio, .movie, .audiovisualContent]

    /// Hands files over. They are written one at a time, in the order they came. `borrowed` ones were made
    /// for the drop and are deleted when they have been written.
    func take(_ urls: [URL], borrowed lent: Bool = false) {
        let wanted = urls.filter(Self.takes)
        if lent {
            borrowed.formUnion(wanted)
            for url in urls where !wanted.contains(url) { try? FileManager.default.removeItem(at: url) }
        }
        guard !wanted.isEmpty else {
            guard !urls.isEmpty else { return }
            problem = urls.count == 1 ? "\(urls[0].lastPathComponent) is not a sound file or a video." : "None of these is a sound file or a video."
            told()
            return
        }
        problem = nil
        waiting += wanted
        next()
    }

    /// Asks which files, and takes them.
    func choose() {
        guard App.scratchHome == nil else { return }
        MainWindow.shared.show(.recordings)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.kinds
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose a recording or a video to write down"
        panel.prompt = "Write Down"
        panel.beginSheetModal(for: MainWindow.shared.window) { [weak self] answer in
            MainActor.assumeIsolated {
                guard answer == .OK else { return }
                self?.take(panel.urls)
            }
        }
    }

    /// Stops the one being written, and lets go of the ones that wait.
    func stop() {
        for url in waiting { discard(url) }
        waiting = []
        flag?.raise()
        work?.stopping = true
        told()
    }

    private func discard(_ url: URL) {
        guard borrowed.remove(url) != nil else { return }
        // With the folder that was made for it.
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent().standardizedFileURL == Self.inbox.standardizedFileURL ? folder : url)
    }

    // MARK: Writing it down

    /// The language a recording is written in, as two letters: the one chosen in Settings where the model
    /// knows it, and otherwise whichever is spoken.
    static func language(for engine: Engine) -> String? {
        let preferences = Preferences.shared
        guard !preferences.tellsLanguage else { return nil }
        guard let code = Desk.code(preferences.language ?? Locale.current.identifier) else { return nil }
        return engine.languages?.contains(code) == true ? code : nil
    }

    private func next() {
        guard work == nil, !waiting.isEmpty else {
            told()
            return
        }
        let url = waiting.removeFirst()
        let name = url.lastPathComponent
        let pretended = Self.pretendedWriter
        guard case .success(let engine) = pretended == nil ? Desk.engine(for: nil) : .success(.nano) else {
            problem = Self.words(for: "no_model", name: name)
            discard(url)
            for url in waiting { discard(url) }
            waiting = []
            told()
            return
        }
        let raised = Flag()
        flag = raised
        work = Work(name: name)
        told()
        let ask = Ask(file: url, model: engine.apiName, language: Self.language(for: engine), verbatim: false, words: engine.timesWords)
        Task {
            let result = if let pretended { await pretended(url) } else {
                await Desk.write(ask, gone: { raised.isUp }, progress: { share in
                    DispatchQueue.main.async { MainActor.assumeIsolated { Recordings.shared.moved(raised, to: share) } }
                })
            }
            // Working a long one out against a big dictionary takes a while, and the app goes on meanwhile.
            let terms = Preferences.shared.terms
            let made = await Task.detached(priority: .userInitiated) { result.map { Self.recording(from: $0, name: name, date: Date(), terms: terms) } }.value
            self.finished(url, made, raised)
        }
    }

    private func moved(_ raised: Flag, to share: Double) {
        guard flag === raised, work != nil, work?.share != share else { return }
        work?.share = share
        told()
    }

    private func finished(_ url: URL, _ result: Result<Recording, Refusal>, _ raised: Flag) {
        guard flag === raised else { return }
        let name = url.lastPathComponent
        flag = nil
        work = nil
        discard(url)
        switch result {
        case .success where raised.isUp:
            break
        case .success(let recording):
            if recording.words == 0 {
                problem = "Nobody speaks in \(name)."
            } else {
                add(recording)
                // Somebody who went on with something else is told that it is done.
                if !MainWindow.shared.window.isKeyWindow { Dictation.shared.tell("WRITTEN", name, good: true) }
            }
        case .failure(let refusal):
            if refusal.code != "stopped" { problem = Self.words(for: refusal.code, name: name, said: refusal.message) }
        }
        next()
    }

    /// Why a recording could not be written, for whoever dropped it.
    nonisolated static func words(for code: String, name: String, said: String = "") -> String {
        switch code {
        case "no_model": return "A model writes recordings down. Download one in Settings."
        case "no_file": return "\(name) is not there any more."
        case "too_long": return "\(name) is longer than four hours."
        case "no_sound": return "\(name) has no sound in it."
        case "unreadable": return "Dotspeak could not read sound from \(name)."
        case "model_failed": return said.isEmpty ? "The model could not be loaded." : said
        default: return "\(name) could not be written down."
        }
    }

    /// A transcript as what is kept of it: the words a paragraph at a time, with the dictionary's spellings,
    /// and the lines of its subtitles.
    nonisolated static func recording(from transcript: Transcript, name: String, date: Date, terms: [Term]) -> Recording {
        let spaced = !Nano.unspaced(transcript.text)
        var text = paragraphs(transcript.passages, spaced: spaced)
        if text.isEmpty { text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var lines = Subtitles.lines(transcript)
        var timed = transcript.words
        let speller = Rules.Speller.of(terms)
        if !speller.isEmpty {
            text = speller.spell(text)
            for index in lines.indices { lines[index].text = speller.spell(lines[index].text) }
            // The same words come again and again. Known by their bytes: to Swift an "é" is the same however it
            // is put together, and to a spelling it is not.
            var known: [[UInt8]: String] = [:]
            for index in timed.indices {
                let word = Array(timed[index].text.utf8)
                if let spelled = known[word] {
                    timed[index].text = spelled
                } else {
                    timed[index].text = speller.spell(timed[index].text)
                    known[word] = timed[index].text
                }
            }
        }
        return Recording(date: date, name: name, text: text, seconds: transcript.duration, words: Rules.wordCount(text), model: transcript.engine.title, lines: lines, timed: timed)
    }

    /// Sentences gathered into paragraphs: a new one begins after a pause, or when one has grown long.
    nonisolated static func paragraphs(_ passages: [Passage], spaced: Bool = true, pause: Double = 2, letters: Int = 480) -> String {
        var all: [String] = []
        var now = ""
        var end = 0.0
        for passage in passages {
            let piece = passage.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if !now.isEmpty, passage.start - end >= pause || now.count >= letters {
                all.append(now)
                now = ""
            }
            now += now.isEmpty || !spaced ? piece : " " + piece
            end = passage.end
        }
        if !now.isEmpty { all.append(now) }
        return all.joined(separator: "\n\n")
    }

    // MARK: Saving it as a file

    /// What a recording can be saved as.
    enum Kind: CaseIterable {
        /// The words, a paragraph at a time.
        case text
        /// A sentence to a line, each with the time it begins.
        case timedText
        /// Subtitles, a line at a time and a word at a time.
        case lines, words
        /// The same two, as the web takes them.
        case webLines, webWords

        var ending: String {
            switch self {
            case .text, .timedText: return "txt"
            case .lines, .words: return "srt"
            case .webLines, .webWords: return "vtt"
            }
        }

        var type: UTType {
            self == .text || self == .timedText ? .plainText : (UTType(filenameExtension: ending) ?? .plainText)
        }

        /// What the menu calls it, under its heading.
        var title: String {
            switch self {
            case .text: return "Plain"
            case .timedText: return "With Times"
            case .lines, .webLines: return "A Line at a Time"
            case .words, .webWords: return "A Word at a Time"
            }
        }

        var timesWords: Bool { self == .words || self == .webWords }

        /// The kinds as the menu groups them, each group under its heading.
        static let groups: [(heading: String, kinds: [Kind])] = [
            ("Text (.txt)", [.text, .timedText]),
            ("Subtitles (.srt)", [.lines, .words]),
            ("Web Subtitles (.vtt)", [.webLines, .webWords]),
        ]
    }

    /// Whether a recording can be saved as a kind: one a word at a time needs every word's time.
    nonisolated static func can(_ recording: Recording, be kind: Kind) -> Bool {
        switch kind {
        case .text: return true
        case .timedText, .lines, .webLines: return !recording.lines.isEmpty
        case .words, .webWords: return !recording.timed.isEmpty
        }
    }

    /// A time as text shows it: 0:07, 12:40, 1:02:05.
    nonisolated static func stamp(_ seconds: Double) -> String {
        let whole = max(Int(seconds), 0)
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole % 3600 / 60, whole % 60) : String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// The lines of the subtitles gathered into sentences, each with the time it begins.
    nonisolated static func timedText(_ lines: [Passage]) -> String {
        var all: [String] = []
        var now = ""
        var start = 0.0
        for line in lines {
            let piece = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if now.isEmpty { start = line.start }
            now += now.isEmpty || Nano.unspaced(piece) ? piece : " " + piece
            if let last = piece.last(where: { !"\"'”’)]»".contains($0) }), Passages.enders.contains(last) {
                all.append("[\(stamp(start))] \(now)")
                now = ""
            }
        }
        if !now.isEmpty { all.append("[\(stamp(start))] \(now)") }
        return all.joined(separator: "\n") + "\n"
    }

    nonisolated static func contents(of recording: Recording, as kind: Kind) -> String {
        switch kind {
        case .text: return recording.text + "\n"
        case .timedText: return timedText(recording.lines)
        case .lines: return Subtitles.srt(recording.lines)
        case .words: return Subtitles.srt(Subtitles.each(recording.timed))
        case .webLines: return Subtitles.vtt(recording.lines)
        case .webWords: return Subtitles.vtt(Subtitles.each(recording.timed))
        }
    }

    @discardableResult
    nonisolated static func write(_ recording: Recording, as kind: Kind, to url: URL) -> Bool {
        (try? Data(contents(of: recording, as: kind).utf8).write(to: url, options: .atomic)) != nil
    }

    /// Every way a recording can be saved, each under its heading. One that needs what this recording has
    /// not got is there and cannot be chosen, and the last line says why.
    func saveItems(for recording: Recording, from window: @escaping () -> NSWindow?) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        for group in Kind.groups {
            if !items.isEmpty { items.append(.separator()) }
            items.append(.heading(group.heading))
            for kind in group.kinds {
                items.append(ActionItem(kind.title, enabled: Self.can(recording, be: kind)) { [weak self] in
                    self?.export(recording, as: kind, from: window())
                })
            }
        }
        if recording.timed.isEmpty {
            items.append(.separator())
            items.append(.heading(Self.noWordTimes))
        }
        return items
    }

    nonisolated static let noWordTimes = "No word was timed in this one. Word times in Settings does it for the next."

    /// Asks where, and saves it there as the kind that was chosen.
    func export(_ recording: Recording, as kind: Kind, from window: NSWindow?) {
        guard App.scratchHome == nil else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(recording.stem).\(kind.ending)"
        panel.allowedContentTypes = [kind.type]
        panel.canCreateDirectories = true
        let finish: (NSApplication.ModalResponse) -> Void = { answer in
            guard answer == .OK, let url = panel.url else { return }
            Self.write(recording, as: kind, to: url)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }
}
