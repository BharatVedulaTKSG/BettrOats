import Foundation

/// Which Meetings a question is about. Every filter that is set must match; with none set, all Meetings.
public struct AIScope: Codable, Sendable, Equatable {
    /// Only these Meetings.
    public var meetingIDs: [String]?
    /// Meetings started on or after `since` and on or before `until`.
    public var since: Date?
    public var until: Date?
    /// Meetings with this person among the participants.
    public var person: String?
    /// Meetings in this folder.
    public var folder: String?

    public init(meetingIDs: [String]? = nil, since: Date? = nil, until: Date? = nil, person: String? = nil, folder: String? = nil) {
        self.meetingIDs = meetingIDs
        self.since = since
        self.until = until
        self.person = person
        self.folder = folder
    }

    public static let all = AIScope()
    public static func meeting(_ id: String) -> AIScope { AIScope(meetingIDs: [id]) }

    /// Meetings in the current week, from the start of its first day (the calendar's first weekday).
    public static func thisWeek(now: Date = Date(), calendar: Calendar = .current) -> AIScope {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: now) else { return .all }
        return AIScope(since: week.start, until: week.end.addingTimeInterval(-1))
    }

    /// The one Meeting this scope is, if it is exactly one.
    public var meetingID: String? {
        guard let ids = meetingIDs, ids.count == 1, since == nil, until == nil, person == nil, folder == nil else { return nil }
        return ids[0]
    }

    /// The Meetings in scope, newest first.
    public func meetings(in library: MeetingLibrary) -> [MeetingLibrary.Meeting] {
        library.meetings(since: since, person: person, folder: folder).filter { m in
            (until.map { m.startedAt <= $0 } ?? true) && (meetingIDs.map { $0.contains(m.id) } ?? true)
        }
    }
}

/// A question for the Notes backend, as the app sends it to `oats ask`.
public struct AIRequest: Codable, Sendable, Equatable {
    public var question: String
    public var scope: AIScope
    /// The conversation to continue and save to (`ChatTurn.newChatID()` for a new one); nil asks without saving.
    public var chat: String?
    /// A `Recipe` id: its prompt is the instruction and `question` (may be empty) is extra detail for it.
    public var recipe: String?

    public init(question: String, scope: AIScope, chat: String? = nil, recipe: String? = nil) {
        self.question = question
        self.scope = scope
        self.chat = chat
        self.recipe = recipe
    }

    /// One line of JSON, no newline: what the app writes to `oats ask` after the keys line.
    public var json: String { String(decoding: (try? AskLine.encoder.encode(self)) ?? Data(), as: UTF8.self) }

    public init?(json: String) {
        guard let request = try? AskLine.decoder.decode(AIRequest.self, from: Data(json.utf8)) else { return nil }
        self = request
    }
}

/// A Transcript line an answer points to.
public struct Citation: Codable, Sendable, Equatable {
    public var meetingID: String
    public var title: String
    /// Seconds from the start of the Meeting.
    public var time: TimeInterval?
    /// The line's text as it is in the Transcript.
    public var quote: String

    public init(meetingID: String, title: String, time: TimeInterval?, quote: String) {
        self.meetingID = meetingID
        self.title = title
        self.time = time
        self.quote = quote
    }
}

public struct AIAnswer: Codable, Sendable, Equatable {
    /// The model's Markdown, with its `[m1 00:12:41]` labels left in.
    public var text: String
    /// The labels in `text` that match a real line, in order.
    public var citations: [Citation]
    public var model: String
    public var startedAt: Date
    public var finishedAt: Date
    /// The conversation it was saved to.
    public var chat: String?
}

/// One turn of a saved conversation.
public struct ChatTurn: Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public var role: Role
    public var text: String
    public var citations: [Citation]
    public var at: Date

    public init(role: Role, text: String, citations: [Citation] = [], at: Date = Date()) {
        self.role = role
        self.text = text
        self.citations = citations
        self.at = at
    }

    /// A name for a new conversation: its start time, `yyyy-MM-dd-HHmmss`.
    public static func newChatID(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.string(from: date)
    }

    public static func load(_ url: URL) -> [ChatTurn] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder.oats.decode([ChatTurn].self, from: $0) } ?? []
    }

    public static func save(_ turns: [ChatTurn], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.oats.encode(turns).write(to: url, options: .atomic)
    }
}

