import OatsCapture
import OatsCore
import SwiftUI

/// Settings: General, Live, AI, Advanced.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TabView {
            GeneralTab(model: model).tabItem { Label("General", systemImage: "gearshape") }
            LiveTab(model: model).tabItem { Label("Live", systemImage: "captions.bubble") }
            AITab(model: model).tabItem { Label("AI", systemImage: "sparkles") }
            AdvancedTab(model: model).tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }
        }
        .accessibilityIdentifier("settings.tabView")
        .frame(width: 560, height: 600)
    }
}

struct GeneralTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            LabeledContent("Notes folder") {
                HStack {
                    Text(model.settings.notesFolder.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle)
                    Button("Choose…", action: model.chooseNotesFolder)
                }
            }
            Picker("Language", selection: model.language) {
                Text("System (\(SettingsModel.languageName(OatsCore.Settings().meetingLanguage)))").tag("")
                ForEach(model.languages, id: \.self) { Text(SettingsModel.languageName($0)).tag($0) }
            }
            LabeledContent("Hotkey") {
                HStack {
                    Text(model.recordingHotkey ? "Press a shortcut…" : model.hotkey?.label ?? "Off").foregroundStyle(.secondary)
                    Button(model.recordingHotkey ? "Cancel" : "Change…") {
                        model.recordingHotkey ? model.endHotkeyRecording() : model.recordHotkey()
                    }
                    if model.hotkey != nil, !model.recordingHotkey { Button("Turn Off") { model.hotkey = nil } }
                }
            }
            Section("Microphone") {
                Toggle("Remove echo", isOn: $model.settings.echoCancellation)
                    .help("Leaves out what your mic picks up from your speakers, so the other side isn't transcribed twice.")
                    .accessibilityIdentifier("settings.echoCancellation")
                Toggle("Pause while muted in Teams", isOn: $model.settings.followTeamsMute)
                    .help("Your mic records silence until you unmute in Teams.")
                    .accessibilityIdentifier("settings.followTeamsMute")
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
                if model.settings.titleFromTeams, !TeamsWindows.allowed {
                    PermissionRow(title: "Accessibility", url: TeamsWindows.privacySettings)
                }
                if model.calendarDenied {
                    PermissionRow(title: "Calendars", url: CalendarTitles.privacySettings)
                }
            }
            Section {
                Toggle("Separate speakers", isOn: $model.settings.separateSpeakers)
                    .help("After the call, the other side is split into voices on this Mac.")
                    .accessibilityIdentifier("settings.separateSpeakers")
                Toggle("Names from Teams", isOn: $model.settings.teamsSpeakerNames)
                    .help("Uses who was in the call and unmuted while each voice spoke.")
                    .disabled(!model.settings.separateSpeakers)
                Toggle("Use the speaking ring", isOn: $model.settings.teamsSpeakingRing)
                    .help("Reads the blue ring around a Teams tile. Nothing is saved.")
                    .disabled(!model.settings.separateSpeakers || !model.settings.teamsSpeakerNames)
                if model.settings.teamsSpeakingRing, !TeamsRing.allowed {
                    PermissionRow(title: "Screen Recording", url: TeamsRing.privacySettings)
                }
                LabeledContent("Remembered voices") {
                    HStack {
                        Text("\(model.rememberedVoices)").foregroundStyle(.secondary)
                        Button("Forget All\u{2026}", role: .destructive) { model.forgetVoices() }.disabled(model.rememberedVoices == 0)
                    }
                }
            } header: { Text("Speakers") } footer: {
                Text("Click a name in a Meeting to fix it.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: model.refreshCalendarAccess)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshCalendarAccess() }
    }
}

struct AITab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            BackendSection(
                title: "Notes", offName: "None", presets: Preset<NotesBackendType>.all,
                footer: "Cloud services receive the transcript.",
                choice: model.choice(\.notes, presets: Preset<NotesBackendType>.all, off: .none, custom: .openAICompatible),
                config: $model.settings.notes, key: model.apiKey(\.notes), status: model.notesTest, test: model.testNotes
            )
            .accessibilityIdentifier("settings.notesBackend")
            if model.settings.notes.type != .none {
                Section("Vocabulary") {
                    TextEditor(text: $model.vocabulary).font(.body).frame(height: 80)
                        .help("Names and terms, one per line, to fix misheard words.")
                }
            }
            BackendSection(
                title: "Transcription", offName: "On-device", presets: Preset<TranscriptionBackendType>.all,
                footer: "On-device keeps audio on this Mac.",
                choice: model.choice(\.transcription, presets: Preset<TranscriptionBackendType>.all, off: .onDevice, custom: .openAIStyle),
                config: $model.settings.transcription, key: model.apiKey(\.transcription), status: model.transcriptionTest,
                test: model.testTranscription
            )
            .accessibilityIdentifier("settings.transcriptionBackend")
            if model.settings.transcription.type == .onDevice {
                OnDeviceModelSection(model: model)
            }
            ClaudeSection(model: model)
        }
        .formStyle(.grouped)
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
    let title: String, offName: String, presets: [Preset<Kind>], footer: String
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
        } header: { Text(title) } footer: { Text(footer).foregroundStyle(.secondary) }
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

struct AdvancedTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("Notes prompt") {
                TextEditor(text: model.notesPrompt).font(.body.monospaced()).frame(minHeight: 240)
                Button("Reset to Default") { model.settings.notesPrompt = nil }.disabled(model.settings.notesPrompt == nil)
            }
            Toggle("Delete audio after Processing", isOn: $model.settings.deleteAudioAfterProcessing)
        }
        .formStyle(.grouped)
    }
}

/// Settings → AI → Claude: lets the Claude app and Claude Code read your Meetings through `oats mcp`.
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

/// A permission OpenOats needs, with a button to the place in System Settings that grants it.
struct PermissionRow: View {
    let title: String, url: URL

    var body: some View {
        LabeledContent {
            Button("Allow\u{2026}") { NSWorkspace.shared.open(url) }
        } label: {
            Label("Needs \(title)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.attention)
        }
    }
}
