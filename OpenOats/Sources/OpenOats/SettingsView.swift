import AVFoundation
import OatsCapture
import OatsCore
import SwiftUI

/// Settings: the everyday choices first (General, Live), then what turns audio into text (Transcription) and what
/// reads that text afterwards (Notes, Claude). Details live in tooltips, not paragraphs.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TabView(selection: $model.settingsTab) {
            GeneralTab(model: model).tabItem { Label("General", systemImage: "gearshape") }.tag(SettingsModel.Tab.general)
            LiveTab(model: model).tabItem { Label("Live", systemImage: "captions.bubble") }.tag(SettingsModel.Tab.live)
            SpeakersTab(model: model).tabItem { Label("Speakers", systemImage: "person.2.wave.2") }.tag(SettingsModel.Tab.speakers)
            TranscriptionTab(model: model).tabItem { Label("Transcription", systemImage: "waveform") }.tag(SettingsModel.Tab.transcription)
            NotesTab(model: model).tabItem { Label("Notes", systemImage: "note.text") }.tag(SettingsModel.Tab.notes)
        }
        .accessibilityIdentifier("settings.tabView")
        .frame(width: 560, height: 600)
        .onAppear(perform: model.refreshPermissions)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshPermissions() }
    }
}

/// Rows appearing and going settle without bounce (critically damped), or simply cut with Reduce Motion.
private struct SettleAnimation<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 1), value: value)
    }
}

extension View {
    func settles<Value: Equatable>(on value: Value) -> some View { modifier(SettleAnimation(value: value)) }
}

struct GeneralTab: View {
    @ObservedObject var model: SettingsModel

