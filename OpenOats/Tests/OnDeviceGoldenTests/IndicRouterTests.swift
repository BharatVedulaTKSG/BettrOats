@testable import OatsOnDevice
import Testing

/// When a line is worth checking for an Indian language, and how a reading is laid out.
@Suite struct IndicRouterTests {
    @Test func unsureOrMostlyNonEnglishIsSuspect() {
        #expect(IndicRouter.suspect("Morning everyone, the release is on track.", confidence: 0.95) == false)
        #expect(IndicRouter.suspect("Morning everyone.", confidence: 0.5))
        #expect(IndicRouter.suspect("Kalka deployment hita ha, but server pay abhi BHI ISUS Hen.", confidence: 0.9))
    }

    @Test func englishLettersMeanEnglish() {
        #expect(IndicRouter.nativeShare("Morning everyवन द release इज on track and testing शुड finish बाय Friday.") < 0.35)
        #expect(IndicRouter.nativeShare("నమస్కారం ఈ రోజు meeting-లో మనం release plan గురించి మాట్లాడుకుందాం") > 0.6)
    }

    @Test func aReadingIsSplitIntoSentencesOverItsTime() {
        let lines = IndicRouter.lines("पहला वाक्य। दूसरा", start: 10, end: 14, confidence: 0.9, language: "hi")
        #expect(lines.map(\.text) == ["पहला वाक्य।", "दूसरा"])
        #expect(lines.first?.start == 10)
        #expect(abs((lines.last?.end ?? 0) - 14) < 0.001)
        #expect(lines.allSatisfy { $0.language == "hi" })
    }
}
