import Foundation
@testable import OatsCore
import Testing

/// Seam: filing a Meeting in folders writes `meeting.json` and the Meeting file's `tags`, and never loses an edit.
@Suite final class FoldersTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    func processed(selfRecording: Bool = false) async throws -> MeetingFolder {
        let folder = try ws.recordedMeeting()
        if selfRecording { try folder.updateStatus { $0.selfRecording = true } }
        try await Processing.run(folder, options: ws.options(FakeTranscription(segments: [.mic: [seg(0, 1, "Hello.")]])))
        return folder
    }

    func tags(_ folder: MeetingFolder) throws -> String? {
        try String(contentsOfFile: #require(folder.readStatus().meetingFile), encoding: .utf8)
            .components(separatedBy: "\n").first { $0.hasPrefix("tags:") }
    }

    @Test func foldersBecomeTagsAndComeBack() async throws {
        let folder = try await processed()
        #expect(try tags(folder) == nil)
        try ws.store.setFolders([" Customers ", "customers", "Q4: plans, [draft]", ""], for: folder)
        #expect(try folder.readStatus().folders == ["Customers", "Q4 plans draft"])
        #expect(try tags(folder) == "tags: [Customers, Q4 plans draft]")
        // Still the file the app wrote, so re-process replaces it and keeps the folders.
        let status = try folder.readStatus()
        #expect(status.meetingFileHash == MeetingFileWriter.hash(try Data(contentsOf: URL(fileURLWithPath: #require(status.meetingFile)))))
        try Processing.prepareReprocess(folder)
        try await Processing.run(folder, options: ws.options(FakeTranscription(segments: [.mic: [seg(0, 1, "Hello.")]])))
        #expect(ws.meetingFiles.count == 1)
        #expect(try tags(folder) == "tags: [Customers, Q4 plans draft]")

        let entry = try #require(ws.store.entries(notesFolder: ws.notesFolder).first)
        #expect(entry.folders == ["Customers", "Q4 plans draft"])
        #expect(ws.store.folders() == [Folders.Folder(name: "Customers", count: 1), Folders.Folder(name: "Q4 plans draft", count: 1)])
        #expect(MeetingLibrary(store: ws.store).meetings(folder: "customers").count == 1)

        try ws.store.setFolders([], for: folder)
        #expect(try folder.readStatus().folders == nil)
        #expect(try tags(folder) == nil)
    }

    @Test func keepsOtherTagsAndAnEditedFile() async throws {
        let folder = try await processed(selfRecording: true)
        #expect(try tags(folder) == "tags: [self-recording]")
        let file = URL(fileURLWithPath: try #require(folder.readStatus().meetingFile))
        // Edited by hand: a tag of your own, and a line in the notes.
        var text = try String(contentsOf: file, encoding: .utf8)
        text = text.replacingOccurrences(of: "tags: [self-recording]", with: "tags: [self-recording, idea]")
            .replacingOccurrences(of: "## Transcript", with: "My own line.\n\n## Transcript")
        try text.write(to: file, atomically: true, encoding: .utf8)

        try ws.store.setFolders(["Ideas"], for: folder)
        try ws.store.setFolders(["Memos"], for: folder)
        let edited = try String(contentsOf: file, encoding: .utf8)
        #expect(edited.contains("tags: [self-recording, idea, Memos]"))
        #expect(edited.contains("My own line."))
        // Still counts as edited: re-process would write a sibling, not replace it.
        #expect(try folder.readStatus().meetingFileHash != MeetingFileWriter.hash(Data(edited.utf8)))
        #expect(ws.store.entries(notesFolder: ws.notesFolder).first?.selfRecording == true)
    }

    @Test func aMeetingBeingRecordedCannotBeFiled() throws {
        let folder = try ws.store.create(startedAt: Workspace.start)
        do {
            let lock = try folder.lock()
            #expect(throws: MeetingError.self) { try ws.store.setFolders(["Customers"], for: folder) }
            withExtendedLifetime(lock) {}
        }
        try ws.store.setFolders(["Customers"], for: folder)
        #expect(try folder.readStatus().folders == ["Customers"])
    }
}
