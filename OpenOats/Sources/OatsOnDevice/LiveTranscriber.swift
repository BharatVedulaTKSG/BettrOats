import FluidAudio
import Foundation
import OatsCore

/// The live preview (ADR 0007): Silero VAD cuts each track into speech segments, Parakeet v3 transcribes them.
/// Feed it samples per track as they arrive; it returns the partial and final lines to show.
/// Not thread-safe: `oats live` drives it from one task.
public final class LiveTranscriber: @unchecked Sendable {
    /// Silero VAD's chunk: 256 ms at 16 kHz.
    static let chunk = VadManager.chunkSize
    /// Parakeet needs at least 1 s; shorter speech is padded with silence.
    static let minimumSamples = 16_000
    /// Continuous speech is cut into finals this long, so a monologue still shows up.
    static let maximumSamples = 12 * 16_000
    /// Speech kept from before VAD fires, so first syllables aren't clipped.
    static let prerollChunks = 2
    /// How often an open segment is re-transcribed as a partial, in samples of new speech. Parakeet runs at ~50×
    /// real time, so redoing a 12 s segment every half second costs about a quarter of a second.
    public var partialSpacing = 8_000
    /// Runs the Vocabulary booster on every partial and every sentence, as before 2.5.1 (`oats bench` only). Normally
    /// it runs once per final line, and only when the line has a word it could change; partials get the spelling fixes.
    public var boostEverything = false

    private struct TrackState {
        var vad = VadStreamState.initial()
        var pending: [Float] = []
        /// Samples of this track already run through the VAD.
        var processed = 0
        var speech: [Float] = []
        var speechStart: Int?
        var recent: [[Float]] = []
        var lastPartialAt = 0
        /// The Indian language this track's last line was in: its next lines are written by the Indic model too.
        var indian: String?
    }

    private let vad: VadManager
    private let asr: AsrManager
    /// Spelled as written in every line; `oats live` adds the Meeting's own names as they appear.
    public var vocabulary: Vocabulary
    private let booster: VocabularyBooster?
    /// Telugu, Hindi… routed to Indic-Transcribe-Flex when Parakeet is unsure (Settings → Transcription).
    private let indian: IndicRouter
    private var tracks: [Track: TrackState] = [.mic: TrackState(), .system: TrackState()]

    private init(vad: VadManager, asr: AsrManager, vocabulary: Vocabulary, booster: VocabularyBooster?, indian: IndicRouter) {
        self.vad = vad
        self.asr = asr
        self.vocabulary = vocabulary
        self.booster = booster
        self.indian = indian
    }

    /// Loads Silero VAD and a Parakeet model, downloading either if missing: the one chosen in Settings, or Parakeet v3
    /// when Automatic or Whisper is chosen (Whisper is too slow to keep up live). Throws for a language Parakeet
    /// doesn't cover.
    public static func load(language: String?, choice: String? = nil, vocabulary: [String] = [], indianLanguages: [String] = [],
                            modelsRoot: URL = OnDeviceTranscription.defaultModelsRoot) async throws -> LiveTranscriber {
        let code = OnDeviceTranscription(language: language).language
        let chosen = OnDeviceModel.resolve(choice, language: code)
        let model = chosen.isParakeet ? chosen : .parakeet
        let onDevice = OnDeviceTranscription(language: language, choice: model.rawValue, modelsRoot: modelsRoot)
        guard model.handles(code) || chosen == model && choice != nil else { throw LiveError.unsupportedLanguage(code) }
        try await onDevice.download()
        let vad = try await VadManager(config: .default, modelDirectory: modelsRoot.appendingPathComponent("vad"))
        let asr = AsrManager(config: .default)
        try await asr.loadModels(try await AsrModels.load(from: onDevice.parakeetDirectory(model), version: model.parakeetVersion!))
        let terms = Vocabulary(vocabulary)
        let indian = IndicRouter(languages: indianLanguages)
        await indian.prepare()
        return LiveTranscriber(vad: vad, asr: asr, vocabulary: terms, booster: try? await VocabularyBooster.load(terms), indian: indian)
    }

    /// How far into the Meeting a track has been run through the VAD, in seconds.
    public func processedSeconds(_ track: Track) -> TimeInterval { seconds(tracks[track]?.processed ?? 0) }

    /// Starts a track `sample` samples into the Meeting, so line times stay right when audio before it is skipped.
    public func start(at sample: Int, track: Track) {
        tracks[track]?.processed = sample
    }

