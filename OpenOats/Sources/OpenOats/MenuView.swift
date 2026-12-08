import AppKit
import AVFoundation
import OatsCore
import SwiftUI

/// The menu bar panel. Reads the app's state into a `MenuPanel.State` and hands the panel its actions; `MenuPanel`
/// draws from those alone, so `MenuSnapshots` can show every state with demo data.
struct MenuView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var settings = SettingsModel.shared
    @ObservedObject private var live = LiveSession.shared
    @Environment(\.dismiss) private var dismiss
    /// The panel is key exactly while it is open (it closes when it loses focus); `onDisappear` doesn't fire on close.
    /// The meters, timer and Processing sweep only run while it is.
    @Environment(\.controlActiveState) private var active
    /// Recent Meetings and the microphone permission, re-read each time the panel opens.
    @State private var entries: [MeetingEntry] = []
    @State private var mic = AVCaptureDevice.authorizationStatus(for: .audio)

    var body: some View {
        MenuPanel(state: state, actions: actions, visible: active == .key,
                  liveTranscript: $settings.settings.liveTranscript,
                  liveDisplay: $settings.settings.liveDisplay,
                  askToRecord: $settings.settings.askToRecordCalls)
            // The panel's window keeps the height it first had: after a recording (taller) the idle panel floated in
            // the middle of it, cut off top and bottom. Fit it to the content after every change, top edge kept.
            .background(FitWindowToContent())
            .onAppear(perform: refresh)
            .onChange(of: active) { if active == .key { refresh() } }
            .onChange(of: model.queue.map(\.id)) { refresh() }
            .onChange(of: model.recorder == nil) { refresh() }
    }

    private func refresh() {
        let fresh = model.store.entries(notesFolder: model.settings.load().notesFolder)
        if fresh != entries { entries = fresh }
        mic = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    private var state: MenuPanel.State {
        var state = MenuPanel.State()
        // Not asked yet isn't a gate: starting a recording asks. The UI smoke suite records a test tone, no microphone.
        if !model.onboarded { state.gate = .setup }
        else if mic == .denied || mic == .restricted, ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] != "1" {
            state.gate = .micDenied
        }
        state.callName = model.calls.last?.name
        state.hotkey = Hotkey.saved?.label
        if let recorder = model.recorder, let startedAt = model.startedAt {
            state.recording = .init(title: model.recordingTitle ?? model.calls.last.map { "\($0.name) Call" } ?? "Untitled Meeting",
                                    startedAt: startedAt, muted: model.mutedInCall, lowDisk: model.lowDiskSpace,
                                    level: { recorder.levels[$0] ?? 0 })
        }
        state.queue = model.queue.map { .init(id: $0.id, label: $0.label, active: $0.id == model.processingID) }
        state.attention = entries.filter(\.needsAttention)
        state.recent = Array(entries.filter { $0.state == .done || $0.state == .interrupted }.prefix(4))
        state.live = .init(running: live.running, paused: live.paused, problem: live.problem)
        state.updates = Updater.enabled
        return state
    }

    private var actions: MenuPanel.Actions {
        MenuPanel.Actions(
            record: { act {
                // A Call on: record it, so the recording stops with the Call.
                if let call = model.calls.last { model.record(call) } else { model.start() }
            } },
            stop: { act { model.stop() } },
            setup: { act { Dock.show(); OnboardingPanel.shared.show() } },
            allowMic: { act { NSWorkspace.shared.open(SettingsModel.microphoneSettings) } },
            open: { id in act { model.selection = id; AppActions.openMainWindow() } },
            openMeetings: { act { AppActions.openMainWindow() } },
            openSettings: { act { AppActions.openSettings() } },
            openLiveWindow: { act { AppActions.openLiveWindow() } },
            checkForUpdates: { act { Updater.shared.check() } },
            about: { act { AppActions.openAbout() } },
            quit: { NSApp.terminate(nil) })
    }

    private func act(_ action: () -> Void) {
        dismiss()
        action()
    }
}

