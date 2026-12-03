import Foundation

/// One line of the live preview (ADR 0007): a partial that is still changing, or a final segment.
/// The `oats live` child prints one per line as JSON; the app shows them in the Live transcript window.
public struct LiveLine: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case partial, final }

    public var kind: Kind
    public var track: Track
    /// Seconds into the Meeting.
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String
    /// Who on the other side is speaking, when Teams makes it clear (live speaker names); nil otherwise.
    public var name: String?

    /// `You` for the Mic track; for the System track the person's name when known, else `Them`.
    public var speaker: String { track == .mic ? "You" : name ?? "Them" }

    public init(kind: Kind, track: Track, start: TimeInterval, end: TimeInterval, text: String, name: String? = nil) {
        self.kind = kind
        self.track = track
        self.start = start
        self.end = end
        self.text = text
        self.name = name
    }

    public func encodedLine() -> Data {
        var data = (try? JSONEncoder.liveLine.encode(self)) ?? Data()
        data.append(0x0A)
        return data
    }

    public static func decode(_ line: Data) -> LiveLine? { try? JSONDecoder().decode(LiveLine.self, from: line) }
}

extension Track: Codable {}

extension JSONEncoder {
    fileprivate static var liveLine: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }
}

extension MeetingFolder {
    public static let liveLinesName = "live.jsonl"
    /// The live preview's final lines, appended by the `oats live` child while the Meeting records.
    public var liveLinesURL: URL { url.appendingPathComponent(Self.liveLinesName) }

    /// The final lines written so far, in order (a window opened mid-meeting starts from these).
    public func readLiveLines() -> [LiveLine] {
        guard let data = try? Data(contentsOf: liveLinesURL) else { return [] }
        return data.split(separator: 0x0A).compactMap { LiveLine.decode(Data($0)) }
    }
}

/// Reads what the Recorder has appended to a `.pcm` track since the last read (16 kHz mono Int16, ADR 0004).
public struct TrackTail: Sendable {
    public let url: URL
    /// Bytes consumed so far; always even, so a sample split across two flushes is read whole next time.
    public private(set) var offset: UInt64 = 0

    public init(url: URL) { self.url = url }

    /// Skips everything written so far (live transcript turned back on mid-Meeting). Returns the samples skipped.
    public mutating func skipToEnd() -> Int {
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? nil) ?? 0
        offset = size - size % 2
        return Int(offset / 2)
    }

    /// Samples in [-1, 1] appended since the last call; empty when nothing new (or the file isn't there yet).
    /// Starts `samples` into the file (16-bit samples), e.g. after work done before a restart.
    @discardableResult
    public mutating func skip(samples: Int) -> Int {
        offset = UInt64(max(0, samples)) * 2
        return samples
    }

    public mutating func readNew() -> [Float] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.readToEnd(), data.count >= 2 else { return [] }
        let count = data.count / 2
        offset += UInt64(count * 2)
        return data.withUnsafeBytes { raw in
            (0..<count).map { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32768 }
        }
    }
}

/// The echo check Processing uses (Mic-track speech that is really Them heard through the speakers), for live lines.
public enum LiveEcho {
    public static func isEcho(_ mic: LiveLine, of system: [LiveLine]) -> Bool {
        TranscriptMerge.isEcho(TimedSegment(start: mic.start, end: mic.end, text: mic.text),
                               of: system.map { TimedSegment(start: $0.start, end: $0.end, text: $0.text) })
    }
}
