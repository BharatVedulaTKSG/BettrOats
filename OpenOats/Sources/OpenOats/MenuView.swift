import AppKit
import OatsCore
import SwiftUI

/// The menu bar panel, in the style of Control Center: a recording module (a big round Record button, or the timer,
/// title, meters and Stop), toggle tiles for the live transcript and call detection, the Processing queue, and a row of
/// glass buttons. On macOS 26 and later the tiles are Liquid Glass over the panel's own material.
struct MenuView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var settings = SettingsModel.shared
    @ObservedObject private var live = LiveSession.shared
    @Environment(\.dismiss) private var dismiss
    /// The panel is key exactly while it is open (it closes when it loses focus); `onDisappear` doesn't fire on close.
    /// The meters, timer and Processing sweep only run while it is.
    @Environment(\.controlActiveState) private var active
    private var visible: Bool { active == .key }

    var body: some View {
        GlassGroup {
            VStack(spacing: 10) {
                Group {
                    if let recorder = model.recorder, let startedAt = model.startedAt {
                        recording(recorder, since: startedAt).transition(Theme.rise)
                    } else {
                        idle.transition(Theme.rise)
                    }
                }
                if let free = model.lowDiskSpace { lowDisk(free).transition(Theme.rise) }
                HStack(spacing: 10) {
                    ToggleTile(title: "Live Transcript", icon: "captions.bubble.fill",
                               detail: live.paused ? "Paused" : settings.settings.liveTranscript
                                   ? (settings.settings.liveDisplay == .subtitles ? "Subtitles" : settings.settings.liveDisplay == .notch ? "Notch" : "Window") : "Off",
                               isOn: $settings.settings.liveTranscript)
                        .accessibilityIdentifier("menu.liveTranscript")
                    ToggleTile(title: "Ask to Record", icon: "phone.badge.waveform.fill",
                               detail: settings.settings.askToRecordCalls ? "When a call starts" : "Off",
                               isOn: $settings.settings.askToRecordCalls)
                        .accessibilityIdentifier("menu.askToRecordCalls")
                }
                if !model.queue.isEmpty { queue.transition(Theme.rise) }
                footer
            }
            .padding(12)
        }
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        // The panel's window keeps the height it first had: after a recording (taller) the idle panel floated in
        // the middle of it, cut off top and bottom. Fit it to the content after every change, top edge kept.
        .background(FitWindowToContent())
        .animation(Theme.gentle, value: model.recorder == nil)
        .animation(Theme.gentle, value: model.queue.map(\.id))
        .animation(Theme.gentle, value: model.lowDiskSpace == nil)
        .animation(Theme.gentle, value: model.recordingTitle)
    }

    // MARK: Recording module

    private var recordLabel: String { model.calls.last.map { "Record \($0.name) Call" } ?? "Start Recording" }

    private var idle: some View {
        Button {
            dismiss()
            // A Call on: record it, so the recording stops with the Call.
            if let call = model.calls.last { model.record(call) } else { model.start() }
        } label: {
            HStack(spacing: 14) {
                RecordGlyph(recording: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(recordLabel).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
                    Text(model.calls.last.map { "\($0.name) is on a call" }
                        ?? (model.queue.isEmpty ? "Ready when you are" : "Processing in the background"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let key = Hotkey.saved?.label { Text(key).font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary) }
            }
            .padding(14)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(TileButtonStyle())
        .glassTile(radius: 22, interactive: true)
        .accessibilityLabel(recordLabel)
        .accessibilityHint(Hotkey.saved.map { "Shortcut \($0.label)" } ?? "")
    }

    private func recording(_ recorder: Recorder, since startedAt: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        PulsingDot(running: visible)
                        Text("Recording").font(.system(size: 11, weight: .semibold)).textCase(.uppercase).tracking(0.5)
                            .foregroundStyle(Theme.recording)
                    }
                    Text(model.recordingTitle ?? model.calls.last.map { "\($0.name) call" } ?? "Untitled meeting")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 0)
                // A live timer only while the panel shows; a hidden one would keep redrawing.
                Group {
                    if visible { Text(startedAt, style: .timer) } else {
                        Text(Duration.seconds(Date().timeIntervalSince(startedAt)).formatted(.time(pattern: .minuteSecond)))
                    }
                }
                .font(.system(size: 30, weight: .semibold).monospacedDigit()).foregroundStyle(.primary)
                .accessibilityLabel("Elapsed time")
            }
            HStack(spacing: 12) {
                VStack(spacing: 8) {
                    LevelMeter(label: "You", speaker: "You", running: visible) { recorder.levels[.mic] ?? 0 }
                    LevelMeter(label: "Them", speaker: "Them", running: visible) { recorder.levels[.system] ?? 0 }
                }
                Button {
                    dismiss()
                    model.stop()
                } label: { RecordGlyph(recording: true) }
                    .buttonStyle(TileButtonStyle())
                    .accessibilityLabel("Stop Recording")
                    .accessibilityHint(Hotkey.saved.map { "Shortcut \($0.label)" } ?? "")
                    .help("Stop Recording")
            }
        }
        .padding(14)
        .glassTile(radius: 22)
    }

    private func lowDisk(_ free: Int64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.attention)
            VStack(alignment: .leading, spacing: 2) {
                Text("Low disk space").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.attention)
                Text("\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free. Recording stops below 200 MB.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .accessibilityElement(children: .combine)
        .glassTile(radius: 18, tint: Theme.attention.opacity(0.25))
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Processing").font(.system(size: 11, weight: .semibold)).textCase(.uppercase).tracking(0.5)
                .foregroundStyle(.secondary)
            ForEach(model.queue, id: \.id) { meeting in
                let active = meeting.id == model.processingID
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: Theme.s2) {
                        Text(meeting.label).font(.system(size: 13)).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Theme.s2)
                        Text(active ? "Processing" : "Waiting").font(.system(size: 12))
                            .foregroundStyle(active ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                    }
                    if active { ProcessingBar(running: visible) }
                }
                .accessibilityElement(children: .combine)
                .transition(Theme.rise)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassTile(radius: 18)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if live.running || live.paused {
                FooterButton(title: "Transcript", icon: "macwindow.on.rectangle", key: "l") { act { AppActions.openLiveWindow() } }
            }
            FooterButton(title: "Meetings", icon: "list.bullet.rectangle", key: "o") { act { AppActions.openMainWindow() } }
            FooterButton(title: "Settings", icon: "gearshape", key: ",") { act { AppActions.openSettings() } }
            if Updater.enabled { FooterButton(title: "Update", icon: "arrow.down.circle") { act { Updater.shared.check() } } }
            FooterButton(title: "Quit", icon: "power", key: "q") { NSApp.terminate(nil) }
        }
    }

    private func act(_ action: () -> Void) {
        dismiss()
        action()
    }
}

