import Foundation

/// The prompt for a question about Meetings. Each Meeting in scope gets a label (`m1`, `m2`, … newest first) and each
/// Transcript line is written `[m1 00:12:41] Jane Cooper: …`, so the model can cite the line; `citations(in:)` reads
/// those labels back and keeps only the ones that are real lines. When everything in scope fits the backend's
/// context it is sent whole; otherwise the lines that best match the question (with 3 lines either side) and the
/// Notes of the best-matching Meetings, best first, until the budget is used. With `expansions` (Find by Meaning) the
/// search also uses those words and each match brings 1 line either side, so about twice as many matches fit.
public struct AIContext: Sendable {
    public var system: String
    public var user: String
    /// True when the Meetings didn't fit whole and lines were picked by search.
    public private(set) var retrieved = false
    private(set) var sources: [String: (meetingID: String, title: String, text: MeetingText)] = [:]

    public static let systemPrompt = """
    You answer questions about the user's meetings, using only the meeting material below: each meeting's notes and \
    its transcript, whole or in excerpts. "You" in a transcript is the user. Transcript lines start with a label such \
    as [m1 00:12:41]: meeting m1, 12 minutes 41 seconds in. Back each point with the label of the line it comes from, \
    written exactly like that, e.g. [m1 00:12:41]. Never make up a label. If the material doesn't answer the question, \
    say so in one sentence. Answer concisely in Markdown, in the language of the question.
    """

    /// Characters kept for the prompt's own wording around the material.
    static let overhead = 200

    public init(question: String, meetings: [(meeting: MeetingLibrary.Meeting, markdown: String)], history: [ChatTurn] = [],
                contextTokens: Int, aboutMe: String? = nil, expansions: [String]? = nil) {
        system = Self.systemPrompt + AboutMe.section(aboutMe)
        let texts = meetings.map { MeetingText(markdown: $0.markdown) }
        let conversation = history.map { "\($0.role == .user ? "User" : "Assistant"): \($0.text)" }.joined(separator: "\n\n")
        let room = (contextTokens - NotesWriter.replyTokens - 100) * 4 - system.count - question.count - conversation.count - Self.overhead

        func label(_ i: Int) -> String { "m\(i + 1)" }
        func header(_ i: Int) -> String {
            let m = meetings[i].meeting
            let with = m.participants.filter { $0 != "You" }
            return "## \(label(i)) · \(m.title) · \(m.startedAt.formatted(.iso8601.year().month().day()))"
                + (with.isEmpty ? "" : " · with \(with.joined(separator: ", "))")
        }
        func notes(_ i: Int) -> String { texts[i].notes.isEmpty ? "" : "Notes:\n\(texts[i].notes)" }
        func line(_ i: Int, _ j: Int) -> String {
            let l = texts[i].lines[j]
            return "[\(label(i)) \(l.time)] \(l.speaker.map { "\($0): " } ?? "")\(l.text)"
        }

        /// What goes in, per Meeting: its Notes or not, and which Transcript lines.
        var picked: [Int: (notes: Bool, lines: Set<Int>)] = [:]
        func render() -> String {
            picked.keys.sorted().map { i in
                var out = [header(i)]
                if picked[i]!.notes, !texts[i].notes.isEmpty { out.append(notes(i)) }
                let lines = picked[i]!.lines.sorted()
                if !lines.isEmpty {
                    out.append("Transcript:")
                    for (k, j) in lines.enumerated() {
                        if k > 0, j != lines[k - 1] + 1 { out.append("…") }
                        out.append(line(i, j))
                    }
                }
                return out.joined(separator: "\n")
            }.joined(separator: "\n\n")
        }

        for i in meetings.indices { picked[i] = (true, Set(texts[i].lines.indices)) }
        var material = render()
        if material.count > room {
            // Keyword retrieval (MeetingSearch, BM25) over the question's words plus any expansions, each word counted once.
            retrieved = true
            picked = [:]
            let around = expansions == nil ? 3 : 1
            let index = Dictionary(meetings.indices.map { (meetings[$0].meeting.id, $0) }, uniquingKeysWith: { a, _ in a })
            let passages = MeetingSearch.passages(([question] + (expansions ?? [])).joined(separator: " "), in: meetings.map {
                MeetingSearch.Document(id: $0.meeting.id, title: $0.meeting.title, date: $0.meeting.startedAt, markdown: $0.markdown)
            }, limit: 500, requireAll: false)
            // Matching lines first, then the Notes of every Meeting in order, while they fit.
            let wanted = passages.compactMap { p in index[p.meetingID].map { ($0, p.line) } } + meetings.indices.map { ($0, Int?.none) }
            var used = 0
            for (i, at) in wanted {
                let have = picked[i] ?? (false, [])
                var cost = picked[i] == nil ? header(i).count + 2 : 0
                var add = have
                if let at {
                    let window = Set(max(0, at - around)...min(texts[i].lines.count - 1, at + around)).subtracting(have.lines)
                    cost += window.reduce(0) { $0 + line(i, $1).count + 1 } + (have.lines.isEmpty ? 12 : 2)
                    add.lines.formUnion(window)
                } else {
                    guard !have.notes, !texts[i].notes.isEmpty else { continue }
                    cost += notes(i).count + 1
                    add.notes = true
                }
                guard used + cost <= room else { continue }
                used += cost
                picked[i] = add
            }
            material = render()
        }

        for i in picked.keys {
            sources[label(i)] = (meetings[i].meeting.id, meetings[i].meeting.title, texts[i])
        }
        var user = "Meetings:\n\n\(material)\n\n"
        if !conversation.isEmpty { user += "Conversation so far:\n\n\(conversation)\n\n" }
        user += "Question: \(question)"
        self.user = user
    }

