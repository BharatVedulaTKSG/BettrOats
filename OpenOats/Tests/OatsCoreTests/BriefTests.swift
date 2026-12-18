import Foundation
@testable import OatsCore
import Testing

/// Keeps the system prompts it was given.
private struct SystemNotes: NotesBackend {
    var name = "system-notes"
    var contextTokens = 100_000
    let systems = Log<String>()
    func complete(system: String, user: String) async throws -> String { "ok" }
    func stream(system: String, user: String) -> AsyncThrowingStream<String, Error> {
        systems.add(system)
        return AsyncThrowingStream { c in c.yield("ok"); c.finish() }
    }
}

/// F9 Pre-meeting brief: past Meetings by attendee, open tasks carried, the brief on top of the prep notes; about-me.md.
extension AskTests {
    func event(_ attendees: [String], title: String = "Keycloak sync", day: Double = 10) -> CalendarEvent {
        let start = Workspace.start.addingTimeInterval(day * 86_400)
        return CalendarEvent(title: title, start: start, end: start + 1800, withOthers: true, id: "e1", attendees: attendees)
    }

    /// Jane Cooper twice (the later one with open and done tasks), Marcus Lee once, and one after the event.
    func history() throws -> (janeOld: MeetingFolder, janeNew: MeetingFolder, marcus: MeetingFolder) {
        let janeOld = try meeting("Realm planning", day: 1, participants: ["You", "Jane Cooper (External)"], notes: "- [ ] Draft the realm list", [
            "[00:00:05] **Jane Cooper:** Let's plan the realms.",
        ])
        let marcus = try meeting("Hiring", day: 2, participants: ["You", "Marcus Lee"], notes: "- [ ] Post the job", [
            "[00:00:05] **Marcus Lee:** We need two engineers.",
        ])
        let janeNew = try meeting("Cut-over check", day: 3, participants: ["You", "Jane Cooper"],
                                  notes: "## Decisions\n\n- Cut-over on Friday\n\n- [ ] Send the rollback plan\n- [x] Book the window", [
            "[00:00:05] **Jane Cooper:** Friday works.",
        ])
        try meeting("Later", day: 20, participants: ["You", "Jane Cooper"], ["[00:00:05] **Jane Cooper:** Hi."])
        return (janeOld, janeNew, marcus)
    }

    @Test func pastMeetingsArePickedByAttendeeEmailOrDisplayName() throws {
        let (janeOld, janeNew, marcus) = try history()
        let byEmail = Brief.context(for: event(["jane.cooper@example.com"]), library: library)
        #expect(byEmail.meetingIDs == [janeNew.id, janeOld.id])
        #expect(Brief.context(for: event(["Jane Cooper"]), library: library).meetingIDs == [janeNew.id, janeOld.id])
        #expect(Brief.context(for: event(["JANE.COOPER+work@example.com", "marcus_lee@example.com"]), library: library).meetingIDs
            == [janeNew.id, marcus.id, janeOld.id])
        // Someone else, or an initial-only email, picks nothing.
        let none = Brief.context(for: event(["alex.morgan@example.com", "jcooper@example.com"]), library: library)
        #expect(none.meetingIDs.isEmpty)
        #expect(none.text.contains("No earlier Meetings with these people."))
        // The same title is enough on its own.
        #expect(Brief.context(for: event([], title: "hiring"), library: library).meetingIDs == [marcus.id])
    }

    @Test func briefContextCarriesOpenTasksAndTheLastNotes() throws {
        try history()
        let text = Brief.context(for: event(["jane.cooper@example.com", "alex.morgan@example.com"]), library: library).text
        #expect(text.contains("Who's coming: Jane Cooper, alex.morgan@example.com"))
        #expect(text.contains("Last met: "))
        #expect(text.contains("\"Cut-over check\" (2 earlier Meetings in scope)"))
        #expect(text.contains("- [ ] Send the rollback plan (Cut-over check"))
        #expect(text.contains("- [ ] Draft the realm list (Realm planning"))
        #expect(!text.contains("Book the window\n") && !text.contains("- [ ] Book the window"))
        #expect(!text.contains("Post the job"))
        #expect(text.contains("Notes from \"Cut-over check\":\n## Decisions\n\n- Cut-over on Friday"))
    }

    @Test func aBriefGoesOnTopReplacingTheLastOneAndKeepingMyLines() {
        let mine = "Agenda\n- Confirm the cut-over date"
        let first = Brief.insert("- Jane owns the cut-over [m1 00:00:05].\n---\n- Open: rollback plan", into: mine)
        #expect(first == "## Brief\n\n- Jane owns the cut-over.\n- Open: rollback plan\n\n---\n\nAgenda\n- Confirm the cut-over date\n")
        let second = Brief.insert("- New brief", into: first + "- Ask about staging\n")
        #expect(second == "## Brief\n\n- New brief\n\n---\n\nAgenda\n- Confirm the cut-over date\n- Ask about staging\n")
        #expect(Brief.insert("- Only", into: "") == "## Brief\n\n- Only\n\n---\n")
    }

    @Test func aboutMeReachesTheAskPromptOnlyWhenItHasText() async throws {
        let (_, pricing) = try pair()
        let file = ws.root.appendingPathComponent("about-me.md")
        #expect(AboutMe.text(at: file) == nil)
        try AboutMe.createIfMissing(at: file)
        #expect(AboutMe.text(at: file) == nil) // the commented starter alone is nothing
        try "<!-- note -->\nRole: identity team lead. Realm: a Keycloak tenant.\n".write(to: file, atomically: true, encoding: .utf8)
        let about = AboutMe.text(at: file)
        #expect(about == "Role: identity team lead. Realm: a Keycloak tenant.")

        let backend = SystemNotes()
        let request = AIRequest(question: "What changed?", scope: .meeting(pricing.id))
        await Ask.run(request, library: library, backend: backend) { _ in }
        await Ask.run(request, library: library, backend: backend, aboutMe: AboutMe.text(at: ws.root.appendingPathComponent("none.md"))) { _ in }
        await Ask.run(request, library: library, backend: backend, aboutMe: about) { _ in }
        let systems = backend.systems.items
        #expect(systems[0] == AIContext.systemPrompt && systems[1] == AIContext.systemPrompt)
        #expect(systems[2].hasPrefix(AIContext.systemPrompt) && systems[2].hasSuffix("\nRole: identity team lead. Realm: a Keycloak tenant."))
    }

    @Test func briefMeRunsThroughAskWithTheContext() async throws {
        try history()
        let context = Brief.context(for: event(["jane.cooper@example.com"]), library: library)
        let backend = StreamingNotes(pieces: ["- Jane wants the rollback plan [m1 00:00:05]."])
        let out = Log<AskLine>()
        await Ask.run(AIRequest(question: context.text, scope: AIScope(meetingIDs: context.meetingIDs), recipe: Brief.recipeID),
                      library: library, backend: backend, recipes: recipes) { out.add($0) }
        let prompt = try #require(backend.prompts.items.first)
        #expect(prompt.contains(Recipe.find("brief-me")!.prompt))
        #expect(prompt.contains("More detail:\nUpcoming meeting: Keycloak sync"))
        #expect(prompt.contains("- [ ] Send the rollback plan"))
        #expect(prompt.contains("· Cut-over check ·") && prompt.contains("· Realm planning ·") && !prompt.contains("· Hiring ·"))
        let answer = try #require(out.items.last?.answer)
        #expect(Brief.insert(answer.text, into: "").hasPrefix("## Brief\n\n- Jane wants the rollback plan.\n"))
    }
}