    /// A global shortcut: its keys, Change… (then "Press a shortcut…" and Cancel), and Turn Off.
    private func shortcutRow(_ title: String, role: Hotkey.Role, key: Hotkey?, off: @escaping () -> Void) -> some View {
        let waiting = model.recordingHotkeyRole == role
        return LabeledContent(title) {
            HStack {
                Text(waiting ? "Press a shortcut\u{2026}" : key?.label ?? "Off").foregroundStyle(.secondary)
                Button(waiting ? "Cancel" : "Change\u{2026}") { waiting ? model.endHotkeyRecording() : model.recordHotkey(role) }
                if key != nil, !waiting { Button("Turn Off", action: off) }
            }
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Notes folder") {
                    HStack {
                        Text(model.settings.notesFolder.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose\u{2026}", action: model.chooseNotesFolder)
                    }
                }
                Picker("Language", selection: model.language) {
                    Text("System (\(SettingsModel.languageName(OatsCore.Settings().meetingLanguage)))").tag("")
                    ForEach(model.languages, id: \.self) { Text(SettingsModel.languageName($0)).tag($0) }
                }
                shortcutRow("Hotkey", role: .record, key: model.hotkey) { model.hotkey = nil }
                    .help("Starts and stops recording a meeting: your mic and the call's sound.")
                shortcutRow("Self-recording hotkey", role: .selfRecording, key: model.selfHotkey) { model.selfHotkey = nil }
                    .help("Starts and stops a Self-recording: your microphone only, processed like a meeting.")
                Toggle("Delete audio after transcribing", isOn: $model.settings.deleteAudioAfterProcessing)
                    .help("Keeps only the Meeting file. Without the audio, a Meeting can't be re-processed.")
            }
            Section("Calls") {
                Toggle("Ask to record when a call starts", isOn: $model.settings.askToRecordCalls)
                    .help("Recording stops by itself about 20 seconds after the call ends.")
                    .accessibilityIdentifier("settings.askToRecordCalls")
                ForEach(model.settings.ignoredCallApps, id: \.self) { id in
                    LabeledContent("Not asking for \(CallApp.named(id)?.name ?? id)") {
                        Button("Ask Again") { model.settings.ignoredCallApps.removeAll { $0 == id } }
                    }
                }
                Toggle("Title from Teams", isOn: $model.settings.titleFromTeams)
                    .help("Names the Meeting after the Teams meeting, or \u{201C}Call with \u{2026}\u{201D} the people in it.")
                    .accessibilityIdentifier("settings.titleFromTeams")
                Toggle("Title from Calendar", isOn: model.calendarTitles)
                    .help("Otherwise, names the Meeting after the calendar event you were in.")
                    .accessibilityIdentifier("settings.titleFromCalendar")
                Toggle("Keep shared-screen snapshots", isOn: $model.settings.shareSnapshots)
                    .help("While recording a Teams call, saves a picture of the call window each time it changes (a new slide), shown with the Meeting. Only the call window, never your screen.")
                    .accessibilityIdentifier("settings.shareSnapshots")
                    .onChange(of: model.settings.shareSnapshots) { _, on in if on, !TeamsRing.allowed { TeamsRing.requestAccess() } }
                Picker("Screen video", selection: $model.settings.screenVideo) {
                    Text("Off").tag(ScreenVideoSource.off)
                    Text("Teams call window").tag(ScreenVideoSource.callWindow)
                    Text("Whole screen").tag(ScreenVideoSource.wholeScreen)
                }
                .help("While recording, also films the Teams call window or your whole screen (BettrOats' own windows left out), to play back with the call. Low frame rate, and nothing is captured while the picture stays the same.")
                .accessibilityIdentifier("settings.screenVideo")
                .onChange(of: model.settings.screenVideo) { _, source in if source != .off, !TeamsRing.allowed { TeamsRing.requestAccess() } }
            }
            Section("Microphone") {
                Toggle("Remove echo", isOn: $model.settings.echoCancellation)
                    .help("Leaves out what your mic picks up from your speakers, so the other side isn't transcribed twice.")
                    .accessibilityIdentifier("settings.echoCancellation")
                Toggle("Pause while muted in Teams", isOn: $model.settings.followTeamsMute)
                    .help("Your mic records silence until you unmute in Teams.")
                    .accessibilityIdentifier("settings.followTeamsMute")
            }
            Section {
                Toggle("Separate speakers", isOn: $model.settings.separateSpeakers)
                    .help("After the call, the other side is split into voices on this Mac.")
                    .accessibilityIdentifier("settings.separateSpeakers")
                if model.settings.separateSpeakers {
                    Toggle("Names from Teams", isOn: $model.settings.teamsSpeakerNames)
                        .help("Uses who was in the call and unmuted while each voice spoke.")
                    if model.settings.teamsSpeakerNames {
                        Toggle("Use the speaking ring", isOn: $model.settings.teamsSpeakingRing)
                            .help("Reads the blue ring around a Teams tile. Nothing is saved.")
                    }
                    LabeledContent("Remembered voices") {
                        HStack {
                            Text("\(model.rememberedVoices)").monospacedDigit().foregroundStyle(.secondary)
                            Button("Manage\u{2026}") { model.settingsTab = .speakers }
                        }
                    }
                }
            } header: { Text("Speakers") } footer: {
                if model.settings.separateSpeakers { Text("Click a name in a Meeting to fix it.").foregroundStyle(.secondary) }
            }
            PermissionsSection(model: model)
            Section {
                LabeledContent("Welcome tour") {
                    Button("Replay") {
                        // Settings closes first so the tour has the screen to itself.
                        NSApp.keyWindow?.close()
                        OnboardingPanel.shared.replay()
                    }
                    .accessibilityIdentifier("settings.replayOnboarding")
                }
                LabeledContent("What's New") {
                    Button("Show") { AppActions.openWhatsNew() }
                }
                LabeledContent("About BettrOats") {
                    HStack {
                        Text(AboutView.version).monospacedDigit().foregroundStyle(.secondary)
                        Button("Credits and Changelog\u{2026}") { AppActions.openAbout() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .settles(on: [model.settings.separateSpeakers, model.settings.teamsSpeakerNames, model.settings.titleFromTeams,
                      model.accessibility, model.screenRecording])
    }
}

/// What macOS lets OpenOats do, live: a tick when allowed, Allow… (to the right pane of System Settings) when not.
/// Only the permissions a feature that is on needs.
struct PermissionsSection: View {
    @ObservedObject var model: SettingsModel

    private var s: OatsCore.Settings { model.settings }

    var body: some View {
        Section {
            row("Microphone", "mic", allowed: model.mic == .authorized, url: SettingsModel.microphoneSettings,
                why: "To record you.", ask: model.mic == .notDetermined)
            if s.titleFromTeams || s.followTeamsMute || s.separateSpeakers && s.teamsSpeakerNames || s.shareSnapshots || s.screenVideo == .callWindow {
                row("Accessibility", "accessibility", allowed: model.accessibility, url: TeamsWindows.privacySettings,
                    why: "To read Teams' window titles, mute button and participants.")
            }
            if s.separateSpeakers && s.teamsSpeakerNames && s.teamsSpeakingRing || s.shareSnapshots || s.screenVideo != .off {
                row("Screen Recording", "rectangle.dashed.badge.record", allowed: model.screenRecording, url: TeamsRing.privacySettings,
                    why: "To see Teams' speaking ring, keep shared-screen snapshots and record screen video. Takes effect after BettrOats restarts.")
            }
            if model.calendarAllowed || model.calendarDenied {
                row("Calendars", "calendar", allowed: model.calendarAllowed, url: CalendarTitles.privacySettings,
                    why: "To name Meetings after calendar events.")
            }
        } header: { Text("Permissions") }
    }

    private func row(_ title: String, _ symbol: String, allowed: Bool, url: URL, why: String, ask: Bool = false) -> some View {
        LabeledContent {
            if allowed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Allowed")
            } else {
                Button("Allow\u{2026}") {
                    if ask { model.requestMic() } else { NSWorkspace.shared.open(url) }
                }
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .help(why)
    }
}

struct TranscriptionTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            BackendSection(
                title: "Service", offName: "On-device", presets: Preset<TranscriptionBackendType>.all,
                footer: model.settings.transcription.type == .onDevice ? "Audio stays on this Mac." : "Audio is uploaded to this service.",
                choice: model.choice(\.transcription, presets: Preset<TranscriptionBackendType>.all, off: .onDevice, custom: .openAIStyle),
                config: $model.settings.transcription, key: model.apiKey(\.transcription), status: model.transcriptionTest,
                test: model.testTranscription
            )
            .accessibilityIdentifier("settings.transcriptionBackend")
            if model.settings.transcription.type == .onDevice {
                OnDeviceModelSection(model: model)
            }
            if model.settings.transcription.type == .onDevice {
                IndianLanguagesSection(model: model)
            }
            Section {
                TextEditor(text: $model.vocabulary).font(.body).frame(height: 80)
                Toggle("Add names from each meeting", isOn: $model.settings.autoVocabulary)
                    .help("People in the call, voices you've named, and unusual words in the meeting's title.")
            } header: { Text("Vocabulary") } footer: {
                Text("One per line. Add how it's misheard after a colon: Keycloak: key cloak").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .settles(on: model.settings.transcription.type == .onDevice)
    }
}

/// Notes written from the transcript (service, vocabulary, prompt), and Claude reading the Meetings.
struct NotesTab: View {
    @ObservedObject var model: SettingsModel

    private var on: Bool { model.settings.notes.type != .none }

    var body: some View {
        Form {
            BackendSection(
                title: "Service", offName: "None", presets: Preset<NotesBackendType>.all,
                footer: on ? "The transcript is sent to this service." : "Meetings get a transcript only.",
                choice: model.choice(\.notes, presets: Preset<NotesBackendType>.all, off: .none, custom: .openAICompatible),
                config: $model.settings.notes, key: model.apiKey(\.notes), status: model.notesTest, test: model.testNotes
            )
            .accessibilityIdentifier("settings.notesBackend")
            if on {
                Section {
                    TextEditor(text: model.notesPrompt).font(.body.monospaced()).frame(minHeight: 160)
                    Button("Reset to Default") { model.settings.notesPrompt = nil }.disabled(model.settings.notesPrompt == nil)
                } header: { Text("Prompt") }
            }
            ClaudeSection(model: model)
        }
        .formStyle(.grouped)
        .settles(on: on)
    }
}

/// Which on-device model transcribes: Parakeet v3 (the default), another fixed model, or Automatic by language.
struct OnDeviceModelSection: View {
    @ObservedObject var model: SettingsModel

    private var choice: Binding<String> {
        Binding { model.settings.transcription.model ?? OnDeviceModel.default.rawValue } set: {
            model.settings.transcription.model = $0 == OnDeviceModel.default.rawValue ? nil : $0
        }
    }

    private var language: String { model.settings.meetingLanguage }
    private var chosen: OnDeviceModel { .resolve(model.settings.transcription.model, language: language) }

    var body: some View {
        Section {
            Picker("Model", selection: choice) {
                ForEach(OnDeviceModel.allCases, id: \.rawValue) { m in
                    option(m.label, m.summary).tag(m.rawValue)
                }
                option("Automatic", "By language").tag(OnDeviceModel.automaticValue)
            }
            .pickerStyle(.radioGroup)
            .accessibilityIdentifier("settings.onDeviceModel")
            if !chosen.handles(language) {
                Label("Can't do \(SettingsModel.languageName(language)). Choose Whisper.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.attention)
            }
        } header: { Text("Model") }
    }

    private func option(_ title: String, _ detail: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Text(detail).font(Theme.meta).foregroundStyle(.secondary)
        }
    }
}

/// One backend slot: off, a Preset (address and model prefilled as placeholders), or a custom server.
struct BackendSection<Kind: Codable & Sendable & Hashable>: View {
    let title: String, offName: String, presets: [Preset<Kind>], footer: String?
    @Binding var choice: String
    @Binding var config: BackendConfig<Kind>
    @Binding var key: String
    let status: String?
    let test: () -> Void

    var body: some View {
        Section {
            Picker("Backend", selection: $choice) {
                Text(offName).tag("")
                ForEach(presets, id: \.name) { Text($0.name).tag($0.name) }
                Text("Custom server").tag("custom")
            }
            if !choice.isEmpty {
                let preset = presets.first { $0.name == choice }
                TextField("Address", text: $config.address.orEmpty, prompt: Text(preset?.address ?? "http://localhost:8000/v1"))
                TextField("Model", text: $config.model.orEmpty, prompt: Text(preset?.model ?? "Server default"))
                if preset?.needsKey ?? true { KeyField(key: $key) }
                HStack {
                    Button("Test", action: test)
                    if let status { Text(status).foregroundStyle(.secondary).lineLimit(2) }
                }
            }
        } header: { Text(title) } footer: {
            if let footer { Text(footer).foregroundStyle(.secondary) }
        }
    }
}

/// The API key, saved on Return, on leaving the field or after a pause in typing, not per keystroke.
struct KeyField: View {
    @Binding var key: String
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        SecureField("API key", text: Binding { draft ?? key } set: { draft = $0 })
            .focused($focused)
            .onSubmit(save)
            .onChange(of: focused) { if !focused { save() } }
            .task(id: draft) {
                guard draft != nil, (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
                save()
            }
            .onDisappear(perform: save)
    }

    private func save() {
        if let draft, draft != key { key = draft }
        draft = nil
    }
}

/// Settings → Notes → Claude: lets the Claude app and Claude Code read your Meetings through `oats mcp`.
struct ClaudeSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Section {
            LabeledContent("Claude app") {
                HStack {
                    if model.inClaudeApp { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Connected") }
                    Button(model.inClaudeApp ? "Remove" : "Install", action: model.toggleClaudeApp)
                        .disabled(!model.inClaudeApp && !ClaudeConnection.hasDesktop)
                        .accessibilityIdentifier("settings.claudeApp")
                }
            }
            LabeledContent("Claude Code") {
                HStack {
                    if model.claudeBusy { ProgressView().controlSize(.small) }
                    if model.inClaudeCode { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Connected") }
                    Button(model.inClaudeCode ? "Remove" : "Install", action: model.toggleClaudeCode)
                        .disabled(model.claudeBusy || !model.inClaudeCode && ClaudeConnection.claudeCodeCLI() == nil)
                        .accessibilityIdentifier("settings.claudeCode")
                }
            }
            if let message = model.claudeMessage {
                Text(message).foregroundStyle(.secondary)
            }
        } header: { Text("Claude") } footer: {
            Text("Lets Claude read your Meetings when you ask.").foregroundStyle(.secondary)
        }
        .onAppear(perform: model.refreshClaude)
    }
}


/// Telugu and Hindi (and the English mixed in with them) through Indic-Transcribe-Flex: which languages, and the
/// model's one-time download. The credit line is the model licence's requirement.
struct IndianLanguagesSection: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var app = AppModel.shared

    private static let languages = [("te", "Telugu"), ("hi", "Hindi")]

    private func binding(_ code: String) -> Binding<Bool> {
        Binding { model.settings.indianLanguages.contains(code) } set: { on in
            model.settings.indianLanguages.removeAll { $0 == code }
            if on { model.settings.indianLanguages.append(code) }
        }
    }

    var body: some View {
        Section {
            ForEach(Self.languages, id: \.0) { code, name in
                Toggle(name, isOn: binding(code))
            }
            if !model.settings.indianLanguages.isEmpty {
                LabeledContent("Model") {
                    if let progress = app.indicDownload {
                        ProgressView(value: progress).frame(width: 140)
                    } else if IndicModelFiles.isDownloaded() {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Downloaded")
                    } else {
                        Button("Download (1.2 GB)", action: app.downloadIndicModel)
                    }
                }
            }
        } header: { Text("Indian languages") } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Lines Parakeet is unsure of are checked; Telugu or Hindi go to a model made for them, with English words kept in English letters.")
                Text(verbatim: IndicModelFiles.credit)
            }
            .foregroundStyle(.secondary)
        }
    }
}
