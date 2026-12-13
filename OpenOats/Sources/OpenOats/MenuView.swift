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
    @ObservedObject private var upNext = UpNextModel.shared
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
                  liveDisplay: $settings.settings.liveDisplay)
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
        upNext.refresh() // the calendar, if access was already given; nothing is asked for here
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
        state.selfHotkey = Hotkey.saved(.selfRecording)?.label
        if let recorder = model.recorder, let startedAt = model.startedAt {
            let title = model.selfRecording ? "Self-recording"
                : model.recordingTitle ?? model.calls.last.map { "\($0.name) Call" } ?? "Untitled Meeting"
            state.recording = .init(title: title, startedAt: startedAt, muted: model.mutedInCall, lowDisk: model.lowDiskSpace,
                                    selfRecording: model.selfRecording, filming: ScreenVideo.shared.filming, level: { recorder.levels[$0] ?? 0 })
        }
        state.queue = model.queue.map { .init(id: $0.id, label: $0.label, active: $0.id == model.processingID) }
        state.attention = entries.filter(\.needsAttention)
        state.recent = MenuPanel.recent(entries)
        state.upNext = upNext.events.first { $0.start < Date() || Calendar.current.isDateInToday($0.start) }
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
            recordSelf: { act { model.startSelfRecording() } },
            stop: { act { model.stop() } },
            unmute: { model.unmuteInTeams() },
            setup: { act { Dock.show(); OnboardingPanel.shared.show() } },
            allowMic: { act { NSWorkspace.shared.open(SettingsModel.microphoneSettings) } },
            open: { id in act { model.selection = id; AppActions.openMainWindow() } },
            prepare: { event in act {
                AppActions.openMainWindow()
                // The Meetings window opens an event's prep notes on this; give a window that is just opening a moment.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    NotificationCenter.default.post(name: FeatureSnapshots.openPrep, object: event)
                }
            } },
            join: { url in act { NSWorkspace.shared.open(url) } },
            openMeetings: { act { AppActions.openMainWindow() } },
            openSettings: { act { AppActions.openSettings() } },
            liveSettings: { act { settings.settingsTab = .live; AppActions.openSettings() } },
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

/// The panel itself, laid out like a system menu: the panel window is the (system) glass, and what's inside it uses
/// the system fills, not glass of its own, so nothing is glass on glass. One hero per state, with one primary action:
/// Continue Setup, Open Privacy Settings, the Record row, or Stop. Below it rows for what needs you (a Meeting that
/// needs attention, the next meeting on your calendar), one list of what's processing and the day's recent Meetings, and a
/// footer: Meetings, the Live Transcript switch (right-click for where it shows), Settings and a ⋯ menu.
struct MenuPanel: View {
    struct State {
        /// What has to happen before recording makes sense.
        enum Gate: Equatable { case none, setup, micDenied }
        struct Recording {
            var title: String
            var startedAt: Date
            var muted = false
            var lowDisk: Int64?
            /// Your microphone only: one meter, no Call.
            var selfRecording = false
            /// What screen video is being filmed right now, if any.
            var filming: ScreenVideoSource?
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
        /// The Self-recording shortcut's label.
        var selfHotkey: String?
        var recording: Recording?
        var queue: [Queued] = []
        var attention: [MeetingEntry] = []
        var recent: [MeetingEntry] = []
        var upNext: CalendarEvent?
        var live = Live()
        var updates = true
    }

    struct Actions {
        var record: @MainActor () -> Void
        /// A Self-recording: your microphone only.
        var recordSelf: @MainActor () -> Void
        var stop: @MainActor () -> Void
        var unmute: @MainActor () -> Void
        var setup: @MainActor () -> Void
        var allowMic: @MainActor () -> Void
        var open: @MainActor (String) -> Void
        var prepare: @MainActor (CalendarEvent) -> Void
        var join: @MainActor (URL) -> Void
        var openMeetings: @MainActor () -> Void
        var openSettings: @MainActor () -> Void
        var liveSettings: @MainActor () -> Void
        var openLiveWindow: @MainActor () -> Void
        var checkForUpdates: @MainActor () -> Void
        var about: @MainActor () -> Void
        var quit: @MainActor () -> Void

