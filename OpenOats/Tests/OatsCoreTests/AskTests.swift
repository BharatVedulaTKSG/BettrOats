import Foundation
@testable import OatsCore
import Testing

/// Answers in pieces and keeps the prompts it was given.
struct StreamingNotes: NotesBackend {
    var name = "streaming-notes"
    var contextTokens = 100_000
    var pieces: [String]
    let prompts = Log<String>()

    func complete(system: String, user: String) async throws -> String { pieces.joined() }

    func stream(system: String, user: String) -> AsyncThrowingStream<String, Error> {
        prompts.add(user)
        return AsyncThrowingStream { c in
            for piece in pieces { c.yield(piece) }
            c.finish()
        }
    }
}

/// Seam: the app writes an `AIRequest` to `oats ask` and reads JSON lines back; the prompt is built from Meeting files.
@Suite final class AskTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    var library: MeetingLibrary { MeetingLibrary(store: ws.store) }

    /// A processed Meeting with a Meeting file.
    @discardableResult
    func meeting(_ title: String, day: Double = 0, participants: [String] = ["You"], folders: [String]? = nil, notes: String = "",
                 _ transcript: [String]) throws -> MeetingFolder {
        let folder = try ws.store.create(startedAt: Workspace.start.addingTimeInterval(day * 86_400), language: "en")
        try FileManager.default.createDirectory(at: ws.notesFolder, withIntermediateDirectories: true)
        let file = ws.notesFolder.appendingPathComponent("\(folder.id).md")
        let text = "---\nschema: openoats/v1\ntitle: \"\(title)\"\nparticipants:\n" + participants.map { "  - \($0)\n" }.joined()
            + "---\n\n# \(title)\n\n\(notes)\n\n## Transcript\n\n" + transcript.joined(separator: "\n\n") + "\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        try folder.updateStatus {
            $0.state = .done
            $0.title = title
            $0.meetingFile = file.path
            $0.folders = folders
        }
        return folder
    }

    func pair() throws -> (standUp: MeetingFolder, pricing: MeetingFolder) {
        let standUp = try meeting("Stand-up", participants: ["You", "Marcus Lee"], [
            "[00:00:05] **Marcus Lee:** The Keycloak upgrade is done.",
        ])
        let pricing = try meeting("Pricing review", day: 1, participants: ["You", "Jane Cooper"], notes: "## Decisions\n\n- New tiers", [
            "[00:00:03] **You:** Morning everyone.",
            "[00:12:41] **Jane Cooper:** The pricing tiers are wrong.",
            "[00:12:50] **You:** I'll redo the tiers this week.",
        ])
        return (standUp, pricing)
    }

    func context(_ question: String, _ scope: AIScope = .all, contextTokens: Int = 100_000) -> AIContext {
        let meetings = scope.meetings(in: library).compactMap { m in library.text(of: m).map { (meeting: m, markdown: $0) } }
        return AIContext(question: question, meetings: meetings, contextTokens: contextTokens)
    }

    @Test func labelsEveryLineWithItsMeetingAndTime() throws {
        try pair()
        let prompt = context("What did Jane Cooper ask for?").user
        #expect(prompt.contains("## m1 · Pricing review · 2025-11-17 · with Jane Cooper"))
        #expect(prompt.contains("Notes:\n## Decisions\n\n- New tiers"))
        #expect(prompt.contains("[m1 00:12:41] Jane Cooper: The pricing tiers are wrong.\n[m1 00:12:50] You: I'll redo the tiers this week."))
        #expect(prompt.contains("## m2 · Stand-up · 2025-11-16 · with Marcus Lee"))
        #expect(prompt.contains("[m2 00:00:05] Marcus Lee: The Keycloak upgrade is done."))
        #expect(prompt.hasSuffix("Question: What did Jane Cooper ask for?"))
    }

    @Test func keepsCitationsOfRealLinesOnly() throws {
        let (_, pricing) = try pair()
        let answer = """
        Jane wants new tiers [m1 00:12:41], as she said [m1 00:12:41]. You agreed [m1 12:50]. Marcus finished Keycloak \
        [m2 00:00:05]. Made up: [m7 00:00:05], [m1 00:59:59], [m1 nonsense].
        """
        let citations = context("tiers?").citations(in: answer)
        #expect(citations.map(\.time) == [761, 770, 5])
        #expect(citations[0] == Citation(meetingID: pricing.id, title: "Pricing review", time: 761, quote: "The pricing tiers are wrong."))
        #expect(citations[2].title == "Stand-up")
        // A Meeting out of scope can't be cited, even with a real time.
        #expect(context("tiers?", .meeting(pricing.id)).citations(in: "[m1 00:12:41] [m2 00:00:05]").count == 1)
    }

    @Test func fitsTheContextByRetrievingTheMatchingLines() throws {
        var lines = (0..<2_000).map { String(format: "[%02d:%02d:%02d] **You:** Filler about the weather and the weekend number %d.", $0 / 3600, $0 / 60 % 60, $0 % 60, $0) }
        lines[1_500] = "[00:25:00] **Jane Cooper:** We should move sign-in to Keycloak."
        let folder = try meeting("Long call", participants: ["You", "Jane Cooper"], notes: "## Summary\n\n- A long call", lines)
        let small = context("What about Keycloak?", .meeting(folder.id), contextTokens: 4_000)
        #expect((small.system.count + small.user.count) / 4 <= 4_000 - NotesWriter.replyTokens)
        #expect(small.user.contains("[m1 00:25:00] Jane Cooper: We should move sign-in to Keycloak."))
        #expect(small.user.contains("number 1497.") && small.user.contains("number 1503."))
        #expect(small.user.contains("…"))
        #expect(small.citations(in: "[m1 00:25:00]").first?.quote == "We should move sign-in to Keycloak.")
        // With room, the whole Meeting goes in.
        #expect(context("What about Keycloak?", .meeting(folder.id)).user.contains("number 0.\n[m1 00:00:01]"))
    }

    @Test func scopesFilterTheMeetings() throws {
        let a = try meeting("Pricing review", participants: ["You", "Jane Cooper"], folders: ["Customers"], ["[00:00:01] **You:** One."])
        let b = try meeting("Stand-up", day: 2, participants: ["You", "Marcus Lee"], ["[00:00:01] **You:** Two."])
        let c = try meeting("Keycloak demo", day: 4, participants: ["You", "Jane Cooper", "Alex Morgan"], folders: ["customers"],
                            ["[00:00:01] **You:** Three."])
        func ids(_ scope: AIScope) -> [String] { scope.meetings(in: library).map(\.id) }
        #expect(ids(.all) == [c.id, b.id, a.id])
        #expect(ids(.meeting(b.id)) == [b.id])
        #expect(ids(AIScope(meetingIDs: [a.id, c.id])) == [c.id, a.id])
        #expect(ids(AIScope(person: "jane cooper")) == [c.id, a.id])
        #expect(ids(AIScope(folder: "Customers")) == [c.id, a.id])
        #expect(ids(AIScope(since: Workspace.start.addingTimeInterval(86_400), until: Workspace.start.addingTimeInterval(3 * 86_400))) == [b.id])
        #expect(ids(AIScope(person: "Alex Morgan", folder: "Customers")) == [c.id])
        #expect(AIScope.meeting(a.id).meetingID == a.id && AIScope(meetingIDs: [a.id], person: "Jane").meetingID == nil)
    }

    @Test func streamsJSONLinesAndSavesTheConversation() async throws {
        let (_, pricing) = try pair()
        let backend = StreamingNotes(pieces: ["Jane wants ", "new tiers [m1 00:12:41]."])
        let out = Log<String>()
        let chat = ChatTurn.newChatID(Workspace.start)
        let request = try #require(AIRequest(json: AIRequest(question: "What did Jane want?", scope: .meeting(pricing.id), chat: chat).json))
        await Ask.run(request, library: library, backend: backend) { out.add($0.json) }

        let lines = out.items.compactMap(AskLine.init(json:))
        #expect(out.items.allSatisfy { !$0.contains("\n") })
        #expect(lines.map(\.delta) == [nil, "Jane wants ", "new tiers [m1 00:12:41].", nil])
        #expect(lines.first?.meetings == 1)
        let answer = try #require(lines.last?.answer)
        #expect(answer.text == "Jane wants new tiers [m1 00:12:41].")
        #expect(answer.citations.map(\.quote) == ["The pricing tiers are wrong."])
        #expect(answer.model == "streaming-notes" && answer.chat == chat)

        let file = pricing.url.appendingPathComponent("chat/\(chat).json")
        #expect(ChatTurn.load(file).map(\.role) == [.user, .assistant])
        #expect(ChatTurn.load(file)[1].citations == answer.citations)

        // A follow-up carries the conversation so far and adds to the same file.
        await Ask.run(AIRequest(question: "And when?", scope: .meeting(pricing.id), chat: chat), library: library, backend: backend) { _ in }
        #expect(backend.prompts.items[1].contains("Conversation so far:\n\nUser: What did Jane want?\n\nAssistant: Jane wants new tiers"))
        #expect(ChatTurn.load(file).map(\.text) == ["What did Jane want?", answer.text, "And when?", answer.text])

        // Across Meetings, it goes in `.chats/` beside the Meeting folders, which the store doesn't list.
        await Ask.run(AIRequest(question: "Who said what?", scope: .all, chat: "across"), library: library, backend: backend) { _ in }
        #expect(ChatTurn.load(ws.store.root.appendingPathComponent(".chats/across.json")).count == 2)
        #expect(ws.store.list().count == 2)
        // Without a chat name nothing is saved.
        await Ask.run(AIRequest(question: "Anything else?", scope: .all), library: library, backend: backend) { _ in }
        #expect(try FileManager.default.contentsOfDirectory(atPath: ws.store.root.appendingPathComponent(".chats").path) == ["across.json"])
    }

    @Test func failuresAreOneErrorLine() async throws {
        let (_, pricing) = try pair()
        func run(_ request: AIRequest?, _ backend: (any NotesBackend)? = FakeNotes(reply: "Fine.")) async -> [AskLine] {
            let out = Log<AskLine>()
            await Ask.run(request, library: library, backend: backend) { out.add($0) }
            return out.items
        }
        let ask = AIRequest(question: "Why?", scope: .all)
        #expect(await run(AIRequest(json: "not json")) == [AskLine(error: "oats ask reads a question as JSON on stdin.")])
        #expect(await run(ask, nil) == [AskLine(error: "No Notes backend is set. Choose one in Settings > AI.")])
        #expect(await run(ask, FakeNotes(reply: nil)) == [AskLine(meetings: 2), AskLine(error: "service unavailable")])
        #expect(await run(AIRequest(question: "Why?", scope: .meeting(pricing.id), chat: "../../escape")) == [AskLine(error: "Bad conversation name.")])
        #expect(await run(AIRequest(question: "Why?", scope: AIScope(person: "Nobody"))) == [AskLine(error: "No processed Meetings match.")])
        #expect(await run(AIRequest(question: "  ", scope: .all)) == [AskLine(error: "Ask a question.")])
        #expect(await run(ask).last?.answer?.text == "Fine.")
    }

    @Test func aRealBackendAnswersThroughTheDefaultStream() async throws {
        let (_, pricing) = try pair()
        let stub = StubHTTP { _, _ in (200, [:], Data(#"{"choices":[{"message":{"content":"Redo the tiers [m1 00:12:50]."}}]}"#.utf8)) }
        let backend = OpenAICompatibleNotes(BackendSetup(type: .openAICompatible, address: stub.base, model: "test", apiKey: "sk-test",
                                                         contextTokens: 32_000), session: stub.session)
        let out = Log<AskLine>()
        await Ask.run(AIRequest(question: "What will I do?", scope: .meeting(pricing.id)), library: library, backend: backend) { out.add($0) }
        #expect(out.items.map(\.delta) == [nil, "Redo the tiers [m1 00:12:50].", nil])
        #expect(out.items.last?.answer?.citations.first?.quote == "I'll redo the tiers this week.")
        let body = String(decoding: try #require(stub.requests.first?.httpBody), as: UTF8.self)
        #expect(body.contains("[m1 00:12:41] Jane Cooper: The pricing tiers are wrong."))
    }
}

/// Seam: what the Ask pane shows, from a Meeting's people and its `chat/` folder.
extension AskTests {
    @Test func suggestsAQuestionAboutTheFirstPersonWhoIsntYou() {
        #expect(AIRequest.suggestions(people: ["You", "Speaker 2", "Jane Cooper (External)", "Marcus Lee"]).last == "What did Jane Cooper commit to?")
        #expect(AIRequest.suggestions(people: ["You", "Them"]) == ["Summarize the decisions", "What questions were left open?", "What are the next steps?"])
    }

    @Test func listsAMeetingsChatsNewestFirst() throws {
        let (_, pricing) = try pair()
        #expect(pricing.chats().isEmpty)
        let older = ChatTurn.newChatID(Workspace.start), newer = ChatTurn.newChatID(Workspace.start.addingTimeInterval(3600))
        for id in [older, newer] {
            try ChatTurn.save([ChatTurn(role: .user, text: id)], to: ws.store.chatURL(id, scope: .meeting(pricing.id)))
        }
        try Data().write(to: pricing.url.appendingPathComponent("chat/notes.txt"))
        #expect(pricing.chats() == [newer, older])
        #expect(pricing.chat(newer).map(\.text) == [newer])
    }

    @Test func answersShowWithoutTheirLabelsAndCitationsAsClockTimes() {
        #expect(Citation.withoutLabels("Jane wants new tiers [m1 00:12:41]. You'll redo them [m1 00:12:50, m1 00:13:02].")
            == "Jane wants new tiers. You'll redo them.")
        #expect(Citation(meetingID: "a", title: "Pricing", time: 761, quote: "").clock == "12:41")
        #expect(Citation(meetingID: "a", title: "Pricing", time: 3725, quote: "").clock == "1:02:05")
        #expect(Citation(meetingID: "a", title: "Pricing", time: nil, quote: "").clock == nil)
    }
}
