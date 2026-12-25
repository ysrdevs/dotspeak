import CryptoKit
import Foundation

/// Stands in for a place the models' files come from. It answers on 127.0.0.1 alone, one request to a line, and
/// counts what it sends.
final class PretendPlace: @unchecked Sendable {
    struct Ask {
        var path: String
        var headers: [String: String]
        /// Where in the file the answer should begin, when only the rest is asked for.
        var from: Int?
        /// How many requests came before this one.
        var before: Int
    }

    struct Answer {
        var status = "200 OK"
        var headers: [String: String] = [:]
        var body = Data()
        /// How long the answer says it is, when it is not cut short or left open.
        var length: Int?
        /// The line stays open and silent when the body has been sent.
        var hangs = false

        /// The file as a good place sends it, or the rest of it. The line is cut when `cut` bytes have gone.
        static func file(_ data: Data, _ ask: Ask, ranges: Bool = true, tag: String? = nil, cut: Int? = nil) -> Answer {
            var answer = Answer(length: data.count)
            var rest = data
            if ranges, let from = ask.from, from < data.count, ask.headers["if-range"].map({ $0 == tag }) ?? true {
                rest = data.dropFirst(from)
                answer.status = "206 Partial Content"
                answer.headers["Content-Range"] = "bytes \(from)-\(data.count - 1)/\(data.count)"
                answer.length = rest.count
            }
            answer.headers["ETag"] = tag
            answer.body = Data(rest.prefix(cut ?? rest.count))
            return answer
        }

        static let page = Answer(headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("<html>Sign in to go on</html>".utf8))
    }

    private let door: Int32
    private let port: UInt16
    private let answer: @Sendable (Ask) -> Answer
    private let lock = NSLock()
    private var asked: [Ask] = []
    private var bytes = 0

    init(_ answer: @escaping @Sendable (Ask) -> Answer) {
        self.answer = answer
        let door = socket(AF_INET, SOCK_STREAM, 0)
        self.door = door
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                _ = bind(door, address, size)
                listen(door, 32)
                getsockname(door, address, &size)
            }
        }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            while case let line = accept(door, nil, nil), line >= 0 {
                Thread.detachNewThread { [self] in
                    serve(line)
                    Darwin.close(line)
                }
            }
        }
    }

    var source: ModelSource { ModelSource(URL(string: "http://127.0.0.1:\(port)/")!) }
    var asks: [Ask] { lock.withLock { asked } }
    /// How many bytes of files it has sent.
    var sent: Int { lock.withLock { bytes } }
    /// Whether that is so many, or a little more: the last few before a cut may be lost and sent again.
    func sent(about count: Int) -> Bool { (count...(count + count / 10)).contains(sent) }

    func close() { shutdown(door, SHUT_RDWR); Darwin.close(door) }

    private func serve(_ line: Int32) {
        var on: Int32 = 1
        setsockopt(line, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var head = Data()
        var piece = [UInt8](repeating: 0, count: 4096)
        while !head.suffix(4).elementsEqual(Data("\r\n\r\n".utf8)) {
            let got = recv(line, &piece, piece.count, 0)
            guard got > 0 else { return }
            head.append(contentsOf: piece[..<got])
        }
        guard let request = HTTPConnection.head(String(decoding: head.dropLast(4), as: UTF8.self)) else { return }
        let from = request.headers["range"].flatMap { Int($0.dropFirst("bytes=".count).dropLast()) }
        let ask = lock.withLock {
            let ask = Ask(path: String(request.path.dropFirst()), headers: request.headers, from: from, before: asked.count)
            asked.append(ask)
            return ask
        }
        let reply = answer(ask)
        var text = "HTTP/1.1 \(reply.status)\r\nConnection: close\r\nContent-Length: \(reply.length ?? reply.body.count)\r\n"
        for (name, value) in reply.headers { text += "\(name): \(value)\r\n" }
        _ = Data((text + "\r\n").utf8).withUnsafeBytes { send(line, $0.baseAddress, $0.count, 0) }
        var at = 0
        reply.body.withUnsafeBytes { body in
            while at < body.count {
                let went = send(line, body.baseAddress! + at, min(body.count - at, 1 << 16), 0)
                guard went > 0 else { return }
                at += went
                lock.withLock { bytes += went }
            }
        }
        // Until the other side leaves.
        if reply.hangs { _ = recv(line, &piece, piece.count, 0) }
        // What has just been sent is lost with a line that goes in the same instant.
        if at < reply.length ?? at { usleep(30_000) }
    }
}

