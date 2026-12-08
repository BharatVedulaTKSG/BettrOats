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
    /// Set as onboarding closes: the content lifts away before the blur fades.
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
    /// The one playful moment: the oat leaves growing.
    static var grow: Animation { reduced ? .easeOut(duration: 0.2) : .spring(duration: 0.6, bounce: 0.22) }
    /// Press feedback.
    static let press = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.12)
}

/// First-run setup over a blurred screen: welcome and consent, permissions, Claude, Vocabulary (optional), done.
/// Shown at launch until the recording-consent acknowledgement is stored; `OnboardingPanel` hosts it.
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, permissions, claude, vocabulary, done }

    @ObservedObject var model: SettingsModel
    @ObservedObject var flow: OnboardingFlow
    @ObservedObject private var app = AppModel.shared
    var finish: () -> Void
    @State private var shown = false
    @State private var stripShown = false
    @StateObject private var call = DemoCall()
    @Namespace private var dots

    private var step: Step { flow.step }

    var body: some View {
        ZStack {
            // Soft green light drifting behind a colourless blur, like Apple Music's backdrop.
            DriftingBlobs().opacity(shown && !flow.leaving ? 1 : 0)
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
            // The whole sheet arrives as a material: out of a slight blur and scale, never from nothing.
            .scaleEffect(shown && !flow.leaving ? 1 : (flow.leaving ? 1.015 : 0.98))
            .blur(radius: shown && !flow.leaving ? 0 : 10)
            .opacity(shown && !flow.leaving ? 1 : 0)
            // The demo call: who's speaking at the top, the live subtitles at the bottom, as BettrOats shows them.
            CallStrip(call: call)
                .opacity(stripShown && !flow.leaving ? 1 : 0)
                .offset(y: stripShown || Motion.reduced ? 0 : -6)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, Self.insets.top + 18)
            SubtitleView(session: .shared, settings: model, sample: call.lines, styleOverride: demoStyle)
                .frame(width: 780, height: 230)
                .opacity(flow.leaving ? 0 : 1)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, Self.insets.bottom + 28)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.root")
        .onAppear {
            model.refreshPermissions()
            model.refreshClaude()
            app.downloadModel()
            withAnimation(Motion.enter.delay(0.08)) { shown = true }
            withAnimation(.easeOut(duration: 0.4).delay(0.35)) { stripShown = true }
            call.play(DemoCall.script(for: step, term: firstTerm))
        }
        .onChange(of: flow.step) { call.play(DemoCall.script(for: flow.step, term: firstTerm)) }
        .onChange(of: flow.leaving) {
            guard flow.leaving else { return }
            call.stop()
            withAnimation(Motion.exit) { shown = false }
        }
        .onDisappear { call.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            withAnimation(Motion.settle) {
                model.refreshPermissions()
                model.refreshClaude()
            }
        }
    }

    /// The menu bar above and the Dock below, which stay over the onboarding window; the demo keeps clear of both.
    static var insets: (top: CGFloat, bottom: CGFloat) {
        guard let screen = NSScreen.main else { return (37, 0) }
        return (screen.frame.maxY - screen.visibleFrame.maxY, screen.visibleFrame.minY - screen.frame.minY)
    }

    /// Your subtitle look, on no background: just the text and its shadow, as over a real screen.
    private var demoStyle: SubtitleStyle {
        var style = model.settings.subtitleStyle
        style.backgroundOpacity = 0
        style.position = .bottom
        style.lines = max(2, min(style.lines, 3))
        return style
    }

    /// The first Vocabulary term, so the demo asks about one of yours.
    private var firstTerm: String? {
        Vocabulary(model.vocabulary.components(separatedBy: "\n")).terms.first?.text
    }

    /// Pages nudge the way you're going, through a light blur; the old one leaves faster than the new one arrives.
    private var pageTransition: AnyTransition {
        guard !Motion.reduced else { return .opacity.animation(.easeOut(duration: 0.2)) }
        let shift: CGFloat = flow.forward ? 28 : -28
        return .asymmetric(
            insertion: .modifier(active: PageState(x: shift, blur: 6, opacity: 0), identity: PageState(x: 0, blur: 0, opacity: 1))
                .animation(Motion.enter),
            removal: .modifier(active: PageState(x: -shift * 0.6, blur: 6, opacity: 0), identity: PageState(x: 0, blur: 0, opacity: 1))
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
            GrowingMark(size: 116).staggered(0)
                .padding(.top, 24).padding(.bottom, 30)
            Text("BettrOats").font(.system(size: 46, weight: .bold)).tracking(-1.1).accessibilityAddTraits(.isHeader)
                .staggered(1)
            Text("Built on OpenOats").font(.callout).foregroundStyle(.tertiary).padding(.top, 6)
                .staggered(2)
            ConsentCheck(isOn: $flow.consent)
                .padding(.top, 48)
                .staggered(4)
        }
        .frame(maxWidth: .infinity)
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
                PermissionRow(index: 4, title: "Calendars", symbol: "calendar", detail: "Optional · Up next and meeting reminders",
                              allowed: model.calendarAllowed) {
                    if model.calendarDenied { NSWorkspace.shared.open(CalendarTitles.privacySettings) } else { model.setCalendarTitles(true) }
                }
                RowDivider()
                PermissionRow(index: 5, title: "Notifications", symbol: "bell.badge.fill",
                              detail: model.notifications == .denied ? "Off · you won't hear when a Meeting is ready" : nil,
                              allowed: [.authorized, .provisional].contains(model.notifications), action: model.requestNotifications)
            }
            .staggered(2)
        }
    }

    private var claude: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Claude")
            Card {
                PermissionRow(index: 0, title: "Claude app", symbol: "sparkle",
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
                SummaryChip(symbol: "sparkle", text: "Claude", on: model.inClaudeApp || model.inClaudeCode)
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
                    Button("Change\u{2026}", action: model.chooseNotesFolder).buttonStyle(PillStyle(prominent: false))
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .frame(maxWidth: 520)
            .padding(.top, 24)
            .staggered(4)
            Label("Done opens a sample Meeting to look around. Move it to the Trash whenever you like.", systemImage: "sparkles.rectangle.stack")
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

    /// Back, progress and the primary button, laid out so nothing shifts when Back appears.
    private var footer: some View {
        ZStack {
            HStack(spacing: 8) {
                ForEach(Step.allCases, id: \.self) { s in
                    ZStack {
                        Circle().fill(Color.primary.opacity(0.18)).frame(width: 7, height: 7)
                        if s == step {
                            Capsule().fill(OatMark.sageBottom).frame(width: 22, height: 7)
                                .matchedGeometryEffect(id: "active", in: dots)
                        }
                    }
                    .frame(width: s == step ? 22 : 7, height: 7)
                }
            }
            .animation(Motion.settle, value: step)
            .accessibilityElement()
            .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")
            HStack {
                Button("Back") { go(Step(rawValue: step.rawValue - 1)!) }
                    .buttonStyle(PillStyle(prominent: false))
                    .keyboardShortcut(.cancelAction)
                    .opacity(step == .welcome ? 0 : 1)
                    .disabled(step == .welcome)
                    .animation(Motion.settle, value: step == .welcome)
                Spacer()
                Group {
                    if step == .done {
                        Button("Done", action: finish)
                    } else {
                        Button(step == .claude || step == .vocabulary ? "Next" : "Continue") { go(Step(rawValue: step.rawValue + 1)!) }
                            .disabled(step == .welcome && !flow.consent)
                    }
                }
                .buttonStyle(PillStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
            }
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

/// The page transition's states: a short nudge, a light blur and a fade.
private struct PageState: ViewModifier {
    var x: CGFloat
    var blur: CGFloat
    var opacity: Double

    func body(content: Content) -> some View {
        content.offset(x: x).blur(radius: blur).opacity(opacity)
    }
}

/// Arrives a beat after the item before it: up 8 pt out of a light blur. Non-uniform delays read as one motion
/// rather than a metronome; it never holds up a click.
private struct Staggered: ViewModifier {
    let index: Int
    @State private var shown = false
    private static let delays: [Double] = [0.04, 0.09, 0.13, 0.16, 0.19, 0.22]

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || Motion.reduced ? 0 : 8)
            .blur(radius: shown || Motion.reduced ? 0 : 3)
            .onAppear {
                withAnimation(Motion.enter.delay(Self.delays[min(index, Self.delays.count - 1)])) { shown = true }
            }
    }
}

private extension View {
    func staggered(_ index: Int) -> some View { modifier(Staggered(index: index)) }
}

/// Buttons that answer a press at once: scale to 0.97 on press, back on release.
struct PillStyle: ButtonStyle {
    var prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, prominent: prominent)
    }

    private struct PillBody: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false

        var body: some View {
            configuration.label
                .font(.body.weight(.semibold))
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, prominent ? 22 : 16).frame(height: 36)
                .background {
                    Capsule().fill(prominent ? AnyShapeStyle(OatMark.sageBottom.gradient) : AnyShapeStyle(.background.opacity(hover ? 0.85 : 0.6)))
                        .overlay(Capsule().strokeBorder(.white.opacity(prominent ? 0.18 : 0.5), lineWidth: 1))
                        .brightness(prominent && hover ? 0.04 : 0)
                }
                .shadow(color: .black.opacity(prominent && enabled ? 0.16 : 0), radius: 8, y: 3)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .opacity(enabled ? 1 : 0.4)
                .animation(Motion.press, value: configuration.isPressed)
                .animation(.easeOut(duration: 0.15), value: hover)
                .animation(Motion.settle, value: enabled)
                .onHover { hover = $0 }
                .contentShape(Capsule())
        }
    }
}

