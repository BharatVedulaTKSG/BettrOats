import Foundation
@testable import OatsCore
import Testing

/// F1: the notes typed before Processing are the outline the Notes step enhances.
@Suite final class EnhanceNotesTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    let typed = "- Keycloak cut-over Friday?\n- Ask Jane Cooper about rollback"

    func options(_ notes: (any NotesBackend)?) -> ProcessingOptions {
        ProcessingOptions(transcription: FakeTranscription(segments: basicTracks), notes: notes, notesFolder: ws.notesFolder)
    }

    func scripted(_ reply: String = "Title: Keycloak sync\n\n## Summary\n\nEnhanced notes.") -> ScriptedNotes {
        ScriptedNotes { _, _ in reply }
    }

    func meetingNotes() throws -> String { Processing.notes(ofMeetingFile: try ws.onlyMeetingFile()) }

    @Test func typedNotesReachThePromptAndAreKept() async throws {
        let folder = try ws.recordedMeeting()
        try Processing.saveNotes(folder, typed) // during the call: no Meeting file yet
        let notes = scripted()
        #expect(try await Processing.run(folder, options: options(notes)).state == .done)
        let system = try #require(notes.requests.last?.system)
        #expect(system.hasSuffix("\n\n" + NotesWriter.enhancePrompt + "\n\n" + typed))
        #expect(folder.readCheckpoint(Processing.userNotes, as: String.self) == typed)
        #expect(folder.readCheckpoint(Processing.editedNotes, as: String.self) == nil)
        #expect(try meetingNotes() == "## Summary\n\nEnhanced notes.")
        #expect(!Processing.hasNewNotes(folder))
        #expect(try folder.readStatus().newNotes == nil)
    }

    @Test func withoutUserNotesThePromptIsUnchanged() async throws {
        let notes = scripted()
        #expect(try await Processing.run(try ws.recordedMeeting(), options: options(notes)).state == .done)
        #expect(notes.requests.last?.system == NotesWriter.defaultPrompt
            + "\n\nStart your reply with one line `Title: <a specific title of at most eight words, no date>`, then the notes.")
        #expect(ws.store.list().allSatisfy { $0.readCheckpoint(Processing.userNotes, as: String.self) == nil })
    }

    @Test func reprocessingAndRegenerateKeepAndFeedThem() async throws {
        let folder = try ws.recordedMeeting()
        try Processing.saveNotes(folder, typed)
        _ = try await Processing.run(folder, options: options(scripted()))
        try Processing.prepareReprocess(folder)
        let again = scripted("## Summary\n\nSecond pass.")
        #expect(try await Processing.run(folder, options: options(again)).state == .done)
        #expect(again.requests.last?.system.hasSuffix(typed) == true)
        #expect(try meetingNotes() == "## Summary\n\nSecond pass.")
        try Processing.prepareRegenerate(folder, template: "stand-up")
        let regenerated = scripted("## Updates\n\nThird pass.")
        var withTemplate = options(regenerated)
        withTemplate.templateStep = { id in NoteTemplate.find(id).map { NotesWriter.step(template: $0) } }
        #expect(try await Processing.run(folder, options: withTemplate).state == .done)
        #expect(regenerated.requests.last?.system.hasSuffix(typed) == true)
        #expect(try meetingNotes() == "## Updates\n\nThird pass.")
        #expect(!Processing.hasNewNotes(folder))
        #expect(folder.readCheckpoint(Processing.userNotes, as: String.self) == typed)
    }

    @Test func notesEditedAfterProcessingAreNeverOverwritten() async throws {
        let folder = try ws.recordedMeeting()
        try Processing.saveNotes(folder, typed)
        _ = try await Processing.run(folder, options: options(scripted()))
        try Processing.saveNotes(folder, "My edit after Processing.")
        try Processing.prepareReprocess(folder)
        let again = scripted("## Summary\n\nSecond pass.")
        _ = try await Processing.run(folder, options: options(again))
        #expect(again.requests.last?.system.hasSuffix(typed) == true, "the original, not the later edit, is the outline")
        #expect(try meetingNotes() == "My edit after Processing.")
        try Processing.prepareRegenerate(folder, template: nil)
        _ = try await Processing.run(folder, options: options(scripted("## Summary\n\nThird pass.")))
        #expect(try meetingNotes() == "My edit after Processing.")
        #expect(Processing.hasNewNotes(folder))
    }

    @Test func prepNotesCountAsUserNotes() async throws {
        let folder = try ws.recordedMeeting()
        try folder.updateStatus { $0.endedAt = Workspace.start + 1800 }
        let event = CalendarEvent(title: "Weekly Product Sync", start: Workspace.start, end: Workspace.start + 1800, withOthers: true, id: "evt-1")
        try ws.store.savePrep(PrepNote(event: event, notes: "- Agenda: Keycloak"))
        try ws.store.applyPrep(to: folder, eventID: event.id)
        let notes = scripted()
        _ = try await Processing.run(folder, options: options(notes))
        #expect(notes.requests.last?.system.hasSuffix("\n\n- Agenda: Keycloak") == true)
        #expect(folder.readCheckpoint(Processing.userNotes, as: String.self) == "- Agenda: Keycloak")
    }

    @Test func withBackendNoneNothingChanges() async throws {
        let folder = try ws.recordedMeeting()
        try Processing.saveNotes(folder, typed)
        #expect(try await Processing.run(folder, options: options(nil)).state == .done)
        #expect(try meetingNotes() == typed)
        #expect(folder.readCheckpoint(Processing.editedNotes, as: String.self) == typed)
        #expect(folder.readCheckpoint(Processing.userNotes, as: String.self) == nil)
    }

    @Test func aFailedNotesStepStillShowsTheUserNotes() async throws {
        let folder = try ws.recordedMeeting()
        try Processing.saveNotes(folder, typed)
        #expect(try await Processing.run(folder, options: options(FakeNotes(reply: nil))).state == .needsAttention)
        #expect(try meetingNotes() == typed)
        let notes = scripted()
        #expect(try await Processing.run(folder, options: options(notes)).state == .done)
        #expect(notes.requests.last?.system.hasSuffix(typed) == true)
        #expect(try meetingNotes() == "## Summary\n\nEnhanced notes.")
    }
}
