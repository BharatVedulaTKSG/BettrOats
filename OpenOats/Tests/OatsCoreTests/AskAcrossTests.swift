import Foundation
@testable import OatsCore
import Testing

/// Seam: Ask across Meetings (the ⌘K window): which Meetings and lines reach the prompt, and where conversations go.
extension AskTests {
    /// Five Meetings two days apart from Sunday 2025-11-16, each long enough that together they don't fit a small context.
    func five() throws -> [String: MeetingFolder] {
        func filler(_ topic: String) -> [String] {
            (0..<150).map { String(format: "[00:%02d:%02d] **You:** Some filler about %@ and the weekend, item %d.", 10 + $0 / 60, $0 % 60, topic, $0) }
        }
        return [
            "planning": try meeting("Keycloak planning", participants: ["You", "Alex Morgan"], folders: ["Platform"], notes: "## Summary\n\n- Plan the move",
                                    ["[00:03:10] **Alex Morgan:** The Keycloak realm cut-over happens on March 14."] + filler("lunch")),
            "pricing": try meeting("Pricing review", day: 2, participants: ["You", "Jane Cooper"], folders: ["Customers"],
                                   ["[00:01:00] **Jane Cooper:** The pricing tiers are wrong."] + filler("tiers")),
            "standUp": try meeting("Stand-up", day: 4, participants: ["You", "Marcus Lee"],
                                   ["[00:00:30] **Marcus Lee:** I upgraded Keycloak on staging."] + filler("staging")),
            "call": try meeting("Customer call", day: 6, participants: ["You", "Jane Cooper"], folders: ["customers"],
                                ["[00:02:00] **Jane Cooper:** Our team likes the Keycloak sign-in."] + filler("sign-in")),
            "retro": try meeting("Retro", day: 8, participants: ["You", "Marcus Lee", "Alex Morgan"],
                                 ["[00:05:00] **Alex Morgan:** The realm work went well."] + filler("retro")),
        ]
    }

    /// The titles of the Meetings in a prompt, in order.
    func titles(_ prompt: String) -> [String] {
        prompt.split(separator: "\n").filter { $0.hasPrefix("## m") }.map { String($0.split(separator: " · ")[1]) }
    }

    @Test func retrievesTheAnswerFromAnOlderMeetingWithinTheBudget() throws {
        let m = try five()
        let question = "When is the Keycloak realm cut-over?"
        let small = context(question, contextTokens: 4_000)
        #expect((small.system.count + small.user.count) / 4 <= 4_000 - NotesWriter.replyTokens)
        // The oldest of five is m5; its line and the lines around it are in, though the newer Meetings come first.
        #expect(small.user.contains("## m5 · Keycloak planning"))
        #expect(small.user.contains("[m5 00:03:10] Alex Morgan: The Keycloak realm cut-over happens on March 14."))
        #expect(small.user.contains("item 2.") && !small.user.contains("lunch and the weekend, item 100."))
        // The cut-over line outranks the other lines about Keycloak or the realm.
        let documents = AIScope.all.meetings(in: library).compactMap { meeting in
            library.text(of: meeting).map { MeetingSearch.Document(id: meeting.id, title: meeting.title, date: meeting.startedAt, markdown: $0) }
        }
        let best = MeetingSearch.passages(question, in: documents, limit: 3, requireAll: false)
        #expect(best.first?.meetingID == m["planning"]!.id && best.first?.time == "00:03:10")
        // A citation in the answer resolves to that Meeting and line.
        #expect(small.citations(in: "It's on March 14 [m5 00:03:10].") == [
            Citation(meetingID: m["planning"]!.id, title: "Keycloak planning", time: 190, quote: "The Keycloak realm cut-over happens on March 14."),
        ])
        // With room, every Meeting goes in whole.
        #expect(titles(context(question).user) == ["Retro", "Customer call", "Stand-up", "Pricing review", "Keycloak planning"])
    }

    @Test func eachScopeLimitsTheMeetingsInThePrompt() async throws {
        let m = try five()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2 // Monday
        let backend = StreamingNotes(pieces: ["Fine."])
        func asked(_ scope: AIScope) async -> [String] {
            await Ask.run(AIRequest(question: "What happened?", scope: scope), library: library, backend: backend) { _ in }
            return titles(backend.prompts.items.last ?? "")
        }
        let friday = Workspace.start.addingTimeInterval(5 * 86_400)
        #expect(await asked(.thisWeek(now: friday, calendar: calendar)) == ["Customer call", "Stand-up", "Pricing review"])
        #expect(await asked(AIScope(since: Workspace.start.addingTimeInterval(86_400), until: Workspace.start.addingTimeInterval(5 * 86_400)))
            == ["Stand-up", "Pricing review"])
        #expect(await asked(AIScope(person: "Marcus Lee")) == ["Retro", "Stand-up"])
        #expect(await asked(AIScope(folder: "Customers")) == ["Customer call", "Pricing review"])
        #expect(await asked(AIScope(meetingIDs: [m["planning"]!.id, m["retro"]!.id])) == ["Retro", "Keycloak planning"])
    }

    @Test func thisWeekStartsOnTheCalendarsFirstWeekday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = { (s: String) in ISO8601DateFormatter().date(from: s)! }
        calendar.firstWeekday = 2
        // Sunday 2025-11-16 belongs to the week that started on Monday the 10th.
        #expect(AIScope.thisWeek(now: date("2025-11-16T07:02:00Z"), calendar: calendar)
            == AIScope(since: date("2025-11-10T00:00:00Z"), until: date("2025-11-16T23:59:59Z")))
        calendar.firstWeekday = 1
        #expect(AIScope.thisWeek(now: date("2025-11-16T07:02:00Z"), calendar: calendar).since == date("2025-11-16T00:00:00Z"))
        #expect(AIScope.thisWeek().meetingID == nil)
    }

    @Test func listsCrossMeetingChatsNewestFirst() throws {
        let m = try five()
        #expect(ws.store.chats().isEmpty)
        let ids = [0.0, 7_200, 3_600].map { ChatTurn.newChatID(Workspace.start.addingTimeInterval($0)) }
        for id in ids { try ChatTurn.save([ChatTurn(role: .user, text: id)], to: ws.store.chatURL(id, scope: .all)) }
        // A conversation about one Meeting stays in that Meeting.
        try ChatTurn.save([ChatTurn(role: .user, text: "one")], to: ws.store.chatURL("2030-01-01-000000", scope: .meeting(m["retro"]!.id)))
        try Data().write(to: ws.store.root.appendingPathComponent(".chats/notes.txt"))
        #expect(ws.store.chats() == [ids[1], ids[2], ids[0]])
        #expect(ws.store.chat(ids[1]).map(\.text) == [ids[1]])
        #expect(ws.store.list().count == 5)
    }
}

