import Foundation
import OatsCore
import Testing

/// Copy & share and after-meeting actions: plain text built from a Meeting file, no model involved.
@Suite struct MeetingTextTests {
    static let file = """
    ---
    schema: openoats/v1
    title: "Weekly Product Sync"
    date: 2026-11-18T10:00:12-05:00
    duration: 32
    participants:
      - You
      - Jane Cooper
      - Marcus Lee
    ---

    # Weekly Product Sync

    ## Release
    - The **Keycloak** upgrade passed QA.
    - Export still times out for _big_ workspaces.
      - Move it to a background job
    - [ ] Marcus: move export to a background job
    - [x] Jane: finish the login flow
    * [ ] Ship on `Thursday` if the fix lands

    See [the plan](https://example.com/plan).

    ## Transcript

    [00:00:04] **You:** Morning both.

    [00:00:09] **Jane Cooper:** The Keycloak upgrade is done.

    [00:00:17] **Marcus Lee:** One thing left: the export.
    """

    @Test func readsTitleParticipantsNotesAndLines() {
        let text = MeetingText(markdown: Self.file)
        #expect(text.title == "Weekly Product Sync")
        #expect(text.participants == ["Jane Cooper", "Marcus Lee"])
        #expect(text.notes.hasPrefix("## Release"))
        #expect(text.lines.count == 3)
        #expect(text.lines[1].speaker == "Jane Cooper")
        #expect(text.lines[1].time == "00:00:09")
        #expect(text.date != nil)
    }

    @Test func transcriptIsOneLinePerTurn() {
        #expect(MeetingText(markdown: Self.file).transcriptText == """
        [00:00:04] You: Morning both.
        [00:00:09] Jane Cooper: The Keycloak upgrade is done.
        [00:00:17] Marcus Lee: One thing left: the export.
        """)
    }

    @Test func actionItemsAreTheUncheckedTasks() {
        let text = MeetingText(markdown: Self.file)
        #expect(text.actionItems == ["Marcus: move export to a background job", "Ship on Thursday if the fix lands"])
        #expect(text.actionItemsText == "☐ Marcus: move export to a background job\n☐ Ship on Thursday if the fix lands")
    }

    @Test func taskCountIncludesTickedTasks() {
        #expect(MeetingText.taskCount(in: "- [x] Ship\n* [X] Test\n- [ ] Docs\n- [] not a task\n- [ ]  ") == .init(done: 2, total: 3))
    }

    @Test func teamsTextHasNoMarkdownMarks() {
        let teams = MeetingText(markdown: Self.file).teamsText
        #expect(teams.hasPrefix("Weekly Product Sync\n"))
        #expect(teams.contains("with Jane Cooper and Marcus Lee"))
        #expect(teams.contains("Release\n• The Keycloak upgrade passed QA."))
        #expect(teams.contains("• Export still times out for big workspaces."))
        #expect(teams.contains("  • Move it to a background job"))
        #expect(teams.contains("☐ Marcus: move export to a background job"))
        #expect(teams.contains("☑ Jane: finish the login flow"))
        #expect(teams.contains("See the plan (https://example.com/plan)."))
        #expect(!teams.contains("**") && !teams.contains("##") && !teams.contains("`"))
    }

    @Test func teamsTextFallsBackToTheTranscriptWithoutNotes() {
        let bare = Self.file.replacingOccurrences(of: Processing.notes(ofMeetingFile: Self.file), with: "")
        let teams = MeetingText(markdown: bare).teamsText
        #expect(teams.contains("Jane Cooper: The Keycloak upgrade is done."))
    }

    @Test func followUpEmailGreetsByFirstNameAndListsNextSteps() {
        let email = MeetingText(markdown: Self.file).followUpEmail(sender: "Sam")
        #expect(email.subject == "Follow-up: Weekly Product Sync")
        #expect(email.body.hasPrefix("Hi Jane and Marcus,"))
        #expect(email.body.contains("Next steps:\n• Marcus: move export to a background job\n• Ship on Thursday if the fix lands"))
        #expect(!email.body.contains("☐"))
        #expect(email.body.hasSuffix("Best,\nSam"))
    }
}

@Suite struct CalendarEventTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func findsTheCallLinkOnAKnownHost() {
        let text = "Agenda: https://example.com/doc\nJoin: https://teams.microsoft.com/l/meetup-join/abc and dial-in"
        #expect(CalendarEvent.callLink(in: text)?.host == "teams.microsoft.com")
        #expect(CalendarEvent.callLink(in: "Lunch at the usual place") == nil)
        #expect(CalendarEvent.callLink(in: "https://us02web.zoom.us/j/123")?.host == "us02web.zoom.us")
        #expect(CalendarEvent.callAppID(for: URL(string: "https://us02web.zoom.us/j/123")!) == "us.zoom.xos")
        #expect(CalendarEvent.callAppID(for: URL(string: "https://meet.google.com/abc")!) == nil)
    }

    @Test func matchReturnsTheWholeEvent() {
        let sync = CalendarEvent(title: "Weekly Product Sync", start: start, end: start + 1800, withOthers: true, id: "e1",
                                 attendees: ["jane@example.com"])
        let lunch = CalendarEvent(title: "Lunch", start: start, end: start + 3600, withOthers: false, id: "e2")
        let found = CalendarEvent.match(for: DateInterval(start: start + 60, duration: 1500), in: [lunch, sync])
        #expect(found?.id == "e1")
        #expect(found?.attendees == ["jane@example.com"])
    }
}

@Suite struct CallPromptScheduleTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func event(_ id: String, in seconds: TimeInterval, link: String? = "https://teams.microsoft.com/l/x") -> CalendarEvent {
        CalendarEvent(title: id, start: now + seconds, end: now + seconds + 1800, withOthers: true, id: id, callLink: link.flatMap(URL.init))
    }

    @Test func promptsAMinuteBeforeEventsWithACallLink() {
        let events = [event("soon", in: 45), event("later", in: 300), event("nolink", in: 30, link: nil),
                      event("started", in: -30), event("long-started", in: -600)]
        #expect(CalendarEvent.dueForPrompt(events, now: now, prompted: []).map(\.id) == ["started", "soon"])
        #expect(CalendarEvent.dueForPrompt(events, now: now, prompted: ["soon"]).map(\.id) == ["started"])
        #expect(CalendarEvent.dueForPrompt(events, now: now, prompted: [], mutedApps: ["com.microsoft.teams2"]).isEmpty)
    }
}
