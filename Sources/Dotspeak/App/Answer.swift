import Foundation

/// What macOS last said to a question it takes its time over. Whoever draws reads `last` and waits for nothing.
/// Looking again goes on off the main thread, and `.trustChanged` tells when the answer has become another.
@MainActor
final class Answer<State: Equatable & Sendable> {
    /// Nil until macOS has said something for the first time.
    private(set) var last: State?
    /// For checks, in a scratch home: what macOS would say. While it is set macOS is never asked.
    private(set) var pretended: State?
    /// How many times the main thread waited for macOS, and how many times it was asked without waiting. For checks.
    private(set) var waits = 0
    private(set) var looks = 0

    private let question: @Sendable () -> State
    /// One look after the other, so that the last to answer is the last that was asked.
    private let queue = DispatchQueue(label: "com.ysr.dotspeak.answer", qos: .userInitiated)
    private var underWay = 0
    /// Counts what was learned in another way, so that a look begun before it does not undo it.
    private var learned = 0

    init(pretended: State?, question: @escaping @Sendable () -> State) {
        self.pretended = pretended
        self.question = question
        last = pretended
    }

    /// Asks macOS again without waiting. `told` hears the answer on the main thread, changed or not.
    func look(then told: (@MainActor @Sendable (State) -> Void)? = nil) {
        // One is being answered and another has yet to be asked: that one will see all this one would.
        if told == nil, underWay > 1 { return }
        underWay += 1
        looks += 1
        let question = question, pretended = pretended, learned = learned
        queue.async {
            let state = pretended ?? question()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.underWay -= 1
                    guard learned == self.learned else { return }
                    self.keep(state)
                    told?(state)
                }
            }
        }
    }

    /// Asks macOS and waits, for when something is decided by the answer at once.
    @discardableResult
    func now() -> State {
        waits += 1
        let state = pretended ?? question()
        learn(state)
        return state
    }

    /// The answer came in another way: from the user, to macOS's own question.
    func learn(_ state: State) {
        learned += 1
        keep(state)
    }

    /// For checks: macOS would now say this. Unless it was `noticed`, the app has yet to find out.
    func pretend(_ state: State, noticed: Bool) {
        guard App.scratchHome != nil else { return }
        pretended = state
        guard noticed else { return }
        learned += 1
        last = state
    }

    /// For checks: as at the start, before macOS has said anything.
    func forget() {
        guard App.scratchHome != nil else { return }
        learned += 1
        last = nil
    }

    private func keep(_ state: State) {
        guard state != last else { return }
        last = state
        NotificationCenter.default.post(name: .trustChanged, object: nil)
    }
}