private extension MeetingEntry {
    var needsAttention: Bool { if case .needsAttention = state { true } else { false } }
    var problem: String? { if case let .needsAttention(reason) = state { reason } else { nil } }
}

/// The panel itself, in the style of Control Center on Liquid Glass. One hero per state, and one primary action in it:
/// Continue Setup, Allow Microphone, the Record tile, or Stop. Below it the switches, the Processing queue, recent
/// Meetings, and a footer of glass buttons. Glass tiles become solid with Reduce Transparency (and in snapshots).
struct MenuPanel: View {
    struct State {
        /// What has to happen before recording makes sense.
        enum Gate: Equatable { case none, setup, micDenied }
        struct Recording {
            var title: String
            var startedAt: Date
            var muted = false
            var lowDisk: Int64?
            var level: (Track) -> Float
        }
        struct Queued: Identifiable, Equatable {
            var id: String
            var label: String
            var active: Bool
        }
        struct Live: Equatable {
            var running = false
            var paused = false
            var problem: String?
        }

        var gate = Gate.none
        var callName: String?
        var hotkey: String?
        var recording: Recording?
        var queue: [Queued] = []
        var attention: [MeetingEntry] = []
        var recent: [MeetingEntry] = []
        var live = Live()
        var updates = true
    }

    struct Actions {
        var record: @MainActor () -> Void
        var stop: @MainActor () -> Void
        var setup: @MainActor () -> Void
        var allowMic: @MainActor () -> Void
        var open: @MainActor (String) -> Void
        var openMeetings: @MainActor () -> Void
        var openSettings: @MainActor () -> Void
        var openLiveWindow: @MainActor () -> Void
        var checkForUpdates: @MainActor () -> Void
        var about: @MainActor () -> Void
        var quit: @MainActor () -> Void

        static let none = Actions(record: {}, stop: {}, setup: {}, allowMic: {}, open: { _ in }, openMeetings: {},
                                  openSettings: {}, openLiveWindow: {}, checkForUpdates: {}, about: {}, quit: {})
    }

    let state: State
    let actions: Actions
    /// The panel is on screen: the timer, meters and sweeps run.
    let visible: Bool
    @Binding var liveTranscript: Bool
    @Binding var liveDisplay: LiveDisplay
    @Binding var askToRecord: Bool
    @Namespace private var glass

    private static let width: CGFloat = 340
    private static let heroRadius: CGFloat = 22
    private static let tileRadius: CGFloat = 18

