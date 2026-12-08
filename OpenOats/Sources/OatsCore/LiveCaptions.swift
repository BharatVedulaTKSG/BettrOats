import Foundation

/// The live subtitles as a roll-up caption (ADR 0007): lines run on as paragraphs, one per speaker turn, and each
/// update marks only the words that are new since the last one, so the view fades in just those and nothing else
/// moves. A line keeps its identity from first partial to final, so committing it changes nothing on screen.
public struct CaptionParagraph: Equatable, Sendable, Identifiable {
    /// The first line's id: stable while the turn grows.
    public var id: String
    public var speaker: String
    public var track: Track
    public var segments: [CaptionSegment]

    public var text: String { segments.map(\.text).filter { !$0.isEmpty }.joined(separator: " ") }
}

/// One line of a paragraph: the words already on screen, then the ones that just arrived (or were rewritten).
public struct CaptionSegment: Equatable, Sendable {
    public var id: String
    public var settled: String
    public var fresh: String

    public var text: String { settled.isEmpty ? fresh : fresh.isEmpty ? settled : settled + " " + fresh }
}

public enum LiveCaptions {
    /// The words of `text` it shares with `previous` from the start, and the rest. A word the recogniser is still
    /// finishing ("Thurs" → "Thursday") counts as new, so it fades in again rather than snapping.
    public static func split(_ text: String, after previous: String?) -> (settled: String, fresh: String) {
        let words = text.split(separator: " ", omittingEmptySubsequences: true)
        guard let previous else { return ("", words.joined(separator: " ")) }
        let old = previous.split(separator: " ", omittingEmptySubsequences: true)
        var shared = 0
        while shared < min(words.count, old.count), words[shared] == old[shared] { shared += 1 }
        return (words[..<shared].joined(separator: " "), words[shared...].joined(separator: " "))
    }

    /// Consecutive lines of one speaker run on as one paragraph; `previous` maps a line's id to the text last shown
    /// for it (a line it doesn't have is all new).
    public static func paragraphs(_ lines: [(line: LiveLine, id: String)], previous: [String: String]) -> [CaptionParagraph] {
        var out: [CaptionParagraph] = []
        for (line, id) in lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let split = Self.split(text, after: previous[id])
            let segment = CaptionSegment(id: id, settled: split.settled, fresh: split.fresh)
            if let last = out.last, last.speaker == line.speaker, last.track == line.track {
                out[out.count - 1].segments.append(segment)
            } else {
                out.append(CaptionParagraph(id: id, speaker: line.speaker, track: line.track, segments: [segment]))
            }
        }
        return out
    }
}

/// Remembers what was last shown, so each update marks only its new words. Deriving again from the same lines
/// returns the same result (a view may evaluate its body more than once per update).
public final class CaptionDiffer {
    /// Goes up whenever an update brings new words; the view restarts its fade-in on it.
    public private(set) var version = 0
    private var key: [String]?
    private var shown: [String: String] = [:]
    private var cached: [CaptionParagraph] = []

    public init() {}

    public func paragraphs(for lines: [(line: LiveLine, id: String)]) -> [CaptionParagraph] {
        let key = lines.flatMap { [$0.id, $0.line.speaker, $0.line.text] }
        if key == self.key { return cached }
        self.key = key
        cached = LiveCaptions.paragraphs(lines, previous: shown)
        shown = Dictionary(lines.map { ($0.id, $0.line.text) }, uniquingKeysWith: { _, new in new })
        if cached.contains(where: { $0.segments.contains { !$0.fresh.isEmpty } }) { version += 1 }
        return cached
    }
}
