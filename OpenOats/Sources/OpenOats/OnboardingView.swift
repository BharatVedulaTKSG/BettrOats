import AppKit
import AVFoundation
import OatsCapture
import OatsCore
import SwiftUI

/// Which onboarding page shows, and which way the last move went (so pages move the way you're going).
@MainActor
final class OnboardingFlow: ObservableObject {
    @Published var step = OnboardingView.Step.welcome
    @Published var forward = true
    @Published var consent = false
    /// Set as onboarding closes: the content lifts away before the window fades.
    @Published var leaving = false
}

/// Motion for onboarding, in one place. Onboarding is seen once, so it may carry a little delight; everything still
/// settles fast, exits faster than it enters, and becomes a plain cross-fade with Reduce Motion.
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Enter: critically damped, no overshoot.
    static var enter: Animation { reduced ? .easeOut(duration: 0.2) : .spring(duration: 0.5, bounce: 0) }
    /// Exit: quicker than enter, strong ease-out.
    static var exit: Animation { reduced ? .easeOut(duration: 0.15) : .timingCurve(0.23, 1, 0.32, 1, duration: 0.18) }
    /// State changes the user caused (a permission granted, the active dot moving).
    static var settle: Animation { reduced ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0) }
    /// Press feedback.
    static let press = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.12)
}

