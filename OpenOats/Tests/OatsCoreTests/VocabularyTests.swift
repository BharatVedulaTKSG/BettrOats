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

    @Test func emptyVocabularyChangesNothing() {
        #expect(Vocabulary([]).apply("key cloak") == "key cloak")
    }
}
