import Foundation

/// A dictation as a model writes it while it is still being spoken.
///
/// The model hears the dictation again and again as it grows, which is what the panel shows. A dictation
/// longer than the model takes at once is cut where it would have been cut at the end, and each part is
/// written for good the moment it is whole, so that letting go of the key never waits for more than the last
/// part. And when nothing was said after the model last heard it, what it wrote then is the text: there is
/// nothing left to wait for at all.
///
/// Everything here runs on one queue, the listener's: `hop` brings an answer back to it.
final class Running: @unchecked Sendable {
    /// `wanted` may be asked while the sound is being written: once it says no, nobody will read the answer.
    typealias Write = (_ sound: [Float], _ wanted: @escaping @Sendable () -> Bool, _ done: @escaping @Sendable (String?) -> Void) -> Void

    /// How much sound the model takes at once, in samples at 16 kHz.
    let window: Int
    private let write: Write
    private let hop: (@escaping @Sendable () -> Void) -> Void
    private let join: ([String], [Cuts.Part]) -> String
    private let ready: () -> Bool
    private let clock: () -> TimeInterval
    /// Whether the dictation is written while it is spoken. Without, parts are still written as they are whole.
    var glimpses = true
    /// What is written so far, whenever that changes.
    var onShown: ((String) -> Void)?
    /// Whether the model has shown words of its own yet.
    private(set) var shown = false

    /// The whole dictation at 16 kHz.
    private(set) var sound: [Float] = []
    /// How many times the model was asked. For checks.
    private(set) var asked = 0
    /// Where the part that is still growing begins.
    private var cut = 0
    private var afterPause = true
    /// The parts that are whole, and what the model wrote for each: nil until it has.
    private var parts: [Cuts.Part] = []
    private var texts: [String?] = []
    private var owed = 0
    private var failed = false
    /// What the model last wrote of the growing part, and how much of it that was.
    private var glimpse: (from: Int, to: Int, text: String)?
    /// The part of the sound the model is hearing now, for a glimpse.
    private var flying: Flight?
    private var landed: ((String?) -> Void)?
    private var next: TimeInterval = 0
    /// Where the last sound that was not quiet ends.
    private var lastLoud = 0
    private var settled: (() -> Void)?
    private var over = false

    /// Half a second is heard before the model is first asked, and a quarter more before it is asked again.
    static let least = 8000
    static let fresh = 4000
    /// A fifth of a second of quiet after the last word: by then the word is over.
    static let margin = 3200
    /// Under this, a piece of sound is quiet: 48 dB under full, a little over where a quiet room sits. Set low
    /// on purpose: in a loud room nothing counts as quiet, and the last part is simply heard once more.
    static let quiet: Float = 0.1
    /// Less than this is nothing to write.
    static let shortest = 4800
    /// Fifteen minutes, like the dictation itself.
    static let most = 16000 * 900

    /// A glimpse on its way. The model asks from a queue of its own whether it is still wanted.
    private final class Flight: @unchecked Sendable {
        let from: Int
        let to: Int
        private let lock = NSLock()
        private var off = false
        var wanted: Bool { lock.withLock { !off } }

        init(from: Int, to: Int) {
            self.from = from
            self.to = to
        }

        func callOff() { lock.withLock { off = true } }
    }

    init(window: Int, write: @escaping Write, hop: @escaping (@escaping @Sendable () -> Void) -> Void, join: @escaping ([String], [Cuts.Part]) -> String,
         ready: @escaping () -> Bool = { true }, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.window = window
        self.write = write
        self.hop = hop
        self.join = join
        self.ready = ready
        self.clock = clock
    }

    /// More of the dictation. `level` is how loud it is, from 0 for silence to 1.
    func add(_ samples: [Float], level: Float) {
        guard !over, sound.count < Self.most else { return }
        sound.append(contentsOf: samples)
        if level >= Self.quiet { lastLoud = sound.count }
        settle()
        look()
    }

    /// Whether everything that was said in the growing part is in what the model heard up to `end`.
    private func holdsAll(upTo end: Int) -> Bool { lastLoud + Self.margin <= end }

    /// A part as long as the model takes at once is cut off and written for good.
    private func settle() {
        while sound.count - cut > window {
            let cuts = Cuts.parts(Array(sound[cut...]), longest: window)
            guard cuts.count > 1, let first = cuts.first, !first.range.isEmpty else { return }
            let end = cut + first.range.upperBound
            let index = parts.count
            parts.append(Cuts.Part(range: cut..<end, afterPause: afterPause))
            texts.append(nil)
            owed += 1
            let piece = Array(sound[cut..<end])
            afterPause = cuts[1].afterPause
            cut = end
            glimpse = nil
            asked += 1
            write(piece, { true }) { [self] text in
                hop { [self] in
                    texts[index] = text
                    if text == nil { failed = true }
                    owed -= 1
                    show()
                    if owed == 0, let settled {
                        self.settled = nil
                        settled()
                    }
                }
            }
        }
    }