/// First-run setup, full screen on the canvas: welcome and consent, permissions, Claude, Vocabulary (optional), done.
/// Shown at launch until the recording-consent acknowledgement is stored; `OnboardingPanel` hosts it.
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, permissions, claude, vocabulary, done }

    @ObservedObject var model: SettingsModel
    @ObservedObject var flow: OnboardingFlow
    @ObservedObject private var app = AppModel.shared
    var finish: () -> Void
    @State private var shown = false

    private var step: Step { flow.step }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    page(step)
                        .id(step)
                        .transition(pageTransition)
                }
                .frame(width: 600, height: 470, alignment: .top)
                footer.padding(.top, 28)
            }
            .offset(y: -24)
            .scaleEffect(shown && !flow.leaving || Motion.reduced ? 1 : (flow.leaving ? 1.015 : 0.98))
            .opacity(shown && !flow.leaving ? 1 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.root")
        .onAppear {
            model.refreshPermissions()
            model.refreshClaude()
            app.downloadModel()
            withAnimation(Motion.enter.delay(0.08)) { shown = true }
        }
        .onChange(of: flow.leaving) {
            guard flow.leaving else { return }
            withAnimation(Motion.exit) { shown = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            withAnimation(Motion.settle) {
                model.refreshPermissions()
                model.refreshClaude()
            }
        }
    }

    /// Pages nudge the way you're going; the old one leaves faster than the new one arrives.
    private var pageTransition: AnyTransition {
        guard !Motion.reduced else { return .opacity.animation(.easeOut(duration: 0.2)) }
        let shift: CGFloat = flow.forward ? 28 : -28
        return .asymmetric(
            insertion: .modifier(active: PageState(x: shift, opacity: 0), identity: PageState(x: 0, opacity: 1))
                .animation(Motion.enter),
            removal: .modifier(active: PageState(x: -shift * 0.6, opacity: 0), identity: PageState(x: 0, opacity: 1))
                .animation(Motion.exit))
    }

    private func go(_ next: Step) {
        flow.forward = next.rawValue > step.rawValue
        withAnimation(Motion.enter) { flow.step = next }
    }

    // MARK: Pages

    @ViewBuilder private func page(_ step: Step) -> some View {
        switch step {
        case .welcome: welcome
        case .permissions: permissions
        case .claude: claude
        case .vocabulary: vocabulary
        case .done: done
        }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            DotMark(size: 128, reveal: true)
            Text("BettrOats").font(.system(size: 40, weight: .bold)).tracking(-0.8).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, Theme.s6)
                .staggered(1)
            ConsentCheck(isOn: $flow.consent)
                .padding(.top, Theme.s5)
                .staggered(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Permissions")
            Card {
                PermissionRow(index: 0, title: "Microphone", symbol: "mic.fill", detail: nil,
                              allowed: model.mic == .authorized) {
                    if model.mic == .notDetermined { model.requestMic() } else { NSWorkspace.shared.open(SettingsModel.microphoneSettings) }
                }
                RowDivider()
                PermissionRow(index: 1, title: "System Audio", symbol: "speaker.wave.2.fill",
                              detail: model.systemAudio.flatMap { $0.isEmpty ? nil : $0 },
                              allowed: model.systemAudio == "", action: model.requestSystemAudio)
                RowDivider()
                PermissionRow(index: 2, title: "Accessibility", symbol: "accessibility",
                              detail: nil, allowed: model.accessibility) {
                    TeamsWindows.requestAccess()
                    NSWorkspace.shared.open(TeamsWindows.privacySettings)
                }
                RowDivider()
                PermissionRow(index: 3, title: "Screen Recording", symbol: "rectangle.dashed.badge.record",
                              detail: nil, allowed: model.screenRecording) {
                    TeamsRing.requestAccess()
                    NSWorkspace.shared.open(TeamsRing.privacySettings)
                }
                RowDivider()
                PermissionRow(index: 4, title: "Calendars", symbol: "calendar", detail: "Optional",
                              allowed: model.calendarAllowed) {
                    if model.calendarDenied { NSWorkspace.shared.open(CalendarTitles.privacySettings) } else { model.setCalendarTitles(true) }
                }
                RowDivider()
                PermissionRow(index: 5, title: "Notifications", symbol: "bell.badge.fill",
                              detail: nil,
                              allowed: [.authorized, .provisional].contains(model.notifications), action: model.requestNotifications)
            }
            .staggered(2)
        }
    }

    private var claude: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Claude")
            Card {
                PermissionRow(index: 0, title: "Claude app", symbol: IconTile.oats,
                              detail: ClaudeConnection.hasDesktop ? nil : "Not installed",
                              allowed: model.inClaudeApp, button: "Install", busy: false, action: model.toggleClaudeApp)
                    .disabled(!ClaudeConnection.hasDesktop && !model.inClaudeApp)
                RowDivider()
                PermissionRow(index: 1, title: "Claude Code", symbol: "terminal",
                              detail: ClaudeConnection.claudeCodeCLI() == nil ? "Not installed" : nil,
                              allowed: model.inClaudeCode, button: "Install", busy: model.claudeBusy, action: model.toggleClaudeCode)
                    .disabled(model.claudeBusy || ClaudeConnection.claudeCodeCLI() == nil && !model.inClaudeCode)
            }
            .staggered(2)
        }
    }

    private var vocabulary: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Vocabulary")
            VocabularyEditor(text: $model.vocabulary).staggered(2)
            HStack(alignment: .firstTextBaseline) {
                Text("Optional").foregroundStyle(.secondary)
                Spacer()
                let count = Vocabulary(model.vocabulary.components(separatedBy: "\n")).terms.count
                Text("\(count) \(count == 1 ? "term" : "terms")")
                    .monospacedDigit().foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(count)))
                    .animation(Motion.settle, value: count)
            }
            .font(.callout).padding(.top, 12).padding(.horizontal, 6)
            .staggered(3)
        }
    }

    private var done: some View {
        VStack(spacing: 0) {
            DrawnCheck().frame(width: 76, height: 76).padding(.top, 20).padding(.bottom, 22)
            Text("You're set").font(.system(size: 38, weight: .bold)).tracking(-0.8).staggered(1)
            HStack(spacing: 8) {
                SummaryChip(symbol: "mic.fill", text: "Microphone", on: model.mic == .authorized)
                SummaryChip(symbol: "accessibility", text: "Teams", on: model.accessibility)
                SummaryChip(symbol: "calendar", text: "Calendar", on: model.calendarAllowed)
                SummaryChip(symbol: IconTile.oats, text: "Claude", on: model.inClaudeApp || model.inClaudeCode)
                let terms = Vocabulary(model.vocabulary.components(separatedBy: "\n")).terms.count
                SummaryChip(symbol: "character.book.closed.fill", text: terms == 0 ? "Vocabulary" : "\(terms) terms", on: terms > 0)
            }
            .padding(.top, 26)
            .staggered(3)
            Card {
                HStack(spacing: 14) {
                    IconTile(symbol: "folder.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Saved to").font(.body.weight(.semibold))
                        Text(model.settings.notesFolder.path(percentEncoded: false)).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 12)
                    Button("Change\u{2026}", action: model.chooseNotesFolder).buttonStyle(PillButtonStyle(filled: false))
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .frame(maxWidth: 520)
            .padding(.top, 24)
            .staggered(4)
            Label { Text("Done opens a sample Meeting.") } icon: { OatLeaves().fill(.secondary).frame(width: 13, height: 13) }
                .font(.callout).foregroundStyle(.secondary).padding(.top, 14)
                .staggered(5)
            if let status = app.modelDownload {
                Label(status, systemImage: status.hasSuffix("ready.") ? "checkmark.circle" : "arrow.down.circle")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 14)
                    .contentTransition(.opacity)
                    .staggered(5)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Footer

    /// A thin progress line, then Back and the primary button.
    private var footer: some View {
        HStack(spacing: Theme.s5) {
            GeometryReader { line in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Capsule().fill(Theme.accent).frame(width: line.size.width * CGFloat(step.rawValue + 1) / CGFloat(Step.allCases.count))
                }
            }
            .frame(height: 2)
            .animation(Motion.reduced ? nil : .easeOut(duration: 0.25), value: step)
            .accessibilityElement()
            .accessibilityLabel("Progress")
            .accessibilityValue("Step \(step.rawValue + 1) of \(Step.allCases.count)")
            HStack(spacing: Theme.s2) {
                if step != .welcome {
                    Button("Back") { go(Step(rawValue: step.rawValue - 1)!) }
                        .buttonStyle(PillButtonStyle(tint: Theme.ink, filled: false))
                        .keyboardShortcut(.cancelAction)
                }
                Group {
                    if step == .done {
                        Button("Done", action: finish)
                    } else {
                        Button("Continue") { go(Step(rawValue: step.rawValue + 1)!) }
                            .disabled(step == .welcome && !flow.consent)
                    }
                }
                .buttonStyle(PillButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .fixedSize()
            .frame(width: 180, alignment: .trailing) // the line keeps its length as Back comes and goes
        }
        .frame(width: 600)
    }

    private func header(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 36, weight: .bold)).tracking(-0.8).accessibilityAddTraits(.isHeader)
                .staggered(0)
        }
        .padding(.horizontal, 6)
        .padding(.top, 18)
        .padding(.bottom, 24)
    }
}

