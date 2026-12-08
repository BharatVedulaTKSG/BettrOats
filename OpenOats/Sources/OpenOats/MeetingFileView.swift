import AppKit
import OatsCore
import SwiftUI

/// Reading a Meeting file: its blocks (frontmatter dropped), the transcript's turns, and the shared bits of how a
/// speaker is shown and renamed.
enum MeetingFileView {
    enum Marker: Hashable { case bullet, number(String), task(Bool) }
    enum Block: Hashable {
        case heading(Int, String), item(Int, Marker, String, [String]), quote(String), code(String), paragraph(String), rule
        case transcript, turn(String, String?, String, continued: Bool)
    }

    /// Renaming a speaker from their label: the names to offer, and what renaming does.
    struct SpeakerMenu {
        var names: [String]
        var rename: (_ from: String, _ to: String) -> Void
        /// Relabels only the lines from `time` until someone else speaks.
        var relabel: (_ time: String, _ from: String, _ to: String) -> Void
    }

    /// You in moss; everyone on the other side (Them, a name, Speaker N) in blue.
    static func color(_ speaker: String) -> Color {
        speaker == "You" ? Theme.accent : speaker == "Speaker" ? Theme.ink2 : Theme.them
    }

    /// "Who is Speaker 2?" with a text field; nil when cancelled or empty.
    @MainActor static func askName(for speaker: String, onlyHere: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = onlyHere ? "Who is speaking here?" : "Who is \(speaker)?"
        alert.informativeText = onlyHere ? "Only these lines are relabelled; the rest of \(speaker)'s lines stay."
            : "Every line of theirs in this Meeting is renamed, and their voice is remembered for next time."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// `00:05:23` → `05:23`; hours stay when there are any.
    static func shortTime(_ time: String) -> String { time.hasPrefix("00:") ? String(time.dropFirst(3)) : time }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    static func parse(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        var inTranscript = false
        var lastSpeaker: String?
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }
        for line in Frontmatter.body(markdown).components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                flush()
                if let c = code { blocks.append(.code(c.joined(separator: "\n"))); code = nil } else { code = [] }
            } else if code != nil {
                code?.append(line)
            } else if trimmed.isEmpty {
                flush()
            } else if inTranscript, let m = trimmed.wholeMatch(of: /\[(\d{2}:\d{2}:\d{2})\](?: \*\*(.+?):\*\*)? ?(.*)/) {
                flush()
                let speaker = m.2.map(String.init)
                blocks.append(.turn(String(m.1), speaker, String(m.3), continued: speaker != nil && speaker == lastSpeaker))
                lastSpeaker = speaker
            } else if let hashes = trimmed.firstIndex(where: { $0 != "#" }), hashes != trimmed.startIndex, trimmed[hashes] == " " {
                flush()
                let level = trimmed.distance(from: trimmed.startIndex, to: hashes), text = String(trimmed[hashes...].dropFirst())
                inTranscript = level == 2 && text == "Transcript"
                lastSpeaker = nil
                blocks.append(inTranscript ? .transcript : .heading(level, text))
            } else if trimmed == "---" || trimmed == "***" {
                flush()
                blocks.append(.rule)
            } else if let m = trimmed.wholeMatch(of: /(?:[-*+]|(\d+\.)) (?:\[([ xX])\] )?(.*)/) {
                flush()
                let depth = (line.count - line.drop { $0 == " " || $0 == "\t" }.count) / 2
                let marker: Marker = m.2.map { .task($0 != " ") } ?? m.1.map { .number(String($0)) } ?? .bullet
                // Dataview fields (`[owner:: You]`) become chips.
                var text = String(m.3), fields: [String] = []
                for f in text.matches(of: /\s*\[(\w+):: ([^\]]+)\]/).reversed() {
                    let date = (try? Date(String(f.2), strategy: .iso8601.year().month().day())).map { $0.formatted(.dateTime.day().month()) }
                    fields.insert(f.1 == "owner" ? String(f.2) : "\(f.1.capitalized) \(date ?? String(f.2))", at: 0)
                    text.removeSubrange(f.range)
                }
                blocks.append(.item(depth, marker, text, fields))
            } else if trimmed.hasPrefix(">") {
                flush()
                blocks.append(.quote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else {
                paragraph.append(trimmed)
            }
        }
        flush()
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        return blocks
    }
}
