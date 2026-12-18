import Foundation
import Security

/// The user's preferences that Processing and the Recorder read. API keys are not here (Keychain).
public struct Settings: Codable, Sendable, Equatable {
    public var notesFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/OpenOats")
    /// BCP 47 code; nil = the system language.
    public var language: String?
    public var vocabulary: [String] = []
    /// Add each Meeting's own names to the Vocabulary while transcribing it (`AutoVocabulary`).
    public var autoVocabulary = true
    /// Indian languages spoken in your calls (e.g. ["te", "hi"]): stretches Parakeet is unsure of are checked and,
    /// when they're one of these, transcribed by Indic-Transcribe-Flex. Empty = off.
    public var indianLanguages: [String] = []
    public var transcription = TranscriptionConfig(type: .onDevice)
    public var notes = NotesConfig(type: .none)
    /// nil = `NotesWriter.defaultPrompt` (Reset sets it back to nil).
    public var notesPrompt: String?
    /// The `NoteTemplate` id for Meetings without their own; nil = `notesPrompt`.
    public var defaultTemplate: String?
    public var deleteAudioAfterProcessing = false
    /// Meeting detection: a "Record this meeting?" prompt when a Call starts.
    public var askToRecordCalls = true
    /// `CallApp` ids the user said not to ask about again.
    public var ignoredCallApps: [String] = []
    /// Name Meetings after the calendar event they happened in. nil until the user chooses, so the app can offer it once.
    public var titleFromCalendar: Bool?
    /// Show a live preview while recording (ADR 0007). The Meeting file always comes from the full recording.
    public var liveTranscript = true
    /// Subtitles over everything (default) or a window.
    public var liveDisplay: LiveDisplay = .subtitles
    public var subtitleStyle = SubtitleStyle()
    /// Title recordings of Teams calls from the Teams call window ("Weekly Status", "Call with Jane Doe").
    public var titleFromTeams = true
    /// Remove the other side heard through the speakers from the Mic track before transcribing it (`EchoGate`), so
    /// it isn't shown as You. The recorded audio itself is untouched.
    public var echoCancellation = true
    /// While you're muted in a Teams call, the Mic track records silence.
    public var followTeamsMute = true
    /// Split the other side into voices after the call and name them (Teams signals, remembered voices).
    public var separateSpeakers = true
    /// Log Teams' roster and mute states during a Teams recording, to name the voices.
    public var teamsSpeakerNames = true
    /// Also read Teams' speaking ring from the call window's pixels (needs Screen Recording).
    public var teamsSpeakingRing = true
    /// While recording a Teams call, keep a picture of the call window whenever what it shows changes (a new slide).
    /// Off by default; needs Screen Recording.
    public var shareSnapshots = false
    /// While recording, also film the Teams call window or the whole screen (`ScreenVideoSource`). Off by default;
    /// needs Screen Recording.
    public var screenVideo = ScreenVideoSource.off
    /// Let Claude, through `oats mcp`, file Meetings in folders, add to their Notes and write them again. Off by default.
    public var mcpWrite = false
    /// Where Send to… can send a Meeting's Notes (`Integration`). Their secrets are in the Keychain.
    public var integrations = IntegrationSettings()
    /// Ask across Meetings, when it must search, first asks the Notes backend for related words to search with too
    /// (`Ask.expansions`, in the `oats ask` child). Off by default.
    public var findByMeaning = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        notesFolder = try c.decodeIfPresent(URL.self, forKey: .notesFolder) ?? d.notesFolder
        language = try c.decodeIfPresent(String.self, forKey: .language)
        vocabulary = try c.decodeIfPresent([String].self, forKey: .vocabulary) ?? []
        autoVocabulary = try c.decodeIfPresent(Bool.self, forKey: .autoVocabulary) ?? true
        indianLanguages = try c.decodeIfPresent([String].self, forKey: .indianLanguages) ?? []
        transcription = try c.decodeIfPresent(TranscriptionConfig.self, forKey: .transcription) ?? d.transcription
        notes = try c.decodeIfPresent(NotesConfig.self, forKey: .notes) ?? d.notes
        notesPrompt = try c.decodeIfPresent(String.self, forKey: .notesPrompt)
        defaultTemplate = try c.decodeIfPresent(String.self, forKey: .defaultTemplate)
        deleteAudioAfterProcessing = try c.decodeIfPresent(Bool.self, forKey: .deleteAudioAfterProcessing) ?? false
        askToRecordCalls = try c.decodeIfPresent(Bool.self, forKey: .askToRecordCalls) ?? true
        ignoredCallApps = try c.decodeIfPresent([String].self, forKey: .ignoredCallApps) ?? []
        titleFromCalendar = try c.decodeIfPresent(Bool.self, forKey: .titleFromCalendar)
        liveTranscript = try c.decodeIfPresent(Bool.self, forKey: .liveTranscript) ?? true
        liveDisplay = try c.decodeIfPresent(LiveDisplay.self, forKey: .liveDisplay) ?? .subtitles
        subtitleStyle = try c.decodeIfPresent(SubtitleStyle.self, forKey: .subtitleStyle) ?? SubtitleStyle()
        titleFromTeams = try c.decodeIfPresent(Bool.self, forKey: .titleFromTeams) ?? true
        echoCancellation = try c.decodeIfPresent(Bool.self, forKey: .echoCancellation) ?? true
        followTeamsMute = try c.decodeIfPresent(Bool.self, forKey: .followTeamsMute) ?? true
        separateSpeakers = try c.decodeIfPresent(Bool.self, forKey: .separateSpeakers) ?? true
        teamsSpeakerNames = try c.decodeIfPresent(Bool.self, forKey: .teamsSpeakerNames) ?? true
        teamsSpeakingRing = try c.decodeIfPresent(Bool.self, forKey: .teamsSpeakingRing) ?? true
        shareSnapshots = try c.decodeIfPresent(Bool.self, forKey: .shareSnapshots) ?? false
        screenVideo = (try? c.decodeIfPresent(ScreenVideoSource.self, forKey: .screenVideo)) ?? .off
        mcpWrite = try c.decodeIfPresent(Bool.self, forKey: .mcpWrite) ?? false
        integrations = try c.decodeIfPresent(IntegrationSettings.self, forKey: .integrations) ?? IntegrationSettings()
        findByMeaning = try c.decodeIfPresent(Bool.self, forKey: .findByMeaning) ?? false
    }

    /// The language a new Meeting is recorded in.
    public var meetingLanguage: String {
        language ?? Locale.preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier } ?? "en"
    }
}

