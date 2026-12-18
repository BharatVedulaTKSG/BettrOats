import Foundation
@testable import OatsCore
import Testing

/// Seam: Claude talks to `oats mcp` in JSON-RPC lines; the answers come from the Meetings on disk.
@Suite final class MCPServerTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    var server: MCPServer { MCPServer(library: MeetingLibrary(store: ws.store)) }

    func send(_ message: [String: Any]) throws -> [String: Any] {
        let reply = try #require(server.handle(try JSONSerialization.data(withJSONObject: message)))
        return try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    func call(_ tool: String, _ arguments: [String: Any] = [:]) throws -> (text: String, isError: Bool) {
        let reply = try send(["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
        let result = try #require(reply["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return (content.first?["text"] as? String ?? "", result["isError"] as? Bool ?? false)
    }

    /// A processed Meeting with a Meeting file.
    func meeting(_ title: String, at start: Date, participants: [String], transcript: [String]) throws -> MeetingFolder {
        let folder = try ws.store.create(startedAt: start, language: "en")
        try FileManager.default.createDirectory(at: ws.notesFolder, withIntermediateDirectories: true)
        let file = ws.notesFolder.appendingPathComponent("\(folder.id).md")
        let text = "---\nschema: openoats/v1\ntitle: \"\(title)\"\nduration: 12\nparticipants:\n"
            + participants.map { "  - \($0)\n" }.joined() + "---\n\n# \(title)\n\n## Transcript\n\n" + transcript.joined(separator: "\n\n") + "\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        try folder.updateStatus {
            $0.state = .done
            $0.title = title
            $0.duration = 720
            $0.meetingFile = file.path
        }
        return folder
    }

    @Test func handshakeAndToolList() throws {
        let hello = try send(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                              "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]]])
        let result = try #require(hello["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "openoats")
        // A notification gets no reply.
        #expect(server.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)
        let tools = try #require(try send(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])["result"] as? [String: Any])
        let names = (tools["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        #expect(names == ["list_meetings", "get_meeting", "search_meetings", "get_live_transcript", "search_transcripts",
                          "get_meeting_transcript", "get_meeting_attachment", "list_folders", "list_templates", "list_recipes", "get_about_me"])
        #expect((try send(["jsonrpc": "2.0", "id": 3, "method": "nope"])["error"] as? [String: Any])?["code"] as? Int == -32601)
    }

    @Test func listsReadsAndSearchesMeetings() throws {
        let older = try meeting("Release planning", at: Workspace.start, participants: ["You", "Ana Silva"],
                                transcript: ["[00:00:03] **Ana Silva:** We ship the release on Friday."])
        _ = try meeting("Daily Dev Sync", at: Workspace.start.addingTimeInterval(86_400), participants: ["You", "Ben"],
                        transcript: ["[00:00:05] **You:** Morning, the build is green."])

        let list = try call("list_meetings").text.split(separator: "\n")
        #expect(list.count == 2)
        #expect(list[0].contains("Daily Dev Sync · 12 min · with Ben"))
        #expect(list[1].contains("Release planning") && list[1].contains("id: \(older.id)"))
        #expect(try call("list_meetings", ["query": "ana"]).text.contains("Release planning"))
        #expect(!(try call("list_meetings", ["query": "ana"]).text.contains("Daily Dev Sync")))

        #expect(try call("get_meeting", ["id": older.id]).text.contains("We ship the release on Friday."))
        #expect(try call("get_meeting", ["id": "latest"]).text.contains("# Daily Dev Sync"))
        #expect(try call("get_meeting", ["id": "missing"]).isError)

        let found = try call("search_meetings", ["query": "RELEASE friday"]).text
        #expect(found.contains("Release planning"))
        #expect(found.contains("    [00:00:03] **Ana Silva:** We ship the release on Friday."))
        #expect(try call("search_meetings", ["query": "kubernetes"]).text.hasPrefix("Nothing found"))
    }

    @Test func liveTranscriptOfTheCallBeingRecorded() throws {
        #expect(try call("get_live_transcript").text == "Nothing is being recorded right now.")
        let folder = try ws.store.create(startedAt: Workspace.start, language: "en")
        try folder.updateStatus { $0.title = "Call with Ana Silva" }
        let lines = [
            LiveLine(kind: .final, track: .mic, start: 1, end: 3, text: "Can you hear me?"),
            LiveLine(kind: .partial, track: .system, start: 4, end: 5, text: "Ye"),
            LiveLine(kind: .final, track: .system, start: 4, end: 6, text: "Yes, loud and clear."),
        ]
        try Data(lines.map { $0.encodedLine() }.joined()).write(to: folder.liveLinesURL)
        let text = try call("get_live_transcript").text
        #expect(text.hasPrefix("Call with Ana Silva, recording since"))
        #expect(text.contains("[00:00:01] You: Can you hear me?\n[00:00:04] Them: Yes, loud and clear."))
        #expect(!text.contains("Ye\n"))
    }

    @Test func frontMatterIsRead() {
        let front = MeetingLibrary.frontMatter("---\ntitle: \"A \\\"quoted\\\" call\"\nparticipants:\n  - You\n  - Ana\nlanguage: en\n---\nbody: x\n")
        #expect(front["title"] == ["A \"quoted\" call"])
        #expect(front["participants"] == ["You", "Ana"])
        #expect(front["body"] == nil)
    }

    @Test func searchesTranscriptsWithTimesAndFilters() throws {
        let pricing = try meeting("Pricing review", at: Workspace.start, participants: ["You", "Jane Cooper"], transcript: [
            "[00:00:03] **You:** Morning.", "[00:12:41] **Jane Cooper:** The pricing page needs the new tiers.",
            "[00:12:50] **You:** Agreed, I'll draft them.",
        ])
        _ = try meeting("Stand-up", at: Workspace.start.addingTimeInterval(86_400), participants: ["You", "Marcus Lee"],
                        transcript: ["[00:00:05] **Marcus Lee:** Nothing on pricing from me, the build is green."])
        try ws.store.setFolders(["Customers"], for: pricing)

        let all = try call("search_transcripts", ["query": "pricing"]).text
        #expect(all.contains("Pricing review") && all.contains("Stand-up"))
        // The line that matched, with the lines around it.
        #expect(all.contains("    [00:12:41] Jane Cooper: The pricing page needs the new tiers.\n    [00:12:50] You: Agreed, I'll draft them."))
        #expect(all.contains("in Customers"))

        let filed = try call("search_transcripts", ["query": "pric", "folder": "customers"]).text
        #expect(filed.contains("Pricing review") && !filed.contains("Stand-up"))
        #expect(try call("search_transcripts", ["query": "pricing", "person": "marcus"]).text.contains("Pricing review") == false)
        #expect(try call("search_transcripts", ["query": "pricing", "since": "2025-11-17"]).text.contains("Jane Cooper") == false)
        #expect(try call("search_transcripts", ["query": "zebra"]).text == "Nothing found for \"zebra\".")
        #expect(try call("search_transcripts", ["query": "pricing", "since": "soon"]).isError)

        #expect(try call("list_folders").text == "- Customers · 1 Meeting")
        #expect(try call("list_meetings", ["folder": "Customers"]).text.contains("Stand-up") == false)
    }

    @Test func readsATranscriptAroundATime() throws {
        let folder = try meeting("Pricing review", at: Workspace.start, participants: ["You", "Jane Cooper"], transcript: [
            "[00:00:03] **You:** One.", "[00:05:00] **Jane Cooper:** Two.", "[00:12:41] **Jane Cooper:** Three.", "[00:20:00] **You:** Four.",
        ])
        #expect(try call("get_meeting_transcript", ["id": folder.id]).text.components(separatedBy: "\n").count == 4)
        #expect(try call("get_meeting_transcript", ["id": folder.id, "around": "00:13:00", "lines": 1]).text
            == "[00:05:00] Jane Cooper: Two.\n[00:12:41] Jane Cooper: Three.\n[00:20:00] You: Four.")
        #expect(try call("get_meeting_transcript", ["id": folder.id, "around": "later"]).isError)
        #expect(try call("get_meeting_transcript", ["id": "nope"]).isError)
    }

    @Test func returnsSharedScreenSnapshotsAsImages() throws {
        let folder = try meeting("Pricing review", at: Workspace.start, participants: ["You"], transcript: ["[00:00:03] **You:** One."])
        #expect(try call("get_meeting_attachment", ["id": folder.id]).text == "Pricing review has no shared-screen snapshots.")
        #expect(try call("get_meeting_attachment", ["id": folder.id, "time": "00:01:00"]).isError)
        try FileManager.default.createDirectory(at: folder.screensFolder, withIntermediateDirectories: true)
        for (name, bytes) in [("000060.png", "first"), ("000754.png", "second")] {
            try Data(bytes.utf8).write(to: folder.screensFolder.appendingPathComponent(name))
        }
        #expect(try call("get_meeting_attachment", ["id": folder.id]).text.hasSuffix("- 00:01:00\n- 00:12:34"))
        let reply = try send(["jsonrpc": "2.0", "id": 9, "method": "tools/call",
                              "params": ["name": "get_meeting_attachment", "arguments": ["id": folder.id, "time": "00:10:00"]]])
        let content = try #require((reply["result"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(content.first?["text"] as? String == "Pricing review, shared screen at 00:01:00")
        #expect(content.last?["type"] as? String == "image" && content.last?["mimeType"] as? String == "image/png")
        #expect(content.last?["data"] as? String == Data("first".utf8).base64EncodedString())
    }
}

/// Seam: Install / Remove edit Claude's settings file without losing anything else in it.
@Suite final class ClaudeConnectionTests: Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("oats-claude-\(UUID().uuidString)")
    deinit { try? FileManager.default.removeItem(at: root) }
    var config: URL { root.appendingPathComponent("claude_desktop_config.json") }

    @Test func installKeepsOtherServersAndSettingsAndBacksUp() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let original = #"{"mcpServers":{"antinote":{"command":"/x/antinote"}},"preferences":{"sidebarMode":"chat"}}"#
        try original.write(to: config, atomically: true, encoding: .utf8)

        try ClaudeConnection.addToDesktop(command: "/Applications/OpenOats.app/Contents/MacOS/oats", config: config)
        #expect(ClaudeConnection.isInDesktop(command: "/Applications/OpenOats.app/Contents/MacOS/oats", config: config))
        #expect(!ClaudeConnection.isInDesktop(command: "/elsewhere/oats", config: config))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
        let servers = try #require(json["mcpServers"] as? [String: Any])
        #expect((servers["openoats"] as? [String: Any])?["args"] as? [String] == ["mcp"])
        #expect((servers["antinote"] as? [String: Any])?["command"] as? String == "/x/antinote")
        #expect((json["preferences"] as? [String: Any])?["sidebarMode"] as? String == "chat")
        #expect(try String(contentsOf: config.appendingPathExtension("before-openoats"), encoding: .utf8) == original)

        try ClaudeConnection.removeFromDesktop(config: config)
        #expect(!ClaudeConnection.isInDesktop(command: "/Applications/OpenOats.app/Contents/MacOS/oats", config: config))
        let after = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
        #expect((after["mcpServers"] as? [String: Any])?.keys.sorted() == ["antinote"])
    }

    @Test func aFileItCantReadIsLeftAlone() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "not json {".write(to: config, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try ClaudeConnection.addToDesktop(command: "/x/oats", config: config) }
        #expect(try String(contentsOf: config, encoding: .utf8) == "not json {")
    }

    @Test func anEntryForAMovedAppFollowsIt() throws {
        try ClaudeConnection.addToDesktop(command: "/Applications/OpenOats.app/Contents/MacOS/oats", config: config)
        #expect(ClaudeConnection.followMovedApp(command: "/Applications/BettrOats.app/Contents/MacOS/oats", config: config))
        #expect(ClaudeConnection.isInDesktop(command: "/Applications/BettrOats.app/Contents/MacOS/oats", config: config))
        #expect(!ClaudeConnection.followMovedApp(command: "/Applications/BettrOats.app/Contents/MacOS/oats", config: config))
    }

    @Test func installCreatesTheFileWhenMissing() throws {
        try ClaudeConnection.addToDesktop(command: "/x/oats", config: config)
        #expect(ClaudeConnection.isInDesktop(command: "/x/oats", config: config))
    }
}