    var body: some View {
        // Small blend distance: tiles and buttons sit 8–12 pt apart and should stay separate; the hero morphs by ID.
        GlassEffectContainer(spacing: Theme.s1) {
            VStack(spacing: Theme.s3) {
                hero
                if state.recording == nil, state.gate != .setup, let first = state.attention.first {
                    attention(first).transition(Theme.rise)
                }
                if state.gate != .setup { controls }
                if !state.queue.isEmpty { queue.transition(Theme.rise) }
                if state.recording == nil, state.gate != .setup, !state.recent.isEmpty { recent.transition(Theme.rise) }
                footer
            }
            .padding(Theme.s3)
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .animation(Theme.gentle, value: state.recording == nil)
        .animation(Theme.gentle, value: state.gate)
        .animation(Theme.gentle, value: state.queue)
        .animation(Theme.gentle, value: state.attention.map(\.id))
        .animation(Theme.gentle, value: state.recording?.lowDisk == nil)
        .animation(Theme.gentle, value: state.recording?.muted)
        .animation(Theme.gentle, value: state.recording?.title)
        .animation(Theme.gentle, value: liveTranscript)
    }

    // MARK: Hero

    @ViewBuilder private var hero: some View {
        if let recording = state.recording {
            recordingCard(recording).transition(Theme.rise)
        } else {
            switch state.gate {
            case .setup: setupCard.transition(Theme.rise)
            case .micDenied: micCard.transition(Theme.rise)
            case .none: recordTile.transition(Theme.rise)
            }
        }
    }

    private var recordTitle: String { state.callName.map { "Record \($0) Call" } ?? "Start Recording" }

    private var recordTile: some View {
        Button(action: actions.record) {
            HStack(spacing: Theme.s3) {
                RecordGlyph()
                VStack(alignment: .leading, spacing: 2) {
                    Text(recordTitle).font(Theme.heading).foregroundStyle(.primary).lineLimit(1)
                    Text(state.callName.map { "\($0) is on a call" }
                        ?? (state.queue.isEmpty ? "Ready when you are"
                            : state.queue.count == 1 ? "A Meeting is processing" : "\(state.queue.count) Meetings processing"))
                        .font(Theme.meta).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: Theme.s2)
                if let key = state.hotkey { Keycap(key) }
            }
            .padding(Theme.s3)
            .contentShape(.rect(cornerRadius: Self.heroRadius, style: .continuous))
        }
        .buttonStyle(TileButtonStyle())
        .glassTile(radius: Self.heroRadius, tint: state.callName == nil ? nil : Theme.recording.opacity(0.14),
                   interactive: true, id: "hero", in: glass)
        .accessibilityLabel(recordTitle)
        .accessibilityHint(state.hotkey.map { "Shortcut \($0)" } ?? "")
    }

    private func recordingCard(_ recording: State.Recording) -> some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            VStack(alignment: .leading, spacing: Theme.s1) {
                HStack(spacing: 6) {
                    PulsingDot(running: visible)
                    Text("Recording").font(Theme.eyebrow).textCase(.uppercase).tracking(0.5).foregroundStyle(Theme.recording)
                    Spacer(minLength: Theme.s2)
                    if let key = state.hotkey { Keycap(key) }
                }
                Text(recording.title)
                    .font(Theme.uiStrong).foregroundStyle(.primary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            HStack(alignment: .center, spacing: Theme.s3) {
                // A live timer only while the panel shows; a hidden one would keep redrawing.
                Group {
                    if visible { Text(recording.startedAt, style: .timer) } else { Text(Self.elapsed(since: recording.startedAt)) }
                }
                .font(Theme.clock).foregroundStyle(.primary)
                .accessibilityLabel("Elapsed time")
                Spacer(minLength: 0)
                Button(action: actions.stop) {
                    Image(systemName: "stop.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.onFill).frame(width: 30, height: 30)
                }
                .buttonStyle(PanelButtonStyle(prominent: true, circle: true))
                .tint(Theme.recording)
                .controlSize(.large)
                .accessibilityLabel("Stop Recording")
                .accessibilityHint(state.hotkey.map { "Shortcut \($0)" } ?? "")
                .help("Stop Recording")
            }
            VStack(spacing: Theme.s2) {
                LevelMeter(label: "You", speaker: "You", running: visible, labelWidth: 40) { recording.level(.mic) }
                LevelMeter(label: "Them", speaker: "Them", running: visible, labelWidth: 40) { recording.level(.system) }
            }
            if recording.muted {
                PanelNotice(icon: "mic.slash.fill", text: "Muted in Teams. Your side records silence until you unmute.")
                    .transition(Theme.rise)
            }
            if let free = recording.lowDisk {
                PanelNotice(icon: "exclamationmark.triangle.fill",
                       text: "Low disk space: \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free. Recording stops below 200 MB.")
                    .transition(Theme.rise)
            }
        }
        .padding(Theme.s4)
        .glassTile(radius: Self.heroRadius, id: "hero", in: glass)
    }

    static func elapsed(since start: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(start))
        return Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    private var setupCard: some View {
        GateCard(icon: AnyView(OatLeaves().fill(Theme.accent).frame(width: 24, height: 24)), tint: Theme.accent,
                 title: "Finish Setting Up",
                 message: "Choose how BettrOats transcribes, and let it hear your calls.") {
            Button(action: actions.setup) { Text("Continue Setup").foregroundStyle(Theme.onFill).frame(maxWidth: .infinity) }
                .buttonStyle(PanelButtonStyle(prominent: true))
                .tint(Theme.accent)
                .controlSize(.large)
        }
        .glassTile(radius: Self.heroRadius, id: "hero", in: glass)
    }

    private var micCard: some View {
        GateCard(icon: AnyView(Image(systemName: "mic.slash.fill").font(.system(size: 18, weight: .semibold))
                         .foregroundStyle(Theme.attention)),
                 tint: Theme.attention,
                 title: "Microphone Is Off",
                 message: "Turn on BettrOats in Privacy & Security › Microphone to record your side of the call.") {
            VStack(spacing: Theme.s1) {
                Button(action: actions.allowMic) {
                    Text("Open Privacy Settings").foregroundStyle(Theme.onFill).frame(maxWidth: .infinity)
                }
                .buttonStyle(PanelButtonStyle(prominent: true))
                .tint(Theme.accent)
                .controlSize(.large)
                Button("Record Without Microphone", action: actions.record)
                    .buttonStyle(.plain).font(Theme.meta).foregroundStyle(.secondary)
                    .padding(.vertical, Theme.s1)
            }
        }
        .glassTile(radius: Self.heroRadius, id: "hero", in: glass)
    }

    // MARK: Sections

    private func attention(_ first: MeetingEntry) -> some View {
        let count = state.attention.count
        return HStack(alignment: .center, spacing: Theme.s3) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 15)).foregroundStyle(Theme.attention)
            VStack(alignment: .leading, spacing: 2) {
                Text(count == 1 ? first.title : "\(count) Meetings need attention")
                    .font(Theme.uiStrong).foregroundStyle(.primary).lineLimit(1)
                Text(count == 1 ? (first.problem ?? "Processing didn't finish.") : "Latest: \(first.title)")
                    .font(Theme.meta).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Review") { actions.open(first.id) }
                .buttonStyle(PanelButtonStyle())
                .accessibilityLabel(count == 1 ? "Review \(first.title)" : "Review \(count) Meetings")
        }
        .padding(Theme.s3)
        .accessibilityElement(children: .combine)
        .glassTile(radius: Self.tileRadius, tint: Theme.attention.opacity(0.16))
    }

