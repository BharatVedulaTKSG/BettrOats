import Foundation
@testable import OatsCore
import Testing

/// Seam: the sidebar's search field and `search_transcripts` rank lines of Meeting files against typed words.
@Suite struct MeetingSearchTests {
    static func doc(_ id: String, _ title: String, day: Double = 0, notes: String = "", _ lines: [String]) -> MeetingSearch.Document {
        let body = "---\nschema: openoats/v1\ntitle: \"\(title)\"\n---\n\n# \(title)\n\n\(notes)\n\n## Transcript\n\n" + lines.joined(separator: "\n\n") + "\n"
        return MeetingSearch.Document(id: id, title: title, date: Workspace.start.addingTimeInterval(day * 86_400), markdown: body)
    }

    let docs = [
        doc("a", "Pricing review", notes: "## Decisions\n\n- Keep **Keycloak** for sign-in", [
            "[00:00:03] **You:** Morning everyone.",
            "[00:12:41] **Jane Cooper:** Pricing, pricing, pricing. The pricing tiers are wrong.",
            "[00:12:50] **You:** I'll redo the tiers this week.",
        ]),
        doc("b", "Stand-up", day: 1, [
            "[00:00:05] **Marcus Lee:** I looked at a lot of things yesterday and one of them, among many others, was pricing for the café.",
            "[00:00:20] **Alex Morgan:** The build is green.",
        ]),
    ]

    @Test func ranksLinesThatSayItMostFirst() {
        let found = MeetingSearch.passages("pricing", in: docs)
        // The title counts double, then the line that repeats the word, then the long line that mentions it once.
        #expect(found.map(\.meetingID) == ["a", "a", "b"])
        #expect(found[0].line == nil && found[0].text == "Pricing review")
        #expect(found[1].time == "00:12:41" && found[1].speaker == "Jane Cooper" && found[1].seconds == 761)
        #expect(found[1].score > found[2].score)
    }

    @Test func matchesWhileTypingAndWithoutAccents() {
        #expect(MeetingSearch.passages("pric", in: docs).count == 3)
        #expect(MeetingSearch.passages("CAFE", in: docs).map(\.meetingID) == ["b"])
        #expect(MeetingSearch.passages("  ", in: docs).isEmpty)
        #expect(MeetingSearch.passages("zebra", in: docs).isEmpty)
    }

    @Test func everyWordMustBeOnTheLineUnlessAnyWill() {
        #expect(MeetingSearch.passages("pricing tiers", in: docs).map(\.time) == ["00:12:41"])
        let any = MeetingSearch.passages("pricing tiers", in: docs, requireAll: false)
        #expect(any.first { $0.line != nil }?.time == "00:12:41")
        #expect(any.contains { $0.time == "00:12:50" })
    }

    @Test func findsNotesAndGivesContextAndGroups() {
        let note = MeetingSearch.passages("keycloak", in: docs)
        #expect(note.map(\.text) == ["• Keep Keycloak for sign-in"])
        #expect(note[0].line == nil && note[0].time == nil)
        let found = MeetingSearch.passages("tiers", in: docs, context: 1)
        #expect(found.first { $0.line == 2 }?.context == [
            "[00:12:41] Jane Cooper: Pricing, pricing, pricing. The pricing tiers are wrong.", "[00:12:50] You: I'll redo the tiers this week.",
        ])
        #expect(MeetingSearch.passages("pricing", in: docs, limit: 2).count == 2)
        let groups = MeetingSearch.grouped(MeetingSearch.passages("pricing", in: docs))
        #expect(groups.map(\.meetingID) == ["a", "b"] && groups[0].passages.count == 2)
    }
}
