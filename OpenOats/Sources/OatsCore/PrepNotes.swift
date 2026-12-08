import Foundation

/// Notes written before a meeting, from Up next: a draft Meeting for a calendar event. Recording that event fills it:
/// at Stop the notes become the new Meeting's own notes (and its title, unless it has one), and the draft is gone.
public struct PrepNote: Codable, Sendable, Equatable, Identifiable {
    /// The calendar event's id (`CalendarEvent.id`).
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var notes: String
    public var updatedAt: Date

    public init(event: CalendarEvent, notes: String, updatedAt: Date = Date()) {
        id = event.id
        title = event.title
        start = event.start
        end = event.end
        self.notes = notes
        self.updatedAt = updatedAt
    }
}

extension MeetingStore {
    /// Draft Meetings, one JSON file per event, in a hidden folder beside the Meeting folders.
    public var prepFolder: URL { root.appendingPathComponent(".prep", isDirectory: true) }

    private func prepURL(_ id: String) -> URL {
        let safe = id.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return prepFolder.appendingPathComponent("\(safe.prefix(120))-\(MeetingFileWriter.hash(Data(id.utf8)).prefix(8)).json")
    }

    public func prep(for id: String) -> PrepNote? {
        (try? Data(contentsOf: prepURL(id))).flatMap { try? JSONDecoder.oats.decode(PrepNote.self, from: $0) }
    }

    /// All drafts, soonest event first.
    public func preps() -> [PrepNote] {
        let files = (try? FileManager.default.contentsOfDirectory(at: prepFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder.oats.decode(PrepNote.self, from: $0) } }
            .sorted { $0.start < $1.start }
    }

    /// Saves a draft; blank notes remove it.
    public func savePrep(_ prep: PrepNote) throws {
        if prep.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? FileManager.default.removeItem(at: prepURL(prep.id))
            return
        }
        try FileManager.default.createDirectory(at: prepFolder, withIntermediateDirectories: true)
        try JSONEncoder.oats.encode(prep).write(to: prepURL(prep.id), options: .atomic)
    }

    /// Gives a just-recorded Meeting the draft of the event it was: by event id when known, else the draft whose event
    /// the recording overlaps (the rule calendar titles use). Its notes become the Meeting's notes (after any already
    /// written), its title the Meeting's when it has none; the draft is removed. Returns the draft used.
    @discardableResult
    public func applyPrep(to folder: MeetingFolder, eventID: String? = nil) throws -> PrepNote? {
        let status = try folder.readStatus()
        let drafts = preps()
        var found = eventID.flatMap { id in drafts.first { $0.id == id } }
        if found == nil, let end = status.endedAt ?? status.length.map({ status.startedAt + $0 }), end > status.startedAt {
            let events = drafts.map { CalendarEvent(title: $0.title, start: $0.start, end: $0.end, withOthers: true, id: $0.id) }
            if let event = CalendarEvent.match(for: DateInterval(start: status.startedAt, end: end), in: events) {
                found = drafts.first { $0.id == event.id }
            }
        }
        guard let prep = found else { return nil }
        let earlier = folder.readCheckpoint(Processing.editedNotes, as: String.self)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let notes = [prep.notes.trimmingCharacters(in: .whitespacesAndNewlines), earlier].filter { !$0.isEmpty }.joined(separator: "\n\n")
        try folder.writeCheckpoint(Processing.editedNotes, notes)
        if status.title == nil, !prep.title.trimmingCharacters(in: .whitespaces).isEmpty {
            try folder.updateStatus { $0.title = prep.title }
        }
        try? FileManager.default.removeItem(at: prepURL(prep.id))
        return prep
    }

    /// Drops drafts whose event ended more than `age` ago and was never recorded.
    public func pruneStalePreps(olderThan age: TimeInterval = 7 * 86_400, now: Date = Date()) {
        for prep in preps() where prep.end < now - age { try? FileManager.default.removeItem(at: prepURL(prep.id)) }
    }
}
