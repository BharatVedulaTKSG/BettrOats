import Foundation
@testable import OatsCore
import Testing

/// A fixed voice separation.
struct FakeSeparator: SpeakerSeparator {
    var separation: SpeakerSeparation
    var fails = false
    func separate(_ audio: URL) async throws -> SpeakerSeparation {
        if fails { throw FakeError() }
        return separation
    }
    func unload() async {}
}

/// Seam: voices separated after the call, named from the Teams log, renamed afterwards.
@Suite final class SpeakerProcessingTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    var voiceBook: URL { ws.root.appendingPathComponent("Voices.json") }

    let tracks: [Track: [TimedSegment]] = [
        .mic: [seg(0, 2, "Morning all.")],
        .system: [seg(3, 5, "Morning, the build is green."), seg(6, 8, "I'll take the release notes."), seg(9, 11, "Thanks, Ana.")],
    ]
    let separation = SpeakerSeparation(spans: [
        .init(speaker: "S1", start: 3, end: 5.2), .init(speaker: "S2", start: 5.8, end: 8.1), .init(speaker: "S1", start: 9, end: 11),
    ], voices: ["S1": [1, 0, 0], "S2": [0, 1, 0]])

    func options(_ separator: FakeSeparator) -> ProcessingOptions {
        var options = ws.options(FakeTranscription(segments: tracks))
        options.separator = separator
        options.voiceBookURL = voiceBook
        return options
    }

    @Test func voicesAreNamedFromWhoWasUnmuted() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        // Ana unmuted while S1 speaks, Ben while S2 speaks; you are never a candidate.
        for t in stride(from: 0.0, through: 12, by: 1) {
            let ana = !(5.5..<8.5).contains(t), ben = (5.5..<8.5).contains(t)
            folder.appendTeamsSignal(TeamsSnapshot(t: t, people: [
                .init(name: "Ana Silva", muted: !ana), .init(name: "Ben Okafor", muted: !ben), .init(name: "Me Myself", muted: false),
            ], me: "Me Myself"))
        }
        let status = try await Processing.run(folder, options: options(FakeSeparator(separation: separation)))
        #expect(status.state == .done)
        #expect(status.speakerNames == ["S1": "Ana Silva", "S2": "Ben Okafor"])
        let file = try ws.onlyMeetingFile()
        #expect(file.contains("[00:00:03] **Ana Silva:** Morning, the build is green."))
        #expect(file.contains("[00:00:06] **Ben Okafor:** I'll take the release notes."))
        #expect(file.contains("participants:\n  - You\n  - Ana Silva\n  - Ben Okafor\n"))
        // Confident names are remembered for next time.
        #expect(VoiceBook.load(voiceBook).voices.keys.sorted() == ["Ana Silva", "Ben Okafor"])
    }

    @Test func withoutTeamsVoicesAreNumberedAndCanBeRenamed() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        _ = try await Processing.run(folder, options: options(FakeSeparator(separation: separation)))
        var file = try ws.onlyMeetingFile()
        #expect(file.contains("**Speaker 1:** Morning, the build is green."))
        #expect(file.contains("**Speaker 2:** I'll take the release notes."))

        try Processing.renameSpeaker(folder, from: "Speaker 2", to: "Ben Okafor", voiceBookURL: voiceBook)
        file = try ws.onlyMeetingFile()
        #expect(file.contains("[00:00:06] **Ben Okafor:** I'll take the release notes."))
        #expect(file.contains("  - Ben Okafor\n"))
        #expect(!file.contains("Speaker 2"))
        #expect(try folder.readStatus().speakerNames == ["S2": "Ben Okafor"])
        #expect(VoiceBook.load(voiceBook).voices["Ben Okafor"]?.embedding == [0, 1, 0])
        // The renamed file is still recognised as unedited, so re-processing may replace it.
        let status = try folder.readStatus()
        #expect(status.meetingFileHash == MeetingFileWriter.hash(Data(file.utf8)))
    }

    @Test func aFailedSeparationKeepsThem() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        let status = try await Processing.run(folder, options: options(FakeSeparator(separation: separation, fails: true)))
        #expect(status.state == .done)
        #expect(try ws.onlyMeetingFile().contains("**Them:** Morning, the build is green."))
    }
}
