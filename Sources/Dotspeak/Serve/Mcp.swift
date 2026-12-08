import Foundation

/// The same work offered as tools to an agent, over the Model Context Protocol: one JSON message in, one out.
enum Mcp {
    /// The versions of the protocol this speaks, the newest first.
    static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    static let instructions = """
        Dotspeak writes down speech with models that run on this Mac. Nothing is sent anywhere. \
        Use transcribe for a sound or video file by its full path, and list_models to see which models are here. \
        For a long recording, pass save_to so the text goes to a file and not into the conversation.
        """

    static func tools() -> [[String: Any]] {
        [
            [
                "name": "transcribe",
                "title": "Transcribe a recording",
                "description": """
                    Writes down the speech in a sound or video file on this Mac (m4a, mp3, wav, aiff, caf, flac, mp4, mov), \
                    up to four hours long. Returns the text, or JSON with the time of every sentence and word, or subtitles. \
                    It runs on this Mac and sends nothing anywhere.
                    """,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "The full path of the file, starting with /."],
                        "format": [
                            "type": "string", "enum": ["text", "json", "srt", "vtt"],
                            "description": "text (the default), json with times, or srt or vtt subtitles.",
                        ],
                        "language": [
                            "type": "string",
                            "description": "The language spoken, as two letters such as en or fr. Leave it out and the model tells.",
                        ],
                        "model": ["type": "string", "description": "A model's id from list_models. Leave it out for the usual one."],
                        "words": ["type": "boolean", "description": "With json: the start and end of every word, where the model times them."],
                        "verbatim": ["type": "boolean", "description": "Write it as it was said, hesitations and all, where the model can."],
                        "save_to": [
                            "type": "string",
                            "description": "A full path to write the result to, in place of returning it. The file must not exist yet.",
                        ],
                    ] as [String: Any],
                    "required": ["path"],
                ] as [String: Any],
                "annotations": ["title": "Transcribe a recording", "readOnlyHint": false, "destructiveHint": false, "openWorldHint": false],
            ],
            [
                "name": "list_models",
                "title": "List the models",
                "description": "The speech models on this Mac that Dotspeak can use: their ids, their languages, and whether they time each word. The first is the one used when none is named.",
                "inputSchema": ["type": "object", "properties": [String: Any]()] as [String: Any],
                "annotations": ["title": "List the models", "readOnlyHint": true, "openWorldHint": false],
            ],
        ]
    }

    static func answer(_ request: HTTPRequest) async -> HTTPResponse {
        guard let sent = try? JSONSerialization.jsonObject(with: request.body) else {
            return .json(failure(NSNull(), -32700, "This is not JSON."), status: 400)
        }
        if let many = sent as? [Any] {
            var answers: [[String: Any]] = []
            for one in many { if let answer = await reply(one, gone: request.gone) { answers.append(answer) } }
            return answers.isEmpty ? HTTPResponse(status: 202) : .json(answers)
        }
        guard let answer = await reply(sent, gone: request.gone) else { return HTTPResponse(status: 202) }
        return .json(answer)
    }

    private static func failure(_ id: Any, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private static func result(_ id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    /// What a tool says back: words for the agent, and whether it went wrong.
    private static func said(_ text: String, wrong: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": wrong]
    }

    /// The answer to one message, or nil for one that wants none.
    private static func reply(_ message: Any, gone: @escaping @Sendable () -> Bool) async -> [String: Any]? {
        guard let message = message as? [String: Any], let method = message["method"] as? String else {
            // An answer to something this server never asks.
            return (message as? [String: Any])?["id"] == nil ? failure(NSNull(), -32600, "This is not a request.") : nil
        }
        guard let id = message["id"], !(id is NSNull) else { return nil }
        let asked = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let wanted = asked["protocolVersion"] as? String ?? ""
            return result(id, [
                "protocolVersion": versions.contains(wanted) ? wanted : versions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "dotspeak", "title": App.name, "version": App.version],
                "instructions": instructions,
            ])
        case "ping":
            return result(id, [:])
        case "tools/list":
            return result(id, ["tools": tools()])
        case "tools/call":
            guard let name = asked["name"] as? String else { return failure(id, -32602, "Name the tool to call.") }
            let given = asked["arguments"] as? [String: Any] ?? [:]
            switch name {
            case "list_models": return result(id, await listModels())
            case "transcribe": return result(id, await transcribe(given, gone: gone))
            default: return failure(id, -32602, "Dotspeak has no tool called \(name).")
            }
        default:
            return failure(id, -32601, "Dotspeak does not know \(method).")
        }
    }

    private static func listModels() async -> [String: Any] {
        let here = await MainActor.run { Desk.here() }
        guard !here.isEmpty else { return said("No model is on this Mac yet. Download one in Dotspeak's Settings.", wrong: true) }
        let listed = here.map { engine -> [String: Any] in
            var facts: [String: Any] = ["id": engine.apiName, "name": engine.title, "times_words": engine.timesWords]
            facts["languages"] = engine.languages?.sorted() ?? []
            return facts
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["models": listed, "default": here[0].apiName], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return said(String(decoding: data, as: UTF8.self))
    }

    private static func transcribe(_ given: [String: Any], gone: @escaping @Sendable () -> Bool) async -> [String: Any] {
        guard let path = given["path"] as? String, path.hasPrefix("/") else { return said("Give the file's full path, starting with /.", wrong: true) }
        let format = (given["format"] as? String ?? "text").lowercased()
        guard ["text", "json", "srt", "vtt"].contains(format) else { return said("format is one of text, json, srt and vtt.", wrong: true) }
        var target: URL?
        if let save = given["save_to"] as? String, !save.isEmpty {
            guard save.hasPrefix("/") else { return said("save_to is a full path, starting with /.", wrong: true) }
            let url = URL(fileURLWithPath: save)
            var isFolder: ObjCBool = false
            guard !FileManager.default.fileExists(atPath: url.path) else { return said("There is already a file at \(save). Choose another name.", wrong: true) }
            guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &isFolder), isFolder.boolValue else {
                return said("The folder \(url.deletingLastPathComponent().path) does not exist.", wrong: true)
            }
            target = url
        }
        let wantsWords = given["words"] as? Bool ?? false
        var ask = Ask(file: URL(fileURLWithPath: path))
        ask.model = given["model"] as? String
        ask.language = given["language"] as? String
        ask.verbatim = given["verbatim"] as? Bool ?? false
        ask.words = wantsWords || format == "srt" || format == "vtt"

        switch await Desk.write(ask, gone: gone) {
        case .failure(let refusal):
            return said(refusal.message, wrong: true)
        case .success(let transcript):
            let text: String
            switch format {
            case "srt": text = Subtitles.srt(transcript)
            case "vtt": text = Subtitles.vtt(transcript)
            case "json":
                let data = (try? JSONSerialization.data(withJSONObject: Desk.json(transcript, words: wantsWords), options: [.withoutEscapingSlashes])) ?? Data()
                text = String(decoding: data, as: UTF8.self)
            default: text = transcript.text
            }
            guard let target else { return said(text.isEmpty ? "Nobody speaks in this recording." : text) }
            do {
                try Data(text.utf8).write(to: target, options: .withoutOverwriting)
            } catch {
                return said("Dotspeak could not write to \(target.path).", wrong: true)
            }
            let words = transcript.text.split { $0 == " " || $0 == "\n" }.count
            return said("Wrote \(format) to \(target.path): \(Self.length(transcript.duration)) of sound, about \(words) words, by \(transcript.engine.title).")
        }
    }

    /// "1 h 2 min", "3 min 5 s", "12 s".
    static func length(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        if whole >= 3600 { return "\(whole / 3600) h \(whole % 3600 / 60) min" }
        if whole >= 60 { return "\(whole / 60) min \(whole % 60) s" }
        return "\(whole) s"
    }
}
