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
            Section {
                Toggle("Cancel echo from your speakers", isOn: $model.settings.echoCancellation)
                    .accessibilityIdentifier("settings.echoCancellation")
                Toggle("Don't record me while I'm muted in Teams", isOn: $model.settings.followTeamsMute)
                    .accessibilityIdentifier("settings.followTeamsMute")
            } header: { Text("Microphone") } footer: {
                Text("Without headphones your mic also hears the other side, which would be transcribed a second time as You. "
                    + "OpenOats compares your mic with what your speakers played and leaves out the echo, keeping you even when "
                    + "you talk over someone. The audio itself isn't changed. Muted in Teams: your mic records silence until you unmute "
                    + "(read from Teams' mic button; needs the Accessibility permission).")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Ask to record when a call starts", isOn: $model.settings.askToRecordCalls)
                    .accessibilityIdentifier("settings.askToRecordCalls")
                ForEach(model.settings.ignoredCallApps, id: \.self) { id in
                    LabeledContent("Not asking for \(CallApp.named(id)?.name ?? id)") {
                        Button("Ask Again") { model.settings.ignoredCallApps.removeAll { $0 == id } }
                    }
                }
            } header: { Text("Meeting detection") } footer: {
                Text("Asks when Zoom, Teams, FaceTime, Slack, a browser tab or another call app uses your microphone along with your speakers or camera. "
                    + "Either way, a recording stops by itself about 20 seconds after its call ends.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Split the other side into speakers after the call", isOn: $model.settings.separateSpeakers)
                    .accessibilityIdentifier("settings.separateSpeakers")
                Toggle("Name them from Teams: who's in the call and unmuted", isOn: $model.settings.teamsSpeakerNames)
                    .disabled(!model.settings.separateSpeakers)
                Toggle("Also use Teams' speaking ring", isOn: $model.settings.teamsSpeakingRing)
                    .disabled(!model.settings.separateSpeakers || !model.settings.teamsSpeakerNames)
                if model.settings.teamsSpeakingRing, !TeamsRing.allowed {
                    LabeledContent("Needs Screen Recording permission to see the ring.") {
                        Button("Open System Settings") { NSWorkspace.shared.open(TeamsRing.privacySettings) }
                    }
                }
                LabeledContent("Remembered voices: \(model.rememberedVoices)") {
                    Button("Forget All…", role: .destructive) { model.forgetVoices() }.disabled(model.rememberedVoices == 0)
                }
            } header: { Text("Speakers") } footer: {
                Text("After a call, the other side is split into voices on this Mac and named from what Teams showed: who was "
                    + "in the call, who was unmuted while each voice spoke, and the speaking ring around their tile (read from "
                    + "the Teams window only, never saved). Unclear voices stay \"Speaker 1\", \"Speaker 2\"; click a name in "
                    + "a Meeting to correct it. Voices you name are remembered on this Mac to recognise people next time.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Name Teams calls from the Teams window", isOn: $model.settings.titleFromTeams)
                    .accessibilityIdentifier("settings.titleFromTeams")
                if model.settings.titleFromTeams, !TeamsWindows.allowed {
                    LabeledContent("Needs Accessibility permission to read Teams' window titles.") {
                        Button("Open System Settings") { NSWorkspace.shared.open(TeamsWindows.privacySettings) }
                    }
                }
                Toggle("Name Meetings after calendar events", isOn: model.calendarTitles)
                    .accessibilityIdentifier("settings.titleFromCalendar")
                if model.calendarDenied {
                    LabeledContent("OpenOats isn't allowed to read your calendar.") {
                        Button("Open System Settings") { NSWorkspace.shared.open(CalendarTitles.privacySettings) }
                    }
                }
            } header: { Text("Meeting titles") } footer: {
                Text("Teams: while you record a Teams call, OpenOats reads the titles of Teams' windows (nothing else) and names the "
                    + "Meeting after the meeting, or \"Call with …\" the people in it, updating it if someone joins. "
                    + "Calendar: otherwise, after a recording, the Meeting is named after the event you were in. "
                    + "Both are read on this Mac and aren't sent anywhere.")
                    .foregroundStyle(.secondary)
            }
            Section {
                TextEditor(text: $model.vocabulary).font(.body).frame(height: 110)
            } header: { Text("Vocabulary") } footer: {
                Text("Names and terms, one per line. They fix misheard words in the Transcript when a Notes backend is set.")
                    .foregroundStyle(.secondary)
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
                title: "Notes backend", offName: "None", presets: Preset<NotesBackendType>.all,
                footer: "None: the Meeting file has the Transcript only. A cloud Preset sends the Transcript to its server.",
                choice: model.choice(\.notes, presets: Preset<NotesBackendType>.all, off: .none, custom: .openAICompatible),
                config: $model.settings.notes, key: model.apiKey(\.notes), status: model.notesTest, test: model.testNotes
            )
            .accessibilityIdentifier("settings.notesBackend")
            BackendSection(
                title: "Transcription backend", offName: "On-device", presets: Preset<TranscriptionBackendType>.all,
                footer: "On-device: audio never leaves this Mac. A cloud Preset uploads the audio to its server.",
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
                    option(m == .default ? "\(m.label) (default)" : m.label, m.summary).tag(m.rawValue)
                }
                option("Automatic by language", "Parakeet v3 for English and 24 other European languages, Whisper for the rest. "
                    + "For \(SettingsModel.languageName(language)) that's \(OnDeviceModel.automatic(for: language).label).")
                    .tag(OnDeviceModel.automaticValue)
            }
            .pickerStyle(.radioGroup)
            .accessibilityIdentifier("settings.onDeviceModel")
            if !chosen.handles(language) {
                Label("\(chosen.label) can't transcribe \(SettingsModel.languageName(language)), your meeting language. "
                    + "Choose Whisper or Automatic by language, or change the language under General.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.attention)
            }
        } header: { Text("On-device model") } footer: {
            Text("Models download the first time they're used and stay on this Mac. The live transcript always uses Parakeet: "
                + "the one chosen here, or Parakeet v3 with Whisper or Automatic.")
                .foregroundStyle(.secondary)
        }
    }

    private func option(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(Theme.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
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
                    if model.inClaudeApp { Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    Button(model.inClaudeApp ? "Remove" : "Install", action: model.toggleClaudeApp)
                        .disabled(!model.inClaudeApp && !ClaudeConnection.hasDesktop)
                        .accessibilityIdentifier("settings.claudeApp")
                }
            }
            LabeledContent("Claude Code") {
                HStack {
                    if model.claudeBusy { ProgressView().controlSize(.small) }
                    if model.inClaudeCode { Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    Button(model.inClaudeCode ? "Remove" : "Install", action: model.toggleClaudeCode)
                        .disabled(model.claudeBusy || !model.inClaudeCode && ClaudeConnection.claudeCodeCLI() == nil)
                        .accessibilityIdentifier("settings.claudeCode")
                }
            }
            if let message = model.claudeMessage {
                Text(message).foregroundStyle(.secondary)
            }
        } header: { Text("Claude") } footer: {
            Text("Lets Claude list, read and search your Meetings, and follow the live transcript of a call, when you ask it to. "
                + "It reads the files on this Mac; a Meeting reaches Claude's servers only as part of a conversation in which "
                + "Claude reads it. Try: \u{201C}Summarise my last call\u{201D} or \u{201C}What did we decide about the release this week?\u{201D}")
                .foregroundStyle(.secondary)
        }
        .onAppear(perform: model.refreshClaude)
    }
}