    private var liveDetail: String {
        if state.live.paused { return "Paused" }
        guard liveTranscript else { return "Off" }
        return switch liveDisplay {
        case .subtitles: "As subtitles"
        case .notch: "In the notch"
        case .window: "In a window"
        }
    }

    /// The switches: Live Transcript (with where it shows, while recording) and, between recordings, Ask to Record.
    private var controls: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            SwitchRow(title: "Live Transcript", icon: "captions.bubble.fill", detail: liveDetail, isOn: $liveTranscript)
                .accessibilityIdentifier("menu.liveTranscript")
            if state.recording != nil {
                HStack(spacing: Theme.s2) {
                    Picker("Show live transcript", selection: $liveDisplay) {
                        Text("Subtitles").tag(LiveDisplay.subtitles)
                        Text("Notch").tag(LiveDisplay.notch)
                        Text("Window").tag(LiveDisplay.window)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(!liveTranscript)
                    if state.live.running || state.live.paused {
                        Button(action: actions.openLiveWindow) {
                            Image(systemName: "macwindow.on.rectangle").font(.system(size: 13, weight: .medium)).frame(width: 18, height: 18)
                        }
                        .buttonStyle(PanelButtonStyle(circle: true))
                        .keyboardShortcut("l")
                        .help("Show Live Transcript Window (⌘L)")
                        .accessibilityLabel("Show Live Transcript Window")
                    }
                }
                .transition(Theme.rise)
                if let problem = state.live.problem {
                    PanelNotice(icon: "exclamationmark.triangle.fill", text: problem).transition(Theme.rise)
                }
            } else {
                Divider().padding(.leading, SwitchRow.iconSize + Theme.s3)
                SwitchRow(title: "Ask to Record Calls", icon: "phone.badge.waveform.fill",
                          detail: askToRecord ? "When a call starts" : "Off", isOn: $askToRecord)
                    .accessibilityIdentifier("menu.askToRecordCalls")
            }
        }
        .padding(Theme.s3)
        .glassTile(radius: Self.tileRadius)
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            SectionHeader(title: "Processing", count: state.queue.count)
            ForEach(state.queue) { meeting in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: Theme.s2) {
                        Text(meeting.label).font(Theme.ui).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Theme.s2)
                        Text(meeting.active ? "Processing" : "Waiting").font(Theme.meta)
                            .foregroundStyle(meeting.active ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                    }
                    if meeting.active { ProcessingBar(running: visible) }
                }
                .accessibilityElement(children: .combine)
                .transition(Theme.rise)
            }
        }
        .padding(Theme.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassTile(radius: Self.tileRadius)
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Recent").padding(.horizontal, Theme.s2).padding(.top, Theme.s1).padding(.bottom, 6)
            ForEach(state.recent) { entry in
                Button { actions.open(entry.id) } label: {
                    HStack(spacing: Theme.s2) {
                        Image(systemName: entry.state == .interrupted ? "waveform.badge.exclamationmark" : "doc.text")
                            .font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
                        Text(entry.title).font(Theme.ui).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Theme.s2)
                        Text(Self.when(entry.date)).font(Theme.meta).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(RowButtonStyle())
                .help(entry.minutes.map { "\(entry.date.formatted(date: .complete, time: .shortened)), \($0) min" }
                    ?? entry.date.formatted(date: .complete, time: .shortened))
                .accessibilityLabel("\(entry.title), \(entry.date.formatted(date: .abbreviated, time: .shortened))")
            }
        }
        .padding(Theme.s2)
        .glassTile(radius: Self.tileRadius)
    }

    /// "9:41 AM" today, then "Yesterday", the weekday within a week, else "Dec 3".
    static func when(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        if let week = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)), date >= week {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Theme.s2) {
            Button(action: actions.openMeetings) {
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet.rectangle")
                    Text("Meetings")
                }
                .font(Theme.ui.weight(.medium))
            }
            .fixedSize()
            .buttonStyle(PanelButtonStyle())
            .controlSize(.large)
            .keyboardShortcut("o")
            .help("Meetings (⌘O)")
            Spacer(minLength: 0)
            FooterIcon(title: "About BettrOats", icon: "info.circle", action: actions.about)
            FooterIcon(title: "Settings", icon: "gearshape", key: ",", action: actions.openSettings)
            if state.updates { FooterIcon(title: "Check for Updates", icon: "arrow.down.circle", action: actions.checkForUpdates) }
            FooterIcon(title: "Quit BettrOats", icon: "power", key: "q", action: actions.quit)
        }
    }
}

