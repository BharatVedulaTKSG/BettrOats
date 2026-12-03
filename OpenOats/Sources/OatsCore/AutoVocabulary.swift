import Foundation

/// Names and terms a Meeting suggests by itself, added to your Vocabulary while it is transcribed (Settings →
/// Transcription → "Add names from each meeting"): the people Teams showed in the call, the voices you have named
/// before, and the unusual words of its title (a product name like "MyAcme", an acronym like "GRO").
public enum AutoVocabulary {
    public static func terms(for folder: MeetingFolder, voices: VoiceBook = VoiceBook()) -> [String] {
        var out: [String] = []
        out += folder.teamsParticipants().map(personName)
        out += voices.voices.keys.sorted()
        if let title = try? folder.readStatus().title { out += titleTerms(title) }
        return out.filter { !$0.isEmpty }
    }

    /// "JANE COOPER (Guest)" → "Jane Cooper": no tags, and capitals only where a name has them.
    public static func personName(_ name: String) -> String {
        var s = name.replacingOccurrences(of: #"\s*[\(\[].*?[\)\]]"#, with: "", options: .regularExpression)
        s = s.components(separatedBy: "|").first ?? s
        s = s.trimmingCharacters(in: .whitespaces)
        let letters = s.filter(\.isLetter)
        if !letters.isEmpty, letters == letters.uppercased(), letters.count > 3 { s = s.capitalized }
        return s
    }

    /// Words of a title that a recogniser wouldn't spell right on its own: inner capitals, digits, or not an
    /// ordinary word.
    public static func titleTerms(_ title: String) -> [String] {
        title.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted)
            .filter { word in
                guard word.count >= 3 else { return false }
                let inner = word.dropFirst().contains { $0.isUppercase }
                let digits = word.contains { $0.isNumber } && word.contains { $0.isLetter }
                return inner || digits || !Vocabulary.isDictionaryWord(word.lowercased())
            }
    }
}
