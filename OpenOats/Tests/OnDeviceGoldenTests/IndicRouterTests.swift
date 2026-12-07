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

    /// Short English the language check took for Telugu or Hindi on real calls ("right" → రైట్, "and" → और):
    /// romanised, the reading is the English Parakeet heard, so it stays English.
    @Test func englishReadAsIndianStaysEnglish() {
        #expect(!IndicRouter.isIndian("Okay right", parakeet: "Okay, right."))
        #expect(!IndicRouter.isIndian("Right sir", parakeet: "Right, sir."))
        #expect(!IndicRouter.isIndian("Aur", parakeet: "And"))              // one word is never enough
        #expect(!IndicRouter.isIndian("Hmm hmm", parakeet: "Hmm."))
        #expect(!IndicRouter.isIndian("Because kaani", parakeet: "Because"))
        #expect(!IndicRouter.isIndian("I already talked to Marcus", parakeet: "I already talked to Marcus."))
        #expect(!IndicRouter.isIndian("Haan haan haan haan haan haan", parakeet: "Mm-hmm."))  // a stuck reading
        #expect(!IndicRouter.isIndian("I already talked", english: ["Oh, you're talking about it.", "Okay"]))  // all English
        #expect(!IndicRouter.isIndian("Ya so make", english: ["Yeah.", "Yeah"]))
        #expect(!IndicRouter.isIndian("Ayi Jaane yaara", english: ["Hi, Jane.", "Hi Jane"]))  // a name, spelt its way
        #expect(!IndicRouter.isIndian("Entha parthu", english: ["Yeah, sure.", ""]))              // two words aren't enough
        #expect(!IndicRouter.isIndian("And when we do it we basically what happens is idantha database",
                                      parakeet: "And when we do it, we basically what happens is Ranta databa"))
    }

    /// Telugu and Hindi Parakeet turned into English-sounding words: most of the reading is words it never heard.
    @Test func indianSpeechGoesToTheIndicModel() {
        #expect(IndicRouter.isIndian("Questions daaniki ippudunchi plan chesukoledu",
                                     parakeet: "question Sudani companieship plan is called"))
        #expect(IndicRouter.isIndian("But ee ID ledu ani clearga cheptharu kada", parakeet: "But uh EID lay do any clear good chips."))
        #expect(IndicRouter.isIndian("Haan yaad hai, kal baat karte hain", parakeet: "Han yard hay, cal but carte hen."))
        #expect(IndicRouter.isIndian("Okay ala adagali inka manam", parakeet: "Okay, Allah Adagali in common."))
        // Real Telugu the model, forced to English, still wrote in Telugu: only its English words count against.
        #expect(IndicRouter.isIndian("Okay ala adagaali inka manam",
                                     english: ["Okay.", IndicRouter.englishOnly("Okay Ala adagaal inka manam")]))
        #expect(IndicRouter.isIndian("But ee ID ledu ani clearga cheptharu kada",
                                     english: ["But uh EID lay do any clear good chips.", IndicRouter.englishOnly("But EID ledu ani clear cut cheppese")]))
    }

    @available(macOS 15, *)
    @Test func theModelsRedactionMarkerIsDropped() {
        #expect(IndicFlex.clean("Yeah REDACTED sure") == "Yeah sure")
        #expect(IndicFlex.clean("[REDACTED]") == "")
    }

    @Test func wordsIgnoreCaseAccentsAndPunctuation() {
        #expect(IndicRouter.words("Okay, RIGHT. Café-lo") == ["okay", "right", "cafe", "lo"])
    }

    @Test func aReadingIsSplitIntoSentencesOverItsTime() {
        let lines = IndicRouter.lines("पहला वाक्य। दूसरा", start: 10, end: 14, confidence: 0.9, language: "hi")
        #expect(lines.map(\.text) == ["पहला वाक्य।", "दूसरा"])
        #expect(lines.first?.start == 10)
        #expect(abs((lines.last?.end ?? 0) - 14) < 0.001)
        #expect(lines.allSatisfy { $0.language == "hi" })
    }
}
