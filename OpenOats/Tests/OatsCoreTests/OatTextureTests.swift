import Foundation
@testable import OatsCore
import Testing

@Suite struct OatTextureTests {
    @Test func aFolderKeepsItsTextureAcrossLaunchesAndCase() {
        // Fixed values: FNV-1a is the same in every process, unlike `hashValue`.
        #expect(OatTexture.hash("") == 14_695_981_039_346_656_037)
        #expect(OatTexture.hash("a") == 0xaf63dc4c8601ec8c)
        #expect(OatTexture(folder: "Customers") == OatTexture(folder: "customers"))
        let picks = ["Customers", "Keycloak", "Hiring", "Q4 plans", "Ideas", "Memos", "Team", "Example"].map { OatTexture(folder: $0) }
        #expect(picks == [.cells, .cells, .beam, .grains, .swell, .swell, .swell, .swell])
        #expect(Set(picks).count == OatTexture.allCases.count)
    }

    @Test func weeklyHarvestCountsTheWeek() throws {
        typealias M = MeetingLibrary.Meeting
        let a = M(id: "a", title: "Keycloak cut-over", startedAt: Date(), duration: 1800, state: .done,
                  participants: ["You", "Jane Cooper", "Marcus Lee"])
        let b = M(id: "b", title: "Stand-up", startedAt: Date(), duration: 900, state: .done, participants: ["You", "Jane Cooper", "Speaker 2"])
        let c = M(id: "c", title: "Memo", startedAt: Date(), duration: nil, state: .processing, participants: [])
        let notes = ["a": "# A\n\n- [ ] Jane Cooper to send the rollback plan\n- [x] Done already\n\n## Transcript\n",
                     "b": "# B\n\n* [ ] Book the window\n\n## Transcript\n"]
        let harvest = try #require(WeeklyHarvest([a, b, c]) { notes[$0.id] })
        #expect(harvest == WeeklyHarvest(meetings: 3, recorded: 2700, openActions: 2, topPerson: "Jane Cooper"))
        #expect(WeeklyHarvest([]) { _ in nil } == nil)
        // A tie goes to the name first in the alphabet.
        let tie = M(id: "d", title: "1:1", startedAt: Date(), duration: 60, state: .done, participants: ["Marcus Lee", "Alex Morgan"])
        #expect(WeeklyHarvest([tie]) { _ in nil }?.topPerson == "Alex Morgan")
    }

    @Test func weeklyHarvestIsTheCurrentCalendarWeekOnly() throws {
        let ws = Workspace()
        defer { try? FileManager.default.removeItem(at: ws.root) }
        _ = try ws.recordedMeeting()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let library = MeetingLibrary(store: ws.store)
        #expect(WeeklyHarvest(library: library, now: Workspace.start.addingTimeInterval(3600), calendar: calendar)?.meetings == 1)
        #expect(WeeklyHarvest(library: library, now: Workspace.start.addingTimeInterval(14 * 86_400), calendar: calendar) == nil)
    }
}
