import Foundation
@testable import OatsCore
import Testing

/// Keyword search (`MeetingSearch`, BM25 with prefix match, as Ask retrieves) on six demo Meetings and eleven questions
/// worded differently from what was said (synonyms, paraphrase). A question counts when the line that answers it is in
/// the top 3. Its score is asserted so a regression in keyword search shows. Find by Meaning adds words the Notes
/// backend suggests (`Ask.expansions`); that hosted model's quality can't be scored offline, so it isn't scored here
/// (`AskAcrossTests` checks the mechanism with a stub backend).
@Suite struct RetrievalEvaluationTests {
    static let meetings: [(id: String, title: String, lines: [String])] = [
        ("m1", "Keycloak migration", [
            "Jane Cooper: Morning everyone, quick one today.",
            "Jane Cooper: We'll move sign-in over to Keycloak on Friday night.",
            "Marcus Lee: If it breaks we roll back to the old login server.",
            "Alex Morgan: Sounds good, I'll be around.",
        ]),
        ("m2", "Budget review", [
            "Marcus Lee: Thanks for joining.",
            "Marcus Lee: We're over on cloud spend by about twelve percent this quarter.",
            "Jane Cooper: Let's turn off the staging cluster at night.",
            "Marcus Lee: Okay, talk next week.",
        ]),
        ("m3", "Hiring sync", [
            "Alex Morgan: Two updates from me.",
            "Alex Morgan: We made an offer to the backend candidate and she starts in March.",
            "Alex Morgan: Two more interviews for the designer role next week.",
            "Jane Cooper: Great, thanks.",
        ]),
        ("m4", "Northwind call", [
            "Jane Cooper: Thanks for making the time.",
            "Alex Morgan: Honestly they're unhappy that exports take ten minutes.",
            "Alex Morgan: They asked for single sign-on before renewing.",
            "Jane Cooper: Let's follow up by email.",
        ]),
        ("m5", "Design review", [
            "Marcus Lee: Let's get started.",
            "Jane Cooper: The new onboarding screens tested well, people finished in half the time.",
            "Marcus Lee: Dark mode colours are too low contrast.",
            "Jane Cooper: I'll fix those this week.",
        ]),
        ("m6", "Incident retro", [
            "Alex Morgan: Okay, the retro.",
            "Alex Morgan: The database ran out of disk at 3am and the site was down for forty minutes.",
            "Marcus Lee: We'll add an alert when the disk is eighty percent full.",
            "Alex Morgan: Good, that's it.",
        ]),
    ]

    /// Question → (Meeting, transcript line index that answers it).
    static let questions: [(question: String, meeting: String, line: Int)] = [
        ("When are we switching authentication providers?", "m1", 1),
        ("What's the fallback if the cutover fails?", "m1", 2),
        ("Are we spending too much on hosting?", "m2", 1),
        ("How can we save money on servers overnight?", "m2", 2),
        ("When does the new engineer join?", "m3", 1),
        ("What did the client complain about?", "m4", 1),
        ("What does the customer need before signing the contract again?", "m4", 2),
        ("How did users do with the first-run flow?", "m5", 1),
        ("Is the night theme readable?", "m5", 2),
        ("How long was the outage?", "m6", 1),
        ("What monitoring are we adding for storage?", "m6", 2),
    ]

    static var documents: [MeetingSearch.Document] {
        meetings.enumerated().map { i, m in
            let body = m.lines.enumerated().map { j, line -> String in
                let parts = line.split(separator: ":", maxSplits: 1)
                return "[00:00:\(String(format: "%02d", j * 10))] **\(parts[0]):**\(parts[1])"
            }.joined(separator: "\n\n")
            let markdown = "---\nschema: openoats/v1\ntitle: \"\(m.title)\"\n---\n\n# \(m.title)\n\n## Transcript\n\n\(body)\n"
            return MeetingSearch.Document(id: m.id, title: m.title, date: Workspace.start.addingTimeInterval(Double(i) * 86_400), markdown: markdown)
        }
    }

    /// (right Meeting in the top 3 Meetings, right line in the top 3 lines) per question, for a ranked list of (Meeting, line).
    static func score(_ rank: (String) -> [(meeting: String, line: Int?)]) -> (meetings: Int, lines: Int) {
        var meetingHits = 0, lineHits = 0
        for q in questions {
            let ranked = rank(q.question)
            var seen: [String] = []
            for r in ranked where !seen.contains(r.meeting) { seen.append(r.meeting) }
            if seen.prefix(3).contains(q.meeting) { meetingHits += 1 }
            if ranked.prefix(3).contains(where: { $0.meeting == q.meeting && $0.line == q.line }) { lineHits += 1 }
        }
        return (meetingHits, lineHits)
    }

    /// Keyword search as Ask retrieves (any word counts).
    static func keyword(_ question: String) -> [(meeting: String, line: Int?)] {
        MeetingSearch.passages(question, in: documents, limit: 50, requireAll: false).map { ($0.meetingID, $0.line) }
    }

    @Test func keywordSearchScore() {
        let s = Self.score(Self.keyword)
        print("P1 keyword search: right Meeting in top 3 for \(s.meetings)/\(Self.questions.count), right line in top 3 for \(s.lines)/\(Self.questions.count)")
        #expect(s.meetings == 5 && s.lines == 4)
    }
}
