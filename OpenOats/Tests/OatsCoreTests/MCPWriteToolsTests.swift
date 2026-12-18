import Foundation
@testable import OatsCore
import Testing

/// F13 part 2: templates, recipes and about-me for Claude, and the write tools behind "Let Claude change Meetings".
@Suite final class MCPWriteToolsTests: @unchecked Sendable {
    let ws = Workspace()
    var writable = false
    let started = Log<String>()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    var support: URL { ws.root.appendingPathComponent("Support") }

    var server: MCPServer {
        MCPServer(library: MeetingLibrary(store: ws.store), templates: support.appendingPathComponent("Templates"),
                  recipes: support.appendingPathComponent("Recipes"), aboutMe: support.appendingPathComponent("about-me.md"),
                  canWrite: { [self] in writable }, writeNotes: { [started] in started.add("\($0.id) \($1 ?? "own")") })
    }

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

    func toolNames() throws -> [String] {
        let result = try #require(try send(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])["result"] as? [String: Any])
        return (result["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
    }

    func write(_ path: String, _ text: String) throws {
        let url = support.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func options(_ reply: String = "Title: Keycloak sync\n\n## Summary\n\nJane Cooper set the cut-over for Friday.") -> ProcessingOptions {
        ProcessingOptions(transcription: FakeTranscription(segments: basicTracks), notes: ScriptedNotes { _, _ in reply }, notesFolder: ws.notesFolder)
    }

    func processed() async throws -> MeetingFolder {
        let folder = try ws.recordedMeeting()
        #expect(try await Processing.run(folder, options: options()).state == .done)
        return folder
    }

    func meetingNotes() throws -> String { Processing.notes(ofMeetingFile: try ws.onlyMeetingFile()) }

    @Test func readToolsListTemplatesRecipesAndAboutMe() throws {
        let read = try toolNames()
        #expect(Array(read.suffix(4)) == ["list_folders", "list_templates", "list_recipes", "get_about_me"])
        try write("Templates/keycloak-review.md", "---\nname: Keycloak review\n---\nList the risks.")
        let templates = try call("list_templates").text
        #expect(templates.hasPrefix("- general · General · built in\n- detailed · Detailed · built in"))
        #expect(templates.hasSuffix("- keycloak-review · Keycloak review · the user's"))
        try write("Recipes/weekly.md", "---\nname: Weekly recap\n---\nRecap the week.")
        let recipes = try call("list_recipes").text
        #expect(recipes.contains("· built in") && recipes.hasSuffix("- weekly · Weekly recap · the user's"))
        #expect(try call("get_about_me").text.contains("hasn't written anything"))
        try write("about-me.md", "<!-- starter -->\nRole: engineering manager, identity team.")
        #expect(try call("get_about_me").text == "Role: engineering manager, identity team.")
    }

    @Test func writeToolsAreHiddenAndRefusedWhileOff() async throws {
        let folder = try await processed()
        #expect(try toolNames().allSatisfy { !MCPServer.writeToolNames.contains($0) })
        for (tool, args) in [("add_to_folder", ["folder": "Customers"]), ("remove_from_folder", ["folder": "Customers"]),
                             ("append_note", ["text": "More."]), ("generate_notes", [:])] {
            let reply = try call(tool, args.merging(["id": folder.id]) { $1 })
            #expect(reply.isError && reply.text.contains("Let Claude change Meetings"), "\(tool)")
        }
        #expect(try folder.readStatus().folders == nil)
        #expect(try meetingNotes() == "## Summary\n\nJane Cooper set the cut-over for Friday.")
        #expect(started.items.isEmpty)
        writable = true
        #expect(Set(try toolNames()).isSuperset(of: MCPServer.writeToolNames))
    }

    @Test func addsAndRemovesFolders() async throws {
        writable = true
        let folder = try await processed()
        #expect(try call("add_to_folder", ["id": folder.id, "folder": "Customers"]).text.contains("in Customers"))
        _ = try call("add_to_folder", ["id": folder.id, "folder": "customers"]) // the same folder, any case
        _ = try call("add_to_folder", ["id": folder.id, "folder": "Keycloak"])
        #expect(try folder.readStatus().folders == ["Customers", "Keycloak"])
        #expect(try ws.onlyMeetingFile().contains("Customers"))
        _ = try call("remove_from_folder", ["id": folder.id, "folder": "CUSTOMERS"])
        #expect(try folder.readStatus().folders == ["Keycloak"])
        #expect(try call("add_to_folder", ["id": folder.id]).isError)
    }

    @Test func appendNoteKeepsTheNotesAndSurvivesReprocessing() async throws {
        writable = true
        let folder = try await processed()
        #expect(!(try call("append_note", ["id": folder.id, "text": "- [ ] Send the rollback plan to Marcus Lee"]).isError))
        let expected = "## Summary\n\nJane Cooper set the cut-over for Friday.\n\n- [ ] Send the rollback plan to Marcus Lee"
        #expect(try meetingNotes() == expected)
        try Processing.prepareReprocess(folder)
        #expect(try await Processing.run(folder, options: options("## Summary\n\nSecond pass.")).state == .done)
        #expect(try meetingNotes() == expected)
        #expect(try call("append_note", ["id": folder.id, "text": "  "]).isError)
    }

    @Test func generateNotesWithATemplate() async throws {
        writable = true
        let folder = try await processed()
        #expect(try call("generate_notes", ["id": folder.id, "template": "nope"]).isError)
        let reply = try call("generate_notes", ["id": folder.id, "template": "detailed"])
        #expect(!reply.isError && reply.text.contains("detailed template"))
        _ = try call("generate_notes", ["id": folder.id])
        #expect(started.items == ["\(folder.id) detailed", "\(folder.id) own"])
        #expect(try meetingNotes() == "## Summary\n\nJane Cooper set the cut-over for Friday.", "the child rewrites them, not the server")
    }

    @Test func oldSettingsLoadWithWritesOff() throws {
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"notesFolder":"file:///tmp/notes/","vocabulary":[]}"#.utf8))
        #expect(!old.mcpWrite && !Settings().mcpWrite)
        var on = Settings()
        on.mcpWrite = true
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(on)).mcpWrite)
    }
}
