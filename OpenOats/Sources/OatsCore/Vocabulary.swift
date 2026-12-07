import Foundation

/// The Vocabulary from Settings: names and terms the transcript must spell right, one per line, optionally with what
/// they tend to be heard as (`Keycloak: key cloak, key clock`). Applied to every transcript, live and after the call,
/// whatever the engine: on-device Parakeet is also biased toward the terms acoustically (`VocabularyBooster`).
public struct Vocabulary: Sendable, Equatable {
    public struct Term: Sendable, Equatable {
        public var text: String
        public var aliases: [String]
    }

    public var terms: [Term]

    public init(_ lines: [String]) {
        terms = lines.compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let text = parts.first, !text.isEmpty else { return nil }
            let aliases = parts.count > 1 ? parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : []
            return Term(text: text, aliases: aliases)
        }
    }

    public init(terms: [Term]) { self.terms = terms }

    /// This Vocabulary plus `more` terms it doesn't have yet (compared ignoring case and spaces).
    public func adding(_ more: [String]) -> Vocabulary {
        var known = Set(terms.map { Self.key($0.text) })
        var out = terms
        for text in more where !text.isEmpty && known.insert(Self.key(text)).inserted {
            out.append(Term(text: text, aliases: []))
        }
        return Vocabulary(terms: out)
    }

    public var isEmpty: Bool { terms.isEmpty }

    /// `text` with the terms spelled as written: a listed alias, the term in other case or split into words
    /// ("my acme", "key cloak"), or a near miss that isn't itself a word ("Kubernetis"), becomes the term.
    public func apply(_ text: String, isWord: (String) -> Bool = Vocabulary.isDictionaryWord) -> String {
        guard !terms.isEmpty, !text.isEmpty else { return text }
        // Words with their ranges; punctuation and spaces between them stay as they are.
        let words = Self.words(text)
        guard !words.isEmpty else { return text }
        var targets: [(key: String, term: String, fuzzy: Bool)] = []
        for term in terms {
            let key = Self.key(term.text)
            guard key.count >= 2 else { continue }
            targets.append((key, term.text, key.count >= 5))
            for alias in term.aliases where Self.key(alias).count >= 2 { targets.append((Self.key(alias), term.text, false)) }
        }
        var replacements: [(Range<String.Index>, String)] = []
        var i = 0
        while i < words.count {
            var matched = false
            for length in stride(from: min(4, words.count - i), through: 1, by: -1) {
                let span = words[i..<(i + length)]
                let key = span.map { Self.key(String(text[$0])) }.joined()
                let heard = span.map { String(text[$0]) }.joined(separator: " ")
                guard let target = targets.first(where: { target in
                    if target.key == key { return true }
                    // A near miss: close in spelling, about as long, and not an ordinary word the speaker may have said.
                    guard target.fuzzy, abs(target.key.count - key.count) <= 2, length <= 2, !isWord(heard.lowercased()) else { return false }
                    return Self.distance(target.key, key) <= (target.key.count >= 9 ? 2 : 1)
                }) else { continue }
                let range = span.first!.lowerBound..<span.last!.upperBound
                if text[range] != target.term { replacements.append((range, target.term)) }
                i += length
                matched = true
                break
            }
            if !matched { i += 1 }
        }
        var out = text
        for (range, term) in replacements.reversed() { out.replaceSubrange(range, with: term) }
        return out
    }

    /// Lower-case letters and digits only, so "Key-Cloak", "key cloak" and "Keycloak" compare equal.
    static func key(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func words(_ text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, range, _, _ in out.append(range) }
        return out
    }

    public static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count), current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// macOS's word list (`/usr/share/dict/words`), so an ordinary word is never "corrected" into a term.
    public static let dictionary: Set<String> = {
        guard let text = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) else { return [] }
        return Set(text.split(separator: "\n").map { $0.lowercased() })
    }()

    public static func isDictionaryWord(_ heard: String) -> Bool {
        heard.split(separator: " ").allSatisfy { dictionary.contains(String($0)) }
    }
}