/// One line of `oats ask` output: a piece of the answer while it streams, then the answer, or an error.
public struct AskLine: Codable, Sendable, Equatable {
    public var delta: String?
    public var answer: AIAnswer?
    public var error: String?
    /// How many Meetings the question was sent with, once, before the answer streams.
    public var meetings: Int?

    public init(delta: String? = nil, answer: AIAnswer? = nil, error: String? = nil, meetings: Int? = nil) {
        self.delta = delta
        self.answer = answer
        self.error = error
        self.meetings = meetings
    }

    /// One line of JSON, no newline.
    public var json: String {
        (try? Self.encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? #"{"error":"Couldn't encode the answer."}"#
    }

    public init?(json: String) {
        guard let line = try? Self.decoder.decode(AskLine.self, from: Data(json.utf8)) else { return nil }
        self = line
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    static let decoder = JSONDecoder.oats
}

extension MeetingStore {
    /// Where a conversation is kept: `chat/<chat>.json` in the Meeting folder when it is about one Meeting,
    /// `.chats/<chat>.json` beside the Meeting folders otherwise. `chat` must be letters, digits, `-` or `_`.
    public func chatURL(_ chat: String, scope: AIScope) throws -> URL {
        guard chat.range(of: #"^[A-Za-z0-9_-]{1,80}$"#, options: .regularExpression) != nil else { throw AskError("Bad conversation name.") }
        guard let id = scope.meetingID else { return root.appendingPathComponent(".chats/\(chat).json") }
        guard let folder = folder(id: id) else { throw AskError("No Meeting \(id).") }
        return folder.url.appendingPathComponent("chat/\(chat).json")
    }
}

public struct AskError: LocalizedError, Equatable {
    public var errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

extension Citation {
    /// `12:41`, or `1:02:05` past the hour; nil without a time.
    public var clock: String? {
        time.map { t in
            let s = Int(t)
            return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
        }
    }

    /// An answer's text without its `[m1 00:12:41]` labels, which show as chips instead.
    public static func withoutLabels(_ text: String) -> String {
        text.replacing(try! Regex(#" ?\[m\d+ (?:\d{1,2}:)?\d{1,2}:\d{2}(?:[,;] ?(?:m\d+ )?(?:\d{1,2}:)?\d{1,2}:\d{2})*\]"#), with: "")
    }
}

extension AIRequest {
    /// What the Ask pane offers on an empty conversation; the third names the first person in `people` who isn't You.
    public static func suggestions(people: [String]) -> [String] {
        let person = people.first(where: PeopleIndex.isPerson).map(TeamsSnapshot.personName)
        return ["Summarize the decisions", "What questions were left open?",
                person.map { "What did \($0) commit to?" } ?? "What are the next steps?"]
    }
}

extension ChatTurn {
    /// The conversations saved in `folder` (`<id>.json`), newest first: ids are start times, so by name.
    static func chats(in folder: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }.sorted(by: >)
    }
}

extension MeetingFolder {
    /// The saved conversations about this Meeting (`chat/<id>.json`), newest first.
    public func chats() -> [String] { ChatTurn.chats(in: url.appendingPathComponent("chat")) }

    public func chat(_ id: String) -> [ChatTurn] { ChatTurn.load(url.appendingPathComponent("chat/\(id).json")) }
}

extension MeetingStore {
    /// The saved conversations across Meetings (`.chats/<id>.json`), newest first.
    public func chats() -> [String] { ChatTurn.chats(in: root.appendingPathComponent(".chats")) }

    public func chat(_ id: String) -> [ChatTurn] { ChatTurn.load(root.appendingPathComponent(".chats/\(id).json")) }
}
