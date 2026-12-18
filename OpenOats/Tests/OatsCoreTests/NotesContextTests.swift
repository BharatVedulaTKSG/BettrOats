import Foundation
@testable import OatsCore
import Testing

/// F2: the Notes step also sees the shared screen's text and about-me, and a Detailed template.
@Suite final class NotesContextTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    static let unchanged = NotesWriter.defaultPrompt
        + "\n\nStart your reply with one line `Title: <a specific title of at most eight words, no date>`, then the notes."

    func shot(_ folder: MeetingFolder, _ seconds: Int, _ text: String?) throws {
        try FileManager.default.createDirectory(at: folder.screensFolder, withIntermediateDirectories: true)
        let png = folder.screensFolder.appendingPathComponent(ScreenSnapshot.name(at: TimeInterval(seconds)))
        try Data("png".utf8).write(to: png)
        if let text { try Data(text.utf8).write(to: png.deletingPathExtension().appendingPathExtension("txt")) }
    }

    func run(_ folder: MeetingFolder, aboutMe: String? = nil) async throws -> String {
        let notes = ScriptedNotes { _, _ in "Title: Keycloak sync\n\n## Summary\n\nNotes." }
        var options = ProcessingOptions(transcription: FakeTranscription(segments: basicTracks), notes: notes, notesFolder: ws.notesFolder)
        options.aboutMe = aboutMe
        #expect(try await Processing.run(folder, options: options).state == .done)
        return try #require(notes.requests.last?.system)
    }

    @Test func screenTextIsTimedDeduplicatedAndCapped() throws {
        let folder = try ws.recordedMeeting()
        #expect(folder.screenText() == nil)
        try shot(folder, 5, "Keycloak\n  migration   plan")
        try shot(folder, 65, "Keycloak migration plan") // the same slide again
        try shot(folder, 90, nil) // a snapshot with no text
        try shot(folder, 754, "Rollback: Marcus Lee")
        #expect(folder.screenText() == "[00:00:05] Keycloak migration plan\n[00:12:34] Rollback: Marcus Lee")
        try shot(folder, 800, String(repeating: "x", count: 10_000))
        let capped = try #require(folder.screenText(maxChars: 100))
        #expect(capped.count <= 100 && capped.hasPrefix("[00:00:05]"))
        #expect(try #require(folder.screenText()).count <= 4_000)
    }

    @Test func screenTextAndAboutMeReachThePrompt() async throws {
        let folder = try ws.recordedMeeting()
        try shot(folder, 754, "Cut-over: Friday")
        try Processing.saveNotes(folder, "- Ask Jane Cooper") // the user's outline stays last
        let system = try await run(folder, aboutMe: "Role: engineering manager, identity team.")
        #expect(system.contains(AboutMe.section("Role: engineering manager, identity team.")))
        #expect(system.contains("\n\n\(NotesWriter.screenPrompt)\n[00:12:34] Cut-over: Friday"))
        #expect(system.hasSuffix("- Ask Jane Cooper"))
    }

    @Test func withNeitherThePromptIsByteForByteUnchanged() async throws {
        let folder = try ws.recordedMeeting()
        try shot(folder, 10, nil) // snapshots without text add nothing
        let missing = ws.root.appendingPathComponent("about-me.md")
        #expect(try await run(folder, aboutMe: AboutMe.text(at: missing)) == Self.unchanged)
    }

    @Test func detailedTemplateLoadsAndGeneralIsUnchanged() throws {
        let folder = ws.root.appendingPathComponent("Templates")
        let detailed = try #require(NoteTemplate.find("detailed", in: folder))
        #expect(detailed.builtIn && detailed.name == "Detailed")
        #expect(detailed.sections == ["Summary", "Discussion", "Decisions", "Open Questions", "Action Items"])
        #expect(detailed.prompt.contains("(mm:ss)") && detailed.prompt.contains(NoteTemplate.rules))
        #expect(NoteTemplate.find("general", in: folder)?.systemPrompt == NotesWriter.defaultPrompt)
    }
}
