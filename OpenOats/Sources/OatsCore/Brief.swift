import Foundation

/// F9: what the Brief me recipe gets before a calendar event. The past Meetings with the same people (or the same
/// title), their open action items, and the last one's Notes.
public enum Brief {
    public struct Context: Sendable, Equatable {
        /// The Meetings to put in scope, newest first; empty when there are none with these people.
        public var meetingIDs: [String]
        /// Plain text for the recipe's "More detail": who's coming, when you last met, open action items, last Notes.
        public var text: String
    }

    public static let recipeID = "brief-me"
    /// The heading a brief goes under at the top of the prep notes.
    public static let heading = "## Brief"
    /// At most this many past Meetings go in scope.
    static let limit = 8

    public static func context(for event: CalendarEvent, library: MeetingLibrary) -> Context {
        let attendees = event.attendees.map(nameWords).filter { !$0.isEmpty }
        let title = fold(event.title).trimmingCharacters(in: .whitespaces)
        var coming: [String] = []
        var picked: [(meeting: MeetingLibrary.Meeting, text: MeetingText)] = []
        for m in library.meetings() where m.startedAt < event.start && picked.count < limit {
            guard let markdown = library.text(of: m) else { continue }
            let people = m.participants.filter(PeopleIndex.isPerson).map(TeamsSnapshot.personName)
            let matched = people.filter { p in attendees.contains { sameName($0, nameWords(p)) } }
            guard !matched.isEmpty || (!title.isEmpty && fold(m.title).trimmingCharacters(in: .whitespaces) == title) else { continue }
            for p in matched where !coming.contains(p) { coming.append(p) }
            picked.append((m, MeetingText(markdown: markdown)))
        }
        // Attendees no past Meeting names, by their email or display name.
        let unmatched = event.attendees.filter { a in !coming.contains { sameName(nameWords(a), nameWords($0)) } }

        var out = ["Upcoming meeting: \(event.title), \(day(event.start))"]
        let everyone = coming + unmatched
        if !everyone.isEmpty { out.append("Who's coming: \(everyone.joined(separator: ", "))") }
        guard let last = picked.first else {
            out.append("No earlier Meetings with these people.")
            return Context(meetingIDs: [], text: out.joined(separator: "\n"))
        }
        out.append("Last met: \(day(last.meeting.startedAt)), \"\(last.meeting.title)\" (\(picked.count) earlier Meeting\(picked.count == 1 ? "" : "s") in scope)")
        let open = picked.flatMap { p in p.text.actionItems.map { "- [ ] \($0) (\(p.meeting.title), \(day(p.meeting.startedAt)))" } }
        if !open.isEmpty { out += ["", "Open action items:"] + open }
        if !last.text.notes.isEmpty { out += ["", "Notes from \"\(last.meeting.title)\":", last.text.notes] }
        return Context(meetingIDs: picked.map(\.meeting.id), text: out.joined(separator: "\n"))
    }

    /// The prep notes with `brief` on top under `## Brief`, ended by a `---` line. A brief already there (from the
    /// heading to its `---`) is replaced; everything below it is the user's and is kept as typed.
    public static func insert(_ brief: String, into notes: String) -> String {
        var mine = notes
        if mine.hasPrefix(heading + "\n"), let end = mine.range(of: "\n---\n") {
            mine = String(mine[end.upperBound...])
        }
        mine = mine.trimmingCharacters(in: .newlines)
        // A `---` inside the brief would end it early next time.
        let body = Citation.withoutLabels(brief).components(separatedBy: "\n").filter { $0.trimmingCharacters(in: .whitespaces) != "---" }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(heading)\n\n\(body)\n\n---\n" + (mine.isEmpty ? "" : "\n\(mine)\n")
    }

    // ponytail: names matched by first + last word only ("jane.cooper@example.com" ~ "Jane Cooper"). Initials or
    // nicknames in emails (jcooper@, jane@) don't match; learn an AttendeeMap from Teams rosters if that hurts.
    static func nameWords(_ attendee: String) -> [String] {
        var s = attendee.trimmingCharacters(in: .whitespaces)
        if let at = s.firstIndex(of: "@") { s = String(s[..<at]).replacingOccurrences(of: #"\+.*$"#, with: "", options: .regularExpression) }
        return fold(TeamsSnapshot.personName(s)).split(whereSeparator: { !$0.isLetter }).map(String.init)
    }

    static func sameName(_ a: [String], _ b: [String]) -> Bool {
        !a.isEmpty && a.first == b.first && a.last == b.last
    }

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    static func day(_ date: Date) -> String { date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year()) }
}

/// `about-me.md`: what the user wrote about themselves (role, priorities, projects, glossary). When it has text it is
/// added to every Ask prompt, so it goes only to the Notes backend the user chose.
public enum AboutMe {
    /// `~/Library/Application Support/OpenOats/about-me.md`; beside a stand-in Meetings root (`OATS_MEETINGS_DIR`).
    public static var url: URL {
        if let root = ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"] {
            return URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent("about-me.md")
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenOats/about-me.md")
    }

    /// The file's text without `<!-- … -->` comments; nil when it is missing or has nothing else.
    public static func text(at url: URL = url) -> String? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let text = raw.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// What goes after a system prompt: nothing without text.
    static func section(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        return "\n\nAbout the user, in their own words (context only; don't repeat it back):\n\(text)"
    }

    /// Creates the file with a commented starter when it is missing; returns its URL.
    @discardableResult
    public static func createIfMissing(at url: URL = url) throws -> URL {
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(starter.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    static let starter = """
    <!-- About you. BettrOats adds what you write below to every AI request (Ask, recipes, Brief me), sent only to
    the Notes backend you chose. Comments like this one are left out; an empty file turns it off.
    A few lines on: your role, your priorities, the projects you're on, and names or terms (a glossary), e.g.
    Role: engineering manager, identity team. Priority: the Keycloak migration by March. Realm: a Keycloak tenant. -->

    """
}
