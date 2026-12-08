import Foundation
@testable import OatsCore
import Testing

/// A Self-recording: your microphone alone, recorded and processed like a Meeting, tagged `self-recording`.
@Suite final class SelfRecordingTests: Sendable {
    let ws = Workspace()
    let source = FakeSource()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    func start() throws -> Recorder {
        try Recorder.start(store: ws.store, source: source, language: "en", selfRecording: true,
                           clock: { [source] in source.now }, freeSpace: { _ in 10_000_000_000 })
    }

    @Test func recordsTheMicTrackOnlyAndIsMarked() throws {
        let recorder = try start()
        source.send(.mic, 1000, seconds: 2, at: 0)
        source.send(.system, 500, seconds: 2, at: 0) // a stray system chunk has nowhere to go
        source.now += 2
        let folder = try recorder.stop()
        #expect(folder.trackFiles(.mic).count == 1)
        #expect(folder.trackFiles(.system).isEmpty)
        let status = try folder.readStatus()
        #expect(status.selfRecording == true)
        #expect(status.state == .processing)
    }

    @Test func aMeetingIsNotASelfRecording() throws {
        let recorder = try Recorder.start(store: ws.store, source: source, language: "en",
                                          clock: { [source] in source.now }, freeSpace: { _ in 10_000_000_000 })
        source.now += 1
        let folder = try recorder.stop()
        #expect(try folder.readStatus().selfRecording == nil)
        #expect(folder.trackFiles(.system).count == 1)
    }

    /// A Self-recording folder as the Recorder leaves it: the Mic track, no System track.
    func recorded() throws -> MeetingFolder {
        let folder = try ws.store.create(startedAt: Workspace.start, language: "en", selfRecording: true)
        try ws.pcm(seconds: 2).write(to: folder.micTrackURL)
        try folder.updateStatus { $0.state = .processing }
        return folder
    }

    @Test func processesLikeAMeetingWithOnlyYou() async throws {
        let folder = try recorded()
        let transcription = FakeTranscription(segments: [.mic: [TimedSegment(start: 0, end: 2, text: "Note to self: call the bank.")]])
        let status = try await Processing.run(folder, options: ws.options(transcription))
        #expect(status.state == .done)
        let file = try ws.onlyMeetingFile()
        #expect(file.contains("[00:00:00] **You:** Note to self: call the bank."))
        #expect(file.contains("participants:\n  - You\n"))
        #expect(!file.contains("Them"))
        #expect(file.contains("tags: [self-recording]\n"))
    }

    @Test func untitledItIsNamedASelfRecording() async throws {
        let folder = try recorded()
        try await Processing.run(folder, options: ws.options(FakeTranscription(segments: [:])))
        let title = "Self-recording, \(Workspace.start.formatted(date: .abbreviated, time: .shortened))"
        #expect(try ws.onlyMeetingFile().contains("title: \"\(title)\"\n"))
        #expect(ws.meetingFiles.map(\.lastPathComponent) == ["\(ws.datePrefix)-self-recording.md"])
    }

    @Test func theListTagsItFromTheFolderAndFromTheFileAlone() async throws {
        let folder = try recorded()
        try await Processing.run(folder, options: ws.options(FakeTranscription(segments: [:])))
        #expect(ws.store.entries(notesFolder: ws.notesFolder).first?.selfRecording == true)
        // The Meeting file on its own (its folder gone) still reads as a Self-recording.
        try FileManager.default.removeItem(at: folder.url)
        let entries = ws.store.entries(notesFolder: ws.notesFolder)
        #expect(entries.count == 1)
        #expect(entries.first?.selfRecording == true)
    }

    @Test func readsInlineTags() {
        #expect(MeetingFileHeader.tags("[self-recording, \"product\"]") == ["self-recording", "product"])
        #expect(MeetingFileHeader.tags("[]") == [])
        #expect(MeetingFileHeader.tags(nil) == [])
    }
}