        static let none = Actions(record: {}, recordSelf: {}, stop: {}, unmute: {}, setup: {}, allowMic: {}, open: { _ in }, prepare: { _ in }, join: { _ in },
                                  openMeetings: {}, openSettings: {}, liveSettings: {}, openLiveWindow: {}, checkForUpdates: {},
                                  about: {}, quit: {})
    }

    let state: State
    let actions: Actions
    /// The panel is on screen: the timer, meters and sweeps run.
    let visible: Bool
    @Binding var liveTranscript: Bool
    @Binding var liveDisplay: LiveDisplay

    private static let width: CGFloat = 320
    /// Rows and cards sit `inset` in from the panel's edge; their corners follow the panel's.
    private static let inset = Theme.s2
    private static let radius = Theme.r2

    /// Between recordings, after setup: the rows below the hero.
    private var lists: Bool { state.recording == nil && state.gate != .setup }

    var body: some View {
        let rows = lists && (state.attention.first != nil || state.upNext != nil)
        // Processing and recent Meetings are one list: what's being written up, then what's ready.
        let list = !state.queue.isEmpty || (lists && !state.recent.isEmpty)
        // The hero is a card while recording and when something blocks recording; under a card, space, not a line.
        let card = state.recording != nil || state.gate != .none
        VStack(alignment: .leading, spacing: 0) {
            hero
            if rows {
                separator(afterCard: card)
                VStack(spacing: 0) {
                    if let first = state.attention.first { attentionRow(first) }
                    if let event = state.upNext { upNextRow(event) }
                }
                .transition(Theme.rise)
            }
            if list {
                separator(afterCard: card && !rows)
                recent.transition(Theme.rise)
            }
            separator(afterCard: card && !rows && !list)
            footer
        }
        .padding(Self.inset)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .animation(Theme.gentle, value: state.recording == nil)
        .animation(Theme.gentle, value: state.gate)
        .animation(Theme.gentle, value: state.queue)
        .animation(Theme.gentle, value: state.attention.map(\.id))
        .animation(Theme.gentle, value: state.upNext)
        .animation(Theme.gentle, value: state.recording?.lowDisk == nil)
        .animation(Theme.gentle, value: state.recording?.muted)
        .animation(Theme.gentle, value: state.recording?.title)
        .animation(Theme.gentle, value: state.live)
    }

    @ViewBuilder private func separator(afterCard: Bool) -> some View {
        if afterCard { Color.clear.frame(height: Theme.s2) } else { MenuDivider() }
    }

    // MARK: Hero

    @ViewBuilder private var hero: some View {
        if let recording = state.recording {
            recordingCard(recording).transition(Theme.rise)
        } else {
            switch state.gate {
            case .setup: setupCard.transition(Theme.rise)
            case .micDenied: micCard.transition(Theme.rise)
            case .none: VStack(spacing: 0) { recordRow; selfRow }.transition(Theme.rise)
            }
        }
    }

    private var recordTitle: String { state.callName.map { "Record \($0) Call" } ?? "Start Recording" }

    /// Only when there's something to say; otherwise the row is one line.
    private var recordDetail: String? { state.callName.map { "\($0) is on a call" } }

