import Foundation
import OatsCore
import Testing

/// Which upcoming meetings Up next lists.
@Suite struct UpNextTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let teams = URL(string: "https://teams.microsoft.com/l/meetup-join/abc")!

    func event(_ title: String, _ from: Int, _ to: Int, id: String = UUID().uuidString, link: URL? = nil,
               people: Int = 0) -> CalendarEvent {
        CalendarEvent(title: title, start: now + Double(from * 60), end: now + Double(to * 60), withOthers: true, id: id,
                      callLink: link, attendees: (0..<people).map { "p\($0)@example.com" })
    }

    @Test func soonestFirstUpToTheLimit() {
        let events = (1...6).reversed().map { event("Sync \($0)", $0 * 60, $0 * 60 + 30) }
        #expect(CalendarEvent.upNext(events, now: now).map(\.title) == ["Sync 1", "Sync 2", "Sync 3", "Sync 4"])
    }

    @Test func overOrLongStartedMeetingsLeave() {
        let events = [event("Over", -60, -1), event("Started long ago", -30, 30), event("Just started", -5, 25)]
        #expect(CalendarEvent.upNext(events, now: now).map(\.title) == ["Just started"])
    }

    @Test func theSameMeetingInTwoCalendarsIsOneRow() {
        let events = [event("Daily sync", 60, 90, id: "a"), event("Daily Sync ", 60, 90, id: "b", link: teams),
                      event("Daily sync", 120, 150, id: "c")]
        let rows = CalendarEvent.upNext(events, now: now)
        #expect(rows.map(\.id) == ["b", "c"])
    }

    @Test func aDuplicateKeepsTheCopyWithMorePeople() {
        let events = [event("Review", 60, 90, id: "a", people: 2), event("Review", 60, 90, id: "b", people: 6)]
        #expect(CalendarEvent.upNext(events, now: now).map(\.id) == ["b"])
    }

    @Test func duplicatesDontUseUpTheLimit() {
        let events = [event("A", 10, 20), event("A", 10, 20), event("B", 30, 40), event("C", 50, 60), event("D", 70, 80)]
        #expect(CalendarEvent.upNext(events, now: now).map(\.title) == ["A", "B", "C", "D"])
    }

    @Test func sameTitleAtAnotherTimeIsAnotherMeeting() {
        let events = [event("Standup", 60, 75), event("Standup", 61, 76)]
        #expect(CalendarEvent.upNext(events, now: now).count == 2)
    }

    @Test func callProviderNames() {
        #expect(CalendarEvent.callProvider(for: teams) == "Teams")
        #expect(CalendarEvent.callProvider(for: URL(string: "https://acme.zoom.us/j/1")!) == "Zoom")
        #expect(CalendarEvent.callProvider(for: URL(string: "https://meet.google.com/abc")!) == "Meet")
        #expect(CalendarEvent.callProvider(for: URL(string: "https://example.com/call")!) == nil)
    }
}
