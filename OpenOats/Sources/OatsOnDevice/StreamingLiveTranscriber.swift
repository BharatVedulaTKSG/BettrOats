@preconcurrency import AVFoundation
import FluidAudio
import Foundation
import OatsCore

/// The live transcript on a true streaming recogniser (cache-aware encoder): each new slice of audio adds words to
/// the line being spoken, instead of re-transcribing the whole open line every second. An utterance ends at the
/// model's end-of-utterance signal (Parakeet EOU) or when no new word has come for `endAfter` seconds of audio.
public final class StreamingLiveTranscriber: LiveEngine, @unchecked Sendable {
    public enum Model: String, CaseIterable, Sendable {
        case eou160 = "eou160", eou320 = "eou320", nemotron560 = "nemotron560", nemotron1120 = "nemotron1120"

        var variant: StreamingModelVariant {
            switch self {
            case .eou160: .parakeetEou160ms
            case .eou320: .parakeetEou320ms
            case .nemotron560: .nemotron560ms
            case .nemotron1120: .nemotron1120ms
            }
        }
    }

    private struct TrackState {
        let asr: any StreamingAsrManager
        var processed = 0
        var text = ""
        var start: Int?
        var lastChange = 0
    }

    public let model: Model
    /// Seconds of audio without a new word after which the line is final.
    public var endAfter: TimeInterval = 0.8
    /// Lines this long are cut, so a monologue still turns final.
    public var longest: TimeInterval = 14
    private let vocabulary: Vocabulary
    private var tracks: [Track: TrackState] = [:]
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private init(model: Model, vocabulary: Vocabulary, mic: any StreamingAsrManager, system: any StreamingAsrManager) {
        self.model = model
        self.vocabulary = vocabulary
        tracks = [.mic: TrackState(asr: mic), .system: TrackState(asr: system)]
    }

    /// One recogniser per track (each keeps its own encoder state). Models download once.
    public static func load(_ model: Model, vocabulary: [String] = []) async throws -> StreamingLiveTranscriber {
        let mic = model.variant.createManager(), system = model.variant.createManager()
        try await mic.loadModels()
        try await system.loadModels()
        if let eou = mic as? StreamingEouAsrManager { await eou.setDebounce(640) }
        if let eou = system as? StreamingEouAsrManager { await eou.setDebounce(640) }
        return StreamingLiveTranscriber(model: model, vocabulary: Vocabulary(vocabulary), mic: mic, system: system)
    }

    public func processedSeconds(_ track: Track) -> TimeInterval { seconds(tracks[track]?.processed ?? 0) }

    public func start(at sample: Int, track: Track) { tracks[track]?.processed = sample }

    public func feed(_ samples: [Float], track: Track) async -> [LiveLine] {
        guard var state = tracks[track], !samples.isEmpty else { return [] }
        defer { tracks[track] = state }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count)) else { return [] }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try? await state.asr.appendAudio(buffer)
        try? await state.asr.processBufferedAudio()
        state.processed += samples.count
        let text = await state.asr.getPartialTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [LiveLine] = []
        if text != state.text {
            if state.start == nil, !text.isEmpty { state.start = max(0, state.processed - samples.count) }
            state.text = text
            state.lastChange = state.processed
            if let start = state.start, !text.isEmpty {
                out.append(LiveLine(kind: .partial, track: track, start: seconds(start), end: seconds(state.processed), text: text))
            }
        }
        let eou = await (state.asr as? StreamingEouAsrManager)?.eouDetected ?? false
        let quiet = seconds(state.processed - state.lastChange) >= endAfter
        let long = state.start.map { seconds(state.processed - $0) >= longest } ?? false
        if let start = state.start, !state.text.isEmpty, eou || quiet || long {
            out.append(LiveLine(kind: .final, track: track, start: seconds(start), end: seconds(state.lastChange),
                                text: vocabulary.apply(state.text)))
            try? await state.asr.reset()
            state.text = ""
            state.start = nil
        }
        return out
    }

    public func flush() async -> [LiveLine] {
        var out: [LiveLine] = []
        for track in [Track.system, .mic] {
            guard var state = tracks[track] else { continue }
            let text = ((try? await state.asr.finish()) ?? state.text).trimmingCharacters(in: .whitespacesAndNewlines)
            if let start = state.start ?? (text.isEmpty ? nil : state.processed), !text.isEmpty {
                out.append(LiveLine(kind: .final, track: track, start: seconds(start), end: seconds(state.processed),
                                    text: vocabulary.apply(text)))
            }
            try? await state.asr.reset()
            state.text = ""
            state.start = nil
            tracks[track] = state
        }
        return out
    }

    public func unload() async {
        for state in tracks.values { await state.asr.cleanup() }
    }

    private func seconds(_ samples: Int) -> TimeInterval { Double(samples) / 16_000 }
}

extension StreamingEouAsrManager {
    func setDebounce(_ ms: Int) { eouDebounceMs = ms }
}