    private var recordRow: some View {
        Button(action: actions.record) {
            HStack(spacing: Theme.s3) {
                RecordGlyph()
                VStack(alignment: .leading, spacing: 1) {
                    Text(recordTitle).font(Theme.reading.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    if let detail = recordDetail { Text(detail).font(Theme.meta).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: Theme.s2)
                // The shortcut as a menu shows one: plain and quiet.
                if let key = state.hotkey { Text(key).font(Theme.ui).foregroundStyle(.tertiary).accessibilityHidden(true) }
            }
        }
        .buttonStyle(MenuRowStyle(vertical: Theme.s2))
        .accessibilityLabel(recordTitle)
        .accessibilityHint(state.hotkey.map { "Shortcut \($0)" } ?? "")
    }

    /// Under Record: a quieter row for a Self-recording, your microphone alone.
    private var selfRow: some View {
        Button(action: actions.recordSelf) {
            HStack(spacing: Theme.s3) {
                ZStack {
                    Circle().fill(.fill.tertiary).frame(width: 26, height: 26)
                    Image(systemName: "mic.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.recording)
                }
                .frame(width: 34)
                .accessibilityHidden(true)
                Text("Record Yourself").font(Theme.ui).foregroundStyle(.primary).lineLimit(1)
                Text("Mic only").font(Theme.meta).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: Theme.s2)
                if let key = state.selfHotkey { Text(key).font(Theme.ui).foregroundStyle(.tertiary).accessibilityHidden(true) }
            }
        }
        .buttonStyle(MenuRowStyle(vertical: Theme.s1))
        .help("A Self-recording: just your microphone, no call audio. It's transcribed and written up like a meeting.")
        .accessibilityLabel("Record Yourself, microphone only")
        .accessibilityHint(state.selfHotkey.map { "Shortcut \($0)" } ?? "")
    }

    private func recordingCard(_ recording: State.Recording) -> some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    PulsingDot(running: visible)
                    Text("Recording").font(Theme.eyebrow).foregroundStyle(Theme.recording)
                    if let filming = recording.filming {
                        Label(filming == .wholeScreen ? "Screen" : "Call window", systemImage: "video.fill")
                            .font(Theme.meta).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                            .help(filming == .wholeScreen ? "Filming your whole screen (BettrOats' own windows left out)." : "Filming the Teams call window.")
                            .accessibilityLabel(filming == .wholeScreen ? "Filming your whole screen" : "Filming the call window")
                            .transition(.opacity)
                    }
                    Spacer(minLength: Theme.s2)
                    if let key = recording.selfRecording ? state.selfHotkey : state.hotkey { Text(key).font(Theme.meta).foregroundStyle(.tertiary).accessibilityHidden(true) }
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
                    Image(systemName: "stop.fill").font(.system(size: 14, weight: .bold))
                }
                .buttonStyle(StopButtonStyle())
                .accessibilityLabel("Stop Recording")
                .accessibilityHint(state.hotkey.map { "Shortcut \($0)" } ?? "")
                .help("Stop Recording")
            }
            VStack(spacing: Theme.s2) {
                HStack(spacing: Theme.s2) {
                    LevelMeter(label: "You", speaker: "You", running: visible, labelWidth: 40) { recording.level(.mic) }
                    // Muted in Teams: your side records silence. The button unmutes you there.
                    if recording.muted {
                        Button(action: actions.unmute) {
                            Image(systemName: "mic.slash.fill").font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(MuteButtonStyle())
                        .help("Muted in Teams, so your side records silence. Click to unmute.")
                        .accessibilityLabel("Unmute in Teams")
                        .transition(.opacity)
                    }
                }
                if !recording.selfRecording {
                    HStack(spacing: Theme.s2) {
                        LevelMeter(label: "Them", speaker: "Them", running: visible, labelWidth: 40) { recording.level(.system) }
                        if recording.muted { Color.clear.frame(width: MuteButtonStyle.size, height: 1) }
                    }
                }
            }
            if recording.lowDisk != nil || state.live.problem != nil {
                VStack(alignment: .leading, spacing: Theme.s1) {
                    if let free = recording.lowDisk {
                        PanelNotice(icon: "exclamationmark.triangle.fill",
                                    text: "Low disk space · \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) left",
                                    detail: "Recording stops below 200 MB free.")
                    }
                    if let problem = state.live.problem {
                        PanelNotice(icon: "captions.bubble", text: "Live transcript stopped", detail: problem)
                    }
                }
                .transition(Theme.rise)
            }
        }
        .padding(Theme.s3)
        .background(RoundedRectangle(cornerRadius: Self.radius, style: .continuous).fill(.fill.quaternary))
    }