// MARK: Parts

/// The hero for a state that blocks recording: an icon in a tinted circle, a title, why, and the one way forward.
private struct GateCard<Actions: View>: View {
    let icon: AnyView
    let tint: Color
    let title: String
    let message: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s4) {
            HStack(alignment: .top, spacing: Theme.s3) {
                ZStack {
                    Circle().fill(tint.opacity(0.16))
                    icon
                }
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.heading).foregroundStyle(.primary)
                    Text(message).font(Theme.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            actions
        }
        .padding(Theme.s4)
    }
}

/// A Control Center switch row: an icon in a circle that fills with the accent when on, a title and a state line,
/// and the switch. Clicking the row toggles too.
private struct SwitchRow: View {
    static let iconSize: CGFloat = 30
    let title: String
    let icon: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: Theme.s3) {
            HStack(spacing: Theme.s3) {
                ZStack {
                    Circle().fill(isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.quaternary))
                    Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isOn ? AnyShapeStyle(Theme.onFill) : AnyShapeStyle(.primary))
                }
                .frame(width: Self.iconSize, height: Self.iconSize)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.uiStrong).foregroundStyle(.primary).lineLimit(1)
                    Text(detail).font(Theme.caption).foregroundStyle(.secondary).lineLimit(1).contentTransition(.opacity)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture { isOn.toggle() }
            .accessibilityHidden(true)
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityValue(isOn ? "On, \(detail)" : "Off")
        }
        .animation(Theme.snappy, value: isOn)
    }
}

