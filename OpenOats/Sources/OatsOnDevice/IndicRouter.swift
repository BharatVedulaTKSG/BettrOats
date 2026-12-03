import Foundation
import OatsCore

/// Decides, for a stretch of speech Parakeet was unsure of, whether it's in one of your Indian languages, and if so
/// has Indic-Transcribe-Flex write it (mixed script). Parakeet's confidence is the cheap first test: English it's
/// sure of never pays for the check. Without the model downloaded, or before macOS 15, nothing is routed.
public final class IndicRouter: @unchecked Sendable {
    /// Below this Parakeet confidence a stretch is checked for an Indian language.
    public static let checkBelow = 0.8
    /// The language check must favour an Indian language at least this much.
    public static let minimumProbability = 0.55

    public let languages: [String]
    private var loading: Task<(any Sendable)?, Never>?
    private let lock = NSLock()

    public init(languages: [String]) { self.languages = languages }

    public var isOn: Bool { !languages.isEmpty }

    /// Loads the model now (it compiles once, the first time), so the first routed line doesn't wait.
    public func prepare() async {
        guard isOn else { return }
        _ = await flex()
    }

    /// Lines for `samples` (seconds `start`…`end` of the track) when they're in an Indian language; nil to keep
    /// Parakeet's reading.
    public func route(_ samples: [Float], parakeetConfidence: Double, parakeetText: String = "", start: TimeInterval,
                      end: TimeInterval) async -> [TimedSegment]? {
        guard isOn, samples.count >= 8_000, Self.suspect(parakeetText, confidence: parakeetConfidence),
              let result = await read(samples) else { return nil }
        return Self.lines(result.text, start: start, end: end, confidence: result.confidence, language: result.language)
    }

    /// Text for `samples` in a language already known (live partials once a speaker is in Telugu, say).
    public func transcribe(_ samples: [Float], language: String) async -> (text: String, confidence: Double)? {
        guard #available(macOS 15, *), let flex = await flex() as? IndicFlex,
              let result = try? flex.transcribe(Array(samples.suffix(30 * 16_000)), language: language) else { return nil }
        return (result.text, result.confidence)
    }

    /// The Indic model's reading of `samples` when they're in one of your Indian languages; nil for English. Its
    /// language check sometimes takes Indian-accented English for Hindi (seen on a test clip), so a reading that is
    /// mostly English letters is treated as English.
    public func read(_ samples: [Float]) async -> (text: String, confidence: Double, language: String)? {
        guard #available(macOS 15, *), let flex = await flex() as? IndicFlex,
              let result = try? flex.readIfIndian(Array(samples.suffix(30 * 16_000)), indian: languages, minimum: Self.minimumProbability),
              !result.text.isEmpty, Self.nativeShare(result.text) >= 0.35 else { return nil }
        return (result.text, result.confidence, result.language)
    }

    /// Worth checking for an Indian language: Parakeet was unsure, or a third or more of the words it heard aren't
    /// English words (Hinglish romanised as English-sounding nonsense, which Parakeet can be sure of).
    public static func suspect(_ text: String, confidence: Double) -> Bool {
        if confidence < checkBelow { return true }
        let words = text.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 2 }
        guard words.count >= 4 else { return false }
        let unknown = words.filter { !Vocabulary.isDictionaryWord($0) }.count
        return Double(unknown) / Double(words.count) >= 0.33
    }

    /// Share of the letters that are in an Indian script rather than Latin.
    static func nativeShare(_ text: String) -> Double {
        var native = 0, all = 0
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            all += 1
            if scalar.value >= 0x0900 && scalar.value <= 0x0DFF { native += 1 } // Devanagari … Malayalam, Telugu included
        }
        return all == 0 ? 0 : Double(native) / Double(all)
    }

    /// The model, loaded once by whoever asks first; everyone else waits for the same load.
    private func flex() async -> (any Sendable)? {
        let task = lock.withLock { () -> Task<(any Sendable)?, Never> in
            if let loading { return loading }
            let task = Task<(any Sendable)?, Never> {
                guard #available(macOS 15, *), IndicFlex.isDownloaded() else { return nil }
                return try? await IndicFlex()
            }
            loading = task
            return task
        }
        return await task.value
    }

    /// The model gives a whole stretch without timings: split it into sentences and spread them over the stretch by
    /// length.
    static func lines(_ text: String, start: TimeInterval, end: TimeInterval, confidence: Double, language: String) -> [TimedSegment] {
        var sentences: [String] = [], current = ""
        for character in text {
            current.append(character)
            if ".?!।॥".contains(character) {
                sentences.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { sentences.append(current.trimmingCharacters(in: .whitespaces)) }
        let total = Double(max(1, sentences.map(\.count).reduce(0, +)))
        var at = start
        return sentences.filter { !$0.isEmpty }.map { sentence in
            let length = (end - start) * Double(sentence.count) / total
            defer { at += length }
            return TimedSegment(start: at, end: at + length, text: sentence, confidence: confidence, language: language)
        }
    }
}