    static func elapsed(since start: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(start))
        return Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    private var setupCard: some View {
        GateCard(icon: AnyView(OatLeaves().fill(Theme.accent).frame(width: 22, height: 22)), tint: Theme.accent,
                 title: "Finish Setting Up",
                 message: "Choose how BettrOats transcribes, and let it hear your calls.") {
            Button(action: actions.setup) { Text("Continue Setup").frame(maxWidth: .infinity) }
                .buttonStyle(FillButtonStyle(prominent: true))
        }
    }

    private var micCard: some View {
        GateCard(icon: AnyView(Image(systemName: "mic.slash.fill").font(.system(size: 16, weight: .semibold))
                         .foregroundStyle(Theme.attention)),
                 tint: Theme.attention,
                 title: "Microphone Is Off",
                 message: "Turn on BettrOats in Privacy & Security › Microphone to record your side of the call.") {
            VStack(spacing: Theme.s1) {
                Button(action: actions.allowMic) { Text("Open Privacy Settings").frame(maxWidth: .infinity) }
                    .buttonStyle(FillButtonStyle(prominent: true))
                Button("Record Without Microphone", action: actions.record)
                    .buttonStyle(.plain).font(Theme.meta).foregroundStyle(.secondary)
                    .padding(.vertical, Theme.s1)
            }
        }
    }

    // MARK: Rows

    private func attentionRow(_ first: MeetingEntry) -> some View {
        let count = state.attention.count
        return Button { actions.open(first.id) } label: {
            RowLabel(icon: "exclamationmark.triangle.fill", iconStyle: AnyShapeStyle(Theme.attention),
                     title: count == 1 ? first.title : "\(count) Meetings need attention",
                     detail: count == 1 ? (first.problem ?? "Processing didn't finish.") : "Latest: \(first.title)") {
                Text("Review").font(Theme.meta).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(MenuRowStyle())
        .help("Open it in Meetings to retry or fix it")
    }

    private func upNextRow(_ event: CalendarEvent) -> some View {
        let joinable = event.callLink != nil && event.start.timeIntervalSinceNow < 15 * 60
        return Button { actions.prepare(event) } label: {
            RowLabel(icon: "calendar", iconStyle: AnyShapeStyle(.secondary), title: event.title,
                     detail: "Up next · \(Self.starts(event.start))") {
                // Room for Join, drawn over the row so it isn't a button inside a button.
                if joinable { Color.clear.frame(width: 52, height: 1) }
            }
        }
        .buttonStyle(MenuRowStyle())
        .overlay(alignment: .trailing) {
            if joinable, let link = event.callLink {
                Button("Join") { actions.join(link) }
                    .buttonStyle(FillButtonStyle(prominent: true, small: true))
                    .padding(.trailing, Theme.s2)
                    .help(link.host ?? "Join the call")
            }
        }
        .help("Up next on your calendar. Click to write prep notes; they become the Meeting's notes when you record it.")
    }

    /// "Now", "in 12 min", "3:30 PM".
    static func starts(_ start: Date, now: Date = Date()) -> String {
        let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return "Now" }
        if minutes < 60 { return "in \(minutes) min" }
        return start.formatted(date: .omitted, time: .shortened)
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // While recording only the queue shows here.
            SectionHeader(title: lists && !state.recent.isEmpty ? "Recent" : "Processing")
            ForEach(state.queue) { meeting in
                Button { actions.open(meeting.id) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: Theme.s2) {
                            Image(systemName: meeting.active ? "waveform" : "clock")
                                .font(.system(size: 12))
                                .foregroundStyle(meeting.active ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                                .frame(width: 16)
                            Text(meeting.label).font(Theme.ui).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: Theme.s2)
                            Text(meeting.active ? "Processing" : "Waiting").font(Theme.meta)
                                .foregroundStyle(meeting.active ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                        }
                        if meeting.active { ProcessingBar(running: visible).padding(.leading, 16 + Theme.s2) }
                    }
                }
                .buttonStyle(MenuRowStyle())
                .accessibilityElement(children: .combine)
                .transition(Theme.rise)
            }
            if lists { ForEach(state.recent) { entry in
                Button { actions.open(entry.id) } label: {
                    HStack(spacing: Theme.s2) {
                        Image(systemName: entry.state == .interrupted ? "waveform.badge.exclamationmark" : entry.selfRecording ? "mic" : "doc.text")
                            .font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
                        Text(entry.title).font(Theme.ui).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Theme.s2)
                        Text(Self.when(entry.date)).font(Theme.meta).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(MenuRowStyle())
                .help(entry.minutes.map { "\(entry.date.formatted(date: .complete, time: .shortened)), \($0) min" }
                    ?? entry.date.formatted(date: .complete, time: .shortened))
                .accessibilityLabel("\(entry.title), \(entry.date.formatted(date: .abbreviated, time: .shortened))")
            } }
        }
    }

