import FluidAudio
import Foundation
import OatsCore
import WhisperKit

/// The On-device Transcription backend. Automatic (the default) picks Parakeet v3 for its 25 European languages and
/// Whisper large-v3-turbo for the rest, per Meeting from its language; Settings can fix one model instead.
/// The model loads on the first track and stays until Processing calls `unload()`.
/// @unchecked Sendable: Processing transcribes one track at a time, so the loaded models are never shared.
public final class OnDeviceTranscription: TranscriptionBackend, @unchecked Sendable {
    public typealias Model = OnDeviceModel

    static var parakeetLanguages: Set<String> { OnDeviceModel.parakeetLanguages }
    static let whisperVariant = "large-v3-v20240930"
    static let whisperRepo = "argmaxinc/whisperkit-coreml"
    public static var defaultModelsRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenOats/Models/Transcription", isDirectory: true)
    }

    /// The model for the language of the last (or next) Meeting.
    public private(set) var model: Model
    public var name: String { model.rawValue }
    /// The model chosen in Settings; nil = Automatic.
    public let choice: String?
    let language: String
    let modelsRoot: URL
    let progress: (@Sendable (Double) -> Void)?
    private var parakeet: AsrManager?
    private var whisper: WhisperKit?
    /// Settings' Vocabulary, for Parakeet's acoustic boost (spelling fixes happen for every engine in Processing).
    let vocabulary: Vocabulary
    private var booster: VocabularyBooster?
    private var boosterTried = false

    /// `language` (BCP 47; nil = system language) is used when a Meeting has none. `progress` reports model download (0…1).
    /// `choice` is the stored Settings value: a `Model` raw value, `OnDeviceModel.automaticValue`, or nil for the default.
    public init(language: String? = nil, choice: String? = nil, modelsRoot: URL = defaultModelsRoot,
                progress: (@Sendable (Double) -> Void)? = nil, vocabulary: [String] = []) {
        self.vocabulary = Vocabulary(vocabulary)
        self.language = Self.languageCode(language)
        self.choice = choice
        model = .resolve(choice, language: self.language)
        self.modelsRoot = modelsRoot
        self.progress = progress
    }

    public static func model(for language: String?) -> Model { .automatic(for: languageCode(language)) }

    static func languageCode(_ language: String?) -> String {
        let locale = language.map(Locale.init(identifier:)) ?? .current
        return locale.language.languageCode?.identifier ?? "en"
    }

    /// 1.x layout: FluidAudio downloads into the parent of this (never created) `current` folder.
    func parakeetDirectory(_ model: Model) -> URL {
        let folder = switch model {
        case .parakeetV2: "parakeet-v2"
        case .parakeetSmall: "parakeet-tdt-ctc-110m"
        default: "parakeet-v3"
        }
        return modelsRoot.appendingPathComponent("parakeet/\(folder)/current")
    }
    var whisperDirectory: URL {
        modelsRoot.appendingPathComponent("whisper/models/\(Self.whisperRepo)/openai_whisper-\(Self.whisperVariant)")
    }

    public var isDownloaded: Bool {
        if let version = model.parakeetVersion { return AsrModels.modelsExist(at: parakeetDirectory(model), version: version) }
        return FileManager.default.fileExists(atPath: whisperDirectory.appendingPathComponent("config.json").path)
    }

    /// Downloads the model if missing, without loading it (onboarding does this in the background).
    public func download() async throws {
        guard !isDownloaded else { return }
        let progress = progress
        if let version = model.parakeetVersion {
            try await AsrModels.download(to: parakeetDirectory(model), version: version) { progress?($0.fractionCompleted) }
        } else {
            _ = try await WhisperKit.download(variant: Self.whisperVariant, downloadBase: modelsRoot.appendingPathComponent("whisper"),
                                              from: Self.whisperRepo) { progress?($0.fractionCompleted) }
        }
    }

    public func transcribe(_ audio: URL, language: String?) async throws -> [TimedSegment] {
        let language = Self.languageCode(language ?? self.language)
        model = .resolve(choice, language: language)
        let samples = try TrackAudio.samples(of: audio)
        guard samples.count >= 16_000 else { return [] } // both models reject < 1 s
        try await download()
        if let version = model.parakeetVersion {
            if parakeet == nil {
                let asr = AsrManager(config: .default)
                try await asr.loadModels(try await AsrModels.load(from: parakeetDirectory(model), version: version))
                parakeet = asr
            }
            if !boosterTried {
                boosterTried = true
                booster = try? await VocabularyBooster.load(vocabulary) // without it, spelling fixes still apply
            }
            // FluidAudio's own long-audio chunking drops stretches of speech, so feed it single-pass pieces.
            var tokens: [TokenTiming] = [], boosted: [TimedSegment] = []
            for piece in Self.pieces(samples) {
                let audio = Array(samples[piece]) + [Float](repeating: 0, count: max(0, 16_000 - piece.count))
                let offset = Double(piece.lowerBound) / TrackAudio.sampleRate
                let result = try await parakeet!.transcribe(audio, source: .system)
                let shifted = (result.tokenTimings ?? []).map {
                    TokenTiming(token: $0.token, tokenId: $0.tokenId, startTime: $0.startTime + offset,
                                endTime: $0.endTime + offset, confidence: $0.confidence)
                }
                guard let booster else {
                    tokens += shifted
                    continue
                }
                // Boosted: segment each piece on its own, then swap in the terms its audio supports.
                let segments = Self.segments(shifted)
                var texts = segments.map(\.text)
                VocabularyBooster.apply(await booster.replacements(result.text, tokens: result.tokenTimings ?? [], samples: audio), to: &texts)
                boosted += zip(segments, texts).map { TimedSegment(start: $0.start, end: $0.end, text: $1) }
            }
            return booster == nil ? Self.segments(tokens) : boosted
        }
        if whisper == nil {
            whisper = try await WhisperKit(WhisperKitConfig(model: Self.whisperVariant, modelRepo: Self.whisperRepo,
                                                            modelFolder: whisperDirectory.path, verbose: false,
                                                            prewarm: true, download: false))
        }
        // Always pass the language: auto-detect transliterates non-Latin scripts.
        // Word timings give real start times (segment starts snap to the chunk start after silence).
        let options = DecodingOptions(language: language,
                                      skipSpecialTokens: true, wordTimestamps: true, chunkingStrategy: .vad)
        let results = try await whisper!.transcribe(audioArray: samples, decodeOptions: options)
        return results.flatMap(\.segments).map {
            TimedSegment(start: Double($0.words?.first?.start ?? $0.start), end: Double($0.words?.last?.end ?? $0.end),
                         text: $0.text.trimmingCharacters(in: .whitespaces))
        }.filter { !$0.text.isEmpty && Self.isAudible($0, in: samples) }
    }

    public func unload() async {
        await parakeet?.cleanup()
        parakeet = nil
        booster = nil
        boosterTried = false
        await whisper?.unloadModels()
        whisper = nil
    }

    /// Splits samples into pieces of at most 15 s (Parakeet's single pass), cut in the quietest 0.5 s after 5 s.
    static func pieces(_ samples: [Float]) -> [Range<Int>] {
        let window = 240_000, minimum = 80_000, quiet = 8_000
        var out: [Range<Int>] = [], start = 0
        while samples.count - start > window {
            var cut = start + window, quietest = Float.infinity
            for f in stride(from: start + minimum, through: start + window - quiet, by: 800) {
                let energy = samples[f..<f + quiet].reduce(0) { $0 + $1 * $1 }
                if energy < quietest { (quietest, cut) = (energy, f + quiet / 2) }
            }
            out.append(start..<cut)
            start = cut
        }
        return out + [start..<samples.count]
    }

    /// False for near-silent spans, where Whisper hallucinates ("Thanks for watching").
    static func isAudible(_ segment: TimedSegment, in samples: [Float]) -> Bool {
        let range = max(0, Int(segment.start * 16_000))..<min(samples.count, Int(segment.end * 16_000) + 1)
        return range.count > 0 && stride(from: range.lowerBound, to: range.upperBound, by: 1_600).contains { f in
            let frame = samples[f..<min(f + 1_600, range.upperBound)]
            return (frame.reduce(0) { $0 + $1 * $1 } / Float(frame.count)).squareRoot() > 0.01
        }
    }

    /// Pause after which a new segment starts even mid-sentence.
    static let segmentGap: TimeInterval = 1.0

    /// Groups Parakeet's tokens (a leading space or `▁` starts a word) into segments, cut after sentence punctuation or a pause.
    static func segments(_ tokens: [TokenTiming]) -> [TimedSegment] {
        var out: [TimedSegment] = []
        var current: TimedSegment?
        for token in tokens {
            let piece = token.token.replacingOccurrences(of: "▁", with: " ")
            if var segment = current {
                let newWord = piece.hasPrefix(" ")
                let sentenceEnd = segment.text.last.map { ".?!".contains($0) } ?? false
                if newWord && (sentenceEnd || token.startTime - segment.end > segmentGap) {
                    out.append(segment)
                    current = TimedSegment(start: token.startTime, end: token.endTime, text: piece)
                    continue
                }
                segment.text += piece
                segment.end = token.endTime
                current = segment
            } else {
                current = TimedSegment(start: token.startTime, end: token.endTime, text: piece)
            }
        }
        if let current { out.append(current) }
        return out.map { TimedSegment(start: $0.start, end: $0.end, text: $0.text.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.text.isEmpty }
    }
}

extension BackendMakers {
    /// `builtIn` plus the On-device backend, which lives outside OatsCore because of its model packages.
    public static func withOnDevice(progress: (@Sendable (Double) -> Void)? = nil) -> BackendMakers {
        var makers = builtIn
        makers.transcription[.onDevice] = { setup in
            OnDeviceTranscription(choice: setup.model, progress: progress, vocabulary: setup.vocabulary)
        }
        makers.separator = { OnDeviceSpeakers() }
        return makers
    }
}

extension OnDeviceModel {
    /// FluidAudio's version for a Parakeet model; nil for Whisper.
    var parakeetVersion: AsrModelVersion? {
        switch self {
        case .parakeet: .v3
        case .parakeetV2: .v2
        case .parakeetSmall: .tdtCtc110m
        case .whisper: nil
        }
    }
}
