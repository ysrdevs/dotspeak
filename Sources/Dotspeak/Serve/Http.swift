import Foundation
import Network

/// What a program on this Mac asked the app for, over HTTP.
struct HTTPRequest: @unchecked Sendable {
    var method: String
    /// The path alone, with what follows a question mark taken off.
    var path: String
    /// Every name in small letters.
    var headers: [String: String]
    var body: Data
    /// True once whoever asked has gone away, so that long work can stop.
    var gone: @Sendable () -> Bool = { false }

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

struct HTTPResponse: Sendable {
    var status: Int
    var headers: [String: String] = [:]
    var body = Data()

    static let reasons = [
        200: "OK", 202: "Accepted", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
        405: "Method Not Allowed", 411: "Length Required", 413: "Content Too Large", 415: "Unsupported Media Type",
        431: "Request Header Fields Too Large", 499: "Client Closed Request", 500: "Internal Server Error", 503: "Service Unavailable",
    ]

    static func json(_ object: Any, status: Int = 200) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: data)
    }

    static func text(_ text: String, type: String = "text/plain", status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "\(type); charset=utf-8"], body: Data(text.utf8))
    }

    /// A refusal, in the shape programs written for OpenAI's API expect.
    static func refusal(_ status: Int, _ code: String, _ message: String) -> HTTPResponse {
        json(["error": ["message": message, "type": status >= 500 ? "server_error" : "invalid_request_error", "code": code]], status: status)
    }

    var bytes: Data {
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "OK")\r\n"
        var all = headers
        all["Content-Length"] = String(body.count)
        all["Connection"] = "close"
        // Nothing here is for a web page to read or keep.
        all["Cache-Control"] = "no-store"
        all["X-Content-Type-Options"] = "nosniff"
        for (name, value) in all.sorted(by: { $0.key < $1.key }) { head += "\(name): \(value)\r\n" }
        return Data((head + "\r\n").utf8) + body
    }
}

