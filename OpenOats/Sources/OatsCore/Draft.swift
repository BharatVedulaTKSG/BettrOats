import Foundation

/// A track transcribed while it was being recorded (`oats draft`), so the Meeting file is ready seconds after Stop:
/// the segments of the first `cursor` samples, by the engine named. Processing transcribes only what comes after.
public struct DraftTranscript: Codable, Sendable, Equatable {
    public var engine: String
    /// Samples of the track (16 kHz) the segments cover.
    public var cursor: Int
    public var segments: [TimedSegment]

    public init(engine: String, cursor: Int = 0, segments: [TimedSegment] = []) {
        self.engine = engine
        self.cursor = cursor
        self.segments = segments
    }

    public static func name(_ track: Track) -> String { "draft-\(track.rawValue)" }
}

extension MeetingFolder {
    public func readDraft(_ track: Track) -> DraftTranscript? { readCheckpoint(DraftTranscript.name(track), as: DraftTranscript.self) }
    public func writeDraft(_ draft: DraftTranscript, _ track: Track) throws { try writeCheckpoint(DraftTranscript.name(track), draft) }
}
