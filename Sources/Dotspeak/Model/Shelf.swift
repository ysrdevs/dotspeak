import Foundation

/// Where the recordings lie on disk: recordings.json is the list, with every recording's words, and each
/// recording is whole, with the time of every word, in a file of its own in the folder beside it. The list is
/// what counts: a recording is kept when the list names it. An older version reads the same list.
struct Shelf: Sendable {
    let list: URL
    let folder: URL

    init(in home: URL) {
        list = home.appendingPathComponent("recordings.json")
        folder = home.appendingPathComponent("recordings", isDirectory: true)
    }

    /// Checks only: asked before each step that changes the disk. A step it refuses is not done, as on a full
    /// disk, or when the app is gone.
    nonisolated(unsafe) static var allows: ((String) -> Bool)?

    private func may(_ step: String) -> Bool { Self.allows?(step) ?? true }

    // MARK: A recording's own file

    /// The name is made of the id, which is read from a file: nothing in it may lead out of the folder.
    private func name(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")) ?? ""
    }

    private func own(_ id: String) -> URL { folder.appendingPathComponent(name(id) + ".json") }

    /// One the list does not name yet. What is found under such a name was never in the list, and is not one
    /// that was deleted.
    private func new(_ id: String) -> URL { folder.appendingPathComponent(name(id) + ".new") }

    func has(_ id: String) -> Bool { access(own(id).path, F_OK) == 0 || access(new(id).path, F_OK) == 0 }

    /// Writes a recording whole, for only the user to read. Says whether it is there.
    func put(_ recording: Recording, new isNew: Bool = false) -> Bool {
        guard may("put"), let data = try? JSONEncoder().encode(recording) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = isNew ? new(recording.id) : own(recording.id)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return true
    }

    /// A recording as its own file has it. Nil when there is none, or it can't be read.
    func read(_ id: String) -> Recording? {
        read(own(id), id) ?? read(new(id), id)
    }

    private func read(_ file: URL, _ id: String? = nil) -> Recording? {
        guard let data = try? Data(contentsOf: file), let read = try? JSONDecoder().decode(Recording.self, from: data) else { return nil }
        return id == nil || read.id == id ? read : nil
    }

    func drop(_ id: String) {
        guard may("drop") else { return }
        try? FileManager.default.removeItem(at: own(id))
        try? FileManager.default.removeItem(at: new(id))
    }

    /// The list names it now.
    func settle(_ id: String) {
        guard may("settle") else { return }
        rename(new(id).path, own(id).path)
    }

    /// Has the disk really hold what was written, should the power go.
    func flush(_ id: String? = nil) {
        let file = open((id.map(own) ?? folder).path, O_RDONLY)
        guard file >= 0 else { return }
        if id != nil { fsync(file) } else { _ = fcntl(file, F_FULLFSYNC) }
        close(file)
    }

    // MARK: The list

    enum Found {
        case none, read([Recording])
        /// There, and not to be made out.
        case broken
    }

    static func read(_ file: URL) -> Found {
        do {
            return .read(try JSONDecoder().decode([Recording].self, from: Data(contentsOf: file)))
        } catch CocoaError.fileReadNoSuchFile {
            return .none
        } catch {
            return .broken
        }
    }

    func write(_ entries: [Recording]) -> Bool {
        guard may("list"), let data = try? JSONEncoder().encode(entries), (try? data.write(to: list, options: .atomic)) != nil else { return false }
        // The user's own words: nobody else on this Mac may read the file.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: list.path)
        return true
    }

    /// Nothing is kept, and nothing is left: neither a recording nor a copy of the list.
    func empty() {
        if may("empty list") { try? FileManager.default.removeItem(at: list) }
        if may("empty folder") { try? FileManager.default.removeItem(at: folder) }
    }

    /// Whether the disk has room for every recording twice, for a moment, and some to spare.
    var hasRoom: Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: list.path)[.size] as? Int) ?? 0
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: list.path)[.systemFreeSize] as? Int) ?? 0
        return free > size * 2 + 50_000_000
    }

    // MARK: Copies of the list

    /// The list as it was before the recordings were moved into files of their own, until the next launch has
    /// found every one of them. A second name for the same file: it takes no time and no room.
    var before: URL { folder.appendingPathComponent("before.list") }

    var hasBefore: Bool { access(before.path, F_OK) == 0 }

    func keepBefore() {
        guard may("keep before") else { return }
        dropBefore()
        link(list.path, before.path)
    }

    func dropBefore() {
        guard may("drop before") else { return }
        unlink(before.path)
    }

    /// A list that can't be made out is kept aside, under the time it is from, before anything is written over
    /// it. It goes with the last recording.
    private func setAside() {
        guard may("set aside") else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let date = (try? FileManager.default.attributesOfItem(atPath: list.path)[.modificationDate] as? Date) ?? Date()
        link(list.path, folder.appendingPathComponent("damaged-\(Int(date.timeIntervalSince1970)).list").path)
    }

    // MARK: Opening

    /// Everything that is kept, newest first, which of it the list does not name yet, and whether the list has to
    /// be written for it to say so.
    func load() -> (entries: [Recording], unlisted: Set<String>, owed: Bool) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        func found(_ ending: String) -> [String] { names.filter { $0.hasSuffix(ending) } }
        func whole(_ names: [String]) -> [Recording] { names.compactMap { read(folder.appendingPathComponent($0)) } }
        var entries: [Recording]
        var unlisted: Set<String> = []
        switch Self.read(list) {
        case .read(let read):
            entries = read
        case .none:
            entries = []
        case .broken:
            // Nothing is deleted on the word of a broken list: what has a file of its own is still here.
            setAside()
            if case .read(let old) = Self.read(before) { entries = old } else { entries = [] }
            var known = Set(entries.map(\.id))
            for recording in whole(found(".json") + found(".new")) where known.insert(recording.id).inserted { entries.append(recording.bare) }
            unlisted = Set(whole(found(".new")).map(\.id))
            entries.sort { $0.date > $1.date }
            return (entries, unlisted, !entries.isEmpty)
        }

        let known = Set(entries.map { name($0.id) })
        for new in found(".new") {
            if known.contains(String(new.dropLast(4))) {
                if may("settle") { rename(folder.appendingPathComponent(new).path, folder.appendingPathComponent(String(new.dropLast(4)) + ".json").path) }
            } else if let recording = read(folder.appendingPathComponent(new)) {
                // Written down, and the list could not be written after it.
                entries.insert(recording.bare, at: entries.firstIndex { $0.date <= recording.date } ?? entries.count)
                unlisted.insert(recording.id)
            }
        }
        guard !entries.isEmpty else {
            // The last one was deleted, by an older version or just before the app was gone.
            if !names.isEmpty { empty() }
            return ([], [], false)
        }
        // What an older version deleted, and what was half written when the app was gone.
        for name in names where !name.hasSuffix(".list") && !name.hasSuffix(".new") && !(name.hasSuffix(".json") && known.contains(String(name.dropLast(5)))) {
            if may("drop") { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        }
        return (entries, unlisted, !unlisted.isEmpty)
    }
}
