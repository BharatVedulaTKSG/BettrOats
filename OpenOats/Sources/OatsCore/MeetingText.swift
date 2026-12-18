import Foundation

/// Plain-text views of a Meeting file for copying and sharing: its notes, its transcript, a clean version to paste
/// into a Teams chat, its action items, and a follow-up email. No model is involved; everything comes from the file.
public struct MeetingText: Sendable {
    public var title: String
    public var date: Date?
    /// The people in the frontmatter, without You.
    public var participants: [String]
    /// The Markdown between the title and `## Transcript`.
    public var notes: String
    /// `(hh:mm:ss, speaker, text)` for each transcript line.
    public var lines: [(time: String, speaker: String?, text: String)]

    public init(markdown: String) {
        let front = MeetingLibrary.frontMatter(markdown)
        let body = Frontmatter.body(markdown).components(separatedBy: "\n")
        title = front["title"]?.first ?? body.first { $0.hasPrefix("# ") }.map { String($0.dropFirst(2)) } ?? "Meeting"
        date = front["date"]?.first.flatMap { ISO8601DateFormatter().date(from: $0) }
        participants = (front["participants"] ?? []).filter { $0 != "You" }
        notes = Processing.notes(ofMeetingFile: markdown)
        var lines: [(String, String?, String)] = []
        var inTranscript = false
        for line in body {
            if line == "## Transcript" { inTranscript = true; continue }
            guard inTranscript, let parsed = Self.parseLine(line) else { continue }
            lines.append(parsed)
        }
        self.lines = lines
    }

    /// `[00:01:02] **Jane Cooper:** text` → ("00:01:02", "Jane Cooper", "text").
    public static func parseLine(_ line: String) -> (time: String, speaker: String?, text: String)? {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
        let time = String(line[line.index(after: line.startIndex)..<close])
        guard time.count == 8, time.filter({ $0 == ":" }).count == 2 else { return nil }
        var rest = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        var speaker: String?
        if rest.hasPrefix("**"), let end = rest.range(of: ":**") {
            speaker = String(rest[rest.index(rest.startIndex, offsetBy: 2)..<end.lowerBound])
            rest = rest[end.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        return (time, speaker, rest)
    }

    // MARK: Copy

    /// The notes as written (Markdown).
    public var notesMarkdown: String { notes }

    /// `[00:00:04] You: text`, one line each.
    public var transcriptText: String {
        lines.map { "[\($0.time)] \($0.speaker.map { "\($0): " } ?? "")\($0.text)" }.joined(separator: "\n")
    }

    /// Unchecked tasks (`- [ ] …`, `* [ ] …`) in the notes, without the box.
    public var actionItems: [String] { Self.actionItems(in: notes) }

    /// Unchecked tasks in some notes.
    public static func actionItems(in notes: String) -> [String] {
        tasks(notes).compactMap { $0.done ? nil : $0.text }
    }

    /// Ticked (`[x]` or `[X]`) and all tasks in some notes.
    public struct Tasks: Sendable, Equatable {
        public var done: Int
        public var total: Int
        public init(done: Int, total: Int) { self.done = done; self.total = total }
    }

    public static func taskCount(in notes: String) -> Tasks {
        let all = tasks(notes)
        return Tasks(done: all.filter(\.done).count, total: all.count)
    }

    /// `- [ ] …`, `* [x] …`, `+ [X] …` lines: ticked or not, and the text without the box.
    private static func tasks(_ notes: String) -> [(done: Bool, text: String)] {
        notes.components(separatedBy: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            for bullet in ["- ", "* ", "+ "] {
                for (box, done) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where t.hasPrefix(bullet + box) {
                    let item = plainInline(String(t.dropFirst(6))).trimmingCharacters(in: .whitespaces)
                    return item.isEmpty ? nil : (done, item)
                }
            }
            return nil
        }
    }

    /// The action items as a list to paste anywhere.
    public var actionItemsText: String { actionItems.map { "☐ \($0)" }.joined(separator: "\n") }

    /// A clean version for a Teams chat: the title, when and with whom, then the notes as plain text (headings on their
    /// own lines, bullets as •, tasks as ☐/☑, no Markdown marks). Without notes, the transcript instead.
    public var teamsText: String {
        var out = [title]
        var meta: [String] = []
        if let date { meta.append(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())) }
        if !participants.isEmpty { meta.append("with " + Self.list(participants)) }
        if !meta.isEmpty { out.append(meta.joined(separator: " · ")) }
        out.append("")
        if notes.isEmpty {
            out.append(lines.map { "\($0.speaker.map { "\($0): " } ?? "")\($0.text)" }.joined(separator: "\n"))
        } else {
            out.append(Self.plain(notes))
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A follow-up email to the people in the meeting: a subject and a plain-text body with the notes and action
    /// items. Only drafted: the app opens it in a compose window, never sends it.
    public func followUpEmail(sender: String? = nil) -> (subject: String, body: String) {
        var body = ["Hi \(participants.isEmpty ? "all" : Self.list(participants.map { $0.split(separator: " ").first.map(String.init) ?? $0 })),",
                    "", "Thanks for your time today. Here's a recap of \(title)."]
        let summary = Self.plain(Self.removingTasks(notes)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty { body += ["", summary] }
        if !actionItems.isEmpty { body += ["", "Next steps:"] + actionItems.map { "• \($0)" } }
        body += ["", "Best,"]
        if let sender, !sender.isEmpty { body.append(sender) }
        return ("Follow-up: \(title)", body.joined(separator: "\n"))
    }

    // MARK: Plain text

    /// Markdown → plain text, line by line.
    public static func plain(_ markdown: String) -> String {
        var out: [String] = []
        for raw in markdown.components(separatedBy: "\n") {
            let indent = raw.prefix { $0 == " " }.count / 2
            let pad = String(repeating: "  ", count: indent)
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                line = String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !out.isEmpty, out.last?.isEmpty == false { out.append("") }
                out.append(plainInline(line))
                continue
            }
            for (mark, symbol) in [("- [ ] ", "☐ "), ("* [ ] ", "☐ "), ("- [x] ", "☑ "), ("- [X] ", "☑ "), ("* [x] ", "☑ "),
                                   ("- ", "• "), ("* ", "• "), ("+ ", "• ")] where line.hasPrefix(mark) {
                line = symbol + line.dropFirst(mark.count)
                break
            }
            if line.hasPrefix("> ") { line = String(line.dropFirst(2)) }
            if line == "---" || line == "***" { line = "" }
            out.append(pad + plainInline(line))
        }
        // No runs of blank lines.
        var tidy: [String] = []
        for line in out where !(line.isEmpty && (tidy.last?.isEmpty ?? true)) { tidy.append(line) }
        return tidy.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strips inline Markdown: `**bold**`, `_em_`, `` `code` ``, `[text](url)` → `text (url)`.
    public static func plainInline(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\(([^)]+)\)"#, with: "$1 ($2)", options: .regularExpression)
        for mark in ["**", "__", "`"] { s = s.replacingOccurrences(of: mark, with: "") }
        s = s.replacingOccurrences(of: #"(?<![\w*])[*_]([^*_]+)[*_](?![\w*])"#, with: "$1", options: .regularExpression)
        return s
    }

    static func removingTasks(_ notes: String) -> String {
        notes.components(separatedBy: "\n").filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !["- [ ] ", "* [ ] ", "+ [ ] "].contains { t.hasPrefix($0) }
        }.joined(separator: "\n")
    }

    /// "A", "A and B", "A, B and C".
    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
