@testable import OatsCore
import Testing

@Suite struct WordErrorRateTests {
    @Test func countsSubstitutionsDeletionsInsertions() {
        let r = WordErrorRate.compute(reference: "The build is green, ship it.", hypothesis: "the build was green ship it now")
        #expect(r.words == 6)
        #expect(r.errors == 2) // was→is, +now
    }

    @Test func emptyCases() {
        #expect(WordErrorRate.compute(reference: "", hypothesis: "").rate == 0)
        #expect(WordErrorRate.compute(reference: "one two", hypothesis: "").rate == 1)
        #expect(WordErrorRate.words("Don’t STOP—now!") == ["don't", "stop", "now"])
    }
}
