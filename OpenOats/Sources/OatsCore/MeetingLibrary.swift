import Foundation

/// The Meetings as Claude sees them through `oats mcp`: what each one is, its Meeting file, and the live transcript of
/// one being recorded. Read-only.
public struct MeetingLibrary: Sendable {
    public struct Meeting: Sendable, Equatable {
        public var id: String
        public var title: String
        public var startedAt: Date
        public var duration: TimeInterval?
        public var state: MeetingStatus.State
        public var participants: [String]
        /// The folders the Meeting is in.
        public var folders: [String] = []
        /// The Meeting file (transcript and notes), once processed.
        public var file: URL?
    }

    public struct Hit: Sendable, Equatable {
        public var meeting: Meeting
        public var lines: [String]
    }

    public let store: MeetingStore

    public init(store: MeetingStore = MeetingStore()) { self.store = store }

    /// Newest first.
    public func meetings() -> [Meeting] {
        store.list().reversed().compactMap(meeting)
    }

    public func meeting(_ folder: MeetingFolder) -> Meeting? {
        guard let status = try? folder.readStatus() else { return nil }
        let file = status.meetingFile.map { URL(fileURLWithPath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let front = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(Self.frontMatter) ?? [:]
        return Meeting(
            id: folder.id,
            title: status.title ?? front["title"]?.first ?? "Meeting",
            startedAt: status.startedAt,
            duration: status.length,
            state: status.state,
            participants: front["participants"] ?? [], folders: status.folders ?? [],
            file: file
        )
    }

    /// A Meeting by id; "latest" is the newest.
    public func meeting(id: String) -> Meeting? {
        id == "latest" ? meetings().first : store.folder(id: id).flatMap(meeting)
    }

    public func text(of meeting: Meeting) -> String? {
        meeting.file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// Transcript lines containing every word of `query` (case- and accent-insensitive), newest Meetings first.
    public func search(_ query: String, limit: Int = 40) -> [Hit] {
        let words = query.split(whereSeparator: \.isWhitespace).map { String($0) }
        guard !words.isEmpty else { return [] }
        var hits: [Hit] = [], count = 0
        for meeting in meetings() where count < limit {
            guard let text = text(of: meeting) else { continue }
            let matchesTitle = words.allSatisfy { meeting.title.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            var lines = text.split(separator: "\n").map(String.init).filter { line in
                !line.hasPrefix("---") && words.allSatisfy { line.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
            if lines.isEmpty && !matchesTitle { continue }
            lines = Array(lines.prefix(limit - count))
            count += max(1, lines.count)
            hits.append(Hit(meeting: meeting, lines: lines))
        }
        return hits
    }

    /// The Meeting being recorded now and its live transcript so far (final lines only), if any.
    public func live() -> (meeting: Meeting, lines: [LiveLine])? {
        guard let folder = store.list().last(where: { (try? $0.readStatus().state) == .recording }),
              let meeting = meeting(folder) else { return nil }
        return (meeting, folder.readLiveLines().filter { $0.kind == .final })
    }

    /// The YAML front matter of a Meeting file, as key → values (a list, or one value).
    static func frontMatter(_ text: String) -> [String: [String]] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.first == "---" else { return [:] }
        var out: [String: [String]] = [:], key: String?
        for line in lines.dropFirst() {
            if line == "---" { break }
            if line.hasPrefix("  - "), let key {
                out[key, default: []].append(Self.unquote(String(line.dropFirst(4))))
            } else if let colon = line.firstIndex(of: ":") {
                let name = String(line[..<colon]), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                key = name
                out[name] = value.isEmpty ? [] : [Self.unquote(value)]
            }
        }
        return out
    }

    private static func unquote(_ s: String) -> String {
        s.count >= 2 && s.hasPrefix("\"") && s.hasSuffix("\"")
            ? String(s.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"") : s
    }
}
