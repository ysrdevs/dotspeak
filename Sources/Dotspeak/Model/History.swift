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

/// What writes times, days and counts the way this Mac has them. Making one of these takes far longer than using
/// it, so they are kept for as long as the region, its clock and the time zone stay what they are.
final class Formats: @unchecked Sendable {
    /// The time of day: "9:41 AM", or "09:41".
    let clock: DateFormatter
    /// A day of this year, and of another one: "3 Mar", "3 Mar 2025".
    let day: DateFormatter
    let year: DateFormatter
    let number: NumberFormatter
    private let region: Locale
    private let zone: TimeZone

    private init(region: Locale, zone: TimeZone) {
        func dates(_ set: (DateFormatter) -> Void) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = region
            formatter.timeZone = zone
            set(formatter)
            return formatter
        }
        clock = dates {
            $0.dateStyle = .none
            $0.timeStyle = .short
        }
        day = dates { $0.setLocalizedDateFormatFromTemplate("d MMM") }
        year = dates { $0.setLocalizedDateFormatFromTemplate("d MMM y") }
        number = NumberFormatter()
        number.locale = region
        number.numberStyle = .decimal
        (self.region, self.zone) = (region, zone)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: Formats?
    /// Debug: the region of a made-up Mac.
    nonisolated(unsafe) static var region: () -> Locale = { .current }

    /// The ones that hold now. A region is the same only when what the user set beside it is too, such as a
    /// clock of 24 hours.
    static var now: Formats {
        lock.withLock {
            let region = region(), zone = NSTimeZone.default
            if let kept, kept.region == region, kept.zone == zone { return kept }
            let made = Formats(region: region, zone: zone)
            kept = made
            return made
        }
    }
}

extension Words {
    /// When something happened, in a word or two: "9:41 AM", "Yesterday", "3 Mar".
    static func when(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return time(date) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let formats = Formats.now
        return (calendar.isDate(date, equalTo: now, toGranularity: .year) ? formats.day : formats.year).string(from: date)
    }

    /// The time of day alone: "9:41 AM".
    static func time(_ date: Date) -> String { Formats.now.clock.string(from: date) }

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
        "\(Formats.now.number.string(from: number as NSNumber) ?? "\(number)") \(number == 1 ? one : many)"
    }

    /// A clock for a dot display: "0:07".
    static func clock(_ seconds: Double) -> String {
        let whole = max(Int(seconds), 0)
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }
}
