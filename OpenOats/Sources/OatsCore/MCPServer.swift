import Foundation

/// `oats mcp`: a Model Context Protocol server over stdio, so Claude (the Claude app, Claude Code) can read your
/// Meetings when you ask it to. Read-only, local: it answers from the files on this Mac and sends nothing anywhere
/// itself. One JSON-RPC message per line in, one per line out.
public final class MCPServer {
    public static let name = "openoats"
    static let versions = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]

    let library: MeetingLibrary
    let version: String

    public init(library: MeetingLibrary = MeetingLibrary(), version: String = "1.0") {
        self.library = library
        self.version = version
    }

    /// Reads stdin until it closes.
    public func serve() {
        while let line = readLine(strippingNewline: true) {
            guard let reply = handle(Data(line.utf8)) else { continue }
            FileHandle.standardOutput.write(reply + Data([0x0A]))
        }
    }

    /// One message in; the reply, or nil for a notification.
    public func handle(_ data: Data) -> Data? {
        guard let message = try? JSONSerialization.jsonObject(with: data) else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        if let batch = message as? [[String: Any]] {
            let replies = batch.compactMap(reply)
            return replies.isEmpty ? nil : encode(replies)
        }
        guard let object = message as? [String: Any], let reply = reply(object) else { return nil }
        return encode(reply)
    }

    func reply(_ message: [String: Any]) -> [String: Any]? {
        guard let id = message["id"], let method = message["method"] as? String else { return nil } // notification / response
        let params = message["params"] as? [String: Any] ?? [:]
        let result: [String: Any]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            result = [
                "protocolVersion": Self.versions.contains(asked) ? asked : "2025-06-18",
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": Self.name, "title": "BettrOats", "version": version],
                "instructions": Self.instructions,
            ]
        case "ping": result = [:]
        case "tools/list": result = ["tools": Self.tools]
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                result = ["content": [["type": "text", "text": try call(name, arguments)]], "isError": false]
            } catch {
                result = ["content": [["type": "text", "text": error.localizedDescription]], "isError": true]
            }
        case "resources/list": result = ["resources": []]
        case "prompts/list": result = ["prompts": []]
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]]
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func encode(_ value: Any) -> Data? {
        try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
    }

    // MARK: Tools

    static let instructions = """
        BettrOats (a build of OpenOats) records and transcribes the user's calls on their Mac. Each Meeting has a Meeting file: a title, date, \
        participants, notes when there are any, and a transcript with timestamped lines labelled You (the user), a \
        participant's name, Speaker N or Them. Use list_meetings to find a Meeting, get_meeting to read it, \
        search_meetings to find what was said across Meetings, and get_live_transcript during a call.
        """

    static var tools: [[String: Any]] { [
        [
            "name": "list_meetings",
            "title": "List Meetings",
            "description": "Recorded Meetings, newest first: id, title, start time, length, participants, state.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Only Meetings whose title or participants contain this."],
                    "since": ["type": "string", "description": "Only Meetings on or after this date (YYYY-MM-DD)."],
                    "limit": ["type": "integer", "description": "At most this many (default 20)."],
                ],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_meeting",
            "title": "Read a Meeting",
            "description": "The full Meeting file (front matter, notes, transcript) of one Meeting. id from list_meetings, or \"latest\".",
            "inputSchema": [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "Meeting id, or \"latest\"."]],
                "required": ["id"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "search_meetings",
            "title": "Search Meetings",
            "description": "Transcript and notes lines containing every word of the query, across all Meetings, newest first.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Words to find (all must be on the line)."],
                    "limit": ["type": "integer", "description": "At most this many lines (default 40)."],
                ],
                "required": ["query"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_live_transcript",
            "title": "Live transcript",
            "description": "What has been said so far in the call being recorded right now (a rough live transcript).",
            "inputSchema": [
                "type": "object",
                "properties": ["last_minutes": ["type": "number", "description": "Only the last N minutes."]],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
    ] }

    struct ToolError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    func call(_ name: String, _ args: [String: Any]) throws -> String {
        switch name {
        case "list_meetings":
            var meetings = library.meetings()
            if let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespaces), !query.isEmpty {
                meetings = meetings.filter { m in
                    ([m.title] + m.participants).contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                }
            }
            if let since = args["since"] as? String {
                guard let day = Self.dayFormatter.date(from: since) else { throw ToolError("since must be YYYY-MM-DD.") }
                meetings = meetings.filter { $0.startedAt >= day }
            }
            let limit = Self.int(args["limit"]) ?? 20
            guard !meetings.isEmpty else { return "No Meetings found." }
            return meetings.prefix(max(1, limit)).map(Self.line).joined(separator: "\n")
        case "get_meeting":
            guard let id = args["id"] as? String, let meeting = library.meeting(id: id) else {
                throw ToolError("No Meeting with that id. Use list_meetings to find one.")
            }
            if let text = library.text(of: meeting) { return text }
            if meeting.state == .recording, let live = library.live(), live.meeting.id == meeting.id {
                return "\(meeting.title) is being recorded now. Live transcript so far:\n\n" + Self.transcript(live.lines)
            }
            return "\(meeting.title) has no Meeting file yet (state: \(meeting.state.rawValue))."
        case "search_meetings":
            guard let query = args["query"] as? String, !query.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ToolError("query is required.")
            }
            let hits = library.search(query, limit: Self.int(args["limit"]) ?? 40)
            guard !hits.isEmpty else { return "Nothing found for \"\(query)\"." }
            return hits.map { hit in
                ([Self.line(hit.meeting)] + hit.lines.map { "    \($0)" }).joined(separator: "\n")
            }.joined(separator: "\n\n")
        case "get_live_transcript":
            guard let live = library.live() else { return "Nothing is being recorded right now." }
            var lines = live.lines
            if let minutes = args["last_minutes"] as? Double ?? (Self.int(args["last_minutes"]).map(Double.init)), let end = lines.last?.end {
                lines = lines.filter { $0.end >= end - minutes * 60 }
            }
            let header = "\(live.meeting.title), recording since \(Self.timeFormatter.string(from: live.meeting.startedAt)). "
                + "Live preview: rough, You = the user, Them = everyone else.\n\n"
            return header + (lines.isEmpty ? "(nothing transcribed yet)" : Self.transcript(lines))
        default:
            throw ToolError("Unknown tool \(name).")
        }
    }

    static func line(_ m: MeetingLibrary.Meeting) -> String {
        var parts = [timeFormatter.string(from: m.startedAt), m.title]
        if let d = m.duration { parts.append("\(max(1, Int((d / 60).rounded()))) min") }
        let others = m.participants.filter { $0 != "You" }
        if !others.isEmpty { parts.append("with " + others.joined(separator: ", ")) }
        if m.state != .done { parts.append(m.state.rawValue) }
        return "- " + parts.joined(separator: " · ") + " · id: \(m.id)"
    }

    static func transcript(_ lines: [LiveLine]) -> String {
        lines.map { line in
            let s = Int(line.start)
            return String(format: "[%02d:%02d:%02d] ", s / 3600, s / 60 % 60, s % 60) + "\(line.speaker): \(line.text)"
        }.joined(separator: "\n")
    }

    static func int(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? Double).map { Int($0) } ?? (value as? String).flatMap { Int($0) }
    }

    static var timeFormatter: DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }

    static var dayFormatter: DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }
}
