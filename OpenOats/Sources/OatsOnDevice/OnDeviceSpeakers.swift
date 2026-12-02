import FluidAudio
import Foundation
import OatsCore

/// Splits the System track into voices on this Mac with FluidAudio's offline pipeline (segmentation, speaker
/// embeddings, VBx clustering): the best-quality option for a whole recording after the call. Models download once.
public final class OnDeviceSpeakers: SpeakerSeparator, @unchecked Sendable {
    public static var defaultModelsDirectory: URL {
        OnDeviceTranscription.defaultModelsRoot.deletingLastPathComponent().appendingPathComponent("Diarizer", isDirectory: true)
    }

    private let directory: URL
    private var manager: OfflineDiarizerManager?
    /// Clustering distance: lower splits voices more readily (FluidAudio's default is 0.6).
    public var threshold: Double
    /// At least this many voices (e.g. the people Teams showed unmuted at some point); nil = let clustering decide.
    public var minSpeakers: Int?

    public init(directory: URL = defaultModelsDirectory, threshold: Double = 0.6, minSpeakers: Int? = nil) {
        self.directory = directory
        self.threshold = threshold
        self.minSpeakers = minSpeakers
    }

    public func separate(_ audio: URL) async throws -> SpeakerSeparation {
        let samples = try TrackAudio.samples(of: audio)
        guard samples.count >= 16_000 * 2 else { return SpeakerSeparation(spans: []) }
        var config = OfflineDiarizerConfig.default
        config.clustering.threshold = threshold
        config.clustering.minSpeakers = minSpeakers
        let manager = self.manager ?? OfflineDiarizerManager(config: config)
        self.manager = manager
        try await manager.prepareModels(directory: directory)
        let result = try await manager.process(audio: samples)
        // FluidAudio's ids → "S1", "S2"… by first appearance, so labels are stable and readable in checkpoints.
        var ids: [String: String] = [:]
        for segment in result.segments.sorted(by: { $0.startTimeSeconds < $1.startTimeSeconds }) where ids[segment.speakerId] == nil {
            ids[segment.speakerId] = "S\(ids.count + 1)"
        }
        let spans = result.segments.map {
            SpeakerSeparation.Span(speaker: ids[$0.speakerId]!, start: TimeInterval($0.startTimeSeconds), end: TimeInterval($0.endTimeSeconds))
        }
        var voices: [String: [Float]] = [:]
        if let database = result.speakerDatabase {
            for (id, embedding) in database { if let mine = ids[id] { voices[mine] = embedding } }
        }
        // Fill in any voice the database lacks with the average of its segments' embeddings.
        for (id, mine) in ids where voices[mine] == nil {
            let embeddings = result.segments.filter { $0.speakerId == id }.map(\.embedding).filter { !$0.isEmpty }
            guard let first = embeddings.first else { continue }
            voices[mine] = embeddings.dropFirst().reduce(first) { zip($0, $1).map(+) }.map { $0 / Float(embeddings.count) }
        }
        return SpeakerSeparation(spans: spans, voices: voices)
    }

    public func unload() async {
        manager = nil
    }
}
