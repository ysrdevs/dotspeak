import Foundation

/// One dictation that was written down. The sound itself is never kept: only the words.
struct Entry: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var date: Date
    /// What was typed.
    var text: String
    /// What the Mac heard, before the rules went over it.
    var heard: String
    /// The app that was in front.
    var app: String
    /// How long it was spoken for.
    var seconds: Double
    var words: Int
    /// Left on the clipboard and not typed.
    var copied = false
    /// The text that was selected and changed as it was told to, when the dictation was an instruction.
    var before: String?
}

/// The dictations that were written down, newest first, in one file in the app's own folder.
@MainActor
final class History {
    static let shared = History()
    static let changed = Notification.Name("DotspeakHistoryChanged")

    private(set) var entries: [Entry] = []
    private let file = App.home.appendingPathComponent("history.json")

    func load() {
        if let data = try? Data(contentsOf: file), let read = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = read
        } else {
            entries = []
        }
        trim()
    }

    func add(_ entry: Entry) {
        guard Preferences.shared.historyLimit > 0 else { return }
        entries.insert(entry, at: 0)
        trim(save: false)
        save()
    }

    /// Keeps a dictation as it was put right by hand.
    func replace(_ id: String, text: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].text = text
        entries[index].words = Rules.wordCount(text)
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

    /// Lets go of what is older than the settings keep. Keeping none keeps nothing at all.
    func trim(save writes: Bool = true) {
        let limit = Preferences.shared.historyLimit
        guard entries.count > limit else { return }
        entries = Array(entries.prefix(limit))
        if writes { save() }
    }

    /// How many words were written down in all that is kept.
    var words: Int { entries.reduce(0) { $0 + $1.words } }

    /// How fast they were spoken, in words a minute, once there is enough to tell.
    var speed: Int? { Self.speed(entries) }

    static func speed(_ entries: [Entry]) -> Int? {
        let seconds = entries.reduce(0) { $0 + $1.seconds }
        let words = entries.reduce(0) { $0 + $1.words }
        guard seconds >= 1, words > 0 else { return nil }
        return Int((Double(words) / seconds * 60).rounded())
    }

    private func save() {
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else {
            if let data = try? JSONEncoder().encode(entries) {
                try? data.write(to: file, options: .atomic)
                // The user's own words: nobody else on this Mac may read the file.
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

extension Words {
    /// When something happened, in a word or two: "9:41 AM", "Yesterday", "3 Mar".
    static func when(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        if calendar.isDate(date, inSameDayAs: now) {
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter.string(from: date)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        formatter.setLocalizedDateFormatFromTemplate(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "d MMM" : "d MMM y")
        return formatter.string(from: date)
    }

    /// The time of day alone: "9:41 AM".
    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// The day something happened on: "Today", "Yesterday", "3 Mar".
    static func day(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? "Today" : when(date, now: now)
    }

    /// How long something took: "6 s", "1 min 20 s".
    static func length(_ seconds: Double) -> String {
        let whole = max(Int(seconds.rounded()), 1)
        if whole < 60 { return "\(whole) s" }
        return whole % 60 == 0 ? "\(whole / 60) min" : "\(whole / 60) min \(whole % 60) s"
    }

    /// A count with its noun: "1 word", "12 words".
    static func count(_ number: Int, _ one: String, _ many: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return "\(formatter.string(from: number as NSNumber) ?? "\(number)") \(number == 1 ? one : many)"
    }

    /// A clock for a dot display: "0:07".
    static func clock(_ seconds: Double) -> String {
        let whole = max(Int(seconds), 0)
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }
}
