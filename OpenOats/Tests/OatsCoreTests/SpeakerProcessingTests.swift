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

    @Test func notesTypedInTheWindowSurviveReprocessing() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        _ = try await Processing.run(folder, options: options(FakeSeparator(separation: separation)))
        try Processing.saveNotes(folder, "- Ship Friday\n- Ben owns the release notes")
        var file = try ws.onlyMeetingFile()
        #expect(Processing.notes(ofMeetingFile: file) == "- Ship Friday\n- Ben owns the release notes")
        #expect(file.contains("[00:00:06] **Speaker 2:** I'll take the release notes."))
        #expect(try folder.readStatus().meetingFileHash == MeetingFileWriter.hash(Data(file.utf8)))

        try Processing.prepareReprocess(folder)
        _ = try await Processing.run(folder, options: options(FakeSeparator(separation: separation)))
        file = try ws.onlyMeetingFile()
        #expect(Processing.notes(ofMeetingFile: file) == "- Ship Friday\n- Ben owns the release notes")

        try Processing.saveNotes(folder, "")
        #expect(Processing.notes(ofMeetingFile: try ws.onlyMeetingFile()).isEmpty)
    }

    @Test func aPersonRenamedInSettingsIsRenamedEverywhere() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        _ = try await Processing.run(folder, options: options(FakeSeparator(separation: separation)))
        try Processing.renameSpeaker(folder, from: "Speaker 2", to: "Ben O", voiceBookURL: voiceBook)
        try Processing.renamePerson("Ben O", to: "Ben Okafor", in: [folder], voiceBookURL: voiceBook)
        #expect(try ws.onlyMeetingFile().contains("[00:00:06] **Ben Okafor:** I'll take the release notes."))
        #expect(try folder.readStatus().speakerNames?["S2"] == "Ben Okafor")
        #expect(Set(VoiceBook.load(voiceBook).voices.keys) == ["Ben Okafor"])
    }

    @Test func aTaggedNameInAMeetingLosesItsTag() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        _ = try await Processing.run(folder, options: options(FakeSeparator(separation: separation)))
        try Processing.renameSpeaker(folder, from: "Speaker 2", to: "Ben Okafor External Familiar", voiceBookURL: nil)
        Processing.repairTaggedNames(folder)
        #expect(try ws.onlyMeetingFile().contains("[00:00:06] **Ben Okafor:** I'll take the release notes."))
        #expect(try folder.readStatus().speakerNames?["S2"] == "Ben Okafor")
    }

    @Test func likelySamePeople() {
        #expect(TeamsSnapshot.samePerson("Cho Park", "Cho Park External Familiar"))
        #expect(TeamsSnapshot.samePerson("Ana", "Ana Silva Moreira"))
        #expect(TeamsSnapshot.samePerson("Ben Okafor", "ben okafor"))
        #expect(TeamsSnapshot.samePerson("Benjamin Okafor", "Benjamin Okafur"))
        #expect(!TeamsSnapshot.samePerson("Ana Silva", "Ben Silva"))
        #expect(!TeamsSnapshot.samePerson("Ana Silva", "Ana Silva"))
        #expect(!TeamsSnapshot.samePerson("Cho Park", "Chi Pak"))
    }

    @Test func voiceBookMergesAndTidies() {
        var book = VoiceBook()
        book.voices = ["Ana": .init(embedding: [1, 0], samples: 1), "Ana Silva": .init(embedding: [0, 1], samples: 3),
                       "On Hold": .init(embedding: [1, 1], samples: 1), "Cho Park External": .init(embedding: [1, 0], samples: 2)]
        book.rename("Ana", to: "Ana Silva")
        #expect(book.voices["Ana Silva"] == .init(embedding: [0.25, 0.75], samples: 4))
        let changed = book.tidy()
        #expect(changed)
        #expect(Set(book.voices.keys) == ["Ana Silva", "Cho Park"])
        let again = book.tidy()
        #expect(!again)
    }

    @Test func aFailedSeparationKeepsThem() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        let status = try await Processing.run(folder, options: options(FakeSeparator(separation: separation, fails: true)))
        #expect(status.state == .done)
        #expect(try ws.onlyMeetingFile().contains("**Them:** Morning, the build is green."))
    }

    @Test func onlyTheseLinesAreRelabelled() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        _ = try await Processing.run(folder, options: options(FakeSeparator(separation: separation)))
        // S1 speaks at 3 s and again at 9 s; the second stretch was someone else.
        try Processing.relabelLines(folder, at: "00:00:09", from: "Speaker 1", to: "Cho Park")
        let file = try ws.onlyMeetingFile()
        #expect(file.contains("[00:00:03] **Speaker 1:** Morning, the build is green."))
        #expect(file.contains("[00:00:09] **Cho Park:** Thanks, Ana."))
        #expect(file.contains("  - Speaker 1\n"))
        #expect(file.contains("  - Cho Park\n"))
        #expect(try folder.readStatus().speakerNames == nil) // the voice keeps its label
        #expect(VoiceBook.load(voiceBook).voices.isEmpty)    // and nothing is remembered from one stretch
        let turns = try #require(folder.readCheckpoint("transcript", as: [Turn].self))
        #expect(turns.map(\.speaker) == ["You", "Speaker 1", "Speaker 2", "Cho Park"])
    }

    @Test func teamsNoticesAreNotPeople() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        for t in stride(from: 0.0, through: 12, by: 1) {
            folder.appendTeamsSignal(TeamsSnapshot(t: t, people: [
                .init(name: "Ana Silva left the meeting", muted: false), .init(name: "Has control of production tools", muted: false),
                .init(name: "Ben Okafor", muted: true), .init(name: "Me Myself", muted: false),
                .init(name: "Content shared by Ben Okafor", muted: false), .init(name: "On Hold", muted: false),
                .init(name: "Cho Park External familiar", muted: true),
            ], me: "Me Myself"))
        }
        #expect(folder.teamsParticipants() == ["Ben Okafor", "Cho Park"])
        #expect(TeamsSnapshot.personName("Ana Silva (Guest)") == "Ana Silva")
        #expect(TeamsSnapshot.personName("Ana Silva, Unverified") == "Ana Silva")
        #expect(TeamsSnapshot.personName("Guest") == "Guest")
        let status = try await Processing.run(folder, options: options(FakeSeparator(separation: separation)))
        #expect(!(status.speakerNames ?? [:]).values.contains { $0.contains("left the meeting") })
    }

    @Test func aNoticeNamedBeforeTheFixGoesBackToSpeakerN() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        _ = try await Processing.run(folder, options: options(FakeSeparator(separation: separation)))
        try Processing.renameSpeaker(folder, from: "Speaker 2", to: "Ana Silva left the meeting", voiceBookURL: voiceBook)
        #expect(try ws.onlyMeetingFile().contains("**Ana Silva left the meeting:**"))
        Processing.repairNoticeNames(folder, voiceBookURL: voiceBook)
        let file = try ws.onlyMeetingFile()
        #expect(!file.contains("left the meeting"))
        #expect(file.contains("[00:00:06] **Speaker 2:** I'll take the release notes."))
        #expect(VoiceBook.load(voiceBook).voices.isEmpty)
    }
}
