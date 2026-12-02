import Foundation

/// The On-device Transcription backend's models, as Settings offers them. The raw value is what
/// `TranscriptionConfig.model` stores for `.onDevice`. Nil there means the default, Parakeet v3; `automaticValue`
/// means Automatic (Parakeet v3 for its languages, Whisper large-v3-turbo for the rest).
public enum OnDeviceModel: String, Sendable, CaseIterable {
    case parakeet = "parakeet-tdt-v3"
    case parakeetV2 = "parakeet-tdt-v2"
    case parakeetSmall = "parakeet-tdt-ctc-110m"
    case whisper = "whisper-large-v3-turbo"

    /// Languages Parakeet v3 handles (NVIDIA parakeet-tdt-0.6b-v3 model card).
    public static let parakeetLanguages: Set<String> = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it",
        "lv", "lt", "mt", "pl", "pt", "ro", "ru", "sk", "sl", "es", "sv", "uk",
    ]

    /// The stored value for Automatic.
    public static let automaticValue = "automatic"
    public static let `default` = OnDeviceModel.parakeet

    /// The model a stored choice means for a Meeting in `language`: nil (or unknown) is the default, Parakeet v3.
    public static func resolve(_ choice: String?, language: String) -> OnDeviceModel {
        if choice == automaticValue { return automatic(for: language) }
        return choice.flatMap(OnDeviceModel.init(rawValue:)) ?? .default
    }

    /// What Automatic picks for a language (a BCP 47 language code).
    public static func automatic(for language: String) -> OnDeviceModel {
        parakeetLanguages.contains(language) ? .parakeet : .whisper
    }

    public var label: String {
        switch self {
        case .parakeet: "Parakeet v3"
        case .parakeetV2: "Parakeet v2 (English)"
        case .parakeetSmall: "Parakeet 110M (English, fastest)"
        case .whisper: "Whisper large-v3-turbo"
        }
    }

    /// One line for Settings.
    public var summary: String {
        switch self {
        case .parakeet: "25 European languages including English. Fast. About 0.5 GB."
        case .parakeetV2: "English only. Often a little more accurate on English than v3. About 0.5 GB."
        case .parakeetSmall: "English only. Smallest and quickest, less accurate. About 0.2 GB."
        case .whisper: "About 99 languages, including Telugu and Hindi. Slower. About 1.5 GB."
        }
    }

    public var isParakeet: Bool { self != .whisper }

    /// Whether the model can transcribe `language` (a BCP 47 language code).
    public func handles(_ language: String) -> Bool {
        switch self {
        case .parakeet: Self.parakeetLanguages.contains(language)
        case .parakeetV2, .parakeetSmall: language == "en"
        case .whisper: true
        }
    }
}
