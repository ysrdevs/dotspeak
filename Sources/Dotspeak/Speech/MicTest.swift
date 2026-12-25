import AVFoundation
import Foundation

/// A try of the microphone from Settings: how soon it starts, and what comes from it. Nothing is kept or
/// written down, and it ends by itself.
@MainActor
final class MicTest {
    static let shared = MicTest()

    enum State: Equatable {
        case idle
        /// Opened, with no sound from it yet.
        case starting
        /// Sound comes from it, first this long after it was opened.
        case hearing(after: TimeInterval)
        /// Over. `heard` is whether anything but silence came.
        case done(after: TimeInterval, heard: Bool)
        case failed(String)
    }

    private(set) var state = State.idle { didSet { if state != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    var onLevel: ((Float) -> Void)?
    var isRunning: Bool {
        switch state {
        case .starting, .hearing: return true
        default: return false
        }
    }

    /// How long a test lasts when it is not stopped.
    static var length: TimeInterval = 10
    /// Under this, what came was silence: a quiet room is well over it.
    static let silence: Float = 0.05
    private static let notAllowed = "Allow it in System Settings"

    private let queue = DispatchQueue(label: "com.ysr.dotspeak.mictest", qos: .userInitiated)
    /// Used on the queue only.
    nonisolated(unsafe) private let microphone = Microphone()
    private var run = 0
    private var began = Date()
    private var loudest: Float = 0
    private var pretending: Timer?

    /// What Settings says under the row.
    nonisolated static func words(_ state: State) -> String {
        switch state {
        case .idle: return "What it hears, and how soon"
        case .starting: return "The microphone is starting"
        case .hearing(let after): return "Started in \(seconds(after)). Say something"
        case .done(let after, let heard): return heard ? "Started in \(seconds(after))" : "Started in \(seconds(after)). Only silence came from it"
        case .failed(let words): return words
        }
    }

    nonisolated static func seconds(_ time: TimeInterval) -> String {
        String(format: "%.1f s", max(time, 0.1))
    }

    func toggle() {
        if isRunning { stop() } else { begin() }
    }

    func begin() {
        guard !isRunning, Dictation.shared.state == .idle else { return }
        let mine = run + 1
        switch MicPermission.toListen(gone: { [weak self] in if self?.run == mine { self?.end(.failed(Self.notAllowed)) } }) {
        case .granted:
            break
        case .unknown:
            MicPermission.request { [weak self] granted in
                if granted { self?.begin() } else { self?.state = .failed("macOS has not allowed it") }
            }
            return
        case .denied:
            state = .failed(Self.notAllowed)
            return
        }
        run = mine
        let run = run
        loudest = 0
        began = Date()
        state = .starting
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.length) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.run == run else { return }
                self.stop()
            }
        }
        // In a scratch home no microphone is opened: sound is made up.
        guard App.scratchHome == nil else {
            var beat = 0
            pretending = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    beat += 1
                    self?.take(0.35 + 0.3 * Float(abs(sin(Double(beat) * 0.9))), run: run)
                }
            }
            return
        }
        let uid = Preferences.shared.microphone
        queue.async { [self] in
            let opening = microphone.open(uid) { buffer in
                guard let mono = Listener.mono(buffer) else { return }
                let level = Listener.level(mono)
                DispatchQueue.main.async { MainActor.assumeIsolated { self.take(level, run: run) } }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Stopped while the microphone was opening: it is closed already, after this on the queue.
                    guard self.run == run else { return }
                    switch opening {
                    case .opened: break
                    case .missing: self.end(.failed(Microphone.noneFound))
                    case .refused: self.end(.failed(Microphone.wouldNotStart))
                    }
                }
            }
        }
    }

    func stop() {
        switch state {
        case .starting: end(.idle)
        case .hearing(let after): end(.done(after: after, heard: loudest >= Self.silence))
        default: break
        }
    }

    private func end(_ last: State) {
        run += 1
        pretending?.invalidate()
        pretending = nil
        if App.scratchHome == nil { queue.async { [self] in microphone.close() } }
        state = last
    }

    private func take(_ level: Float, run: Int) {
        guard run == self.run, isRunning else { return }
        if state == .starting { state = .hearing(after: Date().timeIntervalSince(began)) }
        loudest = max(loudest, level)
        onLevel?(level)
    }
}
