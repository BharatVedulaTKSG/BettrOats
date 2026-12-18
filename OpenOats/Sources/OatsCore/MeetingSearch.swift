import Foundation

/// Search across Meetings without a model: every line of every Meeting file (title, Notes, Transcript) is scored
/// against the query's words, best first. The sidebar's search field, `oats mcp` and, later, Ask all use it.
public enum MeetingSearch {
    /// One Meeting file to search.
    public struct Document: Sendable {
        public var id: String
        public var title: String
        public var date: Date
        public var markdown: String

        public init(id: String, title: String, date: Date, markdown: String) {
            self.id = id
            self.title = title
            self.date = date
            self.markdown = markdown
        }
    }

    public struct Passage: Sendable, Equatable, Identifiable {
        public var meetingID: String
        public var meetingTitle: String
        public var date: Date
        /// The Transcript line's index; nil for the title or a line of the Notes.
        public var line: Int?
        /// `hh:mm:ss` of a Transcript line.
        public var time: String?
        public var speaker: String?
        public var text: String
        /// The Transcript lines around it (itself included) as `[hh:mm:ss] Speaker: text`; empty unless asked for.
        public var context: [String] = []
        public var score: Double

        public var id: String { "\(meetingID)#\(line.map(String.init) ?? text)" }
        public var seconds: TimeInterval? { time.flatMap(MeetingSearch.seconds) }
    }

    /// Lowercased words without accents: "Café-prices" → café → cafe, prices.
    public static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// "00:12:41" or "12:41" → seconds.
    public static func seconds(_ time: String) -> TimeInterval? {
        let parts = time.split(separator: ":").map { Int($0) }
        guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
        return TimeInterval(parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 })
    }

    /// The best-matching lines, best first (BM25 over words; a query word also matches the start of a longer word, so
    /// results appear while typing). `requireAll` keeps only lines with every query word; otherwise any word counts
    /// and lines with more of them rank higher. `context` adds that many Transcript lines either side.
    // ponytail: reads and scores every Meeting file per query, no index; cache the words per file if this gets slow.
    public static func passages(_ query: String, in documents: [Document], limit: Int = 40, context: Int = 0,
                                requireAll: Bool = true) -> [Passage] {
        let terms = Array(Set(words(query)))
        guard !terms.isEmpty, limit > 0 else { return [] }

        struct Line { var passage: Passage; var words: [String]; var boost: Double }
        var lines: [Line] = []
        var transcripts: [String: [String]] = [:]
        for doc in documents {
            let text = MeetingText(markdown: doc.markdown)
            func add(_ string: String, line: Int? = nil, time: String? = nil, speaker: String? = nil, boost: Double = 1) {
                let words = words(string)
                guard !words.isEmpty else { return }
                lines.append(Line(passage: Passage(meetingID: doc.id, meetingTitle: doc.title, date: doc.date, line: line, time: time,
                                                   speaker: speaker, text: string, score: 0), words: words, boost: boost))
            }
            add(doc.title, boost: 2)
            for note in MeetingText.plain(text.notes).components(separatedBy: "\n") { add(note.trimmingCharacters(in: .whitespaces)) }
            for (i, line) in text.lines.enumerated() { add(line.text, line: i, time: line.time, speaker: line.speaker) }
            if context > 0 { transcripts[doc.id] = text.transcriptText.components(separatedBy: "\n") }
        }
        guard !lines.isEmpty else { return [] }

        // How often each query word appears on each line, and on how many lines.
        let counts = lines.map { line in terms.map { term in line.words.filter { $0.hasPrefix(term) }.count } }
        let total = Double(lines.count)
        let average = Double(lines.reduce(0) { $0 + $1.words.count }) / total
        let idf = terms.indices.map { t -> Double in
            let n = Double(counts.filter { $0[t] > 0 }.count)
            return log(1 + (total - n + 0.5) / (n + 0.5))
        }
        var found: [Passage] = []
        for (i, line) in lines.enumerated() {
            let tf = counts[i]
            guard requireAll ? !tf.contains(0) : tf.contains(where: { $0 > 0 }) else { continue }
            let length = Double(line.words.count)
            var score = 0.0
            for t in terms.indices where tf[t] > 0 {
                let f = Double(tf[t])
                score += idf[t] * f * 2.2 / (f + 1.2 * (0.25 + 0.75 * length / average))
            }
            var passage = line.passage
            passage.score = score * line.boost
            found.append(passage)
        }
        found.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.date != b.date { return a.date > b.date }
            return (a.line ?? -1) < (b.line ?? -1)
        }
        return found.prefix(limit).map { passage in
            guard let i = passage.line, let transcript = transcripts[passage.meetingID], transcript.indices.contains(i) else { return passage }
            var passage = passage
            passage.context = Array(transcript[max(0, i - context)...min(transcript.count - 1, i + context)])
            return passage
        }
    }

    /// The passages grouped under their Meetings, the Meeting with the best passage first.
    public static func grouped(_ passages: [Passage]) -> [(meetingID: String, title: String, date: Date, passages: [Passage])] {
        var groups: [(meetingID: String, title: String, date: Date, passages: [Passage])] = []
        for passage in passages {
            if let i = groups.firstIndex(where: { $0.meetingID == passage.meetingID }) {
                groups[i].passages.append(passage)
            } else {
                groups.append((passage.meetingID, passage.meetingTitle, passage.date, [passage]))
            }
        }
        return groups
    }

    /// The Meeting files of the window's list, read from disk.
    public static func documents(_ entries: [MeetingEntry]) -> [Document] {
        entries.compactMap { entry in
            guard let file = entry.meetingFile, let markdown = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            return Document(id: entry.id, title: entry.title, date: entry.date, markdown: markdown)
        }
    }
}

extension MeetingLibrary {
    /// The Meetings on or after `since`, with `person` among the participants, in `folder`; nil skips a filter.
    public func meetings(since: Date? = nil, person: String? = nil, folder: String? = nil) -> [Meeting] {
        meetings().filter { m in
            if let since, m.startedAt < since { return false }
            if let person, !m.participants.contains(where: { $0.range(of: person, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) {
                return false
            }
            if let folder, !m.folders.contains(where: { $0.caseInsensitiveCompare(folder) == .orderedSame }) { return false }
            return true
        }
    }

    /// Scored passages across the Meetings that pass the filters.
    public func passages(_ query: String, since: Date? = nil, person: String? = nil, folder: String? = nil, limit: Int = 20,
                         context: Int = 2, requireAll: Bool = true) -> [MeetingSearch.Passage] {
        let documents = meetings(since: since, person: person, folder: folder).compactMap { m in
            text(of: m).map { MeetingSearch.Document(id: m.id, title: m.title, date: m.startedAt, markdown: $0) }
        }
        return MeetingSearch.passages(query, in: documents, limit: limit, context: context, requireAll: requireAll)
    }
}
