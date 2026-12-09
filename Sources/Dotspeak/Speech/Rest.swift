import Foundation

/// The models leave memory when nothing has been dictated for a while, and are loaded again the moment the
/// key goes down. The microphone never waits for them: what is said while a model loads is kept, and written
/// when it is there.
@MainActor
enum Rest {
    /// How long they may stay, in seconds, as Settings offers it. 0 is always.
    static let choices = [60, 300, 1800, 0]

    /// A choice as its button says it.
    nonisolated static func words(_ seconds: Int) -> String {
        if seconds <= 0 { return "Always" }
        return seconds < 120 ? "1 minute" : "\(seconds / 60) minutes"
    }

    /// What the row says under its name.
    nonisolated static func detail(_ seconds: Int) -> String {
        seconds <= 0 ? "The models stay loaded" : "After the last dictation"
    }

    /// Whether the models were let go and have not been asked for since.
    private(set) static var resting = false
    /// Recordings other programs handed over that are still being written.
    private static var held = 0
    private static var timer: DispatchWorkItem?
    /// For checks: this many seconds in place of the setting.
    static var pace: Double?

    private static var patience: Double { pace ?? Double(Preferences.shared.restsAfter) }

    /// The models were used or asked for: from now they stay as long as the setting says.
    static func used() {
        timer?.cancel()
        timer = nil
        resting = false
        let after = patience
        guard after > 0 else { return }
        let item = DispatchWorkItem { MainActor.assumeIsolated { letGo() } }
        timer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: item)
    }

    /// The key went down: the models the dictation needs are loaded if they were let go, while it is spoken.
    static func wake() {
        let engine = Scribes.current(language: Preferences.shared.language)
        if engine != .mac { Scribes.shared.prepare(engine) }
        if Polisher.wanted { Polisher.shared.prepare() }
        used()
    }

    /// A recording from another program is being written, which can take longer than the models may stay.
    static func hold() {
        held += 1
        used()
    }

    static func release() {
        held = max(held - 1, 0)
        used()
    }

    private static func letGo() {
        timer = nil
        // Not in the middle of a dictation or a recording: the time starts again.
        guard Dictation.shared.state == .idle, held == 0 else {
            used()
            return
        }
        Scribes.shared.forget()
        Polisher.shared.forget()
        resting = true
    }
}
