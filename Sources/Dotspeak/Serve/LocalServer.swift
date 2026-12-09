import AppKit
import Network
import Security

/// The secret every request must carry. It is kept in the Keychain, and made the first time it is wanted.
///
/// In a scratch home it is a file in that folder, so that a check never touches the Keychain.
enum Secret {
    private static let service = App.bundleID + ".api"
    private static let account = "token"

    private static var scratchFile: URL? { App.scratchHome?.appendingPathComponent("api-token") }

    private static func fresh() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return "dsk_" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func read() -> String? {
        if let scratchFile {
            return (try? String(contentsOf: scratchFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func keep(_ token: String) {
        if let scratchFile {
            try? Data(token.utf8).write(to: scratchFile, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: scratchFile.path)
            return
        }
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(item as CFDictionary)
        var added = item
        added[kSecValueData as String] = Data(token.utf8)
        added[kSecAttrLabel as String] = "\(App.name) local server"
        added[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(added as CFDictionary, nil)
    }

    /// The token, made now if there was none.
    static func token() -> String {
        if let token = read(), token.count >= 16 { return token }
        let token = fresh()
        keep(token)
        return token
    }

    /// A new token. Whatever was given the old one is shut out.
    @discardableResult
    static func renew() -> String {
        let token = fresh()
        keep(token)
        return token
    }

    /// Whether two tokens are the same, in a time that does not tell how alike they are.
    static func same(_ one: String, _ other: String) -> Bool {
        let a = Array(one.utf8)
        let b = Array(other.utf8)
        var difference = UInt8(a.count == b.count ? 0 : 1)
        for index in 0..<max(a.count, b.count) {
            difference |= (index < a.count ? a[index] : 0) ^ (index < b.count ? b[index] : 0)
        }
        return difference == 0
    }
}

/// A door for other programs on this Mac: they send a recording and get back what was said, written down by
/// the models already here. It is shut until it is switched on in Settings, it listens to this Mac alone and
/// never to the network, and every request must carry the token.
@MainActor
final class LocalServer {
    static let shared = LocalServer()
    /// Posted when the server starts, stops or fails.
    static let changed = Notification.Name("DotspeakServerChanged")
    /// The port asked for first. Another is taken when it is in use.
    nonisolated static let usualPort = 47824

    enum State: Equatable {
        case off
        case starting
        case on(Int)
        case failed(String)
    }

    private(set) var state: State = .off {
        didSet { if state != oldValue { NotificationCenter.default.post(name: Self.changed, object: nil) } }
    }

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.ysr.dotspeak.server")
    /// What the requests are checked against, read by them off the main thread.
    private let pass = Pass()
    private var rest: DispatchWorkItem?

    final class Pass: @unchecked Sendable {
        private let lock = NSLock()
        private var token = ""
        private var port = 0

        func set(token: String? = nil, port: Int? = nil) {
            lock.lock()
            if let token { self.token = token }
            if let port { self.port = port }
            lock.unlock()
        }

        var now: (token: String, port: Int) {
            lock.lock()
            defer { lock.unlock() }
            return (token, port)
        }
    }

    /// Uploads wait here while they are written down, and are deleted the moment they have been.
    nonisolated static let inbox: URL = (App.scratchHome ?? FileManager.default.temporaryDirectory).appendingPathComponent("Dotspeak-Inbox", isDirectory: true)

    var port: Int? {
        if case .on(let port) = state { return port }
        return nil
    }

    var address: String? { port.map { "http://127.0.0.1:\($0)" } }
    var token: String { pass.now.token }

    /// Starts or stops the server, as the setting says.
    func apply() {
        let wanted = Preferences.shared.servesApps
        if wanted, listener == nil {
            start(on: Preferences.shared.serverPort, retry: true)
        } else if !wanted {
            stop()
        }
    }

    func renewToken() {
        pass.set(token: Secret.renew())
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        state = .off
        try? FileManager.default.removeItem(at: Self.inbox)
        // Only the server asks when each word was said, so what answers that goes with it.
        Scribes.shared.forgetWordTimes()
    }

    private func start(on port: Int, retry: Bool) {
        // Anything a run that ended badly left behind goes first.
        try? FileManager.default.removeItem(at: Self.inbox)
        pass.set(token: Secret.token())
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        guard let made = try? NWListener(using: parameters, on: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? .any) else {
            if retry, port != 0 { start(on: 0, retry: false) } else { state = .failed("The server could not start") }
            return
        }
        listener = made
        state = .starting
        let pass = pass
        made.newConnectionHandler = { line in
            HTTPConnection(line, inbox: Self.inbox) { request in
                let now = pass.now
                return await Router.answer(request, token: now.token, port: now.port)
            }.start()
        }
        made.stateUpdateHandler = { [weak self, weak made] state in
            Task { @MainActor in
                guard let self, let made, self.listener === made else { return }
                switch state {
                case .ready:
                    let taken = Int(made.port?.rawValue ?? 0)
                    self.pass.set(port: taken)
                    Preferences.shared.serverPort = taken
                    self.state = .on(taken)
                case .failed:
                    made.cancel()
                    self.listener = nil
                    // The usual port is some other program's: any free one will do, and it is remembered.
                    if retry, port != 0 { self.start(on: 0, retry: false) } else { self.state = .failed("The server could not start") }
                default:
                    break
                }
            }
        }
        made.start(queue: queue)
    }

    /// What can be copied from Settings to set a tool up.
    enum Handout: String, CaseIterable {
        case address = "Address"
        case token = "Token"
        case claude = "Command for Claude Code"
        case mcp = "Settings for an MCP Client"
        case curl = "Example with curl"

        func text(port: Int, token: String) -> String {
            let address = "http://127.0.0.1:\(port)"
            switch self {
            case .address: return address
            case .token: return token
            case .claude: return "claude mcp add --transport http dotspeak \(address)/mcp --header \"Authorization: Bearer \(token)\""
            case .mcp:
                return """
                    {
                      "mcpServers": {
                        "dotspeak": {
                          "type": "http",
                          "url": "\(address)/mcp",
                          "headers": { "Authorization": "Bearer \(token)" }
                        }
                      }
                    }
                    """
            case .curl: return "curl \(address)/v1/audio/transcriptions -H \"Authorization: Bearer \(token)\" -F file=@recording.m4a"
            }
        }
    }

    /// After a recording, the model the dictation key uses is put back in memory if another was asked for,
    /// once nothing has been asked for a minute.
    func restLater() {
        // A recording that was still being written when the server was switched off has now been.
        if listener == nil { Scribes.shared.forgetWordTimes() }
        rest?.cancel()
        let item = DispatchWorkItem {
            MainActor.assumeIsolated {
                // Let go meanwhile, they are loaded when the key goes down.
                guard !Rest.resting else { return }
                let own = Scribes.current(language: Preferences.shared.language)
                guard let loaded = Scribes.shared.loaded, loaded != own else { return }
                if own == .mac { Scribes.shared.forget() } else { Scribes.shared.prepare(own) }
            }
        }
        rest = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: item)
    }
}

/// Decides who may ask, and sends each request to what answers it.
enum Router {
    static func answer(_ request: HTTPRequest, token: String, port: Int) async -> HTTPResponse {
        // A web page in a browser can reach this Mac's own ports. A browser always says where a request comes
        // from, and no page has any business here.
        if request.header("origin") != nil || request.method == "OPTIONS" {
            return .refusal(403, "forbidden", "Dotspeak does not answer web pages.")
        }
        // Nor a name that was made to point at this Mac.
        let host = (request.header("host") ?? "").lowercased()
        guard ["127.0.0.1:\(port)", "localhost:\(port)", "[::1]:\(port)"].contains(host) else {
            return .refusal(403, "forbidden", "Ask for 127.0.0.1:\(port).")
        }
        let given = request.header("authorization") ?? ""
        guard given.lowercased().hasPrefix("bearer "), Secret.same(String(given.dropFirst(7)).trimmingCharacters(in: .whitespaces), token), !token.isEmpty else {
            var response = HTTPResponse.refusal(401, "invalid_api_key", "Send Dotspeak's token as “Authorization: Bearer …”. It is in Dotspeak's Settings.")
            response.headers["WWW-Authenticate"] = "Bearer"
            return response
        }

        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/v1"):
            return .json(["name": App.name, "version": App.version])
        case ("GET", "/v1/models"):
            return await Api.models()
        case ("POST", "/v1/audio/transcriptions"):
            return await Api.transcriptions(request)
        case ("POST", "/mcp"):
            return await Mcp.answer(request)
        case (_, "/mcp"):
            var response = HTTPResponse.refusal(405, "method_not_allowed", "Send MCP messages with POST.")
            response.headers["Allow"] = "POST"
            return response
        default:
            if request.method == "GET", request.path.hasPrefix("/v1/models/") {
                return await Api.model(String(request.path.dropFirst("/v1/models/".count)))
            }
            return .refusal(404, "not_found", "Dotspeak has nothing at \(request.path).")
        }
    }
}
