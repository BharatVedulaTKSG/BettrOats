import Foundation
@testable import OatsCore
import Testing

/// Seam: a name you give someone flows back to the past Meetings where their voice went unnamed.
@Suite final class NameFlowTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    var voiceBook: URL { ws.root.appendingPathComponent("Voices.json") }

    /// Two voices, each talking well over half a minute.
    let tracks: [Track: [TimedSegment]] = [
        .mic: [seg(0, 2, "Morning all.")],
        .system: [seg(3, 40, "Morning, the build is green."), seg(42, 80, "I'll take the release notes."),
                  seg(82, 120, "Keycloak is upgraded.")],
    ]

    func separation(_ s1: [Float], _ s2: [Float]) -> SpeakerSeparation {
        SpeakerSeparation(spans: [.init(speaker: "S1", start: 3, end: 40.5), .init(speaker: "S2", start: 41.5, end: 80.5),
                                  .init(speaker: "S1", start: 81.5, end: 120)],
                          voices: ["S1": s1, "S2": s2])
    }

    /// A processed Meeting, a day apart from the others so each has its own file.
    func meeting(_ day: Int, _ separation: SpeakerSeparation, signals: [TeamsSnapshot] = []) async throws -> MeetingFolder {
        let folder = try ws.recordedMeeting(seconds: 2, start: Workspace.start.addingTimeInterval(Double(day) * 86_400))
        signals.forEach(folder.appendTeamsSignal)
        var options = ws.options(FakeTranscription(segments: tracks))
        options.separator = FakeSeparator(separation: separation)
        options.voiceBookURL = nil // processed before anyone was remembered
        try await Processing.run(folder, options: options)
        return folder
    }

    func file(_ folder: MeetingFolder) throws -> String {
        try String(contentsOfFile: try #require(try folder.readStatus().meetingFile), encoding: .utf8)
    }

    @Test func aVoiceThatSoundsLikeThemIsNamedInAPastMeeting() async throws {
        let past = try await meeting(0, separation([0.95, 0.1, 0.05], [0, 0, 1]))
        let today = try await meeting(1, separation([1, 0, 0], [0, 1, 0]))
        #expect(try file(past).contains("[00:00:03] **Speaker 1:** Morning, the build is green."))

        try Processing.renameSpeaker(today, from: "Speaker 1", to: "Jane Cooper", voiceBookURL: voiceBook)
        let changed = Processing.flowName("Jane Cooper", from: today, in: [past, today], voiceBookURL: voiceBook)

        #expect(changed.map(\.id) == [past.id])
        let text = try file(past)
        #expect(text.contains("[00:00:03] **Jane Cooper:** Morning, the build is green."))
        #expect(text.contains("[00:00:42] **Speaker 2:** I'll take the release notes."))
        #expect(text.contains("  - Jane Cooper\n"))
        let status = try past.readStatus()
        #expect(status.speakerNames == ["S1": "Jane Cooper"])
        #expect(status.speakersNamedByYou == nil)
        #expect(status.speakerConfidence?["S1"] ?? 0 > 0.9)
        // Still reads as unedited, so re-processing may replace it.
        #expect(status.meetingFileHash == MeetingFileWriter.hash(Data(text.utf8)))
        // The match isn't learned: only names you give teach the voice book.
        #expect(VoiceBook.load(voiceBook).voices["Jane Cooper"]?.samples == 1)
        // Today's Meeting, where you named her, is yours.
        #expect(try today.readStatus().speakersNamedByYou == ["S1"])
    }

    @Test func numbersStayPutAfterAnEarlierSpeakerIsNamed() async throws {
        let past = try await meeting(0, separation([0, 0, 1], [0.95, 0.1, 0.05]))
        let today = try await meeting(1, separation([1, 0, 0], [0, 1, 0]))
        try Processing.renameSpeaker(today, from: "Speaker 1", to: "Jane Cooper", voiceBookURL: voiceBook)
        Processing.flowName("Jane Cooper", from: today, in: [past], voiceBookURL: voiceBook)
        #expect(try file(past).contains("[00:00:42] **Jane Cooper:** I'll take the release notes."))
        // Speaker 1 is still "Speaker 1", and renaming it later renames the right voice.
        try Processing.renameSpeaker(past, from: "Speaker 1", to: "Marcus Lee", voiceBookURL: nil)
        let text = try file(past)
        #expect(text.contains("[00:00:03] **Marcus Lee:** Morning, the build is green."))
        #expect(text.contains("[00:00:42] **Jane Cooper:** I'll take the release notes."))
        #expect(try past.readStatus().speakerNames == ["S1": "Marcus Lee", "S2": "Jane Cooper"])
    }

    @Test func aNameYouSetIsNeverReplaced() async throws {
        let past = try await meeting(0, separation([0.95, 0.1, 0.05], [0, 0, 1]))
        try Processing.renameSpeaker(past, from: "Speaker 1", to: "Marcus Lee", voiceBookURL: nil)
        let today = try await meeting(1, separation([1, 0, 0], [0, 1, 0]))
        try Processing.renameSpeaker(today, from: "Speaker 1", to: "Jane Cooper", voiceBookURL: voiceBook)
        #expect(Processing.flowName("Jane Cooper", from: today, in: [past], voiceBookURL: voiceBook).isEmpty)
        #expect(try file(past).contains("**Marcus Lee:** Morning"))
    }

    @Test func aWeakerGuessGivesWayAnUnknownOneStays() async throws {
        let past = try await meeting(0, separation([0.95, 0.1, 0.05], [0, 0, 1]))
        try Processing.renameSpeaker(past, from: "Speaker 1", to: "Marcus Lee", voiceBookURL: nil, byYou: false, confidence: 0.55)
        let older = try await meeting(2, separation([0.95, 0.1, 0.05], [0, 0, 1]))
        // Named before confidence was kept: nobody knows how sure that was, so it stays.
        try Processing.renameSpeaker(older, from: "Speaker 1", to: "Marcus Lee", voiceBookURL: nil, byYou: false)
        let today = try await meeting(1, separation([1, 0, 0], [0, 1, 0]))
        try Processing.renameSpeaker(today, from: "Speaker 1", to: "Jane Cooper", voiceBookURL: voiceBook)

        let changed = Processing.flowName("Jane Cooper", from: today, in: [past, older], voiceBookURL: voiceBook)
        #expect(changed.map(\.id) == [past.id])
        #expect(try file(past).contains("**Jane Cooper:** Morning"))
        #expect(try file(older).contains("**Marcus Lee:** Morning"))
    }

    @Test func aDoubtfulMatchNamesNobody() async throws {
        // Both voices sound about as much like her; and one that's only somewhat like her.
        let twins = try await meeting(0, separation([0.9, 0.3, 0], [0.88, 0.32, 0.05]))
        let unsure = try await meeting(2, separation([0.6, 0, 0.8], [0, 0, 1]))
        let today = try await meeting(1, separation([1, 0, 0], [0, 1, 0]))
        try Processing.renameSpeaker(today, from: "Speaker 1", to: "Jane Cooper", voiceBookURL: voiceBook)
        #expect(Processing.flowName("Jane Cooper", from: today, in: [twins, unsure], voiceBookURL: voiceBook).isEmpty)
    }

    @Test func aFewSecondsOfVoiceIsNotEnough() async throws {
        let past = try await meeting(0, SpeakerSeparation(spans: [.init(speaker: "S1", start: 3, end: 8), .init(speaker: "S2", start: 41.5, end: 120)],
                                                         voices: ["S1": [1, 0, 0], "S2": [0, 0, 1]]))
        let today = try await meeting(1, separation([1, 0, 0], [0, 1, 0]))
        try Processing.renameSpeaker(today, from: "Speaker 1", to: "Jane Cooper", voiceBookURL: voiceBook)
        #expect(Processing.flowName("Jane Cooper", from: today, in: [past], voiceBookURL: voiceBook).isEmpty)
    }

    @Test func inTheTeamsRosterTheNewVoiceBreaksATie() async throws {
        // Jane and Marcus were both unmuted while S2 spoke: a tie, so S2 was left unnamed.
        let signals = stride(from: 0.0, through: 120, by: 1).map { t in
            TeamsSnapshot(t: t, people: [.init(name: "Jane Cooper", muted: false), .init(name: "Marcus Lee", muted: false),
                                         .init(name: "Me Myself", muted: false)], me: "Me Myself")
        }
        let past = try await meeting(0, separation([1, 0, 0], [0, 0, 1]), signals: signals)
        #expect(try past.readStatus().speakerNames == nil)
        // Now both are remembered: Marcus sounds nothing like S2; Jane only somewhat (too little to name on sound alone).
        var book = VoiceBook()
        book.learn("Marcus Lee", [1, 0, 0.05])
        book.learn("Jane Cooper", [0, 0.785, 0.62])
        try book.save(voiceBook)

        let changed = Processing.flowName("Jane Cooper", in: [past], voiceBookURL: voiceBook)
        #expect(changed.map(\.id) == [past.id])
        #expect(try file(past).contains("[00:00:42] **Jane Cooper:** I'll take the release notes."))
        // Not in the roster of a Meeting without Teams: nothing to go on there.
        let elsewhere = try await meeting(3, separation([1, 0, 0], [0, 0, 1]))
        #expect(Processing.flowName("Jane Cooper", in: [elsewhere], voiceBookURL: voiceBook).isEmpty)
    }
}