    /// Runs new samples of one track through the VAD. Returns the finals of every segment that ended, then a partial
    /// for the segment still open (if it has grown enough since the last one).
    public func feed(_ samples: [Float], track: Track) async -> [LiveLine] {
        guard var state = tracks[track] else { return [] }
        defer { tracks[track] = state }
        var out: [LiveLine] = []
        state.pending += samples
        var read = 0
        while state.pending.count - read >= Self.chunk {
            let chunk = Array(state.pending[read..<read + Self.chunk])
            read += Self.chunk
            let chunkStart = state.processed
            state.processed += Self.chunk
            guard let result = try? await vad.processStreamingChunk(chunk, state: state.vad, config: .default) else { continue }
            state.vad = result.state
            let speaking = state.speechStart != nil
            switch result.event?.kind {
            case .speechStart where !speaking:
                let preroll = state.recent.suffix(Self.prerollChunks).flatMap { $0 }
                state.speech = preroll + chunk
                state.speechStart = max(0, chunkStart - preroll.count)
                state.lastPartialAt = 0
            case .speechEnd where speaking:
                state.speech += chunk
                if let line = await finish(&state, track: track) { out.append(line) }
            default:
                if speaking {
                    state.speech += chunk
                    if state.speech.count >= Self.maximumSamples, let line = await finish(&state, track: track, keepGoing: true) {
                        out.append(line)
                    }
                } else {
                    state.recent.append(chunk)
                    if state.recent.count > Self.prerollChunks { state.recent.removeFirst() }
                }
            }
        }
        state.pending.removeFirst(read)
        // In an Indian language the Indic model writes the partials too, less often (it's slower than Parakeet).
        if let start = state.speechStart, state.speech.count >= Self.minimumSamples,
           state.speech.count - state.lastPartialAt >= (state.indian == nil ? partialSpacing : 24_000) {
            state.lastPartialAt = state.speech.count
            let text = if let language = state.indian { await indian.transcribe(state.speech, language: language)?.text ?? "" }
                else { await transcribe(state.speech, boost: boostEverything).text }
            out.append(LiveLine(kind: .partial, track: track, start: seconds(start),
                                end: seconds(start + state.speech.count), text: text))
        }
        return out
    }

    /// At Stop: the open segments of both tracks as finals.
    public func flush() async -> [LiveLine] {
        var out: [LiveLine] = []
        for track in [Track.system, .mic] {
            guard var state = tracks[track] else { continue }
            if let line = await finish(&state, track: track) { out.append(line) }
            tracks[track] = state
        }
        return out
    }

    public func unload() async {
        await asr.cleanup()
    }

    /// Ends the open segment. With `keepGoing` (a cut in long speech) the next segment starts right after it.
    private func finish(_ state: inout TrackState, track: Track, keepGoing: Bool = false) async -> LiveLine? {
        guard let start = state.speechStart else { return nil }
        let speech = state.speech
        state.speech = []
        state.lastPartialAt = 0
        state.speechStart = keepGoing ? start + speech.count : nil
        guard speech.count >= Self.minimumSamples / 2 else { return nil }
        var (text, sureness) = await transcribe(speech)
        // Unsure, or already speaking an Indian language: check which language, and let the Indic model write it.
        if indian.isOn, IndicRouter.suspect(text, confidence: sureness) || state.indian != nil {
            indian.known = vocabulary.terms.map(\.text)
            let indic = await indian.read(speech, parakeetText: text)
            state.indian = indic?.language
            if let indic { text = vocabulary.apply(indic.text) }
        }
        guard !text.isEmpty else { return nil }
        return LiveLine(kind: .final, track: track, start: seconds(start), end: seconds(start + speech.count), text: text)
    }

    /// Parakeet's reading, and how sure it was (the mean over its tokens).
    private func transcribe(_ samples: [Float], boost: Bool = true) async -> (text: String, sureness: Double) {
        let audio = samples + [Float](repeating: 0, count: max(0, Self.minimumSamples - samples.count))
        guard let result = try? await asr.transcribe(audio, source: .system) else { return ("", 0) }
        var texts = [result.text]
        if boost, let booster {
            VocabularyBooster.apply(await booster.replacements(result.text, tokens: result.tokenTimings ?? [], samples: audio,
                                                               always: boostEverything), to: &texts)
        }
        let confidences = (result.tokenTimings ?? []).map(\.confidence)
        let sureness = confidences.isEmpty ? 0 : Double(confidences.reduce(0, +)) / Double(confidences.count)
        return (vocabulary.apply(texts[0]).trimmingCharacters(in: .whitespacesAndNewlines), sureness)
    }

    private func seconds(_ samples: Int) -> TimeInterval { Double(samples) / TrackAudio.sampleRate }
}

public enum LiveError: LocalizedError {
    case unsupportedLanguage(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedLanguage(code):
            "No live transcript for this language (\(code)): Parakeet doesn't cover it. The Meeting file is unaffected."
        }
    }
}
