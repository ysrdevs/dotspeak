import Foundation

/// What the dictation key's ups and downs mean. Only times and presses go in, so every case can be checked
/// without a keyboard.
///
/// Held and let go: one dictation. Tapped twice quickly: it keeps listening with nothing held, until the key
/// is pressed once more. Tapped once and left: nothing.
struct KeyLogic {
    enum Action: Equatable {
        /// Start listening.
        case start
        /// Stop listening and type what was said.
        case finish
        /// Stop listening and type nothing.
        case cancel
        /// Keep listening with nothing held.
        case lock
    }

    enum State: Equatable {
        case idle
        case holding(since: TimeInterval)
        /// Let go almost at once: a second press within a moment locks.
        case tapped(at: TimeInterval)
        case locked
        /// The press that ends a locked dictation is down: it ends when the key comes up, so the key is not
        /// still held while the text is typed.
        case ending
    }

    /// A press shorter than this is a tap and not something said.
    static let tap: TimeInterval = 0.3
    /// How long a tap waits for its second.
    static let wait: TimeInterval = 0.45

    private(set) var state = State.idle

    var isListening: Bool { state != .idle }
    var isLocked: Bool { state == .locked || state == .ending }

    mutating func down(at time: TimeInterval) -> Action? {
        switch state {
        case .idle:
            state = .holding(since: time)
            return .start
        case .tapped:
            state = .locked
            return .lock
        case .locked:
            state = .ending
            return nil
        case .holding, .ending:
            return nil
        }
    }

    mutating func up(at time: TimeInterval) -> Action? {
        switch state {
        case .holding(let since):
            if time - since < Self.tap {
                state = .tapped(at: time)
                return nil
            }
            state = .idle
            return .finish
        case .ending:
            state = .idle
            return .finish
        case .idle, .tapped, .locked:
            return nil
        }
    }

    /// Time passing: a single tap that got no second is over.
    mutating func tick(at time: TimeInterval) -> Action? {
        if case .tapped(let at) = state, time - at >= Self.wait {
            state = .idle
            return .cancel
        }
        return nil
    }

    /// Another key was pressed while this one was held: it was a shortcut of the user's, not a dictation.
    mutating func otherKey() -> Action? {
        switch state {
        case .holding, .tapped:
            state = .idle
            return .cancel
        case .idle, .locked, .ending:
            return nil
        }
    }

    /// Escape, or anything else that calls the dictation off.
    mutating func abandon() -> Action? {
        guard state != .idle else { return nil }
        state = .idle
        return .cancel
    }

    /// The dictation ended some other way, such as from the menu.
    mutating func reset() { state = .idle }

    /// Started from the menu: listening with nothing held.
    mutating func startLocked() {
        state = .locked
    }
}