/// A rounded group on a solid-enough layer, so text stays legible over the blur.
private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(.background.opacity(0.62), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.5), lineWidth: 1))
            .shadow(color: .black.opacity(0.06), radius: 14, y: 6)
    }
}

private struct RowDivider: View {
    var body: some View { Divider().padding(.leading, 58) }
}

private struct IconTile: View {
    let symbol: String
    var granted = false

    var body: some View {
        Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background((granted ? Color.green : OatMark.sageBottom).gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A permission (or install) with its state: a button until it's allowed, then a tick. The button blurs away as
/// the tick arrives, so it reads as one thing changing, and the row warms for a moment to say "that worked".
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
            IconTile(symbol: symbol, granted: allowed)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            ZStack(alignment: .trailing) {
                if allowed {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(.green)
                        .transition(.scale(scale: 0.85).combined(with: .opacity).combined(with: .modifier(
                            active: BlurState(radius: 4), identity: BlurState(radius: 0))))
                        .accessibilityLabel("Allowed")
                } else if busy {
                    ProgressView().controlSize(.small).transition(.opacity)
                } else {
                    Button(button, action: action).buttonStyle(PillStyle(prominent: false))
                        .transition(.opacity.combined(with: .modifier(active: BlurState(radius: 4), identity: BlurState(radius: 0))))
                }
            }
            .frame(minWidth: 92, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Color.green.opacity(flash ? 0.08 : 0))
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

private struct BlurState: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View { content.blur(radius: radius) }
}

/// The consent checkbox as a soft pill that fills with sage once ticked.
private struct ConsentCheck: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { withAnimation(Motion.settle) { isOn.toggle() } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isOn ? Color.clear : Color.primary.opacity(0.35), lineWidth: 1.5)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isOn ? OatMark.sageBottom : .clear))
                    if isOn {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                }
                .frame(width: 20, height: 20)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                Text("I'll tell people when I record them.")
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .frame(maxWidth: 440)
            .background(.background.opacity(isOn ? 0.7 : 0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isOn ? OatMark.sageBottom.opacity(0.6) : .white.opacity(0.5), lineWidth: 1))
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

