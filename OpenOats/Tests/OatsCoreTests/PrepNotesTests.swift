import Foundation
@testable import OatsCore
import Testing

/// Up next: notes written before a meeting fill the Meeting recorded for it.
@Suite final class PrepNotesTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    let start = Workspace.start
    var event: CalendarEvent {
        CalendarEvent(title: "Weekly Product Sync", start: start, end: start + 1800, withOthers: true, id: "evt-1@1763276520")
    }

    func stopped(at begin: Date, for seconds: TimeInterval) throws -> MeetingFolder {
        let folder = try ws.store.create(startedAt: begin)
        try folder.updateStatus { $0.endedAt = begin + seconds; $0.state = .processing }
        return folder
    }

    @Test func savesLoadsAndDropsBlankDrafts() throws {
        try ws.store.savePrep(PrepNote(event: event, notes: "- Ask about the export"))
        #expect(ws.store.prep(for: event.id)?.notes == "- Ask about the export")
        #expect(ws.store.preps().map(\.id) == [event.id])
        #expect(ws.store.list().isEmpty, "a draft is not a Meeting folder")
        try ws.store.savePrep(PrepNote(event: event, notes: "  \n"))
        #expect(ws.store.prep(for: event.id) == nil)
    }

    @Test func aRecordingOfTheEventTakesItsNotesAndTitle() async throws {
        try ws.store.savePrep(PrepNote(event: event, notes: "- Ask about the export"))
        let folder = try stopped(at: start + 60, for: 1500)
        let used = try ws.store.applyPrep(to: folder)
        #expect(used?.id == event.id)
        #expect(folder.readCheckpoint(Processing.editedNotes, as: String.self) == "- Ask about the export")
        #expect(try folder.readStatus().title == "Weekly Product Sync")
        #expect(ws.store.preps().isEmpty)

        // Processing writes them into the Meeting file as its notes.
        try folder.writeStatus(MeetingStatus(state: .processing, startedAt: start + 60))
        try ws.pcm(seconds: 2).write(to: folder.micTrackURL)
        try ws.pcm(seconds: 2).write(to: folder.systemTrackURL)
        try await Processing.run(folder, options: ws.options(FakeTranscription(segments: basicTracks)))
        let file = try String(contentsOfFile: try folder.readStatus().meetingFile!, encoding: .utf8)
        #expect(Processing.notes(ofMeetingFile: file) == "- Ask about the export")
    }

    @Test func anotherTimeOrATitledMeetingIsLeftAlone() throws {
        try ws.store.savePrep(PrepNote(event: event, notes: "Prep"))
        let later = try stopped(at: start + 7200, for: 600)
        #expect(try ws.store.applyPrep(to: later) == nil)
        let titled = try stopped(at: start, for: 1800)
        try titled.updateStatus { $0.title = "Renamed" }
        #expect(try ws.store.applyPrep(to: titled, eventID: event.id)?.id == event.id)
        #expect(try titled.readStatus().title == "Renamed")
    }

    @Test func keepsNotesAlreadyWrittenAfterThePrep() throws {
        try ws.store.savePrep(PrepNote(event: event, notes: "Agenda"))
        let folder = try stopped(at: start, for: 1800)
        try folder.writeCheckpoint(Processing.editedNotes, "During the call")
        try ws.store.applyPrep(to: folder, eventID: event.id)
        #expect(folder.readCheckpoint(Processing.editedNotes, as: String.self) == "Agenda\n\nDuring the call")
    }

    @Test func staleDraftsArePruned() throws {
        try ws.store.savePrep(PrepNote(event: event, notes: "Old"))
        ws.store.pruneStalePreps(now: start + 8 * 86_400)
        #expect(ws.store.preps().isEmpty)
    }
}

/// Onboarding's sample Meeting: an ordinary, deletable Meeting with made-up content.
@Suite final class SampleMeetingTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    @Test func installsOnceAsAnOrdinaryFinishedMeeting() throws {
        let folder = try SampleMeeting.install(in: ws.store, notesFolder: ws.notesFolder, now: Workspace.start)
        #expect(try SampleMeeting.install(in: ws.store, notesFolder: ws.notesFolder).id == folder.id)
        let entries = ws.store.entries(notesFolder: ws.notesFolder)
        #expect(entries.count == 1)
        #expect(entries[0].title == SampleMeeting.title)
        #expect(entries[0].state == .done)
        let text = MeetingText(markdown: try String(contentsOf: try #require(entries[0].meetingFile), encoding: .utf8))
        #expect(text.participants == ["Jane Cooper", "Marcus Lee"])
        #expect(text.actionItems.count == 2)
        #expect(text.lines.count == 8)
        #expect(PeopleIndex.build(entries).map(\.name) == ["Jane Cooper", "Marcus Lee"])
    }

    @Test func itCanBeTrashedLikeAnyOther() throws {
        try SampleMeeting.install(in: ws.store, notesFolder: ws.notesFolder)
        let entry = try #require(ws.store.entries(notesFolder: ws.notesFolder).first)
        let trash = ws.root.appendingPathComponent("Trash")
        try ws.store.trash(entry) { url in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let to = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
        #expect(ws.store.entries(notesFolder: ws.notesFolder).isEmpty)
    }
}
