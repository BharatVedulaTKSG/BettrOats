import Foundation
@testable import OatsCore
import Testing

@Suite final class TemplatesTests: @unchecked Sendable {
    let ws = Workspace()
    let suite = "oats-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    var templates: URL { ws.root.appendingPathComponent("Templates") }
    init() { defaults = UserDefaults(suiteName: suite)! }
    deinit {
        try? FileManager.default.removeItem(at: ws.root)
        dropSuite(suite, defaults)
    }

    func write(_ id: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: templates.appendingPathComponent("\(id).md"))
    }

    @Test func parsesTemplateFiles() throws {
        let inline = try #require(NoteTemplate(markdown: "---\nname: \"Keycloak review\"\nsections: [Summary, Risks]\n---\n\nList the risks.\n", id: "review"))
        #expect(inline == NoteTemplate(id: "review", name: "Keycloak review", prompt: "List the risks.", sections: ["Summary", "Risks"]))
        let block = try #require(NoteTemplate(markdown: "---\nname: Retro\nsections:\n  - What went well\n- To change\n---\nRun the retro.", id: "retro"))
        #expect(block.sections == ["What went well", "To change"])
        #expect(block.systemPrompt == "Run the retro.\n\nSections, in this order; leave out any that would be empty: `## What went well`, `## To change`.")
        #expect(NoteTemplate(markdown: "Just a prompt.", id: "bare")?.name == "bare")
        #expect(NoteTemplate(markdown: "---\nname: Empty\n---\n\n", id: "empty") == nil)
        #expect(NoteTemplate(markdown: block.markdown, id: "retro") == block) // what Duplicate writes reads back
    }

    @Test func builtInsLoadThenUserFilesByName() throws {
        let general = try #require(NoteTemplate.find("general", in: templates))
        #expect(general.systemPrompt == NotesWriter.defaultPrompt && general.builtIn)
        #expect(NoteTemplate.all(in: templates).map(\.id) == ["general", "detailed", "one-on-one", "customer-call", "stand-up", "interview", "voice-memo"])
        try write("zeta", "---\nname: Alex's sync\n---\nNotes for Alex Morgan.")
        try write("general", "Not allowed to replace a built-in.")
        try write("ignored", "")
        try Data("x".utf8).write(to: templates.appendingPathComponent("readme.txt"))
        let copy = try #require(NoteTemplate.find("one-on-one", in: templates)).duplicate(into: templates)
        #expect(copy.lastPathComponent == "one-on-one-copy.md")
        #expect(try NoteTemplate.find("one-on-one", in: templates)!.duplicate(into: templates).lastPathComponent == "one-on-one-copy-2.md")
        let all = NoteTemplate.all(in: templates)
        #expect(all.dropFirst(7).map(\.name) == ["1:1 copy", "1:1 copy", "Alex's sync"])
        #expect(all.first { $0.id == "general" }?.prompt == NotesWriter.defaultPrompt)
        #expect(all.first { $0.id == "one-on-one-copy" }?.sections == NoteTemplate.find("one-on-one", in: templates)?.sections)
    }

    @Test func oldSettingsDecodeWithoutADefaultTemplate() throws {
        let old = #"{"notesFolder":"file:///tmp/notes/","vocabulary":[],"notesPrompt":"Haiku."}"#
        let settings = try JSONDecoder().decode(Settings.self, from: Data(old.utf8))
        #expect(settings.defaultTemplate == nil && settings.notesPrompt == "Haiku.")
        let status = try JSONDecoder().decode(MeetingStatus.self, from: Data(#"{"state":"done","startedAt":0,"interrupted":false,"completedSteps":[]}"#.utf8))
        #expect(status.template == nil && status.newNotes == nil)
    }

    /// Settings with a Notes backend that answers with `reply` and records each request.
    func store(_ notes: ScriptedNotes, _ change: (inout Settings) -> Void = { _ in }) -> SettingsStore {
        let store = SettingsStore(defaults: defaults, secrets: MemorySecrets(), makers: BackendMakers(
            transcription: [.onDevice: { _ in FakeTranscription(segments: basicTracks) }],
            notes: [.openAICompatible: { _ in notes }]))
        var settings = Settings()
        settings.notesFolder = ws.notesFolder
        settings.notes = NotesConfig(type: .openAICompatible, address: "http://localhost:1/v1", model: "test")
        change(&settings)
        store.save(settings)
        return store
    }

    func notesSystem(_ store: SettingsStore, meeting template: String? = nil) async throws -> String {
        let notes = ScriptedNotes { _, _ in "Title: Keycloak rollout\n\n## Summary\n\nWe planned it." }
        var options = store.processingOptions(templates: templates)
        options.notes = notes
        let folder = try ws.recordedMeeting()
        try folder.updateStatus { $0.template = template }
        #expect(try await Processing.run(folder, options: options).state == .done)
        return try #require(notes.requests.last?.system)
    }

    @Test func meetingTemplateThenDefaultTemplateThenThePrompt() async throws {
        let scripted = ScriptedNotes { _, _ in "" }
        let standUp = try #require(NoteTemplate.find("stand-up", in: templates)).systemPrompt
        let customer = try #require(NoteTemplate.find("customer-call", in: templates)).systemPrompt
        #expect(try await notesSystem(store(scripted)).hasPrefix(NotesWriter.defaultPrompt + "\n\nStart your reply"))
        #expect(try await notesSystem(store(scripted) { $0.notesPrompt = "Haiku." }).hasPrefix("Haiku.\n\nStart"))
        #expect(try await notesSystem(store(scripted) { $0.notesPrompt = "Haiku."; $0.defaultTemplate = "stand-up" }).hasPrefix(standUp))
        #expect(try await notesSystem(store(scripted) { $0.defaultTemplate = "stand-up" }, meeting: "customer-call").hasPrefix(customer))
        // A template that's gone falls back rather than failing.
        #expect(try await notesSystem(store(scripted) { $0.notesPrompt = "Haiku."; $0.defaultTemplate = "deleted" }, meeting: "gone").hasPrefix("Haiku."))
    }

    /// A processed Meeting, then its Notes regenerated with `template`.
    func regenerate(edit: ((MeetingFolder) throws -> Void)? = nil) async throws -> MeetingFolder {
        let store = store(ScriptedNotes { _, _ in "" })
        var options = store.processingOptions(templates: templates)
        options.notes = ScriptedNotes { _, _ in "Title: First\n\n## Summary\n\nFirst notes." }
        let folder = try ws.recordedMeeting()
        #expect(try await Processing.run(folder, options: options).state == .done)
        try edit?(folder)
        try Processing.prepareRegenerate(folder, template: "stand-up")
        let notes = ScriptedNotes { _, _ in "Title: First\n\n## Updates\n\nJane Cooper shipped the export." }
        options.notes = notes
        #expect(try await Processing.run(folder, options: options).state == .done)
        #expect(notes.requests.last?.system.hasPrefix(NoteTemplate.find("stand-up")!.systemPrompt) == true)
        #expect(try folder.readStatus().template == "stand-up")
        return folder
    }

    @Test func regeneratingWithATemplateWritesTheNotes() async throws {
        let folder = try await regenerate()
        let file = try ws.onlyMeetingFile()
        #expect(file.contains("## Updates\n\nJane Cooper shipped the export.") && !file.contains("First notes."))
        #expect(!Processing.hasNewNotes(folder))
    }

    @Test func editedNotesAreKeptAndTheNewOnesOffered() async throws {
        let folder = try await regenerate { try Processing.saveNotes($0, "My own notes about Keycloak.") }
        #expect(try ws.onlyMeetingFile().contains("My own notes about Keycloak.\n"))
        #expect(Processing.hasNewNotes(folder))
        try Processing.keepEditedNotes(folder)
        #expect(!Processing.hasNewNotes(folder))
        #expect(try ws.onlyMeetingFile().contains("My own notes about Keycloak."))

        try Processing.prepareRegenerate(folder, template: nil)
        var options = store(ScriptedNotes { _, _ in "" }).processingOptions(templates: templates)
        options.notes = ScriptedNotes { _, _ in "## Updates\n\nMarcus Lee fixed the login." }
        _ = try await Processing.run(folder, options: options)
        #expect(try folder.readStatus().template == "stand-up") // kept: nil means the Meeting's own
        #expect(Processing.hasNewNotes(folder))
        try Processing.useNewNotes(folder)
        let file = try ws.onlyMeetingFile()
        #expect(file.contains("## Updates\n\nMarcus Lee fixed the login.") && !file.contains("My own notes"))
        #expect(!Processing.hasNewNotes(folder) && folder.readCheckpoint(Processing.editedNotes, as: String.self) == nil)
    }

    @Test func anEditedMeetingFileIsNeverOverwritten() async throws {
        let folder = try await regenerate { folder in
            let path = try #require(try folder.readStatus().meetingFile)
            try Data("Edited by hand in another editor.\n".utf8).write(to: URL(fileURLWithPath: path))
        }
        let texts = try ws.meetingFiles.map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(texts.count == 2 && texts.contains("Edited by hand in another editor.\n"))
        let written = try String(contentsOfFile: try #require(try folder.readStatus().meetingFile), encoding: .utf8)
        #expect(written.contains("Jane Cooper shipped the export."))
    }
}