/// A small eyebrow heading, with a count when there is more than one.
private struct SectionHeader: View {
    let title: String
    var count = 0

    var body: some View {
        HStack(spacing: Theme.s1) {
            Text(title).font(Theme.eyebrow).textCase(.uppercase).tracking(0.5).foregroundStyle(.secondary)
            if count > 1 { Text("\(count)").font(Theme.eyebrow).monospacedDigit().foregroundStyle(.tertiary) }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// An amber line inside a card: muted, low disk, the live transcript's problem.
private struct PanelNotice: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon).foregroundStyle(Theme.attention)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(Theme.meta)
        .accessibilityElement(children: .combine)
    }
}

/// The global shortcut, as a key cap.
private struct Keycap: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(.quaternary))
            .accessibilityHidden(true)
    }
}

/// A round glass icon button in the footer, with its keyboard shortcut.
private struct FooterIcon: View {
    let title: String
    let icon: String
    var key: KeyEquivalent?
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium)).frame(width: 18, height: 18)
        }
        .buttonStyle(PanelButtonStyle(circle: true))
        .controlSize(.large)
        .keyboardShortcut(key.map { KeyboardShortcut($0) })
        .help(key.map { "\(title) (⌘\(String($0.character).uppercased()))" } ?? title)
        .accessibilityLabel(title)
    }
}

/// The Record glyph: a red dot on white, like Voice Memos.
private struct RecordGlyph: View {
    var body: some View {
        ZStack {
            Circle().fill(.white).shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            Circle().fill(Theme.recording).frame(width: 22, height: 22)
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
}

/// The recording dot, breathing while the panel shows (still with Reduce Motion).
private struct PulsingDot: View {
    let running: Bool
    @State private var dim = false

    var body: some View {
        Circle().fill(Theme.recording).frame(width: 7, height: 7)
            .opacity(running && dim && !Theme.reduceMotion ? 0.3 : 1)
            .animation(running && !Theme.reduceMotion ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default, value: dim)
            .onAppear { dim = true }
            .accessibilityHidden(true)
    }
}

/// Pressed state for glass tiles: a slight press-in, no wash (the glass shows hover itself).
private struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Theme.reduceMotion ? 0.98 : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(Theme.snappy, value: configuration.isPressed)
    }
}

/// A list row: a quiet wash on hover, deeper when pressed, concentric with its tile.
private struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false

        var body: some View {
            configuration.label
                .padding(.horizontal, Theme.s2)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.1 : hover ? 0.06 : 0)))
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .animation(Theme.fade, value: hover)
        }
    }
}

