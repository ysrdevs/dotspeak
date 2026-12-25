import Foundation

/// What macOS last said to a question it takes its time over, for whoever draws. Reading it waits for nothing, and
/// has macOS asked again off the main thread: `.trustChanged` tells when the answer has become another. What is done,
/// and not only drawn, asks macOS itself.
@MainActor
final class Answer<State: Equatable & Sendable> {
    private var last: State?
    /// How many times macOS was asked. For checks.
    private(set) var looks = 0
    private let question: @Sendable () -> State
    /// In a scratch home the answers are made up and there at once.
    private let isKept: Bool
    /// One look after the other, so that the last to answer is the last that was asked.
    private let queue = DispatchQueue(label: "com.ysr.dotspeak.answer", qos: .userInitiated)
    private var underWay = 0
    /// Counts what was learned in another way, so that a look begun before it does not undo it.
    private var learned = 0

    init(isKept: Bool = App.scratchHome == nil, _ question: @escaping @Sendable () -> State) {
        self.isKept = isKept
        self.question = question
    }

    /// Nil until macOS has answered for the first time.
    var state: State? {
        guard isKept else { return question() }
        look()
        return last
    }

    func look() {
        // One is being answered and another has yet to be asked: that one will see all this one would.
        guard isKept, underWay < 2 else { return }
        underWay += 1
        looks += 1
        let question = question, learned = learned
        queue.async {
            let state = question()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.underWay -= 1
                    if learned == self.learned { self.keep(state) }
                }
            }
        }
    }

    /// macOS was asked, and waited for, by something that was done.
    func learn(_ state: State) {
        learned += 1
        keep(state)
    }

    private func keep(_ state: State) {
        guard state != last else { return }
        last = state
        NotificationCenter.default.post(name: .trustChanged, object: nil)
    }
}
