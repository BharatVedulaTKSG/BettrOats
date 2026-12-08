import Foundation

/// A calendar event as the title lookup sees it. The app reads these from EventKit, leaving out all-day, cancelled
/// and declined events.
public struct CalendarEvent: Sendable, Equatable {
    public var title: String
    public var start: Date
    public var end: Date
    /// Other attendees or a call link: a meeting, not a personal block such as "Focus" or "Lunch".
    public var withOthers: Bool
    /// EventKit's identifier for this occurrence (`calendarItemExternalIdentifier` + start), to find it again.
    public var id: String
    /// The call link in the event's URL, location or notes (Teams, Zoom, Meet…), if any.
    public var callLink: URL?
    /// The other attendees' email addresses (not yours).
    public var attendees: [String]

    public init(title: String, start: Date, end: Date, withOthers: Bool, id: String = "", callLink: URL? = nil, attendees: [String] = []) {
        self.title = title
        self.start = start
        self.end = end
        self.withOthers = withOthers
        self.id = id
        self.callLink = callLink
        self.attendees = attendees
    }

    /// The call link in some event text: the first https URL on a known call host.
    public static func callLink(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        for match in detector?.matches(in: text, range: range) ?? [] {
            guard let url = match.url, url.scheme == "https", let host = url.host?.lowercased() else { continue }
            if callHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return url }
        }
        return nil
    }

    public static let callHosts = ["meet.google.com", "zoom.us", "teams.microsoft.com", "teams.live.com", "webex.com",
                                   "whereby.com", "around.co", "facetime.apple.com"]

    /// The call app a link opens in, for muting prompts per app (`CallApp.id`); nil for browser-only hosts.
    public static func callAppID(for link: URL) -> String? {
        let host = link.host?.lowercased() ?? ""
        if host.hasSuffix("teams.microsoft.com") || host.hasSuffix("teams.live.com") { return "com.microsoft.teams2" }
        if host.hasSuffix("zoom.us") { return "us.zoom.xos" }
        if host.hasSuffix("webex.com") { return "Cisco-Systems.Spark" }
        if host.hasSuffix("facetime.apple.com") { return "com.apple.FaceTime" }
        return nil
    }

    /// The title of the meeting a recording was part of: the event with others it overlaps most, the shorter one on a
    /// tie (a meeting inside an all-hands block). The overlap must be at least a quarter of the shorter of the two,
    /// so a recording that started in the last minutes of the previous meeting isn't named after it. nil when none.
    public static func title(for recording: DateInterval, in events: [CalendarEvent]) -> String? {
        match(for: recording, in: events).map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Events to prompt for now: with a call link, starting within `lead` seconds (or started under a minute ago),
    /// not prompted before, and not on a call app you muted. Soonest first.
    public static func dueForPrompt(_ events: [CalendarEvent], now: Date, lead: TimeInterval = 60, prompted: Set<String>,
                                    mutedApps: [String] = []) -> [CalendarEvent] {
        events.filter { event in
            guard let link = event.callLink, !prompted.contains(event.id), event.end > now else { return false }
            if let app = callAppID(for: link), mutedApps.contains(app) { return false }
            let until = event.start.timeIntervalSince(now)
            return until <= lead && until > -60
        }
        .sorted { $0.start < $1.start }
    }

    /// The event a recording was part of, by the same rule as `title(for:in:)`.
    public static func match(for recording: DateInterval, in events: [CalendarEvent]) -> CalendarEvent? {
        let candidates = events.compactMap { event -> (CalendarEvent, TimeInterval)? in
            let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard event.withOthers, !title.isEmpty, event.end > event.start else { return nil }
            let overlap = min(event.end, recording.end).timeIntervalSince(max(event.start, recording.start))
            let shorter = min(event.end.timeIntervalSince(event.start), recording.duration)
            guard overlap > 0, overlap >= shorter / 4 else { return nil }
            return (event, overlap)
        }
        return candidates.min { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            let (la, lb) = (a.0.end.timeIntervalSince(a.0.start), b.0.end.timeIntervalSince(b.0.start))
            return la != lb ? la < lb : a.0.start < b.0.start
        }?.0
    }
}

extension CalendarEvent {
    /// The meetings Up next lists, soonest first: not over, and started no more than 10 minutes ago. A meeting that
    /// sits in two calendars (an invite copied to a second account, a forwarded copy) is one row: the same title at
    /// the same time keeps the copy with a call link, then the one with more people.
    public static func upNext(_ events: [CalendarEvent], now: Date, limit: Int = 4) -> [CalendarEvent] {
        var rows: [CalendarEvent] = []
        var index: [String: Int] = [:]
        for event in events.sorted(by: { $0.start < $1.start }) where event.end > now && event.start > now - 600 {
            let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let key = "\(title)@\(Int(event.start.timeIntervalSince1970))"
            guard let i = index[key] else {
                index[key] = rows.count
                rows.append(event)
                continue
            }
            let kept = rows[i]
            let richer = kept.callLink == nil && event.callLink != nil
                || (kept.callLink == nil) == (event.callLink == nil) && event.attendees.count > kept.attendees.count
            if richer { rows[i] = event }
        }
        return Array(rows.prefix(limit))
    }

    /// The call app's name for a call link ("Teams", "Zoom"…), or nil for a link on another host.
    public static func callProvider(for link: URL) -> String? {
        let host = link.host?.lowercased() ?? ""
        let names: [(String, String)] = [("teams.microsoft.com", "Teams"), ("teams.live.com", "Teams"), ("zoom.us", "Zoom"),
                                         ("meet.google.com", "Meet"), ("webex.com", "Webex"), ("whereby.com", "Whereby"),
                                         ("around.co", "Around"), ("facetime.apple.com", "FaceTime")]
        return names.first { host == $0.0 || host.hasSuffix("." + $0.0) }?.1
    }
}
