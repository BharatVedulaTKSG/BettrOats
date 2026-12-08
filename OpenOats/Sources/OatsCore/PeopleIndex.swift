import Foundation

/// Everyone in your Meetings, for the sidebar's People section: the participants each Meeting file names, the voices
/// named in each Meeting, and the voices you've taught BettrOats. You, Them and numbered speakers are not people.
public enum PeopleIndex {
    public struct Person: Sendable, Equatable, Identifiable {
        public var id: String { name }
        public var name: String
        /// The Meetings with them (entry ids), in the order given (newest first for the window's list).
        public var meetings: [String]
        /// A remembered voice: recognised in later Meetings.
        public var remembered: Bool
    }

    /// People with the most Meetings first, then by name. Tagged names ("Jane Cooper (External)") count as the person.
    public static func build(_ entries: [MeetingEntry], voices: [String] = []) -> [Person] {
        var meetings: [String: [String]] = [:]
        var order: [String] = []
        func add(_ raw: String, _ id: String?) {
            guard isPerson(raw) else { return }
            let name = TeamsSnapshot.personName(raw)
            guard !name.isEmpty else { return }
            let key = order.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name
            if meetings[key] == nil { order.append(key); meetings[key] = [] }
            if let id, meetings[key]?.contains(id) == false { meetings[key]?.append(id) }
        }
        for entry in entries {
            for name in names(in: entry) { add(name, entry.id) }
        }
        for voice in voices { add(voice, nil) }
        let remembered = Set(voices.map { TeamsSnapshot.personName($0).lowercased() })
        return order.map { Person(name: $0, meetings: meetings[$0] ?? [], remembered: remembered.contains($0.lowercased())) }
            .sorted { a, b in
                a.meetings.count != b.meetings.count ? a.meetings.count > b.meetings.count
                    : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }

    /// The people a Meeting names: its file's participants and its named voices.
    public static func names(in entry: MeetingEntry) -> [String] {
        var names: [String] = []
        if let file = entry.meetingFile, let head = head(of: file) {
            names += MeetingLibrary.frontMatter(head)["participants"] ?? []
        }
        if let status = try? entry.folder?.readStatus() { names += (status.speakerNames ?? [:]).values.sorted() }
        return names
    }

    /// Not You, Them, a bare or numbered Speaker, or a Teams notice.
    public static func isPerson(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        return !n.isEmpty && !["You", "Them", "Speaker"].contains(n) && !SpeakerNaming.isNumbered(n) && !TeamsSnapshot.isNotice(n)
    }

    /// The frontmatter at the head of a Meeting file (its first 8 KB).
    static func head(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let text = String(decoding: (try? handle.read(upToCount: 8192)) ?? Data(), as: UTF8.self)
        guard text.hasPrefix("---"), let end = text.range(of: "\n---", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex)
        else { return nil }
        return String(text[..<end.upperBound])
    }
}