// MARK: - Pieces

/// The page transition's states: a short nudge and a fade.
private struct PageState: ViewModifier {
    var x: CGFloat
    var opacity: Double

    func body(content: Content) -> some View {
        content.offset(x: x).opacity(opacity)
    }
}

/// Arrives a beat after the item before it: up 8 pt and in. Non-uniform delays read as one motion
/// rather than a metronome; it never holds up a click.
private struct Staggered: ViewModifier {
    let index: Int
    @State private var shown = false
    private static let delays: [Double] = [0.04, 0.09, 0.13, 0.16, 0.19, 0.22]

    func body(content: Content) -> some View {
        content
            .opacity(shown || Motion.reduced ? 1 : 0)
            .offset(y: shown || Motion.reduced ? 0 : 8)
            .onAppear {
                withAnimation(Motion.enter.delay(Self.delays[min(index, Self.delays.count - 1)])) { shown = true }
            }
    }
}

private extension View {
    func staggered(_ index: Int) -> some View { modifier(Staggered(index: index)) }
}

/// A rounded group of rows.
private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: Theme.r3, style: .continuous))
    }
}

private struct RowDivider: View {
    var body: some View { Divider().padding(.leading, 58) }
}

private struct IconTile: View {
    /// Pass as `symbol` for the oats mark instead of an SF Symbol.
    static let oats = "oats"
    let symbol: String

    var body: some View {
        Group {
            if symbol == Self.oats { OatLeaves().fill(Theme.onFill).frame(width: 17, height: 17) } else {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.onFill)
            }
        }
            .frame(width: 30, height: 30)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A permission (or install) with its state: a button until it's allowed, then a tick. The button fades as the tick
/// arrives, so it reads as one thing changing, and the row warms for a moment to say "that worked".
private struct PermissionRow: View {
    let index: Int
    let title: String, symbol: String
    let detail: String?
    let allowed: Bool
    var button = "Allow\u{2026}"
    var busy = false
    let action: () -> Void
    @State private var flash = false

    var body: some View {
        HStack(spacing: 14) {
            IconTile(symbol: symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            ZStack(alignment: .trailing) {
                if allowed {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(Theme.accent)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                        .accessibilityLabel("Allowed")
                } else if busy {
                    ProgressView().controlSize(.small).transition(.opacity)
                } else {
                    Button(button, action: action).buttonStyle(PillButtonStyle(filled: false))
                        .transition(.opacity)
                }
            }
            .frame(minWidth: 92, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.accent.opacity(flash ? 0.08 : 0))
        .animation(Motion.settle, value: allowed)
        .animation(Motion.settle, value: busy)
        .onChange(of: allowed) {
            guard allowed, !Motion.reduced else { return }
            withAnimation(.easeOut(duration: 0.15)) { flash = true }
            withAnimation(.easeOut(duration: 0.6).delay(0.25)) { flash = false }
        }
        .staggered(index + 2)
    }
}

/// The consent line with a flat checkbox.
private struct ConsentCheck: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { withAnimation(Motion.reduced ? nil : Motion.settle) { isOn.toggle() } } label: {
            HStack(spacing: Theme.s3) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(isOn ? Theme.accent : .clear)
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(isOn ? .clear : Theme.ink3, lineWidth: 1.5))
                    if isOn {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(Theme.onFill)
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                }
                .frame(width: 18, height: 18)
                Text("I'll tell people when I record them.")
                    .font(Theme.reading).foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("onboarding.consent")
    }
}

/// Press feedback only, for custom-drawn controls.
private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(Motion.press, value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

/// The text box for the Vocabulary, with an accent focus ring.
private struct VocabularyEditor: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .focused($focused)
            .padding(12)
            .frame(height: 220)
            .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: Theme.r3, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.r3, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.line, lineWidth: focused ? 2 : 1))
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Jane Cooper\nKubernetes\nKeycloak: key cloak")
                        .foregroundStyle(.tertiary).padding(.horizontal, 17).padding(.vertical, 12).allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.15), value: focused)
            .onAppear { focused = true }
    }
}