    /// The `[m1 00:12:41]` labels in an answer that name a line of a Meeting that was sent, in order, without repeats.
    /// A label for another Meeting or a time with no line is dropped.
    public func citations(in answer: String) -> [Citation] {
        let pattern = try! Regex(#"(m\d+) ((?:\d{1,2}:)?\d{1,2}:\d{2})"#)
        var out: [Citation] = []
        for match in answer.matches(of: pattern) {
            guard let label = match.output[1].substring.map(String.init), let source = sources[label],
                  let time = match.output[2].substring.flatMap({ MeetingSearch.seconds(String($0)) }),
                  let line = source.text.lines.first(where: { MeetingSearch.seconds($0.time) == time }) else { continue }
            let citation = Citation(meetingID: source.meetingID, title: source.title, time: time, quote: line.text)
            if !out.contains(citation) { out.append(citation) }
        }
        return out
    }
}

/// `oats ask`: answers a question about Meetings with the Notes backend, streaming the answer as `AskLine`s.
public enum Ask {
    /// `request` nil means stdin wasn't a request; `backend` nil means the Notes backend is None. Both end in an error line.
    /// `aboutMe` (`AboutMe.text()`) goes after the system prompt when there is any. `findByMeaning` is the setting.
    public static func run(_ request: AIRequest?, library: MeetingLibrary, backend: (any NotesBackend)?,
                           recipes: URL = Recipe.folderURL, aboutMe: String? = nil, findByMeaning: Bool = false,
                           emit: @Sendable (AskLine) -> Void) async {
        do {
            guard let request else { throw AskError("oats ask reads a question as JSON on stdin.") }
            guard let backend else { throw AskError("No Notes backend is set. Choose one in Settings > AI.") }
            emit(AskLine(answer: try await answer(request, library: library, backend: backend, recipes: recipes, aboutMe: aboutMe,
                                                  findByMeaning: findByMeaning, emit: emit)))
        } catch {
            emit(AskLine(error: error.localizedDescription))
        }
    }

    static func answer(_ request: AIRequest, library: MeetingLibrary, backend: any NotesBackend, recipes: URL = Recipe.folderURL,
                       aboutMe: String? = nil, findByMeaning: Bool = false, emit: @Sendable (AskLine) -> Void) async throws -> AIAnswer {
        var question = request.question.trimmingCharacters(in: .whitespacesAndNewlines)
        // What the conversation keeps as the user's turn.
        var asked = question
        if let id = request.recipe {
            guard let recipe = Recipe.find(id, in: recipes) else { throw AskError("No recipe \(id).") }
            asked = question.isEmpty ? recipe.name : "\(recipe.name): \(question)"
            question = recipe.instruction(extra: question)
        }
        guard !question.isEmpty else { throw AskError("Ask a question.") }
        let chatURL = try request.chat.map { try library.store.chatURL($0, scope: request.scope) }
        let history = chatURL.map(ChatTurn.load) ?? []
        let meetings = request.scope.meetings(in: library).compactMap { m in library.text(of: m).map { (meeting: m, markdown: $0) } }
        guard !meetings.isEmpty else { throw AskError("No processed Meetings match.") }
        var context = AIContext(question: question, meetings: meetings, history: history, contextTokens: backend.contextTokens, aboutMe: aboutMe)
        if findByMeaning, context.retrieved {
            let terms = await expansions(for: question, backend: backend)
            if !terms.isEmpty {
                context = AIContext(question: question, meetings: meetings, history: history, contextTokens: backend.contextTokens,
                                    aboutMe: aboutMe, expansions: terms)
            }
        }

        emit(AskLine(meetings: context.sources.count))
        let started = Date()
        var text = ""
        for try await delta in UsageLedger.$purpose.withValue(.ask, operation: { backend.stream(system: context.system, user: context.user) }) {
            text += delta
            emit(AskLine(delta: delta))
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AskError("The model returned an empty answer.") }
        let answer = AIAnswer(text: text, citations: context.citations(in: text), model: backend.name, startedAt: started,
                              finishedAt: Date(), chat: request.chat)
        if let chatURL {
            try ChatTurn.save(history + [ChatTurn(role: .user, text: asked, at: started),
                                         ChatTurn(role: .assistant, text: text, citations: answer.citations, at: answer.finishedAt)], to: chatURL)
        }
        return answer
    }

    static let expansionPrompt = """
    List the words and short phrases a meeting transcript would use when talking about the user's question: synonyms, \
    related terms, and any product or people names in it. At most 12, one per line, nothing else.
    """

    /// Find by Meaning: one small call with the question alone (nothing from the Meetings) for more words to search with.
    /// A failed or unusable reply gives none, and Ask searches the question's words alone.
    static func expansions(for question: String, backend: any NotesBackend) async -> [String] {
        let reply = try? await UsageLedger.$purpose.withValue(.ask) { try await backend.complete(system: expansionPrompt, user: question) }
        return terms(in: reply ?? "")
    }

    /// The terms in a reply, one per line or comma: bullets, numbering and quotes dropped, lowercased, no repeats, none
    /// longer than 4 words, at most 12.
    static func terms(in reply: String) -> [String] {
        var out: [String] = []
        for piece in reply.split(whereSeparator: { $0 == "\n" || $0 == "," }) {
            let term = piece.replacing(/^\s*(\d+[.)]|[-*•])\s*/, with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`“”‘’.").union(.whitespaces)).lowercased()
            guard (1...4).contains(term.split(whereSeparator: \.isWhitespace).count), !out.contains(term) else { continue }
            out.append(term)
            if out.count == 12 { break }
        }
        return out
    }
}
