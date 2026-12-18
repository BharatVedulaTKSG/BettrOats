import Foundation

public enum NotesError: LocalizedError {
    case empty
    public var errorDescription: String? {
        "The model returned empty notes. Thinking mode may be enabled on the server, or the token budget ran out before the notes were written."
    }
}

/// The Notes step: Vocabulary correction, then Notes from the notes prompt, in pieces when the Transcript exceeds the model's context.
public enum NotesWriter {
    public static let defaultPrompt = """
    You turn a recorded conversation into Markdown notes for the person who recorded it. They will act on these notes \
    later without re-reading the transcript, so accuracy matters more than polish: everything in the notes must come \
    from what was said.

    About the transcript
    Each line is `[HH:MM:SS] Speaker: what was said`, written by speech recognition, so expect misheard words, missing \
    punctuation and half sentences. Read past obvious recognition mistakes, and never repeat a garbled phrase as if it \
    were a fact. The speaker labels mean:
    - You: the person who recorded it.
    - A name, such as Jane Cooper: a participant identified from the call.
    - Speaker 1, Speaker 2 and so on: voices nobody identified. Keep these labels and don't guess who they are.
    - Them: the other side of the call, not split into voices; it may be several people.
    Refer to people by these labels, except Them: in sentences call them "the other side" (or by the role the call makes \
    clear, such as "the customer"), and keep the label Them for the owner field.

    What kind of recording it is
    - A meeting or call (two or more speakers): use the sections below.
    - A Self-recording (only You speaks): someone thinking aloud or dictating ideas and to-dos. It is not a meeting, so \
    don't mention attendees, a team or agreements. Summarise the thinking, list the to-dos as Action Items owned by You, \
    and put ideas worth keeping under `## Ideas`.
    - Very short, empty or mostly noise (a test, a few fragments, a call that never got going): write only `## Summary` \
    with one sentence saying what little there is. Don't pad it out.

    Language
    Write in the language most of the conversation is in. When English is mixed with an Indian language (Hindi or \
    Telugu, often written in English letters, as in Hinglish or Tinglish), write the notes in English and keep names, \
    terms and short quotes as they were spoken.

    Sections, in this order; leave out any that would be empty
    `## Summary`: one to three short paragraphs of prose, past tense, no bullets: what it was about, what was concluded, \
    and what was left open. Scale it to the conversation: two sentences are enough for a five-minute call.
    `## Action Items`: only commitments, where someone said they would do something or agreed when asked; not every \
    "we should". One line each, in exactly this form:
    `- [ ] Task starting with a verb (HH:MM:SS) [owner:: Label] [due:: YYYY-MM-DD]`
    - (HH:MM:SS) is the time of the line where it was agreed.
    - owner is the speaker label of whoever will do it, exactly as written in the transcript (You, Jane Cooper, \
    Speaker 2, Them). Leave the field out when that isn't clear.
    - due only when a date or day was set. Work out the date from the recording date given with the transcript ("by \
    Friday" means the first Friday after it). Leave the field out otherwise.
    - Nothing else on the line goes in square brackets.
    `## Decisions`: a flat list of what was agreed or settled, each ending with the time it was settled, e.g. \
    `- Ship on Thursday if the export fix lands by Wednesday (00:12:35)`. Only real decisions, not topics that came up.
    `## Ideas`: Self-recordings only; one line per idea worth keeping.
    `## Open Questions`: questions raised and not answered, and points that need follow-up, with who raised them when \
    that is known.

    Staying grounded
    Every decision, action item and question must be traceable to a moment in the transcript; quote a few words when \
    the exact wording matters. When something is ambiguous, such as who owns a task or whether a date was agreed, say \
    so briefly instead of choosing. Add no advice, background or conclusions that nobody voiced.
    """


    /// When the Meeting was recorded, so relative dates ("by Friday") can become due dates. Processing sets it.
    @TaskLocal public static var recordedAt: Date?

    /// "Recorded on Friday 11 December 2026 at 10:00." for the top of the request, or "" when unknown.
    static var recordedLine: String {
        guard let date = recordedAt else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEEE d MMMM yyyy 'at' HH:mm"
        return "Recorded on \(f.string(from: date)).\n\n"
    }

    /// The user's own notes, the outline to enhance; nil or blank writes Notes from the Transcript alone. Processing sets it.
    @TaskLocal public static var userNotes: String?

