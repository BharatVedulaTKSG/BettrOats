import FluidAudio
import Foundation
import OatsCore

/// Biases Parakeet toward the Vocabulary by sound, not just spelling: a small CTC model scores how well each term
/// fits the audio, and a word Parakeet wrote is swapped for a term that fits clearly better (FluidAudio's constrained
/// CTC rescoring). The CTC model (~110M parameters) downloads once, the first time a Vocabulary is used.
public final class VocabularyBooster: @unchecked Sendable {
    private let spotter: CtcKeywordSpotter
    private let rescorer: VocabularyRescorer
    private let context: CustomVocabularyContext

    private init(spotter: CtcKeywordSpotter, rescorer: VocabularyRescorer, context: CustomVocabularyContext) {
        self.spotter = spotter
        self.rescorer = rescorer
        self.context = context
    }

    /// nil for an empty Vocabulary.
    public static func load(_ vocabulary: Vocabulary) async throws -> VocabularyBooster? {
        guard !vocabulary.isEmpty else { return nil }
        let directory = CtcModels.defaultCacheDirectory(for: .ctc110m)
        let models = try await CtcModels.downloadAndLoad(variant: .ctc110m)
        let tokenizer = try await CtcTokenizer.load(from: directory)
        let terms = vocabulary.terms.compactMap { term -> CustomVocabularyTerm? in
            let ids = tokenizer.encode(term.text)
            guard !ids.isEmpty else { return nil }
            return CustomVocabularyTerm(text: term.text, weight: 10, aliases: term.aliases.isEmpty ? nil : term.aliases,
                                        tokenIds: nil, ctcTokenIds: ids)
        }
        guard !terms.isEmpty else { return nil }
        let context = CustomVocabularyContext(terms: terms)
        let spotter = CtcKeywordSpotter(models: models, blankId: models.vocabulary.count)
        let rescorer = try await VocabularyRescorer.create(spotter: spotter, vocabulary: context, config: .default,
                                                           ctcModelDirectory: directory)
        return VocabularyBooster(spotter: spotter, rescorer: rescorer, context: context)
    }

    /// The words to swap in `text` (Parakeet's transcript of `samples`, `tokens` timed from their start).
    /// A transcript of ordinary words only is returned as it is without running the CTC model: every swap it could
    /// propose would replace an ordinary word, which the guard below refuses anyway. `always` skips that shortcut
    /// (`oats bench` uses it to measure the old cost).
    public func replacements(_ text: String, tokens: [TokenTiming], samples: [Float], always: Bool = false) async -> [(from: String, to: String)] {
        guard !tokens.isEmpty, !text.isEmpty, always || Self.couldChange(text),
              let spot = try? await spotter.spotKeywordsWithLogProbs(audioSamples: samples, customVocabulary: context),
              !spot.logProbs.isEmpty else { return [] }
        let config = ContextBiasingConstants.rescorerConfig(forVocabSize: context.terms.count)
        let output = rescorer.ctcTokenRescore(transcript: text, tokenTimings: tokens, logProbs: spot.logProbs,
                                              frameDuration: spot.frameDuration, cbw: config.cbw, marginSeconds: 0.5,
                                              minSimilarity: config.minSimilarity)
        guard output.wasModified else { return [] }
        let edges = CharacterSet.alphanumerics.inverted
        return output.replacements.compactMap { r in
            let from = r.originalWord.trimmingCharacters(in: edges), to = (r.replacementWord ?? "").trimmingCharacters(in: edges)
            // Never turn ordinary words into a term ("background noise" is not "NIS"); only what Parakeet got wrong.
            guard r.shouldReplace, !from.isEmpty, !to.isEmpty, from != to, !Self.isOrdinary(from) else { return nil }
            return (from, to)
        }
    }

    /// Whether `text` has a word the booster may replace: anything but ordinary words.
    static func couldChange(_ text: String) -> Bool {
        let edges = CharacterSet.alphanumerics.inverted
        return text.split(whereSeparator: \.isWhitespace).contains { word in
            let w = word.trimmingCharacters(in: edges)
            return !w.isEmpty && !isOrdinary(w)
        }
    }

    /// A dictionary word (or several), a contraction of one ("don't", "we're"), or a number: never swapped for a term.
    static func isOrdinary(_ heard: String) -> Bool {
        heard.lowercased().split(separator: " ").allSatisfy { word in
            if word.allSatisfy({ $0.isNumber || $0 == "," || $0 == "." || $0 == "%" }) { return true }
            let stem = word.split(whereSeparator: { $0 == "'" || $0 == "’" }).first.map(String.init) ?? String(word)
            return Vocabulary.isDictionaryWord(String(word)) || Vocabulary.isDictionaryWord(stem)
        }
    }

    /// `text` with `replacements` applied, each to its next whole-word occurrence, in order.
    static func apply(_ replacements: [(from: String, to: String)], to texts: inout [String]) {
        var segment = 0, cursor = texts.first?.startIndex
        for (from, to) in replacements {
            while segment < texts.count {
                let text = texts[segment]
                let start = cursor ?? text.startIndex
                if let range = text.range(of: from, options: [.caseInsensitive], range: start..<text.endIndex),
                   range.lowerBound == text.startIndex || !text[text.index(before: range.lowerBound)].isLetter,
                   range.upperBound == text.endIndex || !text[range.upperBound].isLetter {
                    texts[segment].replaceSubrange(range, with: to)
                    cursor = texts[segment].index(range.lowerBound, offsetBy: to.count)
                    break
                }
                segment += 1
                cursor = segment < texts.count ? texts[segment].startIndex : nil
            }
        }
    }
}
