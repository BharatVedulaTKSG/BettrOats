import Foundation

/// `oats mcp`: a Model Context Protocol server over stdio, so Claude (the Claude app, Claude Code) can read your
/// Meetings when you ask it to. Local: it answers from the files on this Mac and sends nothing anywhere itself. The only
/// thing besides text it returns is a shared-screen snapshot, when asked for one. Read-only unless Settings ›
/// "Let Claude change Meetings" is on; even then it only files, appends to and rewrites Notes, never deletes. One
/// JSON-RPC message per line in, one per line out.
public final class MCPServer {
    public static let name = "openoats"
    static let versions = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]

    let library: MeetingLibrary
    let version: String
    let templates: URL, recipes: URL, aboutMe: URL
    /// Settings › "Let Claude change Meetings", read on every request so the switch works without a restart.
    let canWrite: () -> Bool
    /// Starts writing a Meeting's Notes again, with a template or its own (`oats mcp` starts `oats notes`).
    let writeNotes: (MeetingFolder, String?) throws -> Void

    public init(library: MeetingLibrary = MeetingLibrary(), version: String = "1.0", templates: URL = NoteTemplate.folderURL,
                recipes: URL = Recipe.folderURL, aboutMe: URL = AboutMe.url, canWrite: @escaping () -> Bool = { false },
                writeNotes: @escaping (MeetingFolder, String?) throws -> Void = { _, _ in }) {
        self.library = library
        self.version = version
        self.templates = templates
        self.recipes = recipes
        self.aboutMe = aboutMe
        self.canWrite = canWrite
        self.writeNotes = writeNotes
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
        case "tools/list": result = ["tools": Self.tools + (canWrite() ? Self.writeTools : [])]
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                result = ["content": try content(name, arguments), "isError": false]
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
        search_transcripts to find what was said across Meetings (the best passages, with their times), \
        get_meeting_transcript to read around a time, and get_live_transcript during a call. Meetings can be filed in \
        folders (list_folders). list_templates shows the shapes Notes can be written in, list_recipes the saved prompts, \
        and get_about_me what the user wrote about themselves. When the user has turned on "Let Claude change \
        Meetings" in BettrOats Settings, add_to_folder, remove_from_folder, append_note and generate_notes change \
        Meetings; nothing can be deleted.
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
                    "folder": ["type": "string", "description": "Only Meetings in this folder."],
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
        [
            "name": "search_transcripts",
            "title": "Search transcripts",
            "description": "The passages that best match the query across Meetings, best first: the Meeting, the time (hh:mm:ss) and the lines around it. A word also matches longer words that start with it.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Words to find (all must be on the line)."],
                    "since": ["type": "string", "description": "Only Meetings on or after this date (YYYY-MM-DD)."],
                    "person": ["type": "string", "description": "Only Meetings with this participant."],
                    "folder": ["type": "string", "description": "Only Meetings in this folder."],
                    "limit": ["type": "integer", "description": "At most this many passages (default 10)."],
                ],
                "required": ["query"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_meeting_transcript",
            "title": "Read a transcript",
            "description": "The transcript of one Meeting without its notes: all of it, or the lines around a time.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Meeting id, or \"latest\"."],
                    "around": ["type": "string", "description": "A time (hh:mm:ss) to read around."],
                    "lines": ["type": "integer", "description": "With around: how many lines either side (default 10)."],
                ],
                "required": ["id"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_meeting_attachment",
            "title": "Shared-screen snapshots",
            "description": "Pictures of what was shared on screen during a Meeting. Without time: the times that have one. With time: the picture at or just before it.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Meeting id, or \"latest\"."],
                    "time": ["type": "string", "description": "A time (hh:mm:ss)."],
                ],
                "required": ["id"],
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "list_folders",
            "title": "List folders",
            "description": "The folders Meetings are filed in, with how many Meetings each holds.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "list_templates",
            "title": "List templates",
            "description": "The templates Notes can be written in: id, name, and whether it is built in or the user's.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "list_recipes",
            "title": "List recipes",
            "description": "The user's saved prompts for asking about Meetings: id, name, and whether it is built in or the user's.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "get_about_me",
            "title": "About the user",
            "description": "What the user wrote about themselves (role, priorities, projects, glossary), to read their Meetings with.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any]],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
    ] }

    static let writeToolNames: Set<String> = ["add_to_folder", "remove_from_folder", "append_note", "generate_notes"]

    static var writeTools: [[String: Any]] {
        let id: [String: Any] = ["type": "string", "description": "Meeting id, or \"latest\"."]
        func tool(_ name: String, _ title: String, _ description: String, _ properties: [String: Any], _ required: [String]) -> [String: Any] {
            ["name": name, "title": title, "description": description,
             "inputSchema": ["type": "object", "properties": properties, "required": required],
             "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false]]
        }
        let folder: [String: Any] = ["type": "string", "description": "Folder name."]
        return [
            tool("add_to_folder", "File in a folder", "Files a Meeting in a folder (made if new). A Meeting can be in several.",
                 ["id": id, "folder": folder], ["id", "folder"]),
            tool("remove_from_folder", "Take out of a folder", "Takes a Meeting out of a folder. The Meeting is kept.",
                 ["id": id, "folder": folder], ["id", "folder"]),
            tool("append_note", "Add to Notes", "Adds Markdown text at the end of a Meeting's Notes. What is there stays.",
                 ["id": id, "text": ["type": "string", "description": "Markdown to add."]], ["id", "text"]),
            tool("generate_notes", "Write Notes again",
                 "Writes a Meeting's Notes again from its transcript with the user's Notes backend, optionally in another template (list_templates). Notes the user edited are kept; the new ones wait beside them for the user to choose.",
                 ["id": id, "template": ["type": "string", "description": "Template id; default: the Meeting's own."]], ["id"]),
        ]
    }

    struct ToolError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// A tool's answer as MCP content: text, or for a snapshot the picture.
    func content(_ name: String, _ args: [String: Any]) throws -> [[String: Any]] {
        guard name == "get_meeting_attachment", let asked = args["time"] as? String else {
            return [["type": "text", "text": try call(name, args)]]
        }
        let (meeting, shots) = try snapshots(args)
        guard let time = MeetingSearch.seconds(asked) else { throw ToolError("time must be hh:mm:ss.") }
        guard let shot = shots.last(where: { $0.time <= time }) ?? shots.first, let data = try? Data(contentsOf: shot.url) else {
            throw ToolError("\(meeting.title) has no shared-screen snapshots.")
        }
        return [
            ["type": "text", "text": "\(meeting.title), shared screen at \(Processing.clock(shot.time))"],
            ["type": "image", "data": data.base64EncodedString(), "mimeType": "image/png"],
        ]
    }

    func snapshots(_ args: [String: Any]) throws -> (MeetingLibrary.Meeting, [ScreenSnapshot]) {
        let meeting = try meeting(args)
        return (meeting, library.store.folder(id: meeting.id)?.screenSnapshots() ?? [])
    }

    func meeting(_ args: [String: Any]) throws -> MeetingLibrary.Meeting {
        guard let id = args["id"] as? String, let meeting = library.meeting(id: id) else {
            throw ToolError("No Meeting with that id. Use list_meetings to find one.")
        }
        return meeting
    }

    func since(_ args: [String: Any]) throws -> Date? {
        guard let since = args["since"] as? String else { return nil }
        guard let day = Self.dayFormatter.date(from: since) else { throw ToolError("since must be YYYY-MM-DD.") }
        return day
    }

    /// A Meeting to change: write tools are on, and it isn't being recorded or processed.
    func changeable(_ args: [String: Any]) throws -> (MeetingLibrary.Meeting, MeetingFolder) {
        guard canWrite() else {
            throw ToolError("Changing Meetings is off. The user can turn it on in BettrOats Settings › Notes › Claude › Let Claude change Meetings.")
        }
        let meeting = try meeting(args)
        guard meeting.state != .recording, meeting.state != .processing, let folder = library.store.folder(id: meeting.id) else {
            throw ToolError("\(meeting.title) is being recorded or processed. Try again when it is done.")
        }
        return (meeting, folder)
    }

    func text(_ key: String, _ args: [String: Any]) throws -> String {
        guard let value = (args[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            throw ToolError("\(key) is required.")
        }
        return value
    }

    func call(_ name: String, _ args: [String: Any]) throws -> String {
        switch name {
        case "list_templates":
            return NoteTemplate.all(in: templates).map { "- \($0.id) · \($0.name) · \($0.builtIn ? "built in" : "the user's")" }.joined(separator: "\n")
        case "list_recipes":
            return Recipe.all(in: recipes).map { "- \($0.id) · \($0.name) · \($0.builtIn ? "built in" : "the user's")" }.joined(separator: "\n")
        case "get_about_me":
            return AboutMe.text(at: aboutMe) ?? "The user hasn't written anything about themselves (about-me.md is empty or missing)."
        case "add_to_folder", "remove_from_folder":
            let (meeting, folder) = try changeable(args)
            let adding = name == "add_to_folder", label = Folders.clean(try text("folder", args))
            guard !label.isEmpty else { throw ToolError("folder is required.") }
            let others = meeting.folders.filter { $0.caseInsensitiveCompare(label) != .orderedSame }
            try library.store.setFolders(adding ? (others.count < meeting.folders.count ? meeting.folders : others + [label]) : others, for: folder)
            return adding ? "Filed \(meeting.title) in \(label)." : "Took \(meeting.title) out of \(label)."
        case "append_note":
            let (meeting, folder) = try changeable(args)
            let addition = try text("text", args)
            let notes = library.text(of: meeting).map(Processing.notes(ofMeetingFile:))
                ?? folder.readCheckpoint(Processing.editedNotes, as: String.self) ?? ""
            try Processing.saveNotes(folder, notes.isEmpty ? addition : notes + "\n\n" + addition)
            return "Added to the Notes of \(meeting.title)."
        case "generate_notes":
            let (meeting, folder) = try changeable(args)
            let template = args["template"] as? String
            if let template, NoteTemplate.find(template, in: templates) == nil {
                throw ToolError("No template \(template). Use list_templates.")
            }
            try writeNotes(folder, template)
            return "Writing the Notes of \(meeting.title) again\(template.map { " with the \($0) template" } ?? ""). "
                + "This takes a minute or so; read the Meeting with get_meeting afterwards. Notes the user edited are kept, "
                + "and the new ones wait beside them for the user to choose."
        case "list_meetings":
            var meetings = library.meetings()
            if let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespaces), !query.isEmpty {
                meetings = meetings.filter { m in
                    ([m.title] + m.participants).contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                }
            }
            if let day = try since(args) { meetings = meetings.filter { $0.startedAt >= day } }
            if let folder = args["folder"] as? String {
                meetings = meetings.filter { $0.folders.contains { $0.caseInsensitiveCompare(folder) == .orderedSame } }
            }
            let limit = Self.int(args["limit"]) ?? 20
            guard !meetings.isEmpty else { return "No Meetings found." }
            return meetings.prefix(max(1, limit)).map(Self.line).joined(separator: "\n")
        case "get_meeting":
            let meeting = try meeting(args)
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
        case "search_transcripts":
            guard let query = args["query"] as? String, !query.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ToolError("query is required.")
            }
            let passages = library.passages(query, since: try since(args), person: args["person"] as? String,
                                            folder: args["folder"] as? String, limit: max(1, Self.int(args["limit"]) ?? 10))
            guard !passages.isEmpty else { return "Nothing found for \"\(query)\"." }
            return MeetingSearch.grouped(passages).map { group in
                let header = library.meeting(id: group.meetingID).map(Self.line) ?? "- \(group.title) · id: \(group.meetingID)"
                let blocks = group.passages.map { p in
                    p.line == nil ? "    \(p.text)" : p.context.map { "    \($0)" }.joined(separator: "\n")
                }
                return ([header] + blocks).joined(separator: "\n\n")
            }.joined(separator: "\n\n")
        case "get_meeting_transcript":
            let meeting = try meeting(args)
            guard let text = library.text(of: meeting).map(MeetingText.init(markdown:)), !text.lines.isEmpty else {
                return "\(meeting.title) has no transcript yet (state: \(meeting.state.rawValue))."
            }
            let all = text.transcriptText.components(separatedBy: "\n")
            guard let around = args["around"] as? String else { return all.joined(separator: "\n") }
            guard let time = MeetingSearch.seconds(around) else { throw ToolError("around must be hh:mm:ss.") }
            let at = text.lines.lastIndex { (MeetingSearch.seconds($0.time) ?? 0) <= time } ?? 0
            let span = max(0, Self.int(args["lines"]) ?? 10)
            return all[max(0, at - span)...min(all.count - 1, at + span)].joined(separator: "\n")
        case "get_meeting_attachment":
            let (meeting, shots) = try snapshots(args)
            guard !shots.isEmpty else { return "\(meeting.title) has no shared-screen snapshots." }
            return "Shared-screen snapshots of \(meeting.title). Ask again with one of these times to see it:\n"
                + shots.map { "- \(Processing.clock($0.time))" }.joined(separator: "\n")
        case "list_folders":
            let folders = library.store.folders()
            guard !folders.isEmpty else { return "No folders yet." }
            return folders.map { "- \($0.name) · \($0.count) \($0.count == 1 ? "Meeting" : "Meetings")" }.joined(separator: "\n")
        default:
            throw ToolError("Unknown tool \(name).")
        }
    }

    static func line(_ m: MeetingLibrary.Meeting) -> String {
        var parts = [timeFormatter.string(from: m.startedAt), m.title]
        if let d = m.duration { parts.append("\(max(1, Int((d / 60).rounded()))) min") }
        let others = m.participants.filter { $0 != "You" }
        if !others.isEmpty { parts.append("with " + others.joined(separator: ", ")) }
        if !m.folders.isEmpty { parts.append("in " + m.folders.joined(separator: ", ")) }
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