/// The system glass button styles (`.glass`, `.glassProminent`, which handle Reduce Transparency themselves),
/// drawn solid when `solidGlass` is set, for offscreen snapshots that can't render glass.
struct PanelButtonStyle: PrimitiveButtonStyle {
    var prominent = false
    var circle = false

    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration, prominent: prominent, circle: circle) }

    private struct Styled: View {
        let configuration: PrimitiveButtonStyleConfiguration
        let prominent: Bool
        let circle: Bool
        @Environment(\.solidGlass) private var solid

        var body: some View {
            if solid {
                Button(configuration).buttonStyle(Solid(prominent: prominent, circle: circle))
            } else if prominent {
                GlassProminentButtonStyle().makeBody(configuration: configuration).buttonBorderShape(circle ? .circle : .capsule)
            } else {
                GlassButtonStyle().makeBody(configuration: configuration).buttonBorderShape(circle ? .circle : .capsule)
            }
        }
    }

    private struct Solid: ButtonStyle {
        let prominent: Bool
        let circle: Bool

        func makeBody(configuration: Configuration) -> some View { Drawn(configuration: configuration, prominent: prominent, circle: circle) }

        private struct Drawn: View {
            let configuration: ButtonStyleConfiguration
            let prominent: Bool
            let circle: Bool
            @Environment(\.controlSize) private var size

            var body: some View {
                let height: CGFloat = size == .large ? 32 : size == .small ? 22 : 26
                configuration.label
                    .font(Theme.uiStrong)
                    .foregroundStyle(prominent ? AnyShapeStyle(Theme.onFill) : AnyShapeStyle(.primary))
                    .padding(.horizontal, circle ? (size == .large ? 7 : 4) : Theme.s3)
                    .padding(.vertical, circle ? (size == .large ? 7 : 4) : 0)
                    .frame(minHeight: height)
                    .background {
                        if circle {
                            Circle().fill(prominent ? AnyShapeStyle(.tint) : AnyShapeStyle(Theme.raised))
                            if !prominent { Circle().strokeBorder(Theme.line) }
                        } else {
                            Capsule().fill(prominent ? AnyShapeStyle(.tint) : AnyShapeStyle(Theme.raised))
                            if !prominent { Capsule().strokeBorder(Theme.line) }
                        }
                    }
                    .brightness(configuration.isPressed ? -0.06 : 0)
            }
        }
    }
}

extension EnvironmentValues {
    /// Glass drawn solid: set by the offscreen snapshots, where glass doesn't render.
    @Entry var solidGlass = false
}

/// Resizes the hosting window to its content's height whenever SwiftUI lays the view out, keeping its top edge
/// where it is (just under the menu bar). The menu bar panel otherwise keeps a stale height.
private struct FitWindowToContent: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FittingView() }
    func updateNSView(_ view: NSView, context: Context) { (view as? FittingView)?.fitSoon() }

    final class FittingView: NSView {
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); fitSoon() }
        override func layout() { super.layout(); fitSoon() }

        func fitSoon() {
            DispatchQueue.main.async { [weak self] in self?.fit() }
        }

        private func fit() {
            guard let window, let content = window.contentView else { return }
            let height = content.fittingSize.height
            guard height > 40, abs(content.frame.height - height) > 0.5 else { return }
            var frame = window.frame
            let top = frame.maxY
            frame.size.height = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: content.frame.width, height: height)).height
            frame.origin.y = top - frame.height
            window.setFrame(frame, display: true, animate: false)
        }
    }
}

extension View {
    /// A Liquid Glass tile; a solid one with Reduce Transparency (and in snapshots). With an `id`, tiles that replace
    /// each other morph from one into the next.
    func glassTile(radius: CGFloat, tint: Color? = nil, interactive: Bool = false, id: String? = nil, in namespace: Namespace.ID? = nil) -> some View {
        modifier(GlassTile(radius: radius, tint: tint, interactive: interactive, id: id, namespace: namespace))
    }
}

private struct GlassTile: ViewModifier {
    let radius: CGFloat
    let tint: Color?
    let interactive: Bool
    let id: String?
    let namespace: Namespace.ID?
    @Environment(\.solidGlass) private var solid
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if solid || reduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            // Reduce Transparency: a solid tile with a defined edge.
            content
                .background {
                    shape.fill(Theme.raised)
                    if let tint { shape.fill(tint) }
                }
                .overlay(shape.strokeBorder(Theme.line))
        } else {
            let base: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
            let glass = interactive ? base.interactive() : base
            if let id, let namespace, !Theme.reduceMotion {
                content.glassEffect(glass, in: shape).glassEffectID(id, in: namespace)
            } else {
                content.glassEffect(glass, in: shape)
            }
        }
    }
}

