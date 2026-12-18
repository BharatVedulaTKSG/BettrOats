import Foundation

/// A folder's texture: one of a small family, picked from its name so it is the same on every launch and Mac.
public enum OatTexture: Int, CaseIterable, Sendable {
    case grains, cells, beam, swell

    /// For a folder name, case ignored (folders match case-insensitively).
    public init(folder name: String) {
        // The high half: FNV's low bits mix poorly over short names.
        self = Self.allCases[Int((Self.hash(name) >> 32) % UInt64(Self.allCases.count))]
    }

    /// FNV-1a over the lowercased UTF-8: stable, unlike `hashValue`, which is seeded per process.
    public static func hash(_ name: String) -> UInt64 {
        name.lowercased().utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
}

/// This week's Meetings at a glance: how many, how long, open action items in their notes, who you met most.
/// Computed from the Meeting files alone; no model is asked.
public struct WeeklyHarvest: Sendable, Equatable {
    public var meetings: Int
    public var recorded: TimeInterval
    public var openActions: Int
    public var topPerson: String?

    public init(meetings: Int, recorded: TimeInterval, openActions: Int, topPerson: String?) {
        self.meetings = meetings
        self.recorded = recorded
        self.openActions = openActions
        self.topPerson = topPerson
    }

    /// Nil when there are no Meetings in the current calendar week (in `folder`, if given).
    public init?(library: MeetingLibrary, folder: String? = nil, now: Date = Date(), calendar: Calendar = .current) {
        var week = AIScope.thisWeek(now: now, calendar: calendar)
        week.folder = folder
        self.init(week.meetings(in: library), text: library.text(of:))
    }

    /// `meetings` already limited to the week; `text` reads a Meeting file.
    init?(_ meetings: [MeetingLibrary.Meeting], text: (MeetingLibrary.Meeting) -> String?) {
        guard !meetings.isEmpty else { return nil }
        var met: [String: Int] = [:]
        var actions = 0
        for m in meetings {
            actions += text(m).map { MeetingText(markdown: $0).actionItems.count } ?? 0
            for name in Set(m.participants.filter(PeopleIndex.isPerson).map(TeamsSnapshot.personName)) where !name.isEmpty {
                met[name, default: 0] += 1
            }
        }
        let top = met.max { a, b in a.value != b.value ? a.value < b.value : a.key.localizedCaseInsensitiveCompare(b.key) == .orderedDescending }
        self.init(meetings: meetings.count, recorded: meetings.compactMap(\.duration).reduce(0, +), openActions: actions, topPerson: top?.key)
    }
}
