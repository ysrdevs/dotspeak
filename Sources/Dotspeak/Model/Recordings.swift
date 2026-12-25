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
    /// Set when the lines and the timed words are not here but in the recording's own file: which of them it has.
    private(set) var apart: Apart?

    struct Apart: Equatable {
        var lines, words: Bool
    }

    var hasLines: Bool { apart?.lines ?? !lines.isEmpty }
    var timesWords: Bool { apart?.words ?? !timed.isEmpty }

    /// As the list has it: without its times, and saying which there are.
    var bare: Recording {
        var bare = self
        bare.apart = Apart(lines: hasLines, words: timesWords)
        (bare.lines, bare.timed) = ([], [])
        return bare
    }

    /// The same recording with the times its own file has.
    func with(_ own: Recording) -> Recording {
        var whole = self
        (whole.lines, whole.timed, whole.apart) = (own.lines, own.timed, nil)
        return whole
    }

    /// Whether this, read from a file, is all of a recording. A file has the words' times to the hundredth.
    func keeps(_ other: Recording) -> Bool {
        func near(_ one: Double, _ other: Double) -> Bool { abs(one - other) < 0.006 }
        guard timed.count == other.timed.count, zip(timed, other.timed).allSatisfy({ $0.text == $1.text && near($0.start, $1.start) && near($0.end, $1.end) }) else { return false }
        var same = other
        same.timed = timed
        return self == same
    }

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
        if lines.isEmpty, timed.isEmpty, let hasLines = try fields.decodeIfPresent(Bool.self, forKey: .hasLines) {
            apart = Apart(lines: hasLines, words: try fields.decodeIfPresent(Bool.self, forKey: .timesWords) ?? false)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, name, text, seconds, words, model, lines, timed, hasLines, timesWords
    }

    /// An older version finds everything it knows, and only the times missing where they are apart.
    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(date, forKey: .date)
        try fields.encode(name, forKey: .name)
        try fields.encode(text, forKey: .text)
        try fields.encode(seconds, forKey: .seconds)
        try fields.encode(words, forKey: .words)
        try fields.encode(model, forKey: .model)
        if let apart {
            try fields.encode(apart.lines, forKey: .hasLines)
            try fields.encode(apart.words, forKey: .timesWords)
        } else {
            try fields.encode(lines, forKey: .lines)
            try fields.encode(timed, forKey: .timed)
        }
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

    /// Without their times, which are read when they are asked for: see `whole`. One whose own file is not
    /// written yet still has them.
    private(set) var entries: [Recording] = []
    private(set) var work: Work?
    private(set) var waiting: [URL] = []
    /// Why the last one could not be written, until something else is tried.
    private(set) var problem: String?
    private var flag: Flag?
    /// Files that were made for a drop and are Dotspeak's to delete: a recording dragged out of an app that
    /// had no file for it yet.
    private var borrowed: Set<URL> = []
    private let shelf = Shelf(in: App.home)
    /// The ones the list on disk does not name yet.
    private var unlisted: Set<String> = []
    /// Whether recordings are being moved into files of their own.
    private(set) var moving = false

    /// Where a recording that was dragged out of another app is put while it is written down.
    static let inbox = App.home.appendingPathComponent("dropped", isDirectory: true)

    // MARK: What is kept

    /// With nothing to be kept, what was written stays only until the app is quit.
    private var keeps: Bool { Preferences.shared.historyLimit > 0 }

    func load() {
        // A recording that was dragged in and never finished is not left lying about.
        try? FileManager.default.removeItem(at: Self.inbox)
        unlisted = []
        guard keeps else {
            entries = []
            shelf.empty()
            return
        }
        let found = shelf.load()
        (entries, unlisted) = (found.entries, found.unlisted)
        move(opened: true)
        if found.owed { save() }
    }

    func add(_ recording: Recording) {
        // Its own file first: should the list not be written after it, the recording is found there.
        if keeps, shelf.put(recording, new: true) {
            unlisted.insert(recording.id)
            entries.insert(recording.bare, at: 0)
        } else {
            entries.insert(recording, at: 0)
        }
        save()
    }

    func remove(_ id: String) {
        entries.removeAll { $0.id == id }
        let busy = moving
        let listed = save()
        guard !entries.isEmpty, keeps, listed || unlisted.contains(id) else { return }
        shelf.drop(id)
        unlisted.remove(id)
        // What was deleted is not left in the list from before the move either.
        if !busy, shelf.hasBefore, case .read(let now) = Shelf.read(shelf.list), now == entries { shelf.dropBefore() }
    }

    func clear() {
        entries = []
        save()
    }

    /// Writes the list as the settings now stand: a history that is switched off takes every file with it.
    /// Says whether what is on disk is what is here.
    @discardableResult
    func save() -> Bool {
        defer { told() }
        guard !entries.isEmpty, keeps else {
            // Until the app is quit they still have their times.
            entries = Self.whole(entries, shelf)
            unlisted = []
            shelf.empty()
            return true
        }
        guard shelf.write(entries) else { return false }
        unlisted.forEach(shelf.settle)
        unlisted = []
        move()
        return true
    }

    /// A recording with its lines and the time of every word, read from its own file. When that can't be read
    /// it comes back as it is: the words are in the list.
    func whole(_ recording: Recording) -> Recording {
        guard recording.apart != nil else { return recording }
        if let here = entries.first(where: { $0.id == recording.id }), here.apart == nil { return here }
        return Self.whole(recording, shelf)
    }

    private nonisolated static func whole(_ recording: Recording, _ shelf: Shelf) -> Recording {
        guard let apart = recording.apart else { return recording }
        guard apart.lines || apart.words else { return recording.with(recording) }
        return shelf.read(recording.id).map(recording.with) ?? recording
    }

    /// Many at once: each has a file to be read.
    private nonisolated static func whole(_ recordings: [Recording], _ shelf: Shelf) -> [Recording] {
        var all = recordings
        all.withUnsafeMutableBufferPointer { all in
            nonisolated(unsafe) let all = all
            DispatchQueue.concurrentPerform(iterations: all.count) { all[$0] = whole(all[$0], shelf) }
        }
        return all
    }

    // MARK: Moving into files of their own

    /// Gives every recording whose times are still in the list a file of its own: all of them the first time
    /// after a version that kept them there, and later what such a version added. It is done aside, a recording
    /// at a time, and the list stays as it is until each file has been read back.
    private func move(opened: Bool = false) {
        guard !moving, keeps else { return }
        let checks = opened && shelf.hasBefore
        var left = entries.filter { $0.apart == nil }
        if !left.isEmpty {
            // Two of one name would share a file: they stay in the list.
            let names = Dictionary(entries.map { ($0.id.lowercased(), 1) }, uniquingKeysWith: +)
            left.removeAll { names[$0.id.lowercased()] != 1 }
        }
        guard !left.isEmpty || checks else { return }
        moving = true
        let apart = checks ? entries.filter { $0.apart != nil } : []
        let shelf = shelf
        DispatchQueue.global(qos: .utility).async { [left] in
            var some = false
            if !checks || Self.mend(apart, shelf), shelf.hasRoom {
                for recording in left where DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { Recordings.shared.has(recording.id) } }) {
                    guard let bare = Self.move(recording, shelf) else { continue }
                    if DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { Recordings.shared.moved(bare) } }) { some = true }
                }
                if some { shelf.flush() }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { Recordings.shared.endMove(some) } }
        }
    }

    /// Writes one recording's own file and reads it back. Nil when it is not there as it should be: then the
    /// recording stays in the list, whole.
    private nonisolated static func move(_ recording: Recording, _ shelf: Shelf) -> Recording? {
        if recording.lines.isEmpty, recording.timed.isEmpty, shelf.has(recording.id) {
            // An older version has been at the list since, and dropped what it did not know. The times are still here.
            return shelf.read(recording.id).map { recording.with($0).bare }
        }
        guard shelf.put(recording), let read = shelf.read(recording.id), read.keeps(recording) else { return nil }
        shelf.flush(recording.id)
        return recording.bare
    }

    /// Looks, the first time after a move, whether every recording's own file can be read, and writes one that
    /// can't be once more from the list of before. Then that list is let go.
    private nonisolated static func mend(_ apart: [Recording], _ shelf: Shelf) -> Bool {
        let lost = Set(apart.filter { shelf.read($0.id) == nil }.map(\.id))
        if !lost.isEmpty {
            guard case .read(let before) = Shelf.read(shelf.before) else { return false }
            for recording in before where recording.apart == nil && lost.contains(recording.id) {
                guard move(recording, shelf) != nil else { return false }
                _ = DispatchQueue.main.sync { MainActor.assumeIsolated { Recordings.shared.moved(recording.bare) } }
            }
        }
        shelf.dropBefore()
        return true
    }

    /// Whether a recording is still one to be kept.
    private func has(_ id: String) -> Bool { keeps && entries.contains { $0.id == id } }

    /// A recording's own file is written: its times need not be here any more.
    private func moved(_ bare: Recording) -> Bool {
        guard keeps, let index = entries.firstIndex(where: { $0.id == bare.id }) else {
            // Deleted meanwhile, or nothing is to be kept any more.
            if keeps { shelf.drop(bare.id) } else { shelf.empty() }
            return false
        }
        guard shelf.has(bare.id) else { return false }
        entries[index] = bare
        return true
    }

    private func endMove(_ some: Bool) {
        moving = false
        guard some, keeps, !entries.isEmpty else { return }
        shelf.keepBefore()
        save()
    }

    private func told() { NotificationCenter.default.post(name: Self.changed, object: nil) }

    /// Debug: one being written, for a picture or a check. Nothing is read and no model is asked.
    func pretend(_ work: Work?, waiting: [URL] = [], problem: String? = nil) {
        self.work = work
        self.waiting = waiting
        self.problem = problem
        told()
    }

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
        guard case .success(let engine) = Desk.engine(for: nil) else {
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
            let result = await Desk.write(ask, gone: { raised.isUp }, progress: { share in
                DispatchQueue.main.async { MainActor.assumeIsolated { Recordings.shared.moved(raised, to: share) } }
            })
            self.finished(url, result, raised)
        }
    }

    private func moved(_ raised: Flag, to share: Double) {
        guard flag === raised, work != nil, work?.share != share else { return }
        work?.share = share
        told()
    }

    private func finished(_ url: URL, _ result: Result<Transcript, Refusal>, _ raised: Flag) {
        guard flag === raised else { return }
        let name = url.lastPathComponent
        flag = nil
        work = nil
        discard(url)
        switch result {
        case .success(let transcript):
            let recording = Self.recording(from: transcript, name: name, date: Date(), terms: Preferences.shared.terms)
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
        let lines = Subtitles.lines(transcript).map { Passage(start: $0.start, end: $0.end, text: Rules.spell($0.text, terms)) }
        text = Rules.spell(text, terms)
        let timed = transcript.words.map { Word(text: Rules.spell($0.text, terms), start: $0.start, end: $0.end) }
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
        case .timedText, .lines, .webLines: return recording.hasLines
        case .words, .webWords: return recording.timesWords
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
        if !recording.timesWords {
            items.append(.separator())
            items.append(.heading(Self.noWordTimes))
        }
        return items
    }

    nonisolated static let noWordTimes = "No word was timed in this one. Word times in Settings does it for the next."

    /// Asks where, and saves it there as the kind that was chosen.
    func export(_ recording: Recording, as kind: Kind, from window: NSWindow?) {
        guard App.scratchHome == nil else { return }
        let recording = whole(recording)
        guard recording.apart == nil || kind == .text else {
            let alert = NSAlert()
            alert.messageText = "The times of \(recording.name) could not be read."
            alert.informativeText = "Its words are all here, and can be saved as plain text."
            if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
            return
        }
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