/// A backend for Find by Meaning: `complete` is the expansion call (nil `expansion` fails it), `stream` the answer.
struct ExpandingNotes: NotesBackend {
    var name = "expanding-notes"
    var contextTokens = 4_000
    var expansion: String?
    /// (system, user) of each expansion call.
    let calls = Log<[String]>()
    let prompts = Log<String>()

    func complete(system: String, user: String) async throws -> String {
        calls.add([system, user])
        guard let expansion else { throw URLError(.notConnectedToInternet) }
        return expansion
    }

    func stream(system: String, user: String) -> AsyncThrowingStream<String, Error> {
        prompts.add(user)
        return AsyncThrowingStream { c in
            c.yield("Fine.")
            c.finish()
        }
    }
}

extension AskTests {
    static let night = "Is the night theme readable?"
    static let contrast = "[m1 00:00:20] Jane Cooper: Dark mode colours are too low contrast."

    /// The five Meetings plus a design review whose answer shares no word with `night`.
    func designReview() throws {
        _ = try five()
        try meeting("Design review", day: 10, participants: ["You", "Jane Cooper"],
                    ["[00:00:10] **Jane Cooper:** Let's get started.", "[00:00:20] **Jane Cooper:** Dark mode colours are too low contrast."])
    }

    func ask(_ backend: ExpandingNotes, findByMeaning: Bool = true) async -> [AskLine] {
        let lines = Log<AskLine>()
        await Ask.run(AIRequest(question: Self.night, scope: .all), library: library, backend: backend, findByMeaning: findByMeaning) { lines.add($0) }
        return lines.items
    }

    @Test func findByMeaningFindsALineThatSharesNoWordWithTheQuestion() async throws {
        try designReview()
        let backend = ExpandingNotes(expansion: "- Dark mode\n2. contrast\n\"colours\"")
        let lines = await ask(backend)
        #expect(lines.last?.answer?.text == "Fine.")
        // One expansion call, with the question and nothing from the Meetings.
        #expect(backend.calls.items == [[Ask.expansionPrompt, Self.night]])
        #expect(backend.prompts.items.count == 1)
        #expect(backend.prompts.items[0].contains(Self.contrast))
        // Keyword search alone misses it.
        #expect(!context(Self.night, contextTokens: 4_000).user.contains("Dark mode"))
    }

    @Test func withoutFindByMeaningTheBackendIsCalledOnceWithTodaysPrompt() async throws {
        try designReview()
        let backend = ExpandingNotes(expansion: "dark mode")
        _ = await ask(backend, findByMeaning: false)
        #expect(backend.calls.items.isEmpty)
        #expect(backend.prompts.items == [context(Self.night, contextTokens: 4_000).user])
    }

    @Test func noExpansionWhenTheMeetingsFitWhole() async throws {
        try designReview()
        let backend = ExpandingNotes(contextTokens: 100_000, expansion: "dark mode")
        _ = await ask(backend)
        #expect(backend.calls.items.isEmpty)
        #expect(backend.prompts.items == [context(Self.night).user])
    }

    @Test func aFailedOrUnusableExpansionFallsBackToKeywordSearch() async throws {
        try designReview()
        for expansion in [nil, "", "Sorry I cannot help with finding words for that question."] {
            let backend = ExpandingNotes(expansion: expansion)
            let lines = await ask(backend)
            #expect(backend.calls.items.count == 1)
            #expect(lines.last?.answer?.text == "Fine.")
            #expect(backend.prompts.items == [context(Self.night, contextTokens: 4_000).user])
        }
    }

    @Test func expansionTermsAreParsedDefensively() {
        #expect(Ask.terms(in: "- Dark mode\n* contrast\n1. \"Colours\"\n2) night theme\n• dark MODE\n\n") == ["dark mode", "contrast", "colours", "night theme"])
        #expect(Ask.terms(in: "outage, downtime, 'site down',  incident ") == ["outage", "downtime", "site down", "incident"])
        #expect(Ask.terms(in: "Here are some words you could search for\nretro") == ["retro"])
        #expect(Ask.terms(in: (1...20).map { "term\($0)" }.joined(separator: "\n")).count == 12)
        #expect(Ask.terms(in: "2FA\nKeycloak").first == "2fa")
        #expect(Ask.terms(in: "").isEmpty)
    }
}