/// Checks of how the models' files are fetched: over a line that is cut, goes silent or stays away, and from
/// places that answer wrongly. The files are made up and the places are this Mac's own.
@MainActor
enum FetchSelfTest {
    private static func check(_ ok: Bool, _ what: String) { SelfTest.check(ok, what) }

    nonisolated private static let size = 1_000_000
    nonisolated private static func madeUp(_ seed: UInt64, _ count: Int = size) -> Data {
        var state = seed
        return Data((0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 33)
        })
    }

    private static func described(_ path: String, _ data: Data) -> ModelFile {
        ModelFile(path, Int64(data.count), SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    private final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Int64] = []
        func add(_ step: Int64) { lock.withLock { all.append(step) } }
        var goBack: Bool { lock.withLock { zip(all, all.dropFirst()).contains { $1 < $0 } } }
        var last: Int64? { lock.withLock { all.last } }
    }

    /// A folder being filled, and what was said and left when it had been tried.
    private struct Tried {
        var problem: String?
        var whole: Bool
        /// What is there in part, or nil.
        var part: Data?
        var steps: Steps
    }

    private static let good = madeUp(1)
    private static let other = madeUp(2)
    nonisolated private static let path = "Big.mlmodelc/weights/weight.bin"
    private static var folder: URL { App.home.appendingPathComponent("fetched", isDirectory: true) }
    private static var file: URL { folder.appendingPathComponent(path) }
    private static var part: URL { file.appendingPathExtension("part") }

    /// Whether a part is the beginning of the file, nearly up to where the line was cut.
    private static func kept(_ part: Data?) -> Bool {
        guard let part else { return false }
        return part.count > size * 2 / 5 && good.starts(with: part)
    }

    /// Fetches the one file, from nothing or from `left`.
    private static func fetch(from places: [ModelSource], left: Data? = nil, fresh: Bool = true) async -> Tried {
        if fresh { try? FileManager.default.removeItem(at: folder) }
        if let left {
            try? FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? left.write(to: part)
        }
        let steps = Steps()
        let problem = await Models.bring([described(path, good)], from: places, to: folder) { steps.add($0) }
        return Tried(problem: problem, whole: (try? Data(contentsOf: file)) == good, part: try? Data(contentsOf: part), steps: steps)
    }

    /// Fetches it from one place that answers like this, and closes the place.
    private static func fetch(left: Data? = nil, _ answer: @escaping @Sendable (PretendPlace.Ask) -> PretendPlace.Answer) async -> (tried: Tried, place: PretendPlace) {
        let place = PretendPlace(answer)
        defer { place.close() }
        return (await fetch(from: [place.source], left: left), place)
    }

    static func run() async {
        guard App.scratchHome != nil else { return }
        defer {
            Models.hurry = 1
            try? FileManager.default.removeItem(at: folder)
        }
        Models.hurry = 20
        await cuts()
        await wrongAnswers()
        await twoPlaces()
        await leftovers()
        await stopping()
        Models.hurry = 300
        await endings()
        parts()
    }

    private static func cuts() async {
        let good = good, size = size
        var (tried, place) = await fetch { .file(good, $0) }
        check(tried.problem == nil && tried.whole && tried.part == nil && place.sent == size && place.asks.count == 1 && !tried.steps.goBack && tried.steps.last == Int64(size),
              "fetch: a file on a line that holds is asked for once, sent once and lands where it belongs")
        for (share, times) in [(0.95, 1), (0.5, 1), (0.4, .max), (0.05, .max)] {
            (tried, place) = await fetch { .file(good, $0, cut: $0.before < times ? Int(Double(size) * share) : nil) }
            check(tried.problem == nil && tried.whole && tried.part == nil && place.sent(about: size) && !tried.steps.goBack,
                  "fetch: the line cut \(times == 1 ? "at" : "every") \(Int(share * 100)) %, it goes on by itself and nothing is sent twice (\(place.asks.count) requests)")
        }
        (tried, place) = await fetch { ask in
            var answer = PretendPlace.Answer.file(good, ask, cut: ask.before == 0 ? size / 2 : nil)
            answer.hangs = ask.before == 0
            return answer
        }
        check(tried.whole && place.sent(about: size), "fetch: a place that goes silent is given up on and asked again for the rest")
        (tried, place) = await fetch { ask in (1...6).contains(ask.before) ? .init(status: "503 Service Unavailable") : .file(good, ask, cut: ask.before == 0 ? size / 2 : nil) }
        check(tried.whole && place.sent(about: size) && place.asks.count == 8, "fetch: a place that is too busy for a while is waited for")
    }

    private static func wrongAnswers() async {
        let good = good, other = other, size = size, half = size / 2
        var (tried, place) = await fetch { .file(good, $0, ranges: false, cut: $0.before == 0 ? half : nil) }
        check(tried.whole && tried.part == nil && place.sent(about: half + size) && tried.steps.goBack, "fetch: a place that only sends whole files begins again, and what was here gives way")
        (tried, place) = await fetch { .file(good, $0, ranges: false, cut: size * 2 / 5) }
        check(tried.problem == "The download stopped" && place.asks.count == 3, "fetch: but not for ever on a line that never holds that long")
        (tried, place) = await fetch { ask in ask.from != nil ? .init(status: "416 Range Not Satisfiable") : .file(good, ask, cut: ask.before == 0 ? half : nil) }
        check(tried.whole && place.sent(about: half + size), "fetch: a place that says there is no more is asked for the whole file")
        for (range, what) in [("bytes 0-\(size - 1)/\(size)", "from another point"), ("bytes \(half)-\(size)/\(size + 1)", "of a longer file"), ("", "without saying which")] {
            (tried, place) = await fetch { ask in
                var answer = PretendPlace.Answer.file(good, ask, cut: ask.before == 0 ? half : nil)
                if ask.from != nil { answer.headers["Content-Range"] = range.isEmpty ? nil : range }
                return answer
            }
            check(tried.whole && tried.part == nil && place.asks.last?.from == nil, "fetch: a rest \(what) is not added to what is here")
        }
        // The file the place has changes to the right one after the first cut.
        (tried, place) = await fetch { ask in ask.before == 0 ? .file(other, ask, tag: "\"one\"", cut: half) : .file(good, ask, tag: "\"two\"") }
        check(tried.whole && place.asks.last?.headers["if-range"] == "\"one\"" && place.sent(about: half + size), "fetch: a file that changed between two tries is begun again, where the place can tell")
        (tried, place) = await fetch { ask in ask.before == 0 ? .file(other, ask, tag: "W/\"one\"", cut: half) : .file(good, ask, tag: "W/\"one\"") }
        check(tried.whole && place.asks[1].headers["if-range"] == nil && place.sent(about: half + half + size), "fetch: and where it cannot, the checksum finds out and the file is fetched whole")
        (tried, place) = await fetch { .file(good, $0, tag: "\"\($0.before)\"", cut: size * 3 / 10) }
        check(tried.whole && place.asks.filter { $0.headers["if-range"] != nil }.count == 1, "fetch: a place that calls the same file something else each time is soon asked without the name")
        (tried, place) = await fetch { .file(other, $0) }
        check(tried.problem == "A file did not arrive whole" && place.sent == size && tried.part == nil && !tried.whole, "fetch: a wrong file sent in one piece is not taken, and not fetched again")
        (tried, place) = await fetch { .file(other, $0, cut: $0.before == 0 ? half : nil) }
        check(tried.problem == "A file did not arrive whole" && place.sent(about: size * 2) && tried.part == nil, "fetch: one that came in pieces is fetched whole once, and then given up")
        (tried, place) = await fetch { .file(good + other, $0) }
        check(tried.problem == "A file did not arrive whole" && tried.part == nil, "fetch: nor is one that is too long")
        // A network that wants a password first, until it has it.
        (tried, place) = await fetch { ask in (1...2).contains(ask.before) ? .page : .file(good, ask, cut: ask.before == 0 ? half : nil) }
        check(tried.whole && place.sent(about: size) && !tried.steps.goBack, "fetch: a web page in place of the rest does not touch what is here")
        (tried, place) = await fetch { _ in .init(status: "404 Not Found") }
        check(tried.problem == "The download stopped" && place.asks.count == 1 && tried.part == nil, "fetch: a file that is not there is not asked for again")
    }

    private static func twoPlaces() async {
        let good = good, other = other, half = size / 2
        // The address asked sends on to another, each time anew.
        let far = PretendPlace { .file(good, $0, tag: "\"far\"", cut: $0.before == 0 ? half : nil) }
        let near = PretendPlace { _ in .init(status: "302 Found", headers: ["Location": far.source.address(of: path).absoluteString]) }
        var tried = await fetch(from: [near.source])
        check(tried.whole && far.sent(about: size) && near.asks.count == 2 && far.asks.last?.from != nil, "fetch: sent on to another address, the rest is asked for there too")
        far.close()
        near.close()

        for (first, second, what, bytes) in [(good, good, "the second place goes on where the first stopped", half), (other, good, "and fetches the file whole when the two do not fit", half + size)] {
            let one = PretendPlace { $0.before == 0 ? .file(first, $0, cut: half) : .init(status: "503 Service Unavailable") }
            let two = PretendPlace { .file(second, $0) }
            tried = await fetch(from: [one.source, two.source])
            check(tried.whole && tried.part == nil && one.sent == half && two.sent(about: bytes), "fetch: \(what)")
            one.close()
            two.close()
        }
        // The first sends whole files only and the second can go on.
        let whole = PretendPlace { .file(good, $0, ranges: false, cut: $0.before == 0 ? half : nil) }
        let rest = PretendPlace { .file(good, $0) }
        tried = await fetch(from: [whole.source, rest.source])
        check(tried.whole && rest.sent(about: half) && !tried.steps.goBack, "fetch: a place that can go on is asked before what is here is given up")
        whole.close()
        rest.close()
        let wrong = PretendPlace { .file(other, $0) }
        let right = PretendPlace { .file(good, $0) }
        tried = await fetch(from: [wrong.source, right.source])
        check(tried.whole && wrong.sent == size && right.sent == size, "fetch: a wrong file from the first place is fetched from the second")
        wrong.close()
        right.close()
    }

    private static func leftovers() async {
        let good = good, other = other, half = size / 2
        var (tried, place) = await fetch(left: good.prefix(half)) { .file(good, $0) }
        check(tried.whole && place.sent == size - half && tried.part == nil, "fetch: what an earlier run left is gone on from")
        (tried, place) = await fetch(left: good) { .file(good, $0) }
        check(tried.whole && place.asks.isEmpty && tried.part == nil, "fetch: a file that had all come and was not yet put in its place is not asked for")
        for (left, what) in [(other, "of the right length and wrong"), (good + other, "longer than the file"), (other.prefix(half), "wrong"), (Data(), "empty")] {
            (tried, place) = await fetch(left: Data(left)) { .file(good, $0) }
            check(tried.whole && tried.part == nil && place.sent <= half + size, "fetch: a part that is \(what) does no harm")
        }
        // The file is there, put in the folder by hand, and so is a part of it.
        try? good.write(to: file)
        try? other.write(to: part)
        place = PretendPlace { .file(good, $0) }
        tried = await fetch(from: [place.source], fresh: false)
        check(tried.whole && tried.part == nil && place.asks.isEmpty, "fetch: a part of a file that is here is taken away")
        place.close()
    }

    /// Stopped while bytes come, while a silent place is listened to, and while a line is waited for.
    private static func stopping() async {
        let good = good, half = size / 2
        for (what, silent) in [("while a place says nothing", true), ("during a wait", false)] {
            let place = PretendPlace { ask in
                var answer = ask.before == 0 ? PretendPlace.Answer.file(good, ask, cut: half) : .init(status: "503 Service Unavailable")
                answer.hangs = silent
                return answer
            }
            // At its real pace, a wait is long enough to be stopped in.
            Models.hurry = 1
            let task = Task { await fetch(from: [place.source]) }
            let began = Date()
            while place.asks.count < (silent ? 1 : 3) || place.sent < half, Date().timeIntervalSince(began) < 10 { try? await Task.sleep(for: .milliseconds(5)) }
            try? await Task.sleep(for: .milliseconds(100))
            let asked = Date()
            task.cancel()
            let tried = await task.value
            place.close()
            Models.hurry = 20
            check(tried.problem == "" && Date().timeIntervalSince(asked) < 1 && kept(tried.part), "fetch: stopped \(what), it stops at once, says nothing and keeps what came")
            let next = PretendPlace { .file(good, $0) }
            let again = await fetch(from: [next.source], fresh: false)
            check(again.whole && next.sent(about: size - half) && again.part == nil, "fetch: and the next press goes on from there")
            next.close()
        }
        let place = PretendPlace { .file(good, $0, cut: 50_000) }
        var ended = 0
        for step in 0..<40 {
            let task = Task { await fetch(from: [place.source]) }
            try? await Task.sleep(for: .microseconds(step * 400))
            task.cancel()
            let tried = await task.value
            if tried.problem == "" || (tried.problem == nil && tried.whole) { ended += 1 }
        }
        place.close()
        check(ended == 40, "fetch: stopped at any moment, it ends")
        // Long enough to be read through that its folder can go meanwhile, as it does when a model is removed.
        let long = Data(count: 64_000_000), whole = described(path, long)
        var quiet = 0
        for step in 0..<10 {
            try? FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? long.write(to: part)
            let task = Task { await Models.bring([whole], from: [ModelSource(folder)], to: folder) { _ in } }
            try? await Task.sleep(for: .milliseconds(step * 3))
            task.cancel()
            try? FileManager.default.removeItem(at: folder)
            if (await task.value ?? "").isEmpty { quiet += 1 }
        }
        check(quiet == 10, "fetch: taken away while it is being checked, it says nothing (\(quiet) of 10)")
    }

    private static func endings() async {
        let good = good, half = size / 2
        var (tried, place) = await fetch { ask in ask.before == 0 ? .file(good, ask, cut: half) : .init(status: "503 Service Unavailable") }
        check(tried.problem == "The download stopped" && place.asks.count > 5 && kept(tried.part), "fetch: a line that stays away is given up on in the end, and what came is kept")
        (tried, place) = await fetch { ask in ask.before == 0 ? .file(good, ask, cut: half) : .page }
        check(tried.problem == "A file did not arrive whole" && kept(tried.part), "fetch: and so is a network that only sends its own page")
        let gone = PretendPlace { .file(good, $0) }
        gone.close()
        tried = await fetch(from: [gone.source])
        check(tried.problem == "The download stopped" && tried.part == nil && gone.asks.isEmpty, "fetch: nobody there from the start, it says so and leaves nothing")
        // A folder where the part should be stands in for a disk that cannot be written to.
        try? FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
        place = PretendPlace { .file(good, $0) }
        tried = await fetch(from: [place.source], fresh: false)
        check(tried.problem == "The download stopped" && place.asks.count == 1, "fetch: what cannot be written down is not asked for again")
        place.close()
    }

    private static func parts() {
        check(Fetch.begins("bytes 5-9/10", of: 10) == 5 && Fetch.begins("bytes 5-9/*", of: 10) == 5 && Fetch.begins("bytes 5-9/11", of: 10) == nil && Fetch.begins("bytes */10", of: 10) == nil && Fetch.begins("5", of: 10) == nil,
              "fetch: where a rest begins is read, and one of a file of another length is not")
        // Every file of a model there at its full length, but one of them still called a part.
        let models = Models.folder(.nano)
        for (number, file) in Engine.nanoFiles.enumerated() {
            let to = models.appendingPathComponent(file.path + (number == 0 ? ".part" : ""))
            try? FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: to.path, contents: nil)
            truncate(to.path, off_t(file.size))
        }
        Models.shared.lookAgain()
        check(!Models.shared.has(.nano), "fetch: a model is not here while one of its files is a part")
        let first = models.appendingPathComponent(Engine.nanoFiles[0].path)
        try? FileManager.default.moveItem(at: first.appendingPathExtension("part"), to: first)
        Models.shared.lookAgain()
        check(Models.shared.has(.nano), "fetch: and is here when it is whole")
        Models.shared.remove(.nano)
        check(!Models.shared.has(.nano) && !FileManager.default.fileExists(atPath: models.path), "fetch: removed, nothing of it is left")
    }
}