/// The text box for the Vocabulary, with a sage focus ring.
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
            .background(.background.opacity(0.62), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(focused ? OatMark.sageBottom : .white.opacity(0.5), lineWidth: focused ? 2 : 1))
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

/// The mark, whose three leaves grow from their stems one after another, the top one last.
private struct GrowingMark: View {
    let size: CGFloat
    @State private var grown = false

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(LinearGradient(colors: [OatMark.sageTop, OatMark.sageBottom], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 1))
            .overlay {
                ZStack {
                    ForEach([1, 2, 0], id: \.self) { i in
                        let leaf = OatLeaves.leaves[i]
                        OatLeaf(index: i).fill(.white)
                            .scaleEffect(grown || Motion.reduced ? 1 : 0.35, anchor: UnitPoint(x: leaf.0, y: leaf.1))
                            .opacity(grown ? 1 : 0)
                            .animation(Motion.grow.delay(0.3 + (i == 0 ? 0.16 : i == 1 ? 0 : 0.06)), value: grown)
                    }
                }
                .frame(width: size * 0.586, height: size * 0.586).offset(y: -size * 0.01)
            }
            .shadow(color: OatMark.sageBottom.opacity(0.35), radius: size * 0.12, y: size * 0.06)
            .frame(width: size, height: size)
            .onAppear { grown = true }
            .accessibilityHidden(true)
    }
}

