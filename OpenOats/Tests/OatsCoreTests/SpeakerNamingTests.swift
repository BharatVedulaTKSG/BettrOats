@testable import OatsCore
import Testing

/// Naming voices from Teams' signals and remembered voices.
@Suite struct SpeakerNamingTests {
    /// S1 speaks 0–10 s, S2 10–20 s.
    let separation = SpeakerSeparation(spans: [
        .init(speaker: "S1", start: 0, end: 10), .init(speaker: "S2", start: 10, end: 20),
    ], voices: ["S1": [1, 0, 0], "S2": [0, 1, 0]])

    /// One snapshot a second for 20 s, from `state(t)` → [(name, muted, ring)].
    func signals(me: String = "Me", _ state: (Int) -> [(String, Bool, Double?)]) -> [TeamsSnapshot] {
        (0..<20).map { t in
            TeamsSnapshot(t: Double(t) + 0.5, people: state(t).map { .init(name: $0.0, muted: $0.1, ring: $0.2) } + [.init(name: me, muted: false)], me: me)
        }
    }

    @Test func whoeverIsUnmutedAloneIsTheVoice() {
        let s = signals { t in [("Ana", t >= 10, nil), ("Ben", t < 10, nil), ("Cho", true, nil)] }
        let names = SpeakerNaming.guess(separation, signals: s, voices: VoiceBook())
        #expect(names["S1"]?.name == "Ana")
        #expect(names["S2"]?.name == "Ben")
        #expect(names.values.allSatisfy { $0.name != "Me" })
    }

    @Test func theRingDecidesWhenEveryoneIsUnmuted() {
        let s = signals { t in [("Ana", false, t < 10 ? 0.4 : 0.02), ("Ben", false, t >= 10 ? 0.4 : 0.02), ("Cho", false, 0.02)] }
        let names = SpeakerNaming.guess(separation, signals: s, voices: VoiceBook())
        #expect(names["S1"]?.name == "Ana")
        #expect(names["S1"]?.because.contains("ring") == true)
        #expect(names["S2"]?.name == "Ben")
    }

    @Test func someoneMutedTheWholeTimeIsNeverTheVoice() {
        // Ana's ring "shows" during S1, but Ana was muted: a static blue tile, not her speaking.
        let s = signals { _ in [("Ana", true, 0.4), ("Ben", false, nil)] }
        let names = SpeakerNaming.guess(separation, signals: s, voices: VoiceBook())
        #expect(names.values.allSatisfy { $0.name != "Ana" })
    }

    @Test func aRememberedVoiceIsRecognisedWithoutTeams() {
        var book = VoiceBook()
        book.learn("Ana", [0.98, 0.1, 0])
        let names = SpeakerNaming.guess(separation, signals: [], voices: book)
        #expect(names["S1"]?.name == "Ana")
        #expect(names["S1"]?.because == ["voice"])
        #expect(names["S2"] == nil)
    }

    @Test func unclearStaysUnnamed() {
        // Two people unmuted throughout, no ring, no voices: no way to tell them apart.
        let s = signals { _ in [("Ana", false, nil), ("Ben", false, nil)] }
        #expect(SpeakerNaming.guess(separation, signals: s, voices: VoiceBook()).isEmpty)
    }

    @Test func unnamedVoicesAreNumberedInOrderOfAppearance() {
        let labels = SpeakerNaming.labels(separation, names: ["S2": "Ben"])
        #expect(labels == ["S1": "Speaker 1", "S2": "Ben"])
    }

    @Test func aVoiceIsMatchedToTheMostOverlappingSpan() {
        #expect(separation.speaker(from: 8, to: 13) == "S2")
        #expect(separation.speaker(from: 1, to: 3) == "S1")
        #expect(separation.speaker(from: 25, to: 26) == nil)
    }

    @Test func voiceBookAveragesSightings() {
        var book = VoiceBook()
        book.learn("Ana", [1, 0])
        book.learn("Ana", [0, 1])
        #expect(book.voices["Ana"]?.samples == 2)
        #expect(book.voices["Ana"]?.embedding == [0.5, 0.5])
        #expect((book.similarity([1, 0])["Ana"] ?? 0) > 0.7)
    }
}