    /// The three newest finished Meetings from the last 24 hours.
    static func recent(_ entries: [MeetingEntry], now: Date = Date()) -> [MeetingEntry] {
        Array(entries.filter { ($0.state == .done || $0.state == .interrupted) && $0.date > now.addingTimeInterval(-86_400) }.prefix(3))
    }

    /// "9:41 AM" today, "Yesterday" before that (the list only goes back 24 hours).
    static func when(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened) : "Yesterday"
    }

    // MARK: Footer

    private var liveHelp: String {
        let place = switch liveDisplay {
        case .subtitles: "as subtitles"
        case .notch: "in the notch"
        case .window: "in a window"
        }
        let now = state.live.paused ? "paused" : liveTranscript ? "on, \(place)" : "off"
        return "Live Transcript: \(now). Click to turn it \(liveTranscript ? "off" : "on"); right-click to choose where it shows."
    }

    private var footer: some View {
        HStack(spacing: Theme.s2) {
            Button(action: actions.openMeetings) {
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet.rectangle")
                    Text("Meetings")
                }
            }
            .buttonStyle(FillButtonStyle())
            .keyboardShortcut("o")
            .help("Meetings (⌘O)")
            Button { liveTranscript.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: liveTranscript ? "captions.bubble.fill" : "captions.bubble")
                    Text("Live")
                }
            }
            .buttonStyle(FillButtonStyle(on: liveTranscript))
            .overlay(alignment: .topTrailing) {
                // The live transcript stopped with a problem: a dot, and the problem itself in the recording card.
                if state.live.problem != nil {
                    Circle().fill(Theme.attention).frame(width: 7, height: 7).offset(x: -2, y: 2).accessibilityHidden(true)
                }
            }
            .contextMenu {
                Picker("Show Live Transcript", selection: $liveDisplay) {
                    Label("As Subtitles", systemImage: "captions.bubble").tag(LiveDisplay.subtitles)
                    Label("In the Notch", systemImage: "rectangle.topthird.inset.filled").tag(LiveDisplay.notch)
                    Label("In a Window", systemImage: "macwindow").tag(LiveDisplay.window)
                }
                .pickerStyle(.inline)
                Divider()
                if state.live.running || state.live.paused {
                    Button("Show Live Transcript Window", action: actions.openLiveWindow)
                }
                Button("Live Transcript Settings…", action: actions.liveSettings)
            }
            .help(liveHelp)
            .accessibilityLabel("Live Transcript")
            .accessibilityValue(state.live.paused ? "Paused" : liveTranscript ? "On" : "Off")
            .accessibilityAddTraits(liveTranscript ? [.isToggle, .isSelected] : .isToggle)
            .accessibilityIdentifier("menu.liveTranscript")
            Spacer(minLength: 0)
            Button(action: actions.openSettings) { Image(systemName: "gearshape") }
                .buttonStyle(FillButtonStyle(circle: true))
                .keyboardShortcut(",")
                .help("Settings (⌘,)")
                .accessibilityLabel("Settings")
            Menu {
                Button("About BettrOats", action: actions.about)
                if state.updates { Button("Check for Updates…", action: actions.checkForUpdates) }
                Divider()
                Button("Quit BettrOats", action: actions.quit)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(FillButtonStyle(circle: true))
            .help("More")
            .accessibilityLabel("More")
        }
        .background {
            // Shortcuts whose buttons live in menus: Quit, and the live transcript's window.
            HiddenShortcut(key: "q", action: actions.quit)
            if state.live.running || state.live.paused { HiddenShortcut(key: "l", action: actions.openLiveWindow) }
        }
    }
}