/// A tick that draws itself on, in an accent disc.
private struct DrawnCheck: View {
    @State private var drawn = false

    var body: some View {
        ZStack {
            Circle().fill(Theme.accent)
                .scaleEffect(drawn || Motion.reduced ? 1 : 0.85)
                .opacity(drawn || Motion.reduced ? 1 : 0)
            CheckShape()
                .trim(from: 0, to: drawn || Motion.reduced ? 1 : 0)
                .stroke(Theme.onFill, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                .padding(22)
        }
        .onAppear {
            withAnimation(Motion.enter.delay(0.05)) { drawn = true }
        }
        .animation(Motion.reduced ? .easeOut(duration: 0.2) : .timingCurve(0.65, 0, 0.35, 1, duration: 0.45).delay(0.2), value: drawn)
        .accessibilityHidden(true)
    }
}

private struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + rect.width * 0.08, y: rect.minY + rect.height * 0.55))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.38, y: rect.minY + rect.height * 0.82))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.92, y: rect.minY + rect.height * 0.22))
        return p
    }
}

/// What's set up, at a glance on the last page.
private struct SummaryChip: View {
    let symbol: String, text: String, on: Bool

    var body: some View {
        Label {
            Text(text)
        } icon: {
            if !on && symbol == IconTile.oats { OatLeaves().fill(.secondary).frame(width: 13, height: 13) } else {
                Image(systemName: on ? "checkmark" : symbol)
            }
        }
            .font(.callout.weight(.medium))
            .foregroundStyle(on ? Theme.accent : Theme.ink3)
            .padding(.horizontal, 12).frame(height: 30)
            .background((on ? Theme.accent : Theme.ink).opacity(on ? 0.12 : 0.05), in: Capsule())
    }
}

// MARK: - Window

/// Hosts onboarding in a borderless window over the whole screen.
@MainActor
final class OnboardingPanel {
    static let shared = OnboardingPanel()
    let flow = OnboardingFlow()
    private(set) var window: NSWindow?

    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    /// Settings → General → Welcome tour: from the first page again, consent already given.
    func replay() {
        flow.step = .welcome
        flow.forward = true
        flow.consent = AppModel.shared.onboarded
        show()
    }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        guard let screen = NSScreen.main else { return }
        flow.leaving = false
        let window = KeyWindow(contentRect: screen.frame, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.title = "Welcome to BettrOats"
        window.contentView = NSHostingView(rootView: OnboardingView(model: .shared, flow: flow) { [weak self] in self?.finish() })
        window.alphaValue = 0
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // The window fades in under the content, which then settles in.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduced ? 0.15 : 0.4
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            window.animator().alphaValue = 1
        }
    }

    func finish() {
        let first = !AppModel.shared.onboarded
        AppModel.shared.onboarded = true
        if first { openSample() }
        guard let window else { return }
        flow.leaving = true // content lifts away first
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            window.animator().alphaValue = 0
        }) {
            Task { @MainActor in
                window.orderOut(nil)
                self.window = nil
            }
        }
    }
}

extension OnboardingPanel {
    static let sampleShownKey = "v2.sampleMeetingShown"

    /// The first time onboarding ends: a sample Meeting in the window (once ever, and only with no Meetings yet).
    func openSample() {
        let app = AppModel.shared
        guard app.settings.defaults.object(forKey: Self.sampleShownKey) == nil, app.store.list().isEmpty else { return }
        app.settings.defaults.set(Date(), forKey: Self.sampleShownKey)
        guard let folder = try? SampleMeeting.install(in: app.store, notesFolder: app.settings.load().notesFolder) else { return }
        app.selection = folder.id
        AppActions.openMainWindow()
    }
}
