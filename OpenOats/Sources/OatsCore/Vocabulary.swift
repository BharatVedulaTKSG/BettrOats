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
    /// ("my acme", "key cloak"), a near miss that isn't itself a word ("Kubernetis"), or a spelling that sounds the
    /// same ("Calora" for "Kelora", "my Calora" for "MyKelora"), becomes the term. Ordinary words are left alone, except
    /// split into a compound term that they sound exactly like ("my cholera" is "MyKelora"; "my collar" is not).
    public func apply(_ text: String, isWord: (String) -> Bool = Vocabulary.isDictionaryWord) -> String {
        guard !terms.isEmpty, !text.isEmpty else { return text }
        // Words with their ranges; punctuation and spaces between them stay as they are.
        let words = Self.words(text)
        guard !words.isEmpty else { return text }
        let targets = self.targets
        var replacements: [(Range<String.Index>, String)] = []
        var i = 0
        while i < words.count {
            // The cheapest match starting here, the longer span on a tie: "key cloak" beats nothing for "key", and
            // "MyAcme" beats "MyAcme uh" (a filler that sounds like nothing must not be swallowed into the term).
            var best: (length: Int, term: String, cost: Int)?
            for length in 1...min(4, words.count - i) {
                let heard = words[i..<(i + length)].map { String(text[$0]) }
                if let match = Self.bestMatch(heard, targets, isWord: isWord), match.cost <= (best?.cost ?? .max) {
                    best = (length, match.term, match.cost)
                }
            }
            guard let best else { i += 1; continue }
            let span = words[i..<(i + best.length)]
            // The term's possessive keeps its 's: "myacme's" → "MyAcme's".
            let last = String(text[span.last!]), kept = Self.stripPossessive(last).count == last.count ? 0 : 2
            let range = span.first!.lowerBound..<text.index(span.last!.upperBound, offsetBy: -kept)
            if text[range] != best.term { replacements.append((range, best.term)) }
            i += best.length
        }
        var out = text
        for (range, term) in replacements.reversed() { out.replaceSubrange(range, with: term) }
        return out
    }

    /// The term `heard` (one to four words) should be, if any.
    public func match(_ heard: [String], isWord: (String) -> Bool = Vocabulary.isDictionaryWord) -> String? {
        Self.bestMatch(heard, targets, isWord: isWord)?.term
    }

    public struct Target: Sendable {
        public var key: String, sound: String, term: String
        /// Near misses count only for the term itself, at least 5 letters; aliases match exactly.
        public var fuzzy: Bool
        /// One word written as one ("MyAcme", "Keycloak"), which speech recognition tends to split.
        public var compound: Bool
        /// Made of capitalised parts, like "MyAcme": a coined name, not a word that may have a plural.
        public var camelCase: Bool
    }

    public var targets: [Target] {
        terms.flatMap { term -> [Target] in
            let key = Self.key(term.text)
            guard key.count >= 2 else { return [] }
            let oneWord = !term.text.contains(where: \.isWhitespace)
            let camelCase = oneWord && zip(term.text, term.text.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
            return [Target(key: key, sound: Self.sound(key), term: term.text, fuzzy: key.count >= 5,
                           compound: camelCase || (oneWord && key.count >= 8), camelCase: camelCase)]
                + term.aliases.map(Self.key).filter { $0.count >= 2 }
                .map { Target(key: $0, sound: Self.sound($0), term: term.text, fuzzy: false, compound: false, camelCase: false) }
        }
    }

    /// The closest target `heard` is, by the rules on `apply`; ties go to the earlier term.
    static func bestMatch(_ heard: [String], _ targets: [Target], isWord: (String) -> Bool) -> (term: String, cost: Int)? {
        let keys = heard.map { key(stripPossessive($0)) }
        let key = keys.joined()
        guard !key.isEmpty else { return nil }
        let length = heard.count
        let ordinary = isWord(heard.joined(separator: " ").lowercased())
        let sound = Self.sound(key)
        // A word that sounds like a bare vowel ("uh", "a", "oh") can't be part of a term heard as several words.
        let everyWordSounds = length == 1 || keys.allSatisfy { Self.sound($0).contains { $0 != "a" } }
        var best: (term: String, cost: Int)?
        for target in targets {
            var cost: Int?
            if target.key == key {
                cost = 0
            } else if target.fuzzy, abs(target.key.count - key.count) <= (length == 1 ? 3 : 2) {
                let d = distance(target.key, key)
                let soundsSame = target.sound.count >= 4 && target.sound == sound
                if length <= 2, !ordinary, d <= (target.key.count >= 9 ? 2 : 1) {
                    cost = d // a spelling slip: "Kubernetis"
                } else if soundsSame, everyWordSounds, d <= (length == 1 ? max(2, target.key.count * 2 / 5) : 2),
                          length <= (target.compound ? 3 : 2), !ordinary || (target.compound && length >= 2) {
                    cost = d + 1 // spelled another way, sounds the same: "Calora", "my Calora", "my cholera"
                } else if length == 1, !ordinary, target.camelCase, target.key.count >= 8, sound.first == target.sound.first,
                          Self.distance(target.sound, sound) <= 1, d <= target.key.count / 2 {
                    cost = d + 2 // one made-up word a sound away from a long camel-case name: "Mykolor"
                }
            }
            if let cost, cost < (best?.cost ?? .max) { best = (target.term, cost) }
        }
        return best
    }

    static func stripPossessive(_ word: String) -> String {
        for suffix in ["'s", "’s"] where word.count > 3 && word.lowercased().hasSuffix(suffix) { return String(word.dropLast(2)) }
        return word
    }

    /// Roughly how a key sounds, so spellings speech recognition mixes up compare equal: each run of vowels (and a
    /// "y" after the first letter) is one "a", a silent or doubled letter goes, and c/k/q, s/z, ph/f are merged.
    /// "kelora", "calora", "kalora" and "kellora" all sound "kalara".
    public static func sound(_ key: String) -> String {
        let letters = Array(key)
        var out: [Character] = []
        var i = 0
        func next(_ offset: Int) -> Character? { i + offset < letters.count ? letters[i + offset] : nil }
        while i < letters.count {
            let c = letters[i]
            var symbol: Character
            switch c {
            case "a", "e", "i", "o", "u": symbol = "a"
            case "y": symbol = i == 0 ? "y" : "a"
            case "h": symbol = i == 0 ? "h" : "-" // after another letter it's silent or part of a digraph
            case "c": symbol = ["e", "i", "y"].contains(next(1)) ? "s" : "k"
            case "q": symbol = "k"
            case "z": symbol = "s"
            case "x": out.append("k"); symbol = "s"
            case "p" where next(1) == "h": symbol = "f"
            case "w" where next(1).map({ !"aeiouy".contains($0) }) ?? true: symbol = "a" // "ow", "aw"
            default: symbol = c
            }
            if symbol != "-", symbol != out.last { out.append(symbol) }
            i += 1
        }
        return String(out)
    }

    /// Lower-case letters and digits only, so "Key-Cloak", "key cloak" and "Keycloak" compare equal.
    public static func key(_ s: String) -> String {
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

    /// Every word of `heard` is in the word list, as written or as a plural or other simple inflection of one
    /// ("questions", "boxes", "tried", "meeting").
    public static func isDictionaryWord(_ heard: String) -> Bool {
        heard.split(separator: " ").allSatisfy { word in
            let w = String(word)
            if dictionary.contains(w) { return true }
            for (suffix, replacement) in [("s", ""), ("es", ""), ("ies", "y"), ("ed", ""), ("ed", "e"), ("ied", "y"),
                                          ("ing", ""), ("ing", "e"), ("er", ""), ("ly", "")]
            where w.count > suffix.count + 2 && w.hasSuffix(suffix) {
                if dictionary.contains(String(w.dropLast(suffix.count)) + replacement) { return true }
            }
            return false
        }
    }
}
