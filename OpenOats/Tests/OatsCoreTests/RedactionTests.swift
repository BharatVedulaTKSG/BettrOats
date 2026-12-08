import Foundation
@testable import OatsCore
import Testing

/// Transcript cleanup (removing lines everywhere they are kept) and deleting to the Trash with Restore.
@Suite final class RedactionTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    func processed(seconds: Double = 2) async throws -> MeetingFolder {
        let folder = try ws.recordedMeeting(seconds: seconds)
        try await Processing.run(folder, options: ws.options(FakeTranscription(segments: basicTracks)))
        return folder
    }

    func file(_ folder: MeetingFolder) throws -> String {
        try String(contentsOfFile: try folder.readStatus().meetingFile!, encoding: .utf8)
    }

    @Test func removesALineFromTheFileAndEveryCheckpoint() async throws {
        let folder = try await processed()
        #expect(try file(folder).contains("[00:00:03] **Them:** Happy to be here."))
        try "{\"text\":\"Happy to be here.\"}\n".write(to: folder.liveLinesURL, atomically: true, encoding: .utf8)

        try Processing.removeLines(folder, [TranscriptLine(time: "00:00:03", speaker: "Them", text: "Happy to be here.")])

        let text = try file(folder)
        #expect(!text.contains("Happy to be here"))
        #expect(text.contains("[00:00:00] **You:** Hi there, thanks for joining.\n\n[00:00:06] **You:** Let's start with the roadmap."))
        #expect(!text.contains("  - Them"), "Them has no line left, so is no longer a participant")
        #expect(text.contains("  - You"))
        #expect(folder.readCheckpoint("transcript", as: [Turn].self)?.map(\.text) == ["Hi there, thanks for joining.", "Let's start with the roadmap."])
        #expect(folder.readCheckpoint(Track.system.rawValue, as: [TimedSegment].self)?.isEmpty == true)
        #expect(folder.readCheckpoint(Track.mic.rawValue, as: [TimedSegment].self)?.count == 2)
        #expect(!FileManager.default.fileExists(atPath: folder.liveLinesURL.path))
        // Still recognised as unedited, so re-processing replaces it rather than writing a -2 sibling.
        #expect(MeetingFileWriter.hash(Data(text.utf8)) == (try folder.readStatus().meetingFileHash))
    }

    @Test func aLaterMeetingFileWriteKeepsTheLineOut() async throws {
        let folder = try await processed()
        try Processing.removeLines(folder, [TranscriptLine(time: "00:00:00", speaker: "You", text: "Hi there, thanks for joining.")])
        try Processing.saveNotes(folder, "Some notes")
        try Processing.writeMeetingFile(folder, turns: folder.readCheckpoint("transcript", as: [Turn].self) ?? [], options: ws.options(FakeTranscription(segments: basicTracks)))
        #expect(!(try file(folder)).contains("Hi there"))
        #expect(folder.readCheckpoint(Track.mic.rawValue, as: [TimedSegment].self)?.map(\.text) == ["Let's start with the roadmap."])
    }

    @Test func silencesTheAudioTheLineCovers() async throws {
        let folder = try await processed(seconds: 10)
        let audio = try #require(folder.trackFiles(.system).first)
        func loud(_ from: Double, _ to: Double) throws -> Float {
            let s = try TrackAudio.samples(of: audio)
            return s[Int(from * 16_000)..<Int(to * 16_000)].map(abs).max() ?? 0
        }
        #expect(try loud(3.5, 5.5) > 0.05)
        try Processing.removeLines(folder, [TranscriptLine(time: "00:00:03", speaker: "Them", text: "Happy to be here.")], silenceAudio: true)
        #expect(try loud(3.5, 5.5) < 0.01)
        #expect(try loud(1, 2.5) > 0.05, "the rest of the call is untouched")
        #expect(folder.trackFiles(.system).map(\.pathExtension) == ["m4a"])
    }

    // MARK: Trash

    /// A stand-in Trash in the test folder, so tests never touch the real one.
    func mover() -> (URL) throws -> URL {
        let trash = ws.root.appendingPathComponent("Trash")
        return { url in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let to = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
    }

    @Test func deletingMovesToTheTrashAndRestorePutsItBack() async throws {
        let folder = try await processed()
        let entry = try #require(ws.store.entries(notesFolder: ws.notesFolder).first)
        let meetingFile = try #require(entry.meetingFile)

        let trashed = try ws.store.trash(entry, mover: mover())
        #expect(ws.store.entries(notesFolder: ws.notesFolder).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
        #expect(ws.store.recentlyDeleted().map(\.id) == [entry.id])
        #expect(trashed.items.count == 2)

        try ws.store.restore(trashed)
        #expect(ws.store.entries(notesFolder: ws.notesFolder).map(\.id) == [entry.id])
        #expect(FileManager.default.fileExists(atPath: meetingFile.path))
        #expect(ws.store.recentlyDeleted().isEmpty)
    }

    @Test func anEmptiedTrashLeavesNothingToRestore() async throws {
        _ = try await processed()
        let entry = try #require(ws.store.entries(notesFolder: ws.notesFolder).first)
        let trashed = try ws.store.trash(entry, mover: mover())
        try FileManager.default.removeItem(at: ws.root.appendingPathComponent("Trash"))
        #expect(ws.store.recentlyDeleted().isEmpty)
        #expect(throws: TrashError.self) { try self.ws.store.restore(trashed) }
    }

    @Test func aBusyMeetingIsNotDeleted() async throws {
        let folder = try await processed()
        let entry = try #require(ws.store.entries(notesFolder: ws.notesFolder).first)
        let lock = try folder.lock()
        #expect(throws: MeetingError.self) { try self.ws.store.trash(entry, mover: self.mover()) }
        withExtendedLifetime(lock) {}
    }
}