/// One track's level as 24 segments, the last three amber. Core Animation layers moved by a 15 Hz timer that runs
/// only while the window is on screen, so a closed panel costs nothing and an open one stays cheap.
struct LevelMeter: View {
    let label: String
    let speaker: String
    let running: Bool
    var labelWidth: CGFloat = 78
    let level: () -> Float

    var body: some View {
        HStack(spacing: Theme.s3) {
            Text(label).font(Theme.meta).foregroundStyle(Theme.ink2).frame(width: labelWidth, alignment: .leading)
            Bar(running: running, level: level).frame(height: 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) level, \(speaker)")
    }

    private struct Bar: NSViewRepresentable {
        let running: Bool
        let level: () -> Float
        func makeNSView(context: Context) -> MeterView { MeterView(level: level) }
        func updateNSView(_ view: MeterView, context: Context) { view.running = running }
    }
}

final class MeterView: NSView {
    private static let segments = 24
    private let level: () -> Float
    private let track = CAShapeLayer(), clip = CALayer(), lit = CAGradientLayer(), litShape = CAShapeLayer()
    private var timer: Timer?
    var running = false { didSet { if running != oldValue { visibilityChanged() } } }

    init(level: @escaping () -> Float) {
        self.level = level
        super.init(frame: .zero)
        wantsLayer = true
        clip.masksToBounds = true
        lit.mask = litShape
        lit.startPoint = CGPoint(x: 0, y: 0.5)
        lit.endPoint = CGPoint(x: 1, y: 0.5)
        clip.addSublayer(lit)
        layer?.addSublayer(track)
        layer?.addSublayer(clip)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let path = CGMutablePath(), n = CGFloat(Self.segments), gap: CGFloat = 2
        let width = (bounds.width - gap * (n - 1)) / n
        for i in 0..<Self.segments {
            path.addRoundedRect(in: CGRect(x: CGFloat(i) * (width + gap), y: 0, width: width, height: bounds.height), cornerWidth: 1.5, cornerHeight: 1.5)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [track, litShape] { shape.frame = bounds; shape.path = path }
        lit.frame = bounds
        lit.locations = [0, NSNumber(value: Double(Self.segments - 3) / Double(Self.segments)), NSNumber(value: Double(Self.segments - 3) / Double(Self.segments)), 1]
        CATransaction.commit()
        colors()
        tick()
    }

    override func viewDidChangeEffectiveAppearance() { colors() }

    private func colors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // Relative to the text colour, so the unlit segments show on glass and on a solid (Reduce Transparency) tile.
            track.fillColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
            let accent = NSColor(Theme.accent).cgColor, amber = NSColor(Theme.attention).cgColor
            lit.colors = [accent, accent, amber, amber]
        }
    }

    override func viewDidMoveToWindow() {
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        visibilityChanged()
    }

    @objc private func visibilityChanged() {
        timer?.invalidate()
        timer = nil
        guard running, let window, window.occlusionState.contains(.visible) else { return }
        let timer = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let n = CGFloat(Self.segments), step = (bounds.width + 2) / n
        let lit = (CGFloat(level()).squareRoot() * n).rounded()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = CGRect(x: 0, y: 0, width: lit * step, height: bounds.height)
        CATransaction.commit()
    }
}

/// Processing in progress: a soft moss sweep while `running` (and Reduce Motion is off), a still track otherwise.
struct ProcessingBar: View {
    let running: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !running || Theme.reduceMotion)) { timeline in
            GeometryReader { geo in
                let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                let width = geo.size.width * 0.35
                Capsule().fill(Theme.raised)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Theme.accent.opacity(running ? 1 : 0.35))
                            .frame(width: running && !Theme.reduceMotion ? width : geo.size.width * (running ? 1 : 0.0))
                            .offset(x: running && !Theme.reduceMotion ? (geo.size.width + width) * phase - width : 0)
                    }
                    .clipShape(Capsule())
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