    /// `about-me.md` text and text read off the shared screen (`MeetingFolder.screenText`); nil adds nothing. Processing sets them.
    @TaskLocal public static var aboutMe: String?
    @TaskLocal public static var screenText: String?

    static let screenPrompt = "Text seen on the shared screen, by time in the recording (context only; the transcript wins where they differ):"

    static let enhancePrompt = "The user's own notes are below. Keep every point they wrote, in their order, as the outline. "
        + "Expand each from the transcript; add what they missed under the headings."

    /// Tokens kept free for the model's reply.
    static let replyTokens = 2_048

    public static func step(prompt: String = defaultPrompt, vocabulary: [String] = []) -> NotesStep {
        { turns, backend in
            let corrected = try await UsageLedger.$purpose.withValue(.vocabulary) { try await correctVocabulary(turns, vocabulary, backend) }
            var system = prompt + "\n\nStart your reply with one line `Title: <a specific title of at most eight words, no date>`, then the notes."
            if !vocabulary.isEmpty { system += " Spell these names and terms exactly: \(vocabulary.joined(separator: ", "))." }
            system += AboutMe.section(aboutMe)
            if let screen = screenText, !screen.isEmpty { system += "\n\n\(screenPrompt)\n\(screen)" }
            if let mine = userNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !mine.isEmpty {
                system += "\n\n\(enhancePrompt)\n\n\(mine)"
            }
            var notes = Notes(reply: try await write(corrected.plainText, transcript: true, system: system, backend))
            notes.markdown = omitEmptySections(notes.markdown)
            if notes.title == nil, notes.markdown.hasPrefix("# ") { // a model that headed its notes with the title
                let lines = notes.markdown.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                notes.title = String(lines[0].dropFirst(2)).trimmingCharacters(in: .whitespaces)
                notes.markdown = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
            guard !notes.markdown.isEmpty else { throw NotesError.empty }
            notes.turns = corrected == turns ? nil : corrected
            return notes
        }
    }

    /// Asks only for misheard-term replacements and applies them in code, so the Transcript otherwise stays verbatim.
    static func correctVocabulary(_ turns: [Turn], _ vocabulary: [String], _ backend: any NotesBackend) async throws -> [Turn] {
        guard !vocabulary.isEmpty, !turns.isEmpty else { return turns }
        let system = """
        You fix speech-recognition mistakes in names and terms. The Vocabulary is: \(vocabulary.joined(separator: ", ")).
        Find places in the transcript where a Vocabulary term was written wrongly: misspelled, merged, or heard as other \
        words that sound like it (often ordinary words, e.g. "cooper netties" for "Kubernetes"). \
        Reply with only a JSON array like [{"from": "exact wrong text as it appears", "to": "Vocabulary term"}], or [] if there \
        are none. "from" is only the misheard words, never the correct words around them. Never suggest any other change.
        """
        var replacements: [String: String] = [:]
        for piece in chunks(turns.plainText, maxChars: budget(system, backend)) {
            let reply = try await backend.complete(system: system, user: piece)
            guard let open = reply.firstIndex(of: "["), let close = reply.lastIndex(of: "]"), open < close,
                  let pairs = try? JSONDecoder().decode([[String: String]].self, from: Data(reply[open...close].utf8)) else { continue }
            for pair in pairs {
                guard let from = pair["from"]?.trimmingCharacters(in: .whitespaces), !from.isEmpty,
                      let term = vocabulary.first(where: { $0.caseInsensitiveCompare(pair["to"] ?? "") == .orderedSame }),
                      let misheard = misheard(from, as: term, in: piece), misheard != term else { continue }
                replacements[misheard] = term
            }
        }
        guard !replacements.isEmpty else { return turns }
        return turns.map { turn in
            var turn = turn
            for (from, to) in replacements.sorted(by: { $0.key.count > $1.key.count }) {
                let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: from) + "(?![\\p{L}\\p{N}])"
                turn.text = turn.text.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: to),
                                                           options: [.regularExpression, .caseInsensitive])
            }
            return turn
        }
    }

    /// The words to replace with `term`: `from` if it sounds like the term, else the run of words in or around it in
    /// `text` that sounds most like it (models often add or drop a neighbouring word: "array milk" for "an array").
    /// nil if nothing does, so a replacement can't swallow neighbouring words.
    static func misheard(_ from: String, as term: String, in text: String) -> String? {
        if similarity(from, term) >= 0.6 { return from }
        func words(_ s: String) -> [String] {
            s.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted).filter { !$0.isEmpty }
        }
        let all = words(text), target = words(from).map { $0.lowercased() }
        guard !target.isEmpty, all.count >= target.count else { return nil }
        var best: (span: String, score: Double)?
        for start in 0...(all.count - target.count) where all[start..<start + target.count].map({ $0.lowercased() }) == target {
            let end = start + target.count
            for lo in max(0, start - 1)..<end {
                for hi in max(lo, start) + 1...min(all.count, end + 1) {
                    let span = all[lo..<hi].joined(separator: " "), score = similarity(span, term)
                    if score >= 0.6, score > best?.score ?? 0 { best = (span, score) }
                }
            }
        }
        return best?.span
    }

    /// 1 for the same letters, 0 for nothing in common. Doubled letters count once and y counts as i, as they sound the same.
    static func similarity(_ a: String, _ b: String) -> Double {
        func letters(_ s: String) -> [Character] {
            s.lowercased().filter(\.isLetter).map { $0 == "y" ? "i" : $0 }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }
        let x = letters(a), y = letters(b)
        var row = Array(0...y.count)
        for i in 1...max(x.count, 1) where !x.isEmpty {
            var prev = row[0]; row[0] = i
            for j in 1...max(y.count, 1) where !y.isEmpty {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (x[i - 1] == y[j - 1] ? 0 : 1)); prev = cur
            }
        }
        return 1 - Double(row[y.count]) / Double(max(x.count, y.count, 1))
    }

    /// Summarises `text` in one call if it fits, else part by part and then combines the partial notes.
    static func write(_ text: String, transcript: Bool, system: String, _ backend: any NotesBackend, depth: Int = 0) async throws -> String {
        let what = transcript ? "the meeting transcript" : "notes from consecutive parts of one meeting"
        let pieces = depth < 3 ? chunks(text, maxChars: budget(system, backend)) : [text]
        guard pieces.count > 1 else {
            let ask = transcript ? "Write the meeting notes:" : "Combine them into one set of meeting notes, merging duplicates:"
            return try await backend.complete(system: system, user: "\(recordedLine)Here is \(what):\n\n\(text)\n\n\(ask)")
        }
        var parts: [String] = []
        for (i, piece) in pieces.enumerated() {
            let user = "\(recordedLine)Here is part \(i + 1) of \(pieces.count) of \(what):\n\n\(piece)\n\nWrite the meeting notes for this part:"
            parts.append(try await backend.complete(system: system, user: user))
        }
        return try await write(parts.joined(separator: "\n\n---\n\n"), transcript: false, system: system, backend, depth: depth + 1)
    }

    /// Characters of input per call, at ~4 characters per token.
    static func budget(_ system: String, _ backend: any NotesBackend) -> Int {
        max(1_000, backend.contextTokens - replyTokens - system.count / 4 - 100) * 4
    }

    /// Splits text at line breaks into pieces of at most `maxChars` (hard-splitting overlong lines).
    static func chunks(_ text: String, maxChars: Int) -> [String] {
        var pieces: [String] = [], current = ""
        for line in text.components(separatedBy: "\n") {
            var line = Substring(line)
            while line.count > maxChars {
                if !current.isEmpty { pieces.append(current); current = "" }
                pieces.append(String(line.prefix(maxChars)))
                line = line.dropFirst(maxChars)
            }
            if !current.isEmpty, current.count + line.count + 1 > maxChars { pieces.append(current); current = "" }
            current += current.isEmpty ? line : "\n" + line
        }
        return current.isEmpty ? pieces : pieces + [current]
    }

    /// Drops `##` sections with no content, or only "None" / "N/A".
    static func omitEmptySections(_ markdown: String) -> String {
        let sections = ("\n" + markdown).components(separatedBy: "\n## ")
        let kept = sections.prefix(1) + sections.dropFirst().filter { section in
            let body = section.split(separator: "\n", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            let bare = body.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-*•. \n\t"))
            return !["", "none", "n/a", "na", "nothing"].contains(bare)
        }
        return kept.joined(separator: "\n## ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
