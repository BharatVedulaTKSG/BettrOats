import Foundation

/// A saved instruction run on Meetings through Ask ("/" in an Ask field). Built in, or a Markdown file in the Recipes
/// folder in the same shape as a template (frontmatter `name` and `output`; the body is the prompt), so it can be shared.
public struct Recipe: Sendable, Equatable, Identifiable {
    /// Where the answer goes: the conversation, the clipboard, or a new email (never sent).
    public enum Output: String, Sendable { case chat, clipboard, email }

    public var id: String
    public var name: String
    public var prompt: String
    public var output: Output
    public var builtIn: Bool

    public init(id: String, name: String, prompt: String, output: Output = .chat, builtIn: Bool = false) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.output = output
        self.builtIn = builtIn
    }

    /// What the model is asked: the prompt, then `extra` (typed text, or context a caller assembled) when there is any.
    public func instruction(extra: String = "") -> String {
        let extra = extra.trimmingCharacters(in: .whitespacesAndNewlines)
        return extra.isEmpty ? prompt : "\(prompt)\n\nMore detail:\n\(extra)"
    }

    /// `~/Library/Application Support/OpenOats/Recipes`; beside a stand-in Meetings root (`OATS_MEETINGS_DIR`).
    public static var folderURL: URL {
        if let root = ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"] {
            return URL(fileURLWithPath: root).deletingLastPathComponent().appendingPathComponent("Recipes", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenOats/Recipes", isDirectory: true)
    }

    /// The built-ins, then the user's recipes by name. A file with a built-in's id is ignored.
    public static func all(in folder: URL = folderURL) -> [Recipe] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let users = files.filter { $0.pathExtension == "md" }.compactMap { url -> Recipe? in
            let id = url.deletingPathExtension().lastPathComponent
            guard !builtIns.contains(where: { $0.id == id }), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return Recipe(markdown: text, id: id)
        }
        return builtIns + users.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func find(_ id: String?, in folder: URL = folderURL) -> Recipe? {
        all(in: folder).first { $0.id == id }
    }

    /// A recipe file; nil when its body (the prompt) is empty. `name` defaults to the file name, `output` to chat.
    public init?(markdown: String, id: String) {
        let fields = Frontmatter.fields(markdown.components(separatedBy: "\n")) ?? [:]
        let prompt = Frontmatter.body(markdown).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return nil }
        let name = fields["name"].map(MeetingFileHeader.unquote) ?? ""
        let output = fields["output"].map(MeetingFileHeader.unquote).flatMap(Output.init(rawValue:)) ?? .chat
        self.init(id: id, name: name.isEmpty ? id : name, prompt: prompt, output: output)
    }

    /// The recipe as a file `init(markdown:id:)` reads back.
    public var markdown: String {
        "---\nname: \(name)\n" + (output == .chat ? "" : "output: \(output.rawValue)\n") + "---\n\n\(prompt)\n"
    }

    /// Copies a recipe into a new user file ("Coach me copy", `coach-me-copy.md`) and returns it.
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

    /// The "/" picker's filter, when an Ask field's text is `/` and a query on one line; nil otherwise.
    public static func pickerQuery(_ text: String) -> String? {
        guard text.hasPrefix("/"), !text.contains("\n") else { return nil }
        return String(text.dropFirst())
    }

    /// Recipes whose name has every word of `query`, names starting with it first; all of them for an empty query.
    public static func matching(_ query: String, in recipes: [Recipe]) -> [Recipe] {
        let words = query.split(separator: " ").map(String.init)
        let hits = recipes.filter { r in words.allSatisfy { r.name.localizedCaseInsensitiveContains($0) } }
        let q = query.trimmingCharacters(in: .whitespaces)
        return hits.filter { $0.name.lowercased().hasPrefix(q.lowercased()) } + hits.filter { !$0.name.lowercased().hasPrefix(q.lowercased()) }
    }

    /// The Follow-up email recipe's answer as an email: a `Subject:` first line and the body after it, as plain text
    /// without citation labels. Without a subject line, "Follow-up: <title>" and the whole answer as the body.
    public static func email(from answer: String, title: String) -> (subject: String, body: String) {
        var lines = Citation.withoutLabels(answer).trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        var subject = "Follow-up: \(title)"
        let first = lines.first.map { MeetingText.plain($0).trimmingCharacters(in: .whitespaces) } ?? ""
        if first.lowercased().hasPrefix("subject:") {
            let s = first.dropFirst("subject:".count).trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { subject = s }
            lines.removeFirst()
        }
        return (subject, MeetingText.plain(lines.joined(separator: "\n")))
    }

    public static let followUpEmailID = "follow-up-email"

    public static let builtIns: [Recipe] = [
        Recipe(id: followUpEmailID, name: "Follow-up email", prompt: """
        Write a short follow-up email from the user to the other people in this meeting. Thank them, recap what was \
        decided, and list the next steps with who owns each. Plain text, no Markdown headings, friendly and concise. \
        Write the subject on the first line as `Subject: …`, then a blank line, then the body. Don't add citation labels.
        """, output: .email, builtIn: true),
        Recipe(id: "brief-me", name: "Brief me", prompt: """
        Brief me before I talk to these people again: who they are, what we discussed, what was decided, what is \
        still open, and what I promised. Short bullet points.
        """, builtIn: true),
        Recipe(id: "coach-me", name: "Coach me", prompt: """
        Coach me on how I did in this meeting: what went well, where I talked over people or missed a question, and \
        two or three concrete things to do differently next time. Point to the lines you mean.
        """, builtIn: true),
        Recipe(id: "write-prd", name: "Write a PRD", prompt: """
        Write a short product requirements document from this conversation: the problem, who has it, goals and \
        non-goals, requirements, open questions. Only what was said; mark gaps as open questions.
        """, builtIn: true),
        Recipe(id: "product-feedback", name: "Gather product feedback", prompt: """
        List the product feedback in this conversation: feature requests, complaints, praise and bugs, each with who \
        said it and their words where they matter. Group by theme.
        """, builtIn: true),
        Recipe(id: "next-steps", name: "What should I do next", prompt: """
        What should I do next? List my open commitments and the follow-ups I should make, most urgent first, with \
        any dates that were mentioned.
        """, builtIn: true),
    ]
}
