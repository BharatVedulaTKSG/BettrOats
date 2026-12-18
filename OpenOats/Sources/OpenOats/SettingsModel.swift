import AppKit
import AVFoundation
import OatsCapture
import OatsCore
import SwiftUI
import UserNotifications

/// What Settings and onboarding bind to, one instance for both windows. Every change is saved at once; API keys go
/// to the Keychain.
@MainActor
final class SettingsModel: ObservableObject {
    static let shared = SettingsModel()
    let store = AppModel.shared.settings
    @Published var settings: OatsCore.Settings {
        didSet {
            guard settings != oldValue else { return }
            store.save(settings)
            if settings.notes != oldValue.notes {
                notesTest = nil
                if settings.notes.type != oldValue.notes.type || settings.notes.preset != oldValue.notes.preset
                    || settings.notes.address != oldValue.notes.address { checkKeyIfNeeded(.notes) }
            }
            if settings.transcription != oldValue.transcription { transcriptionTest = nil }
            if settings.askToRecordCalls != oldValue.askToRecordCalls { AppModel.shared.watchCalls() }
            if settings.liveTranscript != oldValue.liveTranscript { AppModel.shared.liveTranscriptChanged(settings.liveTranscript) }
        }
    }
    @Published var hotkey = Hotkey.saved { didSet { Hotkey.saved = hotkey } }
    @Published var selfHotkey = Hotkey.saved(.selfRecording) { didSet { Hotkey.save(selfHotkey, for: .selfRecording) } }
    /// Which shortcut is waiting for keys, if any.
    @Published private(set) var recordingHotkeyRole: Hotkey.Role?
    var recordingHotkey: Bool { recordingHotkeyRole == .record }
    @Published var vocabulary: String { didSet { settings.vocabulary = vocabulary.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } }
    @Published var notesTest: TestState?
    // Notes service: saved keys (read once per account), what checking each found, paste notices, usage.
    @Published var keyCache: [String: String] = [:]
    var keyCacheRead: Set<String> = []
    @Published var keyChecks: [String: KeyCheckState] = [:]
    @Published var keyNotices: [KeySlot: KeyNotice] = [:]
    @Published var typingKey: KeySlot?
    @Published var usage = UsageSummary([])
    @Published var meetingTitles: [String: String] = [:]
    @Published var orgUsage: OrgUsageState?
    @Published private(set) var transcriptionTest: String?
    @Published private(set) var mic = AVCaptureDevice.authorizationStatus(for: .audio)
    /// nil until asked; then "" (asked) or the reason capture couldn't start.
    @Published private(set) var systemAudio: String?
    @Published private(set) var calendarAllowed = CalendarTitles.allowed
    @Published private(set) var calendarDenied = CalendarTitles.denied
    private var monitor: Any?
    @Published private(set) var rememberedVoices = VoiceBook.load().voices.count

    /// Re-reads the voice count after a voice is renamed or forgotten.
    func voicesChanged() { rememberedVoices = VoiceBook.load().voices.count }

    /// Deletes every remembered voice (after asking).
    func forgetVoices() {
        let alert = NSAlert()
        alert.messageText = "Forget \(rememberedVoices) remembered voice\(rememberedVoices == 1 ? "" : "s")?"
        alert.informativeText = "BettrOats will no longer recognise these people by their voice. Names already in your Meetings stay."
        alert.addButton(withTitle: "Forget All")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        try? VoiceBook().save()
        rememberedVoices = 0
    }

    // MARK: Claude

    /// The `oats` next to this app: what Claude runs as the OpenOats MCP server.
    static var oatsCommand: String { Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("oats").path }
    @Published private(set) var inClaudeApp = ClaudeConnection.isInDesktop(command: SettingsModel.oatsCommand)
    @Published private(set) var inClaudeCode = ClaudeConnection.isInClaudeCode(command: SettingsModel.oatsCommand)
    @Published private(set) var claudeBusy = false
    /// The outcome of the last Install / Remove, shown under the buttons.
    @Published private(set) var claudeMessage: String?

    /// After the app moved or was renamed: points Claude's entries at this copy's `oats`.
    func followMovedApp() {
        ClaudeConnection.followMovedApp(command: Self.oatsCommand)
        if let old = ClaudeConnection.claudeCodeCommand(), old != Self.oatsCommand, old.hasSuffix("/Contents/MacOS/oats"),
           let cli = ClaudeConnection.claudeCodeCLI() {
            let add = ClaudeConnection.claudeCodeAddArguments(command: Self.oatsCommand)
            Task.detached {
                for arguments in [ClaudeConnection.claudeCodeRemoveArguments, add] {
                    let process = Process()
                    process.executableURL = cli
                    process.arguments = arguments
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = FileHandle.nullDevice
                    try? process.run()
                    process.waitUntilExit()
                }
                await MainActor.run { SettingsModel.shared.refreshClaude() }
            }
        }
        refreshClaude()
    }