// MARK: Parts

/// A separator between sections, inset like a menu's.
private struct MenuDivider: View {
    var body: some View {
        Divider().padding(.horizontal, Theme.s2).padding(.vertical, 5)
    }
}

/// A row's content: an icon, a title over a detail line, and something at the end.
private struct RowLabel<Trailing: View>: View {
    let icon: String
    let iconStyle: AnyShapeStyle
    let title: String
    let detail: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: Theme.s2) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(iconStyle).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.ui).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                Text(detail).font(Theme.meta).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: Theme.s2)
            trailing
        }
    }
}

/// The hero for a state that blocks recording: an icon in a tinted circle, a title, why, and the one way forward.
private struct GateCard<Actions: View>: View {
    let icon: AnyView
    let tint: Color
    let title: String
    let message: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            HStack(alignment: .top, spacing: Theme.s3) {
                ZStack {
                    Circle().fill(tint.opacity(0.16))
                    icon
                }
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.uiStrong).foregroundStyle(.primary)
                    Text(message).font(Theme.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            actions
        }
        .padding(Theme.s3)
        .background(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous).fill(.fill.quaternary))
    }
}

/// A small heading over a list, as a menu has one.
private struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title).font(Theme.eyebrow).foregroundStyle(.secondary)
            .padding(.horizontal, Theme.s2).padding(.top, 2).padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A short amber line inside a card (low disk, the live transcript's problem); the rest in its tooltip.
private struct PanelNotice: View {
    let icon: String
    let text: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon).foregroundStyle(Theme.attention)
            Text(text).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(Theme.meta)
        .help(detail ?? text)
        .accessibilityElement(children: .combine)
        .accessibilityHint(detail ?? "")
    }
}

/// The muted mic beside your meter: amber, and a click unmutes you in Teams.
private struct MuteButtonStyle: ButtonStyle {
    static let size: CGFloat = 20

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.onFill)
            .frame(width: Self.size, height: Self.size)
            .background(Circle().fill(Theme.attention))
            .brightness(configuration.isPressed ? -0.08 : 0)
            .contentShape(Circle())
    }
}

/// A keyboard shortcut with no button of its own on screen.
private struct HiddenShortcut: View {
    let key: KeyEquivalent
    let action: @MainActor () -> Void

    var body: some View {
        Button("", action: action).keyboardShortcut(key).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }
}

/// The Record glyph: a red dot in a grey circle, like Control Center's buttons.
private struct RecordGlyph: View {
    var body: some View {
        ZStack {
            Circle().fill(.fill.tertiary)
            Circle().fill(Theme.recording).frame(width: 13, height: 13)
        }
        .frame(width: 34, height: 34)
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

/// A menu row: a grey wash on hover, deeper when pressed, with corners that follow the panel's.
private struct MenuRowStyle: ButtonStyle {
    var vertical: CGFloat = 5

    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, vertical: vertical) }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        let vertical: CGFloat
        @State private var hover = false

        var body: some View {
            configuration.label
                .padding(.horizontal, Theme.s2)
                .padding(.vertical, vertical)
                .frame(minHeight: 28)
                .background(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous)
                    .fill(configuration.isPressed ? AnyShapeStyle(.fill.secondary) : hover ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear)))
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .animation(Theme.fade, value: hover)
        }
    }
}

