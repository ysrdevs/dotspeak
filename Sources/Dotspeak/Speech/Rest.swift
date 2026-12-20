import AppKit
import CoreGraphics

/// When the models leave memory. Set to Automatic they stay while this Mac is in use: they are let go when it
/// has been left alone for a long while, or when macOS runs short of memory, and are back when it is used
/// again. Set to a time they are let go that long after the last dictation, and loaded again the moment the
/// key goes down. The microphone never waits for them: what is said while a model loads is kept, and written
/// when it is there.
@MainActor
enum Rest {
    /// Automatic, as the setting keeps it.
    nonisolated static let automatic = -1

    /// How long they may stay, in seconds, as Settings offers it. 0 is always.
    static let choices = [automatic, 60, 300, 1800, 0]

    /// A choice as its button says it.
    nonisolated static func words(_ seconds: Int) -> String {
        if seconds < 0 { return "Automatic" }
        if seconds == 0 { return "Always" }
        return seconds < 120 ? "1 minute" : "\(seconds / 60) minutes"
    }

    /// What the row says under its name.
    nonisolated static func detail(_ seconds: Int) -> String {
        if seconds < 0 { return "While this Mac is in use" }
        return seconds == 0 ? "The models stay loaded" : "After the last dictation"
    }

    /// Why the models were let go.
    enum Cause {
        /// Nothing was dictated for as long as the setting says.
        case quiet
        /// Nobody has touched the Mac for a long while.
        case away
        /// macOS is short of memory.
        case pressure
    }

    /// Whether the models were let go and have not been asked for since.
    private(set) static var resting = false
    /// Why, while they are.
    private(set) static var cause: Cause?
    /// Recordings other programs handed over that are still being written.
    private static var held = 0
    private static var timer: DispatchWorkItem?
    /// Whether macOS last said it is short of memory.
    private(set) static var tight = false
    /// When the models were last let go.
    private static var left = Date.distantPast
    private static var source: DispatchSourceMemoryPressure?
    private static var observer: NSObjectProtocol?

    /// For checks: this many seconds in place of the setting. Below 0 is Automatic.
    static var pace: Double?
    /// How long the Mac has gone without a key, a click or a movement of the pointer, in seconds. Which key
    /// is not known here, only how long ago.
    static var untouched: () -> Double = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
    /// Untouched this long, the Mac counts as left alone.
    static var alone = 1800.0
    /// How often it is looked whether somebody is back, while nobody is.
    static var glance = 3.0
    /// Short of memory, the models go this long after a dictation.
    static var brief = 60.0
    /// Let go for want of memory, they are not back sooner than this.
    static var calm = 300.0

    private static var patience: Double { pace ?? Double(Preferences.shared.restsAfter) }
    private static var isAutomatic: Bool { patience < 0 }

    /// Begins to hear of memory running short and of the screen coming on. Once, when the app starts.
    static func start() {
        guard source == nil else { return }
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        pressure.setEventHandler {
            MainActor.assumeIsolated { memory(short: !pressure.data.isDisjoint(with: [.warning, .critical])) }
        }
        pressure.resume()
        source = pressure
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            // The screen can come on with nobody there. Only a touch says that somebody is.
            MainActor.assumeIsolated { if untouched() < alone { back() } }
        }
    }

    /// The models were used or asked for: from now they stay as long as the setting says.
    static func used() {
        timer?.cancel()
        timer = nil
        resting = false
        cause = nil
        let after = patience
        if after < 0 {
            // Short of memory they are only borrowed for the dictation.
            if tight { later(brief) { letGo(.pressure) } } else { watch() }
        } else if after > 0 {
            later(after) { letGo(.quiet) }
        }
    }

    /// The key went down: the models the dictation needs are loaded if they were let go, while it is spoken.
    static func wake() {
        let engine = Scribes.current(language: Preferences.shared.language)
        if engine != .mac { Scribes.shared.prepare(engine) }
        if Polisher.wanted { Polisher.shared.prepare() }
        used()
    }

    /// Opened at login, the models are loaded once the Mac has had a moment for everything else that opens.
    static func wakeSoon(after seconds: Double = 5) {
        later(seconds) { wake() }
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

    /// macOS said it is short of memory, or that it no longer is.
    static func memory(short: Bool) {
        let was = tight
        tight = short
        guard isAutomatic, was != short else { return }
        if short {
            if !resting { letGo(.pressure) }
        } else if !resting {
            // They were only borrowed: now they may stay.
            used()
        } else if cause == .pressure {
            // There is room again. Not at once if they have only just gone, or they would come and go.
            later(max(calm - Date().timeIntervalSince(left), 0)) {
                if resting, cause == .pressure, !tight, isAutomatic { wake() }
            }
        }
    }

    private static func later(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        timer?.cancel()
        let item = DispatchWorkItem {
            MainActor.assumeIsolated {
                timer = nil
                work()
            }
        }
        timer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    /// Automatic: looks again when the Mac could first have been left alone for long enough.
    private static func watch() {
        later(max(alone - untouched(), min(alone, 1))) {
            guard isAutomatic else { return used() }
            if untouched() >= alone { letGo(.away) } else { watch() }
        }
    }

    /// Nobody is at the Mac: looks now and then whether somebody is again.
    private static func lookOut() {
        later(glance) {
            guard resting, cause == .away else { return }
            if untouched() < alone { back() } else { lookOut() }
        }
    }

    /// Somebody is at the Mac again.
    private static func back() {
        guard resting, cause == .away, isAutomatic else { return }
        // Short of memory they wait for the key, or for room.
        if tight { cause = .pressure } else { wake() }
    }

    private static func letGo(_ why: Cause) {
        timer?.cancel()
        timer = nil
        // Not in the middle of a dictation or a recording: the time starts again.
        guard Dictation.shared.state == .idle, held == 0, Recordings.shared.work == nil else {
            used()
            return
        }
        Scribes.shared.forget()
        Polisher.shared.forget()
        resting = true
        cause = why
        left = Date()
        if why == .away { lookOut() }
    }
}
