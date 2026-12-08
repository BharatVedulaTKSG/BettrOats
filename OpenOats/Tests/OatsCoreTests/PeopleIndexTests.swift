import Foundation
@testable import OatsCore
import Testing

/// The sidebar's People: who is in which Meetings.
@Suite final class PeopleIndexTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    func meeting(_ name: String, participants: [String], voices: [String: String]? = nil, start: Date) throws -> MeetingEntry {
        let folder = try ws.store.create(startedAt: start)
        try FileManager.default.createDirectory(at: ws.notesFolder, withIntermediateDirectories: true)
        let file = ws.notesFolder.appendingPathComponent("\(name).md")
        try """
        ---
        schema: openoats/v1
        title: "\(name)"
        participants:
        \(participants.map { "  - \($0)" }.joined(separator: "\n"))
        ---

        # \(name)
        """.write(to: file, atomically: true, encoding: .utf8)
        try folder.updateStatus {
            $0.state = .done
            $0.meetingFile = file.path
            $0.speakerNames = voices
        }
        return try #require(ws.store.entries(notesFolder: ws.notesFolder).first { $0.id == folder.id })
    }

    @Test func listsPeopleByHowOftenYouMeetThem() throws {
        let a = try meeting("Sync", participants: ["You", "Jane Cooper", "Marcus Lee"], start: Workspace.start)
        let b = try meeting("Review", participants: ["You", "Jane Cooper (External)", "Speaker 2", "Them"],
                            voices: ["S1": "Jane Cooper", "S2": "Speaker 2"], start: Workspace.start + 3600)
        let people = PeopleIndex.build([b, a], voices: ["Marcus Lee", "Ana Silva"])
        #expect(people.map(\.name) == ["Jane Cooper", "Marcus Lee", "Ana Silva"])
        #expect(people[0].meetings == [b.id, a.id])
        #expect(people[1].meetings == [a.id])
        #expect(people[1].remembered && people[2].remembered && !people[0].remembered)
        #expect(people[2].meetings.isEmpty)
    }

    @Test func placeholdersAndNoticesAreNotPeople() {
        for name in ["You", "Them", "Speaker", "Speaker 3", "Jane Cooper left the meeting", " "] {
            #expect(!PeopleIndex.isPerson(name), "\(name)")
        }
        #expect(PeopleIndex.isPerson("Marcus Lee"))
    }

    @Test func namesComeFromTheFileAndTheNamedVoices() throws {
        let entry = try meeting("Sync", participants: ["You", "Jane Cooper"], voices: ["S1": "Marcus Lee"], start: Workspace.start)
        #expect(PeopleIndex.names(in: entry) == ["You", "Jane Cooper", "Marcus Lee"])
    }
}