    func refreshClaude() {
        inClaudeApp = ClaudeConnection.isInDesktop(command: Self.oatsCommand)
        inClaudeCode = ClaudeConnection.isInClaudeCode(command: Self.oatsCommand)
    }

    func toggleClaudeApp() {
        do {
            if inClaudeApp {
                try ClaudeConnection.removeFromDesktop()
                claudeMessage = "Removed. Restart Claude to finish."
            } else {
                try ClaudeConnection.addToDesktop(command: Self.oatsCommand)
                claudeMessage = "Added. Restart Claude to use it."
            }
        } catch {
            claudeMessage = error.localizedDescription
        }
        refreshClaude()
    }

    func toggleClaudeCode() {
        guard let cli = ClaudeConnection.claudeCodeCLI() else {
            claudeMessage = "Claude Code isn't installed."
            return
        }
        let arguments = inClaudeCode ? ClaudeConnection.claudeCodeRemoveArguments : ClaudeConnection.claudeCodeAddArguments(command: Self.oatsCommand)
        let removing = inClaudeCode
        claudeBusy = true
        Task {
            let (status, output) = await Task.detached { () -> (Int32, String) in
                let process = Process()
                process.executableURL = cli
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do { try process.run() } catch { return (-1, error.localizedDescription) }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return (process.terminationStatus, String(decoding: data, as: UTF8.self))
            }.value
            claudeBusy = false
            if status == 0 {
                claudeMessage = removing ? "Removed from Claude Code." : "Added to Claude Code."
            } else {
                claudeMessage = "Claude Code said: " + output.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            refreshClaude()
        }
    }

    /// Parakeet's languages plus common Whisper ones; "" = the system language.
    let languages = ["ar", "bg", "cs", "da", "de", "el", "en", "es", "et", "fa", "fi", "fr", "he", "hi", "hr", "hu", "id", "it", "ja",
                     "ko", "lt", "lv", "ms", "mt", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "th", "tr", "uk", "ur", "vi", "zh",
                     "bn", "gu", "kn", "ml", "mr", "ta", "te"]
        .sorted { SettingsModel.languageName($0) < SettingsModel.languageName($1) }

    private init() {
        let settings = store.load()
        self.settings = settings
        vocabulary = settings.vocabulary.joined(separator: "\n")
    }

    static func languageName(_ code: String) -> String { Locale.current.localizedString(forLanguageCode: code) ?? code }

    var language: Binding<String> {
        Binding { self.settings.language ?? "" } set: { self.settings.language = $0.isEmpty ? nil : $0 }
    }

    var notesPrompt: Binding<String> {
        Binding { self.settings.notesPrompt ?? NotesWriter.defaultPrompt }
            set: { self.settings.notesPrompt = $0 == NotesWriter.defaultPrompt ? nil : $0 }
    }

    /// The backend picker: "" = off (None / On-device), "custom" = an address of your own, else a Preset name.
    func choice<K>(_ path: WritableKeyPath<OatsCore.Settings, BackendConfig<K>>, presets: [Preset<K>], off: K, custom: K) -> Binding<String> {
        Binding {
            let config = self.settings[keyPath: path]
            return config.preset ?? (config.type == off ? "" : "custom")
        } set: { name in
            self.settings[keyPath: path] = presets.first { $0.name == name }.map { BackendConfig(type: $0.type, preset: $0.name) }
                ?? BackendConfig(type: name == "custom" ? custom : off)
        }
    }

    /// One tiny request, timed; the answer or the problem in plain words. Counted in Usage as a test.
    func testNotes() {
        guard let backend = store.notesBackend(settings.notes) else { return }
        notesTest = .running
        let service = keyServiceName(.notes), model = store.resolved(settings.notes).model, ledger = store.usageLedger
        Task {
            do {
                let report = try await UsageLedger.$current.withValue(ledger) { try await backend.test() }
                notesTest = .passed(report)
            } catch {
                notesTest = .failed(ServiceProblem.explain(error, service: service, model: model))
            }
            refreshUsage()
        }
    }

    /// Sends 1 s of the test tone; any reply (even no text) proves the address, key and model.
    func testTranscription() {
        transcriptionTest = "Testing…"
        let backend = store.transcriptionBackend(settings.transcription), language = settings.meetingLanguage
        Task {
            transcriptionTest = await Self.outcome {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("oats-test-\(UUID().uuidString).pcm")
                defer { try? FileManager.default.removeItem(at: url) }
                try ToneSource.tone(440, 0..<Int(TrackAudio.sampleRate)).withUnsafeBytes { try Data($0).write(to: url) }
                _ = try await backend.transcribe(url, language: language)
            }
        }
    }

    private static func outcome(_ work: () async throws -> Void) async -> String {
        do {
            try await work()
            return "Works."
        } catch { return error.localizedDescription }
    }

    func chooseNotesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = settings.notesFolder
        if panel.runModal() == .OK, let url = panel.url { settings.notesFolder = url }
    }