/// A Control Center toggle tile: an icon in a circle that fills with the accent when on, a title and a state line.
/// The whole tile toggles.
private struct ToggleTile: View {
    let title: String
    let icon: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.quaternary))
                    Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                }
                .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(TileButtonStyle())
        .glassTile(radius: 18, interactive: true)
        .animation(Theme.snappy, value: isOn)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On, \(detail)" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A small glass button: an icon over a label, with its keyboard shortcut.
private struct FooterButton: View {
    let title: String
    let icon: String
    var key: KeyEquivalent?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium))
                Text(title).font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(TileButtonStyle())
        .glassTile(radius: 14, interactive: true)
        .keyboardShortcut(key.map { KeyboardShortcut($0) })
        .help(key.map { "\(title) (⌘\(String($0.character).uppercased()))" } ?? title)
    }
}

/// The round Record / Stop button: a red dot on white to record, a white square on red to stop.
private struct RecordGlyph: View {
    let recording: Bool

    var body: some View {
        ZStack {
            Circle().fill(recording ? AnyShapeStyle(Theme.recording) : AnyShapeStyle(.white))
                .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            RoundedRectangle(cornerRadius: recording ? 4 : 12, style: .continuous)
                .fill(recording ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.recording))
                .frame(width: recording ? 16 : 24, height: recording ? 16 : 24)
        }
        .frame(width: 46, height: 46)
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
            .scaleEffect(configuration.isPressed && !Theme.reduceMotion ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(Theme.snappy, value: configuration.isPressed)
    }
}

/// Groups glass tiles so they blend as one surface (macOS 26+); a plain container before.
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

private struct GlassGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 10) { content }
        } else {
            content
        }
    }
}

extension View {
    /// A Liquid Glass tile on macOS 26 and later; a material card before.
    @ViewBuilder func glassTile(radius: CGFloat, tint: Color? = nil, interactive: Bool = false) -> some View {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            // Reduce Transparency: a solid tile with a defined edge.
            background(Theme.raised, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.line))
        } else if #available(macOS 26.0, *) {
            let glass: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
            glassEffect(interactive ? glass.interactive() : glass, in: .rect(cornerRadius: radius, style: .continuous))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.08)))
        }
    }
}

/// One track's level as 24 segments, the last three amber. Core Animation layers moved by a 15 Hz timer that runs
/// only while the window is on screen, so a closed panel costs nothing and an open one stays cheap.
struct LevelMeter: View {
    let label: String
    let speaker: String
    let running: Bool
    let level: () -> Float

    var body: some View {
        HStack(spacing: Theme.s3) {
            Text(label).font(Theme.meta).foregroundStyle(Theme.ink2).frame(width: 78, alignment: .leading)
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
            track.fillColor = NSColor(Theme.raised).cgColor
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

