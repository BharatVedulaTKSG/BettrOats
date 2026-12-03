import Foundation
@testable import OatsCore
import Testing

/// Seam: a draft written during the recording means Processing transcribes only the rest of the track.
@Suite final class DraftTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    @Test func processingTranscribesOnlyWhatComesAfterTheDraft() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        // The first 8 s of the System track were drafted during the call.
        try folder.writeDraft(DraftTranscript(engine: "fake-transcription", cursor: 8 * 16_000,
                                              segments: [TimedSegment(start: 1, end: 3, text: "Drafted during the call.")]), .system)
        let seen = Log<String>()
        var fake = FakeTranscription(segments: [.mic: [seg(0, 1, "Hi.")], .system: [seg(1, 2, "After the draft.")]])
        fake.during = { url in seen.add(url.path) }
        _ = try await Processing.run(folder, options: ws.options(fake))
        let system = try #require(folder.readCheckpoint(Track.system.rawValue, as: [TimedSegment].self))
        #expect(system.map(\.text) == ["Drafted during the call.", "After the draft."])
        #expect(system.last?.start == 9) // 1 s into the rest, which starts at 8 s
        #expect(seen.items.contains { $0.hasSuffix("draft-tail/system.pcm") })
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("draft-tail").path))
    }

    @Test func aDraftByAnotherEngineIsIgnored() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        try folder.writeDraft(DraftTranscript(engine: "whisper", cursor: 8 * 16_000,
                                              segments: [TimedSegment(start: 1, end: 3, text: "Old engine.")]), .system)
        _ = try await Processing.run(folder, options: ws.options(FakeTranscription(segments: [.system: [seg(1, 2, "Whole track.")]])))
        let system = try #require(folder.readCheckpoint(Track.system.rawValue, as: [TimedSegment].self))
        #expect(system.map(\.text) == ["Whole track."])
    }
}
