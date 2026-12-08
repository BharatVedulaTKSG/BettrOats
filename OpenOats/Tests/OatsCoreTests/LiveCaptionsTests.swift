import Foundation
@testable import OatsCore
import Testing

/// The roll-up caption's model: paragraphs per speaker turn, and only new words marked.
@Suite struct LiveCaptionsTests {
    func line(_ track: Track, _ text: String, _ start: Double = 0, kind: LiveLine.Kind = .partial, name: String? = nil) -> LiveLine {
        LiveLine(kind: kind, track: track, start: start, end: start + 1, text: text, name: name)
    }

    @Test func appendedWordsAreTheOnlyFreshOnes() {
        let split = LiveCaptions.split("can you share a demo", after: "can you share")
        #expect(split.settled == "can you share")
        #expect(split.fresh == "a demo")
    }

    @Test func aWordRewrittenInPlaceIsNotFresh() {
        // Already on screen: it changes in place instead of fading out and back in.
        let split = LiveCaptions.split("share a demo on Thursday.", after: "share a demo on Thurs")
        #expect(split.settled == "share a demo on Thursday.")
        #expect(split.fresh.isEmpty)
        let grown = LiveCaptions.split("Share a demo on Thursday, please", after: "share a demo on Thurs")
        #expect(grown.settled == "Share a demo on Thursday,")
        #expect(grown.fresh == "please")
        #expect(LiveCaptions.split("hello there", after: nil) == ("", "hello there"))
        #expect(LiveCaptions.split("hello", after: "hello there") == ("hello", ""))
    }

    @Test func oneRowPerLineNameOnlyWhereTheSpeakerChanges() {
        let lines = [
            (line: line(.system, "Morning.", 0, name: "Jane Cooper"), id: "a"),
            (line: line(.system, "Ready?", 1, name: "Jane Cooper"), id: "b"),
            (line: line(.mic, "Yes.", 2), id: "c"),
            (line: line(.system, "Great.", 3), id: "d"),
        ]
        let paragraphs = LiveCaptions.paragraphs(lines, previous: [:])
        #expect(paragraphs.map(\.id) == ["a", "b", "c", "d"])
        #expect(paragraphs.map(\.opensTurn) == [true, false, true, true])
        #expect(paragraphs.map(\.text) == ["Morning.", "Ready?", "Yes.", "Great."])
    }

    @Test func committingAPartialChangesNothing() {
        let differ = CaptionDiffer()
        _ = differ.paragraphs(for: [(line: line(.system, "let's go through the"), id: "l1")])
        let v = differ.version
        let grown = differ.paragraphs(for: [(line: line(.system, "let's go through the checklist"), id: "l1")])
        #expect(grown[0].segments[0].fresh == "checklist")
        #expect(differ.version == v + 1)
        // The final lands with the partial's id and the same words: the same caption, no new fade.
        let final = differ.paragraphs(for: [(line: line(.system, "let's go through the checklist", kind: .final), id: "l1")])
        #expect(final == grown)
        #expect(differ.version == v + 1)
        // A final that fixes a word changes it in place: no fade, no blink.
        let fixed = differ.paragraphs(for: [(line: line(.system, "let's go through the check-list.", kind: .final), id: "l1")])
        #expect(fixed[0].segments[0].settled == "let's go through the check-list.")
        #expect(fixed[0].segments[0].fresh.isEmpty)
        #expect(differ.version == v + 1)
    }

    @Test func derivingTwiceFromTheSameLinesIsStable() {
        let differ = CaptionDiffer()
        let lines = [(line: line(.mic, "Sounds good"), id: "l1")]
        let first = differ.paragraphs(for: lines)
        let again = differ.paragraphs(for: lines)
        #expect(first == again)
        #expect(again[0].segments[0].fresh == "Sounds good")
        #expect(differ.version == 1)
    }

    @Test func emptyLinesAreLeftOut() {
        #expect(LiveCaptions.paragraphs([(line: line(.mic, "  "), id: "x")], previous: [:]).isEmpty)
    }
}
