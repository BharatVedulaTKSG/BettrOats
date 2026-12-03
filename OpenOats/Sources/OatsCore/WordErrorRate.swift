import Foundation

/// Word error rate between a reference and a hypothesis transcript, after normalising case, punctuation and
/// whitespace: (substitutions + deletions + insertions) / reference words.
public enum WordErrorRate {
    public struct Result: Sendable, Equatable {
        public var errors: Int
        public var words: Int
        public var rate: Double { words == 0 ? 0 : Double(errors) / Double(words) }
    }

    public static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty && $0 != "'" }
    }

    public static func compute(reference: String, hypothesis: String) -> Result {
        let r = words(reference), h = words(hypothesis)
        guard !r.isEmpty else { return Result(errors: h.count, words: 0) }
        guard !h.isEmpty else { return Result(errors: r.count, words: r.count) }
        var previous = Array(0...h.count), current = [Int](repeating: 0, count: h.count + 1)
        for i in 1...r.count {
            current[0] = i
            for j in 1...h.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (r[i - 1] == h[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return Result(errors: previous[h.count], words: r.count)
    }
}
