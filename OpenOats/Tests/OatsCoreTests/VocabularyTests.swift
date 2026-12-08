@testable import OatsCore
import Testing

/// Vocabulary terms are spelled as written in every transcript.
@Suite struct VocabularyTests {
    let vocabulary = Vocabulary(["Acme", "Keycloak: key clock", "Okafor", "Kubernetes", "GRO"])

    @Test func linesAndAliasesParse() {
        #expect(vocabulary.terms.map(\.text) == ["Acme", "Keycloak", "Okafor", "Kubernetes", "GRO"])
        #expect(vocabulary.terms[1].aliases == ["key clock"])
        #expect(Vocabulary(["", "  "]).isEmpty)
    }

    @Test func caseSplitWordsAndAliasesBecomeTheTerm() {
        let none: (String) -> Bool = { _ in false }
        #expect(vocabulary.apply("We moved acme to key cloak today.", isWord: none) == "We moved Acme to Keycloak today.")
        #expect(vocabulary.apply("the key clock login", isWord: none) == "the Keycloak login")
        #expect(vocabulary.apply("ask the g r o team", isWord: none) == "ask the GRO team")
    }

    @Test func nearMissesOnlyWhenNotAnOrdinaryWord() {
        let words: Set = ["cuban", "eighties", "okay", "for"]
        let isWord: (String) -> Bool = { $0.split(separator: " ").allSatisfy { words.contains(String($0)) } }
        #expect(vocabulary.apply("deploy on kubernetis", isWord: isWord) == "deploy on Kubernetes")
        #expect(vocabulary.apply("ask Okafer", isWord: isWord) == "ask Okafor")
        // "okay for" is two real words: leave it.
        #expect(vocabulary.apply("okay for now", isWord: isWord) == "okay for now")
    }

    let compounds = Vocabulary(["MyAcme", "SkyHarbor", "Okafor", "Captions"])
    let none: (String) -> Bool = { _ in false }
    let words: Set = ["my", "sky", "harbour", "uh", "yes", "the", "portal", "log", "in", "to", "today", "guy", "ack", "talk"]
    var isWord: (String) -> Bool { { [words] in $0.split(separator: " ").allSatisfy { words.contains(String($0)) } } }

    @Test func compoundTermSplitOrInOtherCaseBecomesTheTerm() {
        #expect(compounds.apply("log in to my acme today", isWord: isWord) == "log in to MyAcme today")
        #expect(compounds.apply("log in to MY ACME", isWord: isWord) == "log in to MyAcme")
        #expect(compounds.apply("log in to My-Acme", isWord: isWord) == "log in to MyAcme")
    }

    @Test func spellingsThatSoundTheSameBecomeTheTerm() {
        // Two letters off, so not a spelling slip, but it sounds exactly like the term.
        #expect(compounds.apply("the MyAkmi portal", isWord: isWord) == "the MyAcme portal")
        #expect(compounds.apply("the my Akmi portal", isWord: isWord) == "the MyAcme portal")
        // Ordinary words split from a compound term they sound exactly like.
        #expect(compounds.apply("dock at sky harbour today", isWord: isWord) == "dock at SkyHarbor today")
        // One made-up word a sound away from a long camel-case name.
        #expect(compounds.apply("the Skaharbin portal", isWord: isWord) == "the SkyHarbor portal")
    }

    @Test func ordinaryWordsThatOnlySoundCloseStay() {
        #expect(compounds.apply("log in to my guy today", isWord: isWord) == "log in to my guy today")
        #expect(compounds.apply("my ack yes", isWord: isWord) == "my ack yes")
    }

    @Test func fillersAndNeighboursAreNeverSwallowed() {
        #expect(compounds.apply("MyAcme uh yes", isWord: isWord) == "MyAcme uh yes")
        #expect(compounds.apply("talk to uh Okafer", isWord: isWord) == "talk to uh Okafor")
        #expect(compounds.apply("my acme, yes", isWord: isWord) == "MyAcme, yes")
    }

    @Test func possessiveKeepsItsS() {
        #expect(compounds.apply("the my acme's portal", isWord: isWord) == "the MyAcme's portal")
        #expect(compounds.apply("MyAkmi's portal", isWord: isWord) == "MyAcme's portal")
    }

    @Test func pluralsOfDictionaryWordsAreOrdinary() {
        // macOS's word list has "question", not "questions": a plural must not read as a made-up word.
        #expect(Vocabulary.isDictionaryWord("questions"))
        #expect(Vocabulary.isDictionaryWord("meetings tried"))
        #expect(!Vocabulary.isDictionaryWord("skaharbin"))
        #expect(compounds.apply("any questions?") == "any questions?")
    }

    @Test func soundsMergeWhatRecognisersMixUp() {
        #expect(Vocabulary.sound("keycloak") == Vocabulary.sound("keyclock"))
        #expect(Vocabulary.sound("myacme") == Vocabulary.sound("myakmi"))
        #expect(Vocabulary.sound("skyharbor") == Vocabulary.sound("skyharbour"))
        #expect(Vocabulary.sound("okafor") != Vocabulary.sound("okay"))
    }

    @Test func emptyVocabularyChangesNothing() {
        #expect(Vocabulary([]).apply("key cloak") == "key cloak")
    }
}
