import Foundation
import OatsCore

/// Decides, for a stretch of speech Parakeet was unsure of, whether it's in one of your Indian languages, and if so
/// has Indic-Transcribe-Flex write it, romanised (Telugu and Hindi in Latin letters, as people type them). Parakeet's confidence is the cheap first test: English it's
/// sure of never pays for the check. Without the model downloaded, or before macOS 15, nothing is routed.
public final class IndicRouter: @unchecked Sendable {
    /// Below this Parakeet confidence a stretch is checked for an Indian language.
    public static let checkBelow = 0.8
    /// The language check must favour an Indian language at least this much.
    public static let minimumProbability = 0.55

    public let languages: [String]
    /// Names and terms of this call (Vocabulary, participants): words of theirs are never Indian evidence, since
    /// the Indic model spells names its own way ("Jaane" for Jane).
    public var known: [String] = []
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
              let result = await read(samples, parakeetText: parakeetText) else { return nil }
        return Self.lines(result.text, start: start, end: end, confidence: result.confidence, language: result.language)
    }

    /// Text for `samples` in a language already known (live partials once a speaker is in Telugu, say).
    public func transcribe(_ samples: [Float], language: String) async -> (text: String, confidence: Double)? {
        guard #available(macOS 15, *), let flex = await flex() as? IndicFlex,
              let result = try? flex.transcribe(Array(samples.suffix(30 * 16_000)), language: language, script: .romanised) else { return nil }
        return (result.text, result.confidence)
    }

    /// The Indic model's romanised reading of `samples` when they're in one of your Indian languages; nil for
    /// English. Its language check alone is not enough: on short English ("right", "and", "hmm") it often picks
    /// Telugu or Hindi, so the reading must also be Indian words, not the English Parakeet heard (`isIndian`).
    public func read(_ samples: [Float], parakeetText: String) async -> (text: String, confidence: Double, language: String)? {
        guard #available(macOS 15, *), let flex = await flex() as? IndicFlex,
              let both = try? flex.readIfIndian(Array(samples.suffix(30 * 16_000)), indian: languages, minimum: Self.minimumProbability),
              !both.reading.text.isEmpty,
              Self.isIndian(both.reading.text, english: [parakeetText, Self.englishOnly(both.english.text)] + known) else { return nil }
        return (both.reading.text, both.reading.confidence, both.reading.language)
    }

    /// Whether a romanised reading is Indian-language speech rather than English: at least three of its words, and
    /// more than half of them, appear in none of the `english` readings (Parakeet's, the Indic model's own reading
    /// as English, the call's names), allowing a letter's difference in longer words; and at least one of them is
    /// not an English word at all. A dictionary alone can't decide it, since macOS's word list also holds "hain",
    /// "theek", "ante" and most short Hindi and Telugu words, but it does catch English the model heard differently
    /// ("I already talked"). Words count once, so a reading stuck repeating itself ("haan haan…") can't pass.
    /// Tuned on every unsure line of four real calls (`oats indic --audit`): on three English calls the lines sent
    /// to the Indic model fell from 51 to 5, while the Telugu call kept its Telugu sentences. Short asides of one
    /// or two words stay with Parakeet.
    public static func isIndian(_ romanised: String, english: [String]) -> Bool {
        let heard = Set(english.flatMap(words))
        let read = Set(words(romanised))
        let indian = read.filter { word in
            !heard.contains(word) && !heard.contains { $0.count >= 4 && word.count >= 4 && Vocabulary.distance($0, word) <= 1 }
        }
        return indian.count >= 3 && indian.count * 2 > read.count && indian.contains { $0.count >= 3 && !isEnglishWord($0) }
    }

    /// The English words of the Indic model's reading-as-English. Forced to English on real Telugu it still writes
    /// Telugu ("okay ala adagaal inka manam"), and those words must not count as English evidence.
    public static func englishOnly(_ text: String) -> String {
        words(text).filter { $0.count < 3 || isEnglishWord($0) }.joined(separator: " ")
    }

    /// In macOS's word list, directly or as an inflection of one ("talked", "makes", "making"): that list has
    /// only base forms.
    static func isEnglishWord(_ word: String) -> Bool {
        if Vocabulary.isDictionaryWord(word) { return true }
        for suffix in ["ing", "ed", "es", "s", "ly", "er", "d"] where word.hasSuffix(suffix) && word.count > suffix.count + 2 {
            let stem = String(word.dropLast(suffix.count))
            if Vocabulary.isDictionaryWord(stem) || Vocabulary.isDictionaryWord(stem + "e") { return true }
        }
        return false
    }

    public static func isIndian(_ romanised: String, parakeet: String) -> Bool { isIndian(romanised, english: [parakeet]) }

    static func words(_ text: String) -> [String] {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split { !$0.isLetter && $0 != "'" }.map { $0.replacingOccurrences(of: "'", with: "") }.filter { !$0.isEmpty }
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