/// Where API keys live; the Keychain in the app, an in-memory fake in tests.
public protocol SecretStore: Sendable {
    func secret(_ account: String) -> String?
    func setSecret(_ value: String?, _ account: String)
}

public struct Keychain: SecretStore {
    public var service = "com.openoats.app"
    public init() {
        if let suite = ProcessInfo.processInfo.environment["OATS_DEFAULTS_SUITE"] { service += ".\(suite)" }
    }

    public func secret(_ account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setSecret(_ value: String?, _ account: String) {
        SecItemDelete(base(account) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var query = base(account)
        query[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(query as CFDictionary, nil)
    }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
}

/// Loads and saves `Settings` (shared by the app and the `oats` CLI) and turns them into backends.
public struct SettingsStore: @unchecked Sendable {
    public static let domain = "com.openoats.app"
    static let key = "v2.settings"
    public let defaults: UserDefaults
    public let secrets: any SecretStore
    public let makers: BackendMakers
    /// Where the Notes requests of `processingOptions()` are counted; nil counts nothing (tests).
    public let usageLedger: UsageLedger?

    /// `OATS_DEFAULTS_SUITE` (UI tests, manual runs) keeps the app and its `oats` child off the real settings domain.
    public init(defaults: UserDefaults? = nil, secrets: any SecretStore = Keychain(), makers: BackendMakers = .builtIn,
                usageLedger: UsageLedger? = nil) {
        self.usageLedger = usageLedger
        self.defaults = defaults ?? ProcessInfo.processInfo.environment["OATS_DEFAULTS_SUITE"].flatMap(UserDefaults.init(suiteName:))
            ?? (Bundle.main.bundleIdentifier == Self.domain ? .standard : UserDefaults(suiteName: Self.domain)!)
        self.secrets = secrets
        self.makers = makers
    }

    public func load() -> Settings {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    public func save(_ settings: Settings) {
        defaults.set(try? JSONEncoder().encode(settings), forKey: Self.key)
    }

    /// Keys are kept per Preset (or per type for a custom address), so switching Presets keeps each key.
    public static func keyAccount<K>(for config: BackendConfig<K>) -> String {
        "v2.\(K.self == NotesBackendType.self ? "notes" : "transcription").\(config.preset ?? "\(config.type)")"
    }

    public func apiKey<K>(for config: BackendConfig<K>) -> String? { secrets.secret(Self.keyAccount(for: config)) }
    public func setAPIKey<K>(_ key: String?, for config: BackendConfig<K>) { secrets.setSecret(key, Self.keyAccount(for: config)) }

    /// The Anthropic Admin key (`sk-ant-admin…`), which only reads the organisation's usage and cost.
    public static let adminKeyAccount = "v2.anthropic.admin"
    public var adminKey: String? {
        get { secrets.secret(Self.adminKeyAccount) }
        nonmutating set { secrets.setSecret(newValue, Self.adminKeyAccount) }
    }

    public func transcriptionBackend(_ config: TranscriptionConfig) -> any TranscriptionBackend {
        makers.transcription[config.type]?(setup(config, Preset.all)) ?? UnavailableBackend(name: config.type.rawValue)
    }

    /// nil for the `none` type (the Notes step is skipped).
    public func notesBackend(_ config: NotesConfig) -> (any NotesBackend)? {
        guard config.type != .none else { return nil }
        return makers.notes[config.type]?(setup(config, Preset.all)) ?? UnavailableBackend(name: config.type.rawValue)
    }

    /// Onboarding shows until the recording-consent acknowledgement is stored.
    public var consentAcknowledged: Bool {
        get { defaults.object(forKey: "v2.consentAcknowledged") != nil }
        nonmutating set { defaults.set(newValue ? Date() : nil, forKey: "v2.consentAcknowledged") }
    }

    /// What `ProcessingQueue` and `oats process` run with, from the saved settings. The Notes follow the Meeting's
    /// template, else the default template, else the notes prompt.
    public func processingOptions(templates folder: URL = NoteTemplate.folderURL) -> ProcessingOptions {
        let s = load()
        let terms = Vocabulary(s.vocabulary).terms.map(\.text), templates = NoteTemplate.all(in: folder)
        let step: @Sendable (String?) -> NotesStep? = { id in templates.first { $0.id == id }.map { NotesWriter.step(template: $0, vocabulary: terms) } }
        var options = ProcessingOptions(
            transcription: transcriptionBackend(s.transcription), notes: notesBackend(s.notes),
            notesStep: step(s.defaultTemplate) ?? NotesWriter.step(prompt: s.notesPrompt ?? NotesWriter.defaultPrompt, vocabulary: terms),
            notesFolder: s.notesFolder, keepAudio: !s.deleteAudioAfterProcessing, removeEcho: s.echoCancellation,
            separator: s.separateSpeakers ? makers.separator?() : nil, voiceBookURL: VoiceBook.defaultURL
        )
        options.vocabulary = Vocabulary(s.vocabulary)
        options.autoVocabulary = s.autoVocabulary
        options.usageLedger = usageLedger
        options.templateStep = step
        options.aboutMe = AboutMe.text()
        return options
    }

    /// The address and model a Notes config resolves to (its own, else its Preset's).
    public func resolved(_ config: NotesConfig) -> (address: String?, model: String?) {
        let preset = Preset<NotesBackendType>.all.first { $0.name == config.preset && $0.type == config.type }
        return (config.address ?? preset?.address, config.model.flatMap { $0.isEmpty ? nil : $0 } ?? preset?.model)
    }

    func setup<K>(_ config: BackendConfig<K>, _ presets: [Preset<K>]) -> BackendSetup<K> {
        let preset = presets.first { $0.name == config.preset && $0.type == config.type }
        let address = config.address ?? preset?.address
        let model = config.model.flatMap { $0.isEmpty ? nil : $0 } ?? preset?.model
        return BackendSetup(type: config.type, address: address, model: model, apiKey: apiKey(for: config),
                            contextTokens: BackendSetup<K>.contextTokens(address), vocabulary: load().vocabulary,
                            indianLanguages: load().indianLanguages)
    }
}
