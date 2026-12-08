import AppKit
import Combine
import OatsCore
import SwiftUI

/// "Record this meeting?" as a small glass panel at the top right that never takes focus: a minute before a calendar
/// event with a call link, and when the call detector (`CallWatcher`) sees a call start. Record, Not now, or stop
/// asking for that app. A calendar prompt has a solid edge; one for a call that just started (ad hoc) a dashed one.
/// It goes away by itself once a recording starts or the call ends.
@MainActor
final class CallStartPrompt {
    static let shared = CallStartPrompt()

    enum Kind: Equatable {
        case calendar(CalendarEvent)
        case call(CallApp)

        var mutedApp: CallApp? {
            switch self {
            case let .call(app): app
            case let .calendar(event): event.callLink.flatMap(CalendarEvent.callAppID).flatMap(CallApp.named)
            }
        }
    }

    private(set) var kind: Kind?
    private var panel: NSPanel?
    private var timer: Timer?
    private var watching: AnyCancellable?
    /// Calendar events already asked about (this launch).
    private var prompted: Set<String> = []

    private var app: AppModel { .shared }

    /// Checks the calendar every 20 s for an event starting within a minute. Needs calendar access; asks nothing.
    func watchCalendar() {
        guard timer == nil, Bundle.main.bundleIdentifier != nil, Snapshots.folder == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in MainActor.assumeIsolated { CallStartPrompt.shared.checkCalendar() } }
        follow()
    }

    private func follow() {
        guard watching == nil else { return }
        watching = app.objectWillChange.sink { _ in DispatchQueue.main.async { MainActor.assumeIsolated { CallStartPrompt.shared.followApp() } } }
    }

    private func checkCalendar() {
        let settings = app.settings.load()
        guard settings.askToRecordCalls, app.recorder == nil, kind == nil, CalendarTitles.allowed else { return }
        let now = Date()
        let due = CalendarEvent.dueForPrompt(CalendarTitles.events(from: now - 3600, to: now + 120), now: now,
                                             prompted: prompted, mutedApps: settings.ignoredCallApps)
        guard let event = due.first else { return }
        prompted.insert(event.id)
        show(.calendar(event))
    }

    /// A call started (from `AppModel`'s call events). Replaces a calendar prompt for the same meeting.
    func ask(_ call: CallApp) {
        if case .calendar = kind { return } // already asking about this meeting, with its name
        show(.call(call))
    }

    /// Closes the prompt when what it asks about is settled: a recording started, the call ended, the event is well under way.
    private func followApp() {
        guard let kind else { return }
        switch kind {
        case _ where app.recorder != nil: dismiss()
        case let .call(call) where !app.calls.contains(call): dismiss()
        case let .calendar(event) where Date() > event.start + 300: dismiss()
        default: break
        }
    }

    func show(_ kind: Kind) {
        follow()
        self.kind = kind
        let card = CallPromptCard(kind: kind, record: { [weak self] in self?.record() }, later: { [weak self] in self?.dismiss() },
                                  mute: kind.mutedApp.map { app in { [weak self] in self?.mute(app) } })
        let host = NSHostingView(rootView: card)
        let size = host.fittingSize
        let panel = self.panel ?? Self.makePanel()
        panel.contentView = host
        panel.setContentSize(size)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(CGPoint(x: frame.maxX - size.width - 16, y: frame.maxY - size.height - 12))
        }
        self.panel = panel
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Theme.reduceMotion ? 0.12 : 0.25
            panel.animator().alphaValue = 1
        }
    }

    func dismiss() {
        kind = nil
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }) { Task { @MainActor in if self.kind == nil { panel.orderOut(nil) } } }
    }

    private func record() {
        guard let kind else { return }
        dismiss()
        switch kind {
        case let .call(call): app.record(call)
        case let .calendar(event):
            app.start()
            if app.recorder != nil { app.recordingEventID = event.id }
        }
    }

    private func mute(_ callApp: CallApp) {
        dismiss()
        app.ignore(callApp)
    }

    /// Floats over everything, on every Space and over full-screen apps, and never becomes key or active.
    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 360, height: 120),
                            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.title = "Record this meeting?"
        return panel
    }
}

/// The prompt itself. Calendar: the event's name and start, a solid edge. Ad hoc: the app on a call, a dashed edge.
struct CallPromptCard: View {
    let kind: CallStartPrompt.Kind
    let record: () -> Void
    let later: () -> Void
    let mute: (() -> Void)?

    private var calendar: Bool { if case .calendar = kind { true } else { false } }

    private var title: String {
        switch kind {
        case let .calendar(event): event.title
        case let .call(app): "\(app.name) call"
        }
    }

    private var subtitle: String {
        switch kind {
        case let .calendar(event):
            let minutes = Int((event.start.timeIntervalSinceNow / 60).rounded())
            return minutes > 0 ? "Starts in \(minutes) min · record it?" : "Starting now · record it?"
        case .call:
            return "A call just started · record it?"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            HStack(alignment: .top, spacing: Theme.s3) {
                Image(systemName: calendar ? "calendar" : "waveform")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(calendar ? Theme.onFill : Theme.accent)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(calendar ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.accent.opacity(0.14))))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.uiStrong).foregroundStyle(Theme.ink).lineLimit(1)
                    Text(subtitle).font(Theme.meta).foregroundStyle(Theme.ink2).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(action: later) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(QuietButtonStyle(square: true)).foregroundStyle(Theme.ink3)
                    .help("Not now").accessibilityLabel("Not now")
            }
            HStack(spacing: Theme.s2) {
                Button(action: record) { Label("Record", systemImage: "record.circle") }
                    .buttonStyle(PillButtonStyle(tint: Theme.recording))
                Button("Not now", action: later).buttonStyle(PillButtonStyle(tint: Theme.ink2, filled: false))
                Spacer(minLength: 0)
                if let mute, let app = kind.mutedApp {
                    Menu {
                        Button("Don't ask for \(app.name)", action: mute)
                    } label: { Image(systemName: "bell.slash") }
                    .menuStyle(.button).buttonStyle(QuietButtonStyle(square: true)).menuIndicator(.hidden).fixedSize()
                    .foregroundStyle(Theme.ink3)
                    .help("Don't ask for \(app.name) again (Settings → General turns it back on)")
                    .accessibilityLabel("Don't ask for \(app.name)")
                }
            }
        }
        .padding(Theme.s4)
        .frame(width: 340)
        .glassTile(radius: Theme.r3 + 4)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.r3 + 4, style: .continuous)
                .strokeBorder(calendar ? Theme.accent.opacity(0.7) : Theme.ink3.opacity(0.8),
                              style: StrokeStyle(lineWidth: 1.5, dash: calendar ? [] : [5, 4]))
        )
        .padding(Theme.s2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(calendar ? "Record \(title)?" : "Record this \(title)?")
        .accessibilityIdentifier(calendar ? "prompt.calendar" : "prompt.call")
    }
}