/// One leaf of `OatLeaves`.
private struct OatLeaf: Shape {
    let index: Int
    func path(in rect: CGRect) -> Path {
        Path(OatLeaves.cgPath(in: rect, only: index))
    }
}

/// A tick that draws itself on, in a sage ring.
private struct DrawnCheck: View {
    @State private var drawn = false

    var body: some View {
        ZStack {
            Circle().fill(OatMark.sageBottom.gradient)
                .scaleEffect(drawn || Motion.reduced ? 1 : 0.85)
                .opacity(drawn ? 1 : 0)
                .shadow(color: OatMark.sageBottom.opacity(0.4), radius: 16, y: 8)
            CheckShape()
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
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
        Label(text, systemImage: on ? "checkmark" : symbol)
            .font(.callout.weight(.medium))
            .foregroundStyle(on ? OatMark.sageBottom : .secondary)
            .padding(.horizontal, 12).frame(height: 30)
            .background(.background.opacity(on ? 0.75 : 0.4), in: Capsule())
            .overlay(Capsule().strokeBorder(on ? OatMark.sageBottom.opacity(0.4) : .white.opacity(0.4), lineWidth: 1))
    }
}

// MARK: - Window

/// Hosts onboarding in a borderless window over the whole screen, which blurs everything behind it.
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
        let blur = NSVisualEffectView(frame: NSRect(origin: .zero, size: screen.frame.size))
        blur.material = .fullScreenUI
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.autoresizingMask = [.width, .height]
        let host = NSHostingView(rootView: OnboardingView(model: .shared, flow: flow) { [weak self] in self?.finish() })
        host.frame = blur.bounds
        host.autoresizingMask = [.width, .height]
        blur.addSubview(host)
        window.contentView = blur
        window.alphaValue = 0
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // The blur fades in under the content, which then settles out of its own blur.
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

/// Soft green light drifting slowly behind the blur, like Apple Music's backdrop: a few large radial glows on long,
/// unrelated periods (half a minute or so), so the movement never reads as a loop. Still with Reduce Motion.
private struct DriftingBlobs: View {
    private struct Blob {
        let color: Color, size: CGFloat
        let x: (Double) -> Double, y: (Double) -> Double
    }

    private static let blobs: [Blob] = [
        Blob(color: Color(red: 0.62, green: 0.76, blue: 0.56), size: 0.62,
             x: { 0.22 + 0.13 * sin($0 / 4.7) }, y: { 0.28 + 0.12 * cos($0 / 5.9) }),
        Blob(color: Color(red: 0.40, green: 0.56, blue: 0.42), size: 0.56,
             x: { 0.78 + 0.11 * cos($0 / 5.3 + 1) }, y: { 0.72 + 0.13 * sin($0 / 4.1) }),
        Blob(color: Color(red: 0.72, green: 0.84, blue: 0.62), size: 0.46,
             x: { 0.62 + 0.16 * sin($0 / 6.1 + 2) }, y: { 0.22 + 0.10 * sin($0 / 4.9 + 1) }),
        Blob(color: Color(red: 0.30, green: 0.46, blue: 0.36), size: 0.42,
             x: { 0.30 + 0.12 * cos($0 / 5.7 + 3) }, y: { 0.80 + 0.09 * cos($0 / 6.7) }),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: Motion.reduced)) { context in
            let t = Motion.reduced ? 0 : context.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                let side = max(geo.size.width, geo.size.height)
                ZStack {
                    ForEach(Self.blobs.indices, id: \.self) { i in
                        let blob = Self.blobs[i]
                        let size = side * blob.size * (1 + 0.06 * sin(t / (3.7 + Double(i))))
                        Circle()
                            .fill(RadialGradient(colors: [blob.color.opacity(0.5), blob.color.opacity(0)], center: .center,
                                                 startRadius: 0, endRadius: size / 2))
                            .frame(width: size, height: size)
                            .position(x: geo.size.width * blob.x(t), y: geo.size.height * blob.y(t))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