/// Control Center's buttons: a grey fill (a circle for an icon, a capsule with a label), the accent while on.
/// `prominent` is the state's primary action, accent-filled.
private struct FillButtonStyle: ButtonStyle {
    var circle = false
    var on = false
    var prominent = false
    var small = false

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, circle: circle, filled: on || prominent, small: small)
    }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let circle: Bool
        let filled: Bool
        let small: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false

        var body: some View {
            let height: CGFloat = small ? 22 : 30
            configuration.label
                .font(small ? Theme.meta.weight(.semibold) : Theme.ui.weight(.medium))
                .foregroundStyle(filled ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .padding(.horizontal, circle ? 0 : small ? 10 : Theme.s3)
                .frame(width: circle ? height : nil, height: height)
                .background {
                    Capsule().fill(filled ? AnyShapeStyle(Color.accentColor)
                        : configuration.isPressed ? AnyShapeStyle(.fill) : hover ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.fill.tertiary))
                }
                .brightness(filled && configuration.isPressed ? -0.08 : filled && hover ? 0.04 : 0)
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Capsule())
                .onHover { hover = $0 && enabled }
                .animation(Theme.fade, value: hover)
                .animation(Theme.snappy, value: filled)
        }
    }
}

/// Stop: a red circle with a square, the one primary action while recording.
private struct StopButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.onFill)
            .frame(width: 38, height: 38)
            .background(Circle().fill(Theme.recording))
            .brightness(configuration.isPressed ? -0.08 : 0)
            .scaleEffect(configuration.isPressed && !Theme.reduceMotion ? 0.96 : 1)
            .contentShape(Circle())
            .animation(Theme.snappy, value: configuration.isPressed)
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
/// The sweep is a Core Animation animation, so the render server draws it at the display's rate (120 Hz on ProMotion)
/// with no work on the main thread per frame.
struct ProcessingBar: View {
    let running: Bool

    var body: some View {
        Sweep(running: running, still: Theme.reduceMotion)
            .frame(height: 3)
            .accessibilityHidden(true)
    }

    private struct Sweep: NSViewRepresentable {
        let running: Bool
        let still: Bool
        func makeNSView(context: Context) -> SweepView { SweepView() }
        func updateNSView(_ view: SweepView, context: Context) { view.set(running: running, still: still) }
    }
}

final class SweepView: NSView {
    private static let period: CFTimeInterval = 1.6
    private static let share: CGFloat = 0.35
    private let track = CALayer(), sweep = CALayer()
    private var running = false, still = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(track)
        layer?.addSublayer(sweep)
    }

    required init?(coder: NSCoder) { nil }

    func set(running: Bool, still: Bool) {
        guard running != self.running || still != self.still else { return }
        self.running = running
        self.still = still
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let radius = bounds.height / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = radius
        track.frame = bounds
        track.cornerRadius = radius
        let moving = running && !still
        let width = moving ? bounds.width * Self.share : running ? bounds.width : 0
        sweep.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        sweep.cornerRadius = radius
        // The model position sits part-way along, so a still picture (a snapshot) shows the sweep mid-run.
        sweep.position = CGPoint(x: moving ? bounds.width * 0.45 : width / 2, y: bounds.midY)
        CATransaction.commit()
        colors()
        sweep.removeAnimation(forKey: "sweep")
        guard moving, bounds.width > 0 else { return }
        let animation = CABasicAnimation(keyPath: "position.x")
        animation.fromValue = -width / 2
        animation.toValue = bounds.width + width / 2
        animation.duration = Self.period
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        // In step with every other bar, wherever it appears.
        animation.beginTime = CACurrentMediaTime() - CACurrentMediaTime().truncatingRemainder(dividingBy: Self.period)
        sweep.add(animation, forKey: "sweep")
    }

    override func viewDidChangeEffectiveAppearance() { colors() }

    private func colors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Relative to the text colour, so the track shows on glass, fills and solid backgrounds alike.
            track.backgroundColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
            sweep.backgroundColor = NSColor(Theme.accent).withAlphaComponent(running ? 1 : 0.35).cgColor
            CATransaction.commit()
        }
    }
}

