import Foundation

/// What an API key looks like it is for, from its prefix, and how to show one without revealing it.
/// Nothing here logs or prints a key.
public enum APIKeys {
    /// Who issued a key, as far as its prefix tells.
    public enum Issuer: String, Sendable, Equatable, CaseIterable {
        case anthropic, anthropicAdmin, openAI, openRouter, gemini, groq, elevenLabs, requesty

        public var name: String {
            switch self {
            case .anthropic: "Anthropic"
            case .anthropicAdmin: "Anthropic Admin"
            case .openAI: "OpenAI"
            case .openRouter: "OpenRouter"
            case .gemini: "Gemini"
            case .groq: "Groq"
            case .elevenLabs: "ElevenLabs"
            case .requesty: "Requesty"
            }
        }

        /// The Preset this key belongs with, if there is one (an Admin key belongs to none: it can't write notes).
        public var preset: String? {
            switch self {
            case .anthropicAdmin: nil
            default: name
            }
        }

        /// Where to create one.
        public var consoleURL: URL? {
            switch self {
            case .anthropic: URL(string: "https://platform.claude.com/settings/keys")
            case .anthropicAdmin: URL(string: "https://platform.claude.com/settings/admin-keys")
            case .openAI: URL(string: "https://platform.openai.com/api-keys")
            case .openRouter: URL(string: "https://openrouter.ai/settings/keys")
            case .gemini: URL(string: "https://aistudio.google.com/apikey")
            case .groq: URL(string: "https://console.groq.com/keys")
            case .elevenLabs: URL(string: "https://elevenlabs.io/app/settings/api-keys")
            case .requesty: URL(string: "https://app.requesty.ai/api-keys")
            }
        }

        /// The issuer of a Preset's keys, by Preset name.
        public init?(preset: String?) {
            guard let preset, let issuer = Self.allCases.first(where: { $0.preset == preset }) else { return nil }
            self = issuer
        }
    }

    /// The issuer a key's prefix points to; nil when it could be anyone's.
    public static func issuer(of key: String) -> Issuer? {
        let k = clean(key)
        if k.hasPrefix("sk-ant-admin") { return .anthropicAdmin }
        if k.hasPrefix("sk-ant-") { return .anthropic }
        if k.hasPrefix("sk-or-") { return .openRouter }
        if k.hasPrefix("gsk_") { return .groq }
        if k.hasPrefix("AIza") { return .gemini }
        if k.hasPrefix("sk_") { return .elevenLabs }
        if k.hasPrefix("sk-proj-") || k.hasPrefix("sk-svcacct-") || k.hasPrefix("sk-admin-") || k.hasPrefix("sk-") { return .openAI }
        return nil
    }

    /// A key as pasted from a web page, a `.env` file or a shell line: surrounding space, quotes, `NAME=`, `export`,
    /// `Bearer ` and line breaks removed. A plain key comes back unchanged.
    public static func clean(_ pasted: String) -> String {
        var s = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("export ") { s.removeFirst(7) }
        if let eq = s.firstIndex(of: "="), s[..<eq].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), !s[..<eq].isEmpty {
            s = String(s[s.index(after: eq)...])
        }
        if s.lowercased().hasPrefix("bearer ") { s.removeFirst(7) }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'` \t;"))
        return s.filter { !$0.isWhitespace }
    }

    /// Plausibly a key at all: long enough, one token, printable ASCII. Stops a paste of a sentence or a URL being saved.
    public static func looksLikeKey(_ key: String) -> Bool {
        let k = clean(key)
        return k.count >= 20 && k.count <= 400 && !k.contains("://")
            && k.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 32 && $0.value < 127 }
    }

    /// `sk-ant-…abcd`: the issuer's prefix (up to its second dash, never more than 8 characters) and the last four.
    public static func masked(_ key: String) -> String {
        let k = clean(key)
        guard k.count > 12 else { return String(repeating: "•", count: max(k.count, 4)) }
        var prefix = ""
        var dashes = 0
        for ch in k.prefix(8) {
            if ch == "-" || ch == "_" { dashes += 1 }
            prefix.append(ch)
            if dashes == 2 || (k.hasPrefix("AIza") && prefix.count == 4) { break }
        }
        if dashes == 0, !k.hasPrefix("AIza") { prefix = String(k.prefix(3)) }
        return prefix + "\u{2026}" + k.suffix(4)
    }
}
