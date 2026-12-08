import Foundation

/// The live subtitles as a roll-up caption (ADR 0007): each line (one utterance) starts on a row of its own, the
/// speaker's name only where the speaker changes, and each update marks only the words appended since the last one,
/// so the view fades in just those. A line keeps its identity from first partial to final, so committing it changes
/// nothing on screen.
public struct CaptionParagraph: Equatable, Sendable, Identifiable {
    /// The line's id: stable from partial to final.
    public var id: String
    public var speaker: String
    public var track: Track
    /// The first line of a speaker's turn: it carries the name.
    public var opensTurn: Bool
    public var segments: [CaptionSegment]

    public var text: String { segments.map(\.text).filter { !$0.isEmpty }.joined(separator: " ") }
}

/// A line's words: the ones already on screen, then the ones that just arrived.
public struct CaptionSegment: Equatable, Sendable {
    public var id: String
    public var settled: String
    public var fresh: String

    public var text: String { settled.isEmpty ? fresh : fresh.isEmpty ? settled : settled + " " + fresh }
}

public enum LiveCaptions {
    /// The words of `text` past the number `previous` had, and the ones before. The recogniser re-reads the whole
    /// utterance on every partial and often rewrites its last words ("checklist" → "checklist."); a rewritten word
    /// that was already on screen just changes in place. Only words in new positions count as fresh and fade in,
    /// so nothing already visible ever blinks out and back.
    public static func split(_ text: String, after previous: String?) -> (settled: String, fresh: String) {
        let words = text.split(separator: " ", omittingEmptySubsequences: true)
        guard let previous else { return ("", words.joined(separator: " ")) }
        let shown = min(words.count, previous.split(separator: " ", omittingEmptySubsequences: true).count)
        return (words[..<shown].joined(separator: " "), words[shown...].joined(separator: " "))
    }

    /// One paragraph per line, so each utterance starts on a row of its own; the name only where the speaker
    /// changes. `previous` maps a line's id to the text last shown for it (a line it doesn't have is all new).
    public static func paragraphs(_ lines: [(line: LiveLine, id: String)], previous: [String: String]) -> [CaptionParagraph] {
        var out: [CaptionParagraph] = []
        for (line, id) in lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let split = Self.split(text, after: previous[id])
            let opens = out.last.map { $0.speaker != line.speaker || $0.track != line.track } ?? true
            out.append(CaptionParagraph(id: id, speaker: line.speaker, track: line.track, opensTurn: opens,
                                        segments: [CaptionSegment(id: id, settled: split.settled, fresh: split.fresh)]))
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
