import Foundation
@testable import OatsCore
import Testing

/// Each Meeting adds its own names to the Vocabulary.
@Suite final class AutoVocabularyTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    @Test func peopleAreCleanedUp() {
        #expect(AutoVocabulary.personName("JANE MARIE COOPER") == "Jane Marie Cooper")
        #expect(AutoVocabulary.personName("Ana Silva (Guest)") == "Ana Silva")
        #expect(AutoVocabulary.personName("Ben Okafor | Acme") == "Ben Okafor")
        #expect(AutoVocabulary.personName("JD") == "JD")
    }

    @Test func titleKeepsOnlyUnusualWords() {
        let terms = AutoVocabulary.titleTerms("MyAcme - Daily Dev Sync with GRO and C360")
        #expect(terms.contains("MyAcme"))
        #expect(terms.contains("C360"))
        #expect(!terms.contains("Daily"))
        #expect(!terms.contains("with"))
    }

    @Test func addingSkipsWhatIsThere() {
        let v = Vocabulary(["Keycloak: key cloak"]).adding(["keycloak", "Ana Silva"])
        #expect(v.terms.map(\.text) == ["Keycloak", "Ana Silva"])
        #expect(v.terms[0].aliases == ["key cloak"])
    }

    @Test func processingSpellsThePeopleInTheCall() async throws {
        let folder = try ws.recordedMeeting(seconds: 12)
        folder.appendTeamsSignal(TeamsSnapshot(t: 1, people: [.init(name: "Okafor Bennett", muted: false)]))
        var options = ws.options(FakeTranscription(segments: [.system: [seg(1, 3, "Thanks okafor bennet, see you.")]]))
        options.autoVocabulary = true
        _ = try await Processing.run(folder, options: options)
        let system = try #require(folder.readCheckpoint(Track.system.rawValue, as: [TimedSegment].self))
        #expect(system.first?.text.contains("Okafor Bennett") == true)
    }
}
