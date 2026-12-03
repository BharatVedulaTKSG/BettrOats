import Foundation
import OatsCore

/// What `oats live` drives: a recogniser fed one track's samples as they arrive, returning the lines to show.
public protocol LiveEngine: AnyObject, Sendable {
    /// Runs new samples of one track; returns finals for utterances that ended, then a partial for the one still open.
    func feed(_ samples: [Float], track: Track) async -> [LiveLine]
    /// At Stop: the open utterances of both tracks as finals.
    func flush() async -> [LiveLine]
    /// How far into the Meeting a track has been processed, in seconds.
    func processedSeconds(_ track: Track) -> TimeInterval
    /// Starts a track `sample` samples into the Meeting (turned on mid-Meeting).
    func start(at sample: Int, track: Track)
    func unload() async
}

extension LiveTranscriber: LiveEngine {}
