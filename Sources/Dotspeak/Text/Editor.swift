import Foundation
import FoundationModels

/// Changing a text as it is told to: "make this shorter", "turn this into a list". The language model
/// that macOS has on the Mac does it, so there is nothing to fetch and nothing leaves the Mac. It is there
/// only where Apple Intelligence is switched on.
enum Editor {
    enum Standing: Equatable {
        case ready
        /// Apple Intelligence is switched off in System Settings.
        case off
        /// macOS is still fetching its model.
        case fetching
        /// This Mac cannot run it.
        case none
    }

    /// For checks: stands in for the model, given what was said and the text. Nil is the model having nothing to offer.
    nonisolated(unsafe) static var pretend: (@Sendable (_ said: String, _ text: String) -> String?)?
    /// For checks: how the model stands, in place of asking macOS.
    nonisolated(unsafe) static var pretendedStanding: Standing?
    /// Whether macOS's model is asked at all. Not in a scratch home, but for the check of the model itself.
    nonisolated(unsafe) static var real = App.scratchHome == nil

    static var standing: Standing {
        if let pretendedStanding { return pretendedStanding }
        if pretend != nil { return .ready }
        guard real else { return .none }
        switch SystemLanguageModel.default.availability {
        case .available: return .ready
        case .unavailable(.appleIntelligenceNotEnabled): return .off
        case .unavailable(.modelNotReady): return .fetching
        case .unavailable: return .none
        }
    }

    /// The longest text that is taken, in characters: the model holds only so much at once.
    static let longest = 6000
    /// How long the model may take before the text is left as it was.
    static var patience: TimeInterval = 30

    static let instructions = """
        You change a text as you are told. You are given an instruction and a text. Reply with the changed text and nothing else: no explanation, no heading, and no quotation marks around it. Keep the language of the text unless you are told to translate it. Change only what the instruction asks for, and keep the rest as it is.
        """

    static func prompt(_ said: String, _ text: String) -> String { "Instruction: \(said)\n\nText:\n\(text)" }

    /// What the model wrote, as it is typed: without the marks or the fence a model likes to put around a
    /// text, and with the space or line break the text began and ended with.
    static func clean(_ written: String, for text: String) -> String {
        var result = written.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasPrefix("```"), result.hasSuffix("```"), result.count >= 6 {
            result = String(result.dropFirst(3).dropLast(3))
            if let line = result.firstIndex(where: \.isNewline), !result[..<line].contains(" ") { result = String(result[line...]) }
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("\"", "\""), ("“", "”")] where result.count >= 2 && result.hasPrefix(open) && result.hasSuffix(close) && !(core.hasPrefix(open) && core.hasSuffix(close)) {
            result = String(result.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !result.isEmpty, let range = text.range(of: core) else { return result }
        return text[..<range.lowerBound] + result + text[range.upperBound...]
    }

    /// Loads the model ahead of the first use.
    static func warm() {
        guard pretend == nil, standing == .ready else { return }
        LanguageModelSession(instructions: instructions).prewarm()
    }

    /// Changes `text` as `said` asks. Nil when the model is not there, has nothing to offer, or is not done
    /// in time: the text is then left as it was.
    static func edit(_ text: String, as said: String, done: @escaping @MainActor @Sendable (String?) -> Void) {
        let answered = Once()
        let finish: @Sendable (String?) -> Void = { result in
            guard answered.first() else { return }
            let clean = result.map { Self.clean($0, for: text) }.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(clean) } }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + patience) { finish(nil) }
        if let pretend {
            DispatchQueue.global(qos: .userInitiated).async { finish(pretend(said, text)) }
            return
        }
        guard standing == .ready else {
            finish(nil)
            return
        }
        Task.detached(priority: .userInitiated) {
            let session = LanguageModelSession(instructions: instructions)
            let answer = try? await session.respond(to: prompt(said, text), options: GenerationOptions(samplingMode: .greedy))
            finish(answer?.content)
        }
    }

    /// Lets the first of several answers through.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if used { return false }
            used = true
            return true
        }
    }
}
