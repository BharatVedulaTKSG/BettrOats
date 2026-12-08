import Foundation

/// One transcript line as the Meeting file writes it: `[hh:mm:ss] **speaker:** text`.
public struct TranscriptLine: Sendable, Hashable {
    public var time: String
    public var speaker: String?
    public var text: String

    public init(time: String, speaker: String?, text: String) {
        self.time = time
        self.speaker = speaker
        self.text = text
    }

    var fileLine: String { "[\(time)]\(speaker.map { " **\($0):**" } ?? "") \(text)" }
    var seconds: TimeInterval { time.split(separator: ":").reduce(0) { $0 * 60 + (TimeInterval($1) ?? 0) } }
}

extension Processing {
    /// Removes transcript lines from a processed Meeting: the Meeting file (and its participants), the transcript
    /// and Notes checkpoints, the per-track segments they came from, and the drafts and live preview, so neither the
    /// window nor a later Notes run brings them back. With `silenceAudio`, the stretch each line covers is silenced in
    /// every kept track too; without it, Re-process transcribes them again from the audio.
    public static func removeLines(_ folder: MeetingFolder, _ lines: [TranscriptLine], silenceAudio: Bool = false) throws {
        guard !lines.isEmpty else { return }
        let lock = try folder.lock()
        defer { withExtendedLifetime(lock) {} }
        let removed = Set(lines.map(\.fileLine))
        let turns = folder.readCheckpoint("transcript", as: [Turn].self) ?? []
        func matches(_ turn: Turn) -> Bool { removed.contains(TranscriptLine(time: clock(turn.start), speaker: turn.speaker, text: turn.text).fileLine) }

        // Where each removed line starts and ends: until the next line (of anyone), from the checkpoint when there is one.
        var spans: [(start: TimeInterval, end: TimeInterval, speaker: String?, text: String)] = []
        if !turns.isEmpty {
            for (i, turn) in turns.enumerated() where matches(turn) {
                let end = turns[(i + 1)...].first { $0.start > turn.start }?.start ?? turn.start + max(5, Double(turn.text.split(separator: " ").count) * 0.6)
                spans.append((turn.start, end, turn.speaker, turn.text))
            }
        } else {
            let all = (try? meetingFileLines(folder)) ?? []
            for (i, line) in all.enumerated() where removed.contains(line.fileLine) {
                let end = all[(i + 1)...].first { $0.seconds > line.seconds }?.seconds ?? line.seconds + 8
                spans.append((line.seconds, end, line.speaker, line.text))
            }
        }

        // Checkpoints.
        if !turns.isEmpty { try folder.writeCheckpoint("transcript", turns.filter { !matches($0) }) }
        if var notes = folder.readCheckpoint("notes", as: Notes.self), let noteTurns = notes.turns {
            notes.turns = noteTurns.filter { !matches($0) }
            try folder.writeCheckpoint("notes", notes)
        }
        for track in Track.allCases {
            guard var segments = folder.readCheckpoint(track.rawValue, as: [TimedSegment].self) else { continue }
            let before = segments.count
            segments.removeAll { segment in
                let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return spans.contains { span in
                    let ownTrack = folder.isMixed || (span.speaker == "You") == (track == .mic)
                    return ownTrack && !text.isEmpty && segment.start >= span.start - 0.5 && segment.start < span.end && span.text.contains(text)
                }
            }
            if segments.count != before { try folder.writeCheckpoint(track.rawValue, segments) }
        }
        for track in Track.allCases { try? FileManager.default.removeItem(at: folder.checkpointURL(DraftTranscript.name(track))) }
        try? FileManager.default.removeItem(at: folder.liveLinesURL)

        // The Meeting file: the lines, the blank line after each, and participants left with no line.
        try editMeetingFile(folder) { lines in
            var out: [String] = []
            var skipBlank = false
            for line in lines {
                if removed.contains(line) { skipBlank = true; continue }
                if skipBlank, line.isEmpty { skipBlank = false; continue }
                skipBlank = false
                out.append(line)
            }
            if let end = out.dropFirst().firstIndex(of: "---"), let header = out[..<end].firstIndex(of: "participants:") {
                let names = out[(header + 1)..<end].prefix { $0.hasPrefix("  - ") }.map { String($0.dropFirst(4)) }
                var kept = names.filter { name in name == "You" || out.contains { $0.contains("] **\(name):**") } }
                if kept.isEmpty { kept = [names.first ?? "You"] }
                out.replaceSubrange((header + 1)..<(header + 1 + names.count), with: kept.map { "  - \($0)" })
            }
            lines = out
        }

        if silenceAudio { try silence(folder, spans.map { ($0.start, $0.end) }) }
    }

    /// The transcript lines of the Meeting file.
    static func meetingFileLines(_ folder: MeetingFolder) throws -> [TranscriptLine] {
        guard let path = try folder.readStatus().meetingFile else { return [] }
        return try String(contentsOfFile: path, encoding: .utf8).components(separatedBy: "\n").compactMap { line in
            MeetingText.parseLine(line).map { TranscriptLine(time: $0.time, speaker: $0.speaker, text: $0.text) }
        }
    }

