import Foundation

/// A shape for the Notes: the prompt the Notes backend gets and the `##` sections it should write. Built in, or a
/// Markdown file in the Templates folder (frontmatter `name` and `sections`; the body is the prompt).
public struct NoteTemplate: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var prompt: String
    /// Asked for in this order after the prompt; empty when the prompt names its own sections (General).
    public var sections: [String]
    public var builtIn: Bool

    public init(id: String, name: String, prompt: String, sections: [String] = [], builtIn: Bool = false) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.sections = sections
        self.builtIn = builtIn
    }

    /// What the Notes step is given: the prompt, then the sections.
    public var systemPrompt: String {
        guard !sections.isEmpty else { return prompt }
        return prompt + "\n\nSections, in this order; leave out any that would be empty: "
            + sections.map { "`## \($0)`" }.joined(separator: ", ") + "."
    }

    /// `~/Library/Application Support/OpenOats/Templates`; beside a stand-in Meetings root (`OATS_MEETINGS_DIR`:
    /// demos, snapshots, UI tests) so demo runs never show the real templates.
    public static var folderURL: URL {
        if let root = ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"] {
            return URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent("Templates", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenOats/Templates", isDirectory: true)
    }

    /// The built-ins, then the user's templates by name. A file with a built-in's id is ignored.
    public static func all(in folder: URL = folderURL) -> [NoteTemplate] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let users = files.filter { $0.pathExtension == "md" }.compactMap { url -> NoteTemplate? in
            let id = url.deletingPathExtension().lastPathComponent
            guard !builtIns.contains(where: { $0.id == id }), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return NoteTemplate(markdown: text, id: id)
        }
        return builtIns + users.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func find(_ id: String?, in folder: URL = folderURL) -> NoteTemplate? {
        all(in: folder).first { $0.id == id }
    }

    /// A template file; nil when its body (the prompt) is empty. `name` defaults to the file name.
    public init?(markdown: String, id: String) {
        let lines = markdown.components(separatedBy: "\n")
        let fields = Frontmatter.fields(lines) ?? [:]
        let prompt = Frontmatter.body(markdown).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return nil }
        var sections = MeetingFileHeader.tags(fields["sections"])
        if fields["sections"] == "", let range = Frontmatter.fieldLines(lines),
           let start = lines[range].firstIndex(where: { $0.hasPrefix("sections:") }) {
            sections = lines[(start + 1)..<range.upperBound].map { $0.trimmingCharacters(in: .whitespaces) }
                .prefix { $0.hasPrefix("- ") }
                .map { MeetingFileHeader.unquote(String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces)) }
        }
        let name = fields["name"].map(MeetingFileHeader.unquote) ?? ""
        self.init(id: id, name: name.isEmpty ? id : name, prompt: prompt, sections: sections)
    }

    /// The template as a file `init(markdown:id:)` reads back.
    public var markdown: String {
        "---\nname: \(name)\n" + (sections.isEmpty ? "" : "sections:\n" + sections.map { "  - \($0)\n" }.joined()) + "---\n\n\(prompt)\n"
    }

    /// Copies a template into a new user file ("1:1 copy", `one-on-one-copy.md`) and returns it.
    @discardableResult
    public func duplicate(into folder: URL = folderURL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var copy = self
        copy.name = "\(name) copy"
        copy.builtIn = false
        var n = 1, url: URL
        repeat {
            url = folder.appendingPathComponent("\(id)-copy\(n == 1 ? "" : "-\(n)").md")
            n += 1
        } while FileManager.default.fileExists(atPath: url.path)
        try Data(copy.markdown.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    /// The rules every built-in but General shares (General is `NotesWriter.defaultPrompt` itself).
    static let rules = """
    About the transcript
    Each line is `[HH:MM:SS] Speaker: what was said`, written by speech recognition: read past misheard words and \
    never repeat a garbled phrase as a fact. You is the person who recorded it; Them is the other side of the call, \
    maybe several people; Speaker 1, Speaker 2 and so on are voices nobody identified, so don't guess who they are.

    Write in the language most of the conversation is in. Everything must come from what was said: add no advice or \
    conclusions nobody voiced, and when something is ambiguous, such as who owns a task, say so briefly.

    Action items are commitments only, one line each, in exactly this form:
    `- [ ] Task starting with a verb (HH:MM:SS) [owner:: Label] [due:: YYYY-MM-DD]`
    (HH:MM:SS) is when it was agreed. Leave out owner when it isn't clear and due when no date was set; work out \
    dates from the recording date given with the transcript.
    """

    static func builtIn(_ id: String, _ name: String, _ intro: String, _ sections: [String]) -> NoteTemplate {
        NoteTemplate(id: id, name: name, prompt: intro + "\n\n" + rules, sections: sections, builtIn: true)
    }

    public static let builtIns: [NoteTemplate] = [
        NoteTemplate(id: "general", name: "General", prompt: NotesWriter.defaultPrompt, builtIn: true),
        builtIn("detailed", "Detailed", """
        You turn a recorded conversation into long, thorough Markdown notes for the person who recorded it, for when \
        they need more than a summary. Walk through the discussion topic by topic, keeping the reasoning, numbers and \
        names that were said. After each key point put the time it was said as (mm:ss), or (h:mm:ss) past the first \
        hour, taken from the transcript line, so the reader can find it in the Transcript. List every decision, every \
        open question with who raised it, and every action item with its owner.
        """, ["Summary", "Discussion", "Decisions", "Open Questions", "Action Items"]),
        builtIn("one-on-one", "1:1", """
        You turn a recorded one-to-one conversation (a manager and a report, or two peers) into Markdown notes for the \
        person who recorded it. Capture how each person is doing, what they raised, the feedback given both ways and \
        what each agreed to do before the next 1:1.
        """, ["Summary", "Updates", "Feedback", "Action Items", "For next time"]),
        builtIn("customer-call", "Customer call", """
        You turn a recorded call with a customer or prospect into Markdown notes for the person who recorded it. \
        Capture who the customer is and what they need, the problems and objections they raised in their own words, \
        what was promised to them, and the agreed next steps.
        """, ["Summary", "Customer needs", "Pain points", "Objections", "Next steps", "Action Items"]),
        builtIn("stand-up", "Stand-up", """
        You turn a recorded stand-up into short Markdown notes for the person who recorded it. Go person by person: \
        what each did, what each will do next, and anything blocking them. Keep each line short.
        """, ["Updates", "Blockers", "Action Items"]),
        builtIn("interview", "Interview", """
        You turn a recorded interview into Markdown notes for the person who recorded it. Capture the questions \
        asked, the substance of each answer with short quotes where the wording matters, and any concerns or \
        strengths that came up. Don't score or judge the candidate beyond what was said.
        """, ["Summary", "Questions and answers", "Strengths", "Concerns", "Action Items"]),
        builtIn("voice-memo", "Voice memo", """
        You turn a Self-recording, someone thinking aloud or dictating, into Markdown notes for them. It is not a \
        meeting: don't mention attendees or agreements. Summarise the thinking, keep every idea worth keeping, and \
        list the to-dos as Action Items owned by You.
        """, ["Summary", "Ideas", "Action Items"]),
    ]
}

extension NotesWriter {
    public static func step(template: NoteTemplate, vocabulary: [String] = []) -> NotesStep {
        step(prompt: template.systemPrompt, vocabulary: vocabulary)
    }
}

extension Processing {
    /// Clears the Notes so the next run writes them again, with `template` (nil keeps the Meeting's own). Notes the
    /// user edited stay in the Meeting file; the new ones wait in `notes.json` until they choose (`hasNewNotes`).
    public static func prepareRegenerate(_ folder: MeetingFolder, template: String?) throws {
        try prepareNotes(folder)
        let edited = folder.readCheckpoint(editedNotes, as: String.self) != nil
        try folder.updateStatus {
            if let template { $0.template = template }
            $0.newNotes = edited ? true : nil
        }
    }

    /// Regenerated Notes are waiting beside the user's edited ones.
    public static func hasNewNotes(_ folder: MeetingFolder) -> Bool {
        (try? folder.readStatus().newNotes) == true && folder.readCheckpoint("notes", as: Notes.self) != nil
            && folder.readCheckpoint(editedNotes, as: String.self) != nil
    }

    /// "Use them": the regenerated Notes replace the user's in the Meeting file.
    public static func useNewNotes(_ folder: MeetingFolder) throws {
        guard let notes = folder.readCheckpoint("notes", as: Notes.self) else { return }
        try saveNotes(folder, notes.markdown)
        try? FileManager.default.removeItem(at: folder.checkpointURL(editedNotes))
        try folder.updateStatus { $0.newNotes = nil }
    }

    /// "Keep mine".
    public static func keepEditedNotes(_ folder: MeetingFolder) throws {
        try folder.updateStatus { $0.newNotes = nil }
    }
}