    /// The next ⌃/⌥/⌘ shortcut becomes the hotkey for `role`; Esc cancels. The old one is off meanwhile so it can be
    /// pressed again. The other role's shortcut isn't taken: it beeps and keeps waiting.
    func recordHotkey(_ role: Hotkey.Role = .record) {
        if recordingHotkeyRole != nil { endHotkeyRecording() }
        recordingHotkeyRole = role
        HotkeyMonitor.register(nil, for: role)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let key = Hotkey(event), cancel = event.keyCode == 53
            MainActor.assumeIsolated {
                guard let self else { return }
                if let key, key == (role == .record ? self.selfHotkey : self.hotkey) { NSSound.beep(); return }
                if let key {
                    if role == .record { self.hotkey = key } else { self.selfHotkey = key }
                }
                if key != nil || cancel { self.endHotkeyRecording() }
            }
            return nil
        }
    }

    func endHotkeyRecording() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        if let role = recordingHotkeyRole { HotkeyMonitor.register(role == .record ? hotkey : selfHotkey, for: role) }
        recordingHotkeyRole = nil
    }

    /// The "Name Meetings after calendar events" switch. Turning it on asks for calendar access the first time and
    /// stays on only once access is granted; a declined prompt saves "off", so nothing asks again.
    var calendarTitles: Binding<Bool> {
        Binding { self.settings.titleFromCalendar == true } set: { self.setCalendarTitles($0) }
    }

    func setCalendarTitles(_ on: Bool) {
        guard on else { return settings.titleFromCalendar = false }
        Task {
            settings.titleFromCalendar = await CalendarTitles.requestAccess()
            refreshCalendarAccess()
        }
    }

    /// Calendar access can change in System Settings at any time; re-read it whenever a view shows it.
    func refreshCalendarAccess() {
        calendarAllowed = CalendarTitles.allowed
        calendarDenied = CalendarTitles.denied
    }

    enum Tab: String, CaseIterable { case general, live, speakers, transcription, notes, integrations }
    @Published var settingsTab = Tab.general

    // MARK: Permissions

    @Published private(set) var accessibility = TeamsWindows.allowed
    @Published private(set) var screenRecording = TeamsRing.allowed
    /// Notifications: nil until read, then whether banners are allowed.
    @Published private(set) var notifications: UNAuthorizationStatus?

    /// Re-reads every permission (on opening Settings and on coming back from System Settings).
    func refreshPermissions() {
        mic = AVCaptureDevice.authorizationStatus(for: .audio)
        accessibility = TeamsWindows.allowed
        screenRecording = TeamsRing.allowed
        refreshCalendarAccess()
        refreshNotifications()
    }

    static let notificationSettings = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!

    func refreshNotifications() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor in if SettingsModel.shared.notifications != status { SettingsModel.shared.notifications = status } }
        }
    }

    /// Asks the first time; afterwards only System Settings can change it.
    func requestNotifications() {
        guard notifications == .notDetermined, Bundle.main.bundleIdentifier != nil else {
            NSWorkspace.shared.open(Self.notificationSettings)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            Task { @MainActor in SettingsModel.shared.refreshNotifications() }
        }
    }

    static let microphoneSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!

    func requestMic() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            Task { @MainActor in self.mic = AVCaptureDevice.authorizationStatus(for: .audio) }
        }
    }

    /// No preflight API: a short capture makes macOS ask. `stop()` waits while the prompt is up, so off the main thread.
    func requestSystemAudio() {
        systemAudio = nil
        Task.detached {
            let source = LiveCapture { _ in }
            var problem = ""
            do { try source.start { _ in } } catch { problem = error.localizedDescription }
            try? await Task.sleep(for: .seconds(1))
            source.stop()
            await MainActor.run { self.systemAudio = problem }
        }
    }
}

extension Binding where Value == String? {
    /// "" ↔ nil, for optional text fields.
    var orEmpty: Binding<String> {
        Binding<String> { wrappedValue ?? "" } set: { wrappedValue = $0.isEmpty ? nil : $0 }
    }
}