    /// Writes silence over `spans` (seconds) in every kept track, keeping each track's format.
    static func silence(_ folder: MeetingFolder, _ spans: [(TimeInterval, TimeInterval)]) throws {
        guard !spans.isEmpty else { return }
        for file in Track.allCases.flatMap(folder.trackFiles) {
            var samples = try TrackAudio.samples(of: file)
            for (start, end) in spans {
                let a = max(0, Int(start * TrackAudio.sampleRate)), b = min(samples.count, Int(end * TrackAudio.sampleRate))
                if a < b { for i in a..<b { samples[i] = 0 } }
            }
            let pcm = file.pathExtension == "pcm" ? file : folder.url.appendingPathComponent("redact-\(UUID().uuidString).pcm")
            let ints = samples.map { Int16(max(-1, min(1, $0)) * 32767) }
            try ints.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: pcm, options: .atomic)
            guard pcm != file else { continue }
            defer { try? FileManager.default.removeItem(at: pcm) }
            let out = folder.url.appendingPathComponent("redact-\(UUID().uuidString).\(file.pathExtension)")
            try TrackAudio.compress(pcm, to: out)
            _ = try FileManager.default.replaceItemAt(file, withItemAt: out)
        }
    }
}

// MARK: Trash

/// A Meeting moved to the Trash: where each of its items went, so it can be put back.
public struct TrashedMeeting: Codable, Sendable, Equatable, Identifiable {
    public struct Item: Codable, Sendable, Equatable {
        public var original: URL
        public var trashed: URL
    }

    public var id: String
    public var title: String
    public var date: Date
    public var deletedAt: Date
    public var items: [Item]

    /// Still in the Trash (the Trash wasn't emptied).
    public var restorable: Bool { !items.isEmpty && items.allSatisfy { FileManager.default.fileExists(atPath: $0.trashed.path) } }
}

public enum TrashError: LocalizedError {
    case gone
    case occupied(String)

    public var errorDescription: String? {
        switch self {
        case .gone: "This Meeting is no longer in the Trash."
        case let .occupied(name): "Couldn't put it back: “\(name)” already exists."
        }
    }
}

extension MeetingStore {
    /// The Meetings deleted lately, newest first, kept beside the Meeting folders.
    public var recentlyDeletedURL: URL { root.appendingPathComponent(".recently-deleted.json") }

    /// Moves a file to the Trash and returns where it went.
    public static func moveToTrash(_ url: URL) throws -> URL {
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        return (out as URL?) ?? url
    }

    /// Deletes a Meeting by moving its Meeting file and its folder to the Trash, and remembers it under
    /// Recently Deleted so it can be restored. Throws `MeetingError.busy` while it is recorded or processed.
    @discardableResult
    public func trash(_ entry: MeetingEntry, mover: (URL) throws -> URL = MeetingStore.moveToTrash) throws -> TrashedMeeting {
        let lock = try entry.folder.flatMap { FileManager.default.fileExists(atPath: $0.url.path) ? try $0.lock() : nil }
        defer { withExtendedLifetime(lock) {} }
        var items: [TrashedMeeting.Item] = []
        if let file = entry.meetingFile, FileManager.default.fileExists(atPath: file.path) {
            items.append(.init(original: file, trashed: try mover(file)))
        }
        if let folder = entry.folder, FileManager.default.fileExists(atPath: folder.url.path) {
            items.append(.init(original: folder.url, trashed: try mover(folder.url)))
        }
        let trashed = TrashedMeeting(id: entry.id, title: entry.title, date: entry.date, deletedAt: Date(), items: items)
        var log = recentlyDeleted(includingGone: true).filter { $0.id != entry.id }
        log.insert(trashed, at: 0)
        try saveRecentlyDeleted(Array(log.prefix(30)))
        return trashed
    }

    /// Recently deleted Meetings still in the Trash, newest first.
    public func recentlyDeleted(includingGone: Bool = false) -> [TrashedMeeting] {
        guard let data = try? Data(contentsOf: recentlyDeletedURL),
              let log = try? JSONDecoder.oats.decode([TrashedMeeting].self, from: data) else { return [] }
        return includingGone ? log : log.filter(\.restorable)
    }

    /// Puts a deleted Meeting back where it was.
    public func restore(_ trashed: TrashedMeeting) throws {
        guard trashed.restorable else {
            try forget(trashed)
            throw TrashError.gone
        }
        for item in trashed.items where FileManager.default.fileExists(atPath: item.original.path) {
            throw TrashError.occupied(item.original.lastPathComponent)
        }
        for item in trashed.items {
            try FileManager.default.createDirectory(at: item.original.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: item.trashed, to: item.original)
        }
        try forget(trashed)
    }

    /// Drops a Meeting from Recently Deleted (it stays in the Trash).
    public func forget(_ trashed: TrashedMeeting) throws {
        try saveRecentlyDeleted(recentlyDeleted(includingGone: true).filter { $0.id != trashed.id })
    }

    private func saveRecentlyDeleted(_ log: [TrashedMeeting]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder.oats.encode(log).write(to: recentlyDeletedURL, options: .atomic)
    }
}
