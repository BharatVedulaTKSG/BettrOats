@testable import OatsCore
import Testing

/// Titles from Teams window titles: the main window is never the call; a subject stays; people become "Call with …".
@Suite struct CallTitleTests {
    @Test func theMainWindowIsNeverTheCall() {
        #expect(CallTitle.from(teamsWindowTitles: ["Chat | Sateesh Polina"]) == nil)
        #expect(CallTitle.from(teamsWindowTitles: ["Calendar | Calendar | Microsoft Teams", "Microsoft Teams"]) == nil)
        #expect(CallTitle.from(teamsWindowTitles: []) == nil)
    }

    @Test func aMeetingKeepsItsSubject() {
        #expect(CallTitle.from(teamsWindowTitles: ["Chat | Jane Doe", "Data Team Sync || Acme | Microsoft Teams"])
            == "Data Team Sync || Acme")
        #expect(CallTitle.from(teamsWindowTitles: ["Acme - Daily Standup | Microsoft Teams"]) == "Acme - Daily Standup")
        #expect(CallTitle.from(teamsWindowTitles: ["UX Reediness Checkpoint"]) == "UX Reediness Checkpoint")
        #expect(CallTitle.from(teamsWindowTitles: ["GDB"]) == "GDB")
    }

    @Test func aCallWithPeopleIsNamedAfterThem() {
        #expect(CallTitle.from(teamsWindowTitles: ["Chat | Someone", "Sateesh Polina | Microsoft Teams"]) == "Call with Sateesh Polina")
        #expect(CallTitle.from(teamsWindowTitles: ["JANE MARIE COOPER"]) == "Call with JANE MARIE COOPER")
        #expect(CallTitle.from(teamsWindowTitles: ["Juan de Dios Alonzo"]) == "Call with Juan de Dios Alonzo")
    }

    @Test func someoneAddedMidCallUpdatesTheTitle() {
        #expect(CallTitle.from(teamsWindowTitles: ["Sateesh Polina, Akhil Kumar Adepu"]) == "Call with Sateesh Polina and Akhil Kumar Adepu")
        #expect(CallTitle.from(teamsWindowTitles: ["A Bee, Cee Dee, Ee Ef"]) == "Call with A Bee, Cee Dee and Ee Ef")
        #expect(CallTitle.list(["A", "B", "C", "D", "E", "F"]) == "A, B, C and 3 others")
    }

    @Test func compactViewIsTheSameMeeting() {
        // As logged in a real call when the meeting window shrank to compact view.
        #expect(CallTitle.from(teamsWindowTitles: ["Meeting compact view | Acme - Daily Standup", "Acme - Daily Standup",
                                                   "Chat | Someone"]) == "Acme - Daily Standup")
        #expect(CallTitle.from(teamsWindowTitles: ["Meeting compact view | Acme - Daily Standup"]) == "Acme - Daily Standup")
    }

    @Test func titlesTeamsAlreadyPhrasedStayAsTheyAre() {
        #expect(CallTitle.from(teamsWindowTitles: ["Call with Jane Doe | Microsoft Teams"]) == "Call with Jane Doe")
        #expect(CallTitle.from(teamsWindowTitles: ["Meeting with Jane Doe"]) == "Meeting with Jane Doe")
    }
}