/// One part of a form sent as multipart/form-data: a field, or a file.
struct FormPart {
    var name: String
    var filename: String?
    var type: String?
    /// A stretch of the body and not a copy, which for a long recording would fill memory: it does not start at 0.
    var data: Data
    var text: String { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum Form {
    /// The boundary a multipart body is cut at, from its Content-Type.
    static func boundary(_ type: String) -> String? {
        for piece in type.split(separator: ";").dropFirst() {
            let pair = piece.trimmingCharacters(in: .whitespaces)
            guard pair.lowercased().hasPrefix("boundary=") else { continue }
            var value = String(pair.dropFirst("boundary=".count))
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 { value = String(value.dropFirst().dropLast()) }
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// One named value of a header such as `form-data; name="file"; filename="a b.wav"`.
    static func value(_ name: String, in header: String) -> String? {
        var rest = Substring(header)
        while let semicolon = rest.firstIndex(of: ";") {
            rest = rest[rest.index(after: semicolon)...]
            let trimmed = rest.drop { $0 == " " }
            guard trimmed.lowercased().hasPrefix(name + "=") else { continue }
            let value = trimmed.dropFirst(name.count + 1)
            if value.hasPrefix("\"") {
                var out = ""
                var escaped = false
                for letter in value.dropFirst() {
                    if escaped {
                        out.append(letter)
                        escaped = false
                    } else if letter == "\\" {
                        escaped = true
                    } else if letter == "\"" {
                        return out
                    } else {
                        out.append(letter)
                    }
                }
                return out
            }
            return String(value.prefix { $0 != ";" }).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    static func parts(_ body: Data, boundary: String) -> [FormPart] {
        let mark = Data("--\(boundary)".utf8)
        let lineEnd = Data("\r\n".utf8)
        let headEnd = Data("\r\n\r\n".utf8)
        var parts: [FormPart] = []
        guard var at = body.range(of: mark)?.upperBound else { return [] }
        while at < body.endIndex {
            // Two dashes after a boundary end the form.
            if body[at...].starts(with: Data("--".utf8)) { break }
            guard let lineBreak = body.range(of: lineEnd, in: at..<body.endIndex), lineBreak.lowerBound == at,
                  let head = body.range(of: headEnd, in: lineBreak.lowerBound..<body.endIndex),
                  let next = body.range(of: Data("\r\n".utf8) + mark, in: head.upperBound..<body.endIndex) else { break }
            var name: String?
            var filename: String?
            var type: String?
            for line in String(decoding: body[lineBreak.upperBound..<head.lowerBound], as: UTF8.self).components(separatedBy: "\r\n") {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key == "content-disposition" {
                    name = Self.value("name", in: value)
                    filename = Self.value("filename", in: value)
                } else if key == "content-type" {
                    type = value
                }
            }
            if let name { parts.append(FormPart(name: name, filename: filename, type: type, data: body[head.upperBound..<next.lowerBound])) }
            at = next.upperBound
        }
        return parts
    }
}

/// One program's visit: its request is read, answered and the line is closed.
final class HTTPConnection: @unchecked Sendable {
    /// More than any header needs.
    static let mostHead = 64 * 1024
    /// Four gigabytes: an hour of film and more.
    static let mostBody = 4 * 1024 * 1024 * 1024
    /// A body larger than this is kept in a file while it arrives, and not in memory.
    static let inMemory = 8 * 1024 * 1024

    private let line: NWConnection
    private let queue: DispatchQueue
    private let inbox: URL
    private let answer: @Sendable (HTTPRequest) async -> HTTPResponse
    private var buffer = Data()
    private var head: (method: String, path: String, headers: [String: String])?
    private var wanted = 0
    private var got = 0
    private var file: (url: URL, handle: FileHandle)?
    private var lastHeard = Date()
    private var done = false
    private let lock = NSLock()
    private var left = false

    init(_ line: NWConnection, inbox: URL, answer: @escaping @Sendable (HTTPRequest) async -> HTTPResponse) {
        self.line = line
        self.inbox = inbox
        self.answer = answer
        queue = DispatchQueue(label: "com.ysr.dotspeak.http")
    }

    private var isGone: Bool {
        lock.lock()
        defer { lock.unlock() }
        return left
    }

    private func leave() {
        lock.lock()
        left = true
        lock.unlock()
    }

    func start() {
        line.stateUpdateHandler = { [self] state in
            switch state {
            case .failed, .cancelled: leave()
            default: break
            }
        }
        line.start(queue: queue)
        watch()
        read()
    }

    /// A visitor that says nothing for half a minute is shown out.
    private func watch() {
        queue.asyncAfter(deadline: .now() + 10) { [self] in
            guard !done, !isGone else { return }
            if Date().timeIntervalSince(lastHeard) > 30 {
                close()
            } else {
                watch()
            }
        }
    }

    private func close() {
        done = true
        try? file?.handle.close()
        if let file { try? FileManager.default.removeItem(at: file.url) }
        file = nil
        line.cancel()
    }

    private func send(_ response: HTTPResponse) {
        done = true
        line.send(content: response.bytes, completion: .contentProcessed { [self] _ in
            queue.async { [self] in close() }
        })
    }

    private func read() {
        line.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [self] data, _, complete, error in
            lastHeard = Date()
            if let data, !data.isEmpty { take(data) }
            if done { return }
            if complete || error != nil {
                leave()
                close()
                return
            }
            read()
        }
    }

    private func take(_ data: Data) {
        guard head != nil else {
            buffer.append(data)
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > Self.mostHead { send(.refusal(431, "headers_too_large", "The request's headers are too long.")) }
                return
            }
            guard let parsed = Self.head(String(decoding: buffer[..<end.lowerBound], as: UTF8.self)) else {
                send(.refusal(400, "bad_request", "This is not an HTTP request."))
                return
            }
            head = parsed
            let rest = buffer.subdata(in: end.upperBound..<buffer.endIndex)
            buffer = Data()
            if parsed.headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
                send(.refusal(411, "length_required", "Send the body with a Content-Length."))
                return
            }
            wanted = Int(parsed.headers["content-length"] ?? "0") ?? -1
            guard wanted >= 0, wanted <= Self.mostBody else {
                send(.refusal(413, "too_large", "The body is larger than Dotspeak takes."))
                return
            }
            if wanted > Self.inMemory {
                try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
                let url = inbox.appendingPathComponent("body-\(UUID().uuidString)")
                FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
                guard let handle = try? FileHandle(forWritingTo: url) else {
                    send(.refusal(500, "no_room", "Dotspeak could not keep the upload."))
                    return
                }
                file = (url, handle)
            }
            if parsed.headers["expect"]?.lowercased() == "100-continue", wanted > 0 {
                line.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
            }
            if !rest.isEmpty || wanted == 0 { take(rest) }
            return
        }
        let room = wanted - got
        let piece = data.count > room ? data.prefix(room) : data
        got += piece.count
        if let file {
            do { try file.handle.write(contentsOf: piece) } catch {
                send(.refusal(500, "no_room", "Dotspeak could not keep the upload."))
                return
            }
        } else {
            buffer.append(piece)
        }
        if got >= wanted { finish() }
    }

    private func finish() {
        guard let head, !done else { return }
        done = true
        var body = buffer
        buffer = Data()
        let kept = file
        file = nil
        if let kept {
            try? kept.handle.close()
            // Read as it is needed, and not all at once.
            body = (try? Data(contentsOf: kept.url, options: .alwaysMapped)) ?? Data()
        }
        let request = HTTPRequest(method: head.method, path: head.path, headers: head.headers, body: body, gone: { [self] in isGone })
        // The line is still listened to, only to learn that whoever asked has gone away.
        line.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [self] _, _, complete, error in
            if complete || error != nil { leave() }
        }
        Task.detached { [self] in
            let response = await answer(request)
            queue.async { [self] in
                if let kept { try? FileManager.default.removeItem(at: kept.url) }
                done = false
                send(response)
            }
        }
    }

    /// The first line and the headers of a request.
    static func head(_ text: String) -> (method: String, path: String, headers: [String: String])? {
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let target = String(first[1])
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        return (String(first[0]).uppercased(), path, headers)
    }
}
