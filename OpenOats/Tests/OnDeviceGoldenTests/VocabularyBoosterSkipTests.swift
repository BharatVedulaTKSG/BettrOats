@testable import OatsOnDevice
import Testing

/// The booster's CTC pass is skipped for sentences it could not change: the guard refuses to swap ordinary words.
@Suite struct VocabularyBoosterSkipTests {
    @Test func ordinarySentencesSkipTheCTCPass() {
        #expect(!VocabularyBooster.couldChange("We should ship the release on Friday."))
        #expect(!VocabularyBooster.couldChange("I don't think we're ready, it's 50% done by 2026."))
        #expect(!VocabularyBooster.couldChange(""))
    }

    @Test func unusualWordsStillRunIt() {
        #expect(VocabularyBooster.couldChange("The Kubernetis cluster is down."))
        #expect(VocabularyBooster.couldChange("Deploy it with Keycloak."))
    }

    @Test func guardAndSkipAgree() {
        // Whatever the guard would refuse to replace must never make the pass run.
        for word in ["don't", "we're", "2026", "50%", "release", "Friday"] {
            #expect(VocabularyBooster.isOrdinary(word))
            #expect(!VocabularyBooster.couldChange(word))
        }
    }
}