    /// Has the model hear the growing part as it now is, when there is something new in it to hear and the
    /// model is free. One glimpse at a time, and a rest after each: as long as it took, and twice that for a
    /// model that takes long, so that one is seldom in the way when the key is let go.
    ///
    /// The glimpse that matters most is the one after the last word, for it is the text if nothing more is
    /// said. So when it goes quiet the model is left alone for a moment, and asked the moment the word is over.
    private func look() {
        guard glimpses, !over, flying == nil, ready() else { return }
        guard sound.count - cut >= Self.least, lastLoud > cut else { return }
        let quiet = sound.count - lastLoud
        if let glimpse, glimpse.from == cut, holdsAll(upTo: glimpse.to) { return }
        if quiet > 0, quiet < Self.margin { return }
        if quiet == 0 {
            guard clock() >= next else { return }
            if let glimpse, glimpse.from == cut, sound.count - glimpse.to < Self.fresh { return }
        }
        let from = cut, to = sound.count
        let began = clock()
        let flight = Flight(from: from, to: to)
        flying = flight
        asked += 1
        write(Array(sound[from..<to]), { flight.wanted }) { [self] text in
            hop { [self] in
                flying = nil
                let took = clock() - began
                next = clock() + (took < 0.25 ? max(0.1, took) : took * 2)
                if let text, from == cut {
                    glimpse = (from, to, text)
                    show()
                }
                if let landed {
                    self.landed = nil
                    landed(from == cut ? text : nil)
                }
            }
        }
    }

    /// What is written so far: the whole parts, and the growing one as it was last heard.
    private func show() {
        guard !over else { return }
        var written = Array(texts.prefix { $0 != nil }.compactMap { $0 })
        var shown = Array(parts.prefix(written.count))
        if let glimpse, glimpse.from == cut, written.count == parts.count {
            var text = glimpse.text
            // The model ends whatever it hears with a full stop: while the sentence is still being said, it has none.
            if !holdsAll(upTo: glimpse.to), let last = text.last, last == "." || last == "。" { text.removeLast() }
            written.append(text)
            shown.append(Cuts.Part(range: cut..<glimpse.to, afterPause: afterPause))
        }
        guard glimpses, !written.isEmpty else { return }
        self.shown = true
        onShown?(join(written, shown))
    }

    /// The dictation is over. `done` is given the whole text, or nil when the model could not write it.
    func finish(_ done: @escaping (String?) -> Void) {
        guard !over else { return }
        over = true
        let from = cut
        let last = Cuts.Part(range: cut..<sound.count, afterPause: afterPause)
        let end: (String?) -> Void = { [self] text in
            let complete = { [self] in
                let whole = texts.compactMap { $0 }
                guard !failed, let text, whole.count == parts.count else {
                    done(nil)
                    return
                }
                done(join(whole + [text], parts + [last]))
            }
            if owed == 0 { complete() } else { settled = complete }
        }
        let hear = { [self] in
            asked += 1
            write(Array(sound[from...]), { true }) { [self] text in hop { end(text) } }
        }
        if sound.count - from < Self.shortest {
            end("")
        } else if let glimpse, glimpse.from == from, holdsAll(upTo: glimpse.to) {
            // Nothing was said after the model last heard it.
            end(glimpse.text)
        } else if let flying, flying.from == from, holdsAll(upTo: flying.to) {
            // The model is hearing all that was said this very moment.
            landed = { text in
                if let text { end(text) } else { hear() }
            }
        } else {
            hear()
        }
        // A glimpse that is not waited for will be read by nobody. The model breaks it off, and is free for
        // the text that much sooner. Only a glimpse: a whole part is part of the text.
        if landed == nil { flying?.callOff() }
    }

    /// The dictation is called off.
    func stop() {
        over = true
        onShown = nil
        settled = nil
        landed = nil
        flying?.callOff()
    }
}

extension Engine {
    /// How much sound it takes at once, in samples at 16 kHz.
    var window: Int {
        switch self {
        case .mac: return 0
        case .parakeet: return Parakeet.window
        case .nano, .transcribe: return Nano.window
        }
    }

    /// The texts of a dictation's parts as one, the way the model itself joins them.
    func join(_ texts: [String], _ parts: [Cuts.Part]) -> String {
        switch self {
        case .mac, .parakeet: return Cuts.join(texts, parts)
        case .nano, .transcribe:
            // Chinese and Japanese are written with no spaces between the parts.
            return Nano.unspaced(texts.joined()) ? texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined() : Cuts.join(texts, parts)
        }
    }
}
