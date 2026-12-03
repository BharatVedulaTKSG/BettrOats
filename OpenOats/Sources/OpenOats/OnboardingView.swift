import AppKit
import AVFoundation
import OatsCapture
import OatsCore
import SwiftUI

/// First-run setup over a blurred screen: welcome and consent, permissions, Claude, Vocabulary (optional), done.
/// Shown at launch until the recording-consent acknowledgement is stored; `OnboardingPanel` hosts it.
/// Which onboarding page shows, and which way the last move went (so pages slide the way you're going).
@MainActor
final class OnboardingFlow: ObservableObject {
    @Published var step = OnboardingView.Step.welcome
    @Published var forward = true
    @Published var consent = false
}

struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, permissions, claude, vocabulary, done }

    @ObservedObject var model: SettingsModel
    @ObservedObject var flow: OnboardingFlow
    @ObservedObject private var app = AppModel.shared
    var finish: () -> Void
    private var step: Step { flow.step }
    private var forward: Bool { flow.forward }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Critically damped: settles without bounce (Apple's default for UI that wasn't flung).
    private var settle: Animation { reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 1) }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 40)
            ZStack {
                page(step)
                    .id(step)
                    .transition(transition)
            }
            .frame(width: 560, height: 500, alignment: .top)
            .clipped()
            footer
            Spacer(minLength: 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.root")
        .onAppear {
            model.refreshPermissions()
            model.refreshClaude()
            app.downloadModel()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissions()
            model.refreshClaude()
        }
    }

    /// Pages come in from the side they're going to and leave the way they came.
    private var transition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity))
    }

    private func go(_ next: Step) {
        flow.forward = next.rawValue > step.rawValue
        withAnimation(settle) { flow.step = next }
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
        VStack(spacing: 14) {
            OatMark(size: 108).padding(.bottom, 10)
            Text("BettrOats").font(.system(size: 40, weight: .bold)).tracking(-0.6).accessibilityAddTraits(.isHeader)
            Text("Your calls, transcribed on this Mac.").font(.title3).foregroundStyle(.secondary)
            Text("Built on OpenOats").font(.callout).foregroundStyle(.tertiary)
            Spacer().frame(height: 36)
            Toggle(isOn: $flow.consent) {
                Text("I'll tell people when I record them, as the law where I live requires.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .frame(maxWidth: 400)
            .accessibilityIdentifier("onboarding.consent")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Permissions", "Allow what you'll use. You can change these later in Settings.")
            group {
                row("Microphone", "mic.fill", "Records you.", allowed: model.mic == .authorized) {
                    if model.mic == .notDetermined { model.requestMic() } else { NSWorkspace.shared.open(SettingsModel.microphoneSettings) }
                }
                divider
                row("System Audio", "speaker.wave.2.fill", model.systemAudio.flatMap { $0.isEmpty ? nil : $0 } ?? "Records the other side of the call.",
                    allowed: model.systemAudio == "", action: model.requestSystemAudio)
                divider
                row("Accessibility", "accessibility", "Reads Teams' meeting title, mute button and who's in the call.",
                    allowed: model.accessibility) {
                    TeamsWindows.requestAccess()
                    NSWorkspace.shared.open(TeamsWindows.privacySettings)
                }
                divider
                row("Screen Recording", "rectangle.dashed.badge.record", "Sees who's speaking in Teams. Nothing is saved.",
                    allowed: model.screenRecording) {
                    TeamsRing.requestAccess()
                    NSWorkspace.shared.open(TeamsRing.privacySettings)
                }
                divider
                row("Calendars", "calendar", "Optional. Names meetings after your calendar events.", allowed: model.calendarAllowed) {
                    if model.calendarDenied { NSWorkspace.shared.open(CalendarTitles.privacySettings) } else { model.setCalendarTitles(true) }
                }
            }
        }
    }

    private var claude: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Claude", "Ask Claude about your meetings: summaries, decisions, who said what.")
            group {
                row("Claude app", "sparkle", ClaudeConnection.hasDesktop ? "Restart Claude after installing." : "The Claude app isn't installed.",
                    allowed: model.inClaudeApp, button: "Install", action: model.toggleClaudeApp)
                    .disabled(!ClaudeConnection.hasDesktop && !model.inClaudeApp)
                divider
                row("Claude Code", "terminal", ClaudeConnection.claudeCodeCLI() == nil ? "Claude Code isn't installed." : "For every Claude Code session.",
                    allowed: model.inClaudeCode, button: "Install", action: model.toggleClaudeCode)
                    .disabled(model.claudeBusy || ClaudeConnection.claudeCodeCLI() == nil && !model.inClaudeCode)
            }
            if let message = model.claudeMessage {
                Text(message).font(.callout).foregroundStyle(.secondary).padding(.top, 12).padding(.horizontal, 4)
            }
            Text("Optional. Claude reads your meetings only when you ask it to.")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 16).padding(.horizontal, 4)
        }
    }

    private var vocabulary: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Vocabulary", "Names and terms your calls use, one per line. Optional.")
            TextEditor(text: $model.vocabulary)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(height: 230)
                .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if model.vocabulary.isEmpty {
                        Text("Priya Raman\nKubernetes\nKeycloak: key cloak")
                            .foregroundStyle(.tertiary).padding(.horizontal, 15).padding(.vertical, 10).allowsHitTesting(false)
                    }
                }
            Text("Spelled exactly as written in live and saved transcripts. Add what it's misheard as after a colon.")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 12).padding(.horizontal, 4)
        }
    }

    private var done: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 64)).foregroundStyle(OatMark.sageBottom)
                .padding(.bottom, 8)
            Text("You're set").font(.system(size: 32, weight: .bold)).tracking(-0.4)
            Text("BettrOats lives in the menu bar. It asks to record when a call starts.")
                .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            group {
                LabeledContent {
                    Button("Change\u{2026}", action: model.chooseNotesFolder)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Meetings are saved to")
                            Text(model.settings.notesFolder.path(percentEncoded: false)).font(.callout).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    } icon: { Image(systemName: "folder.fill").foregroundStyle(OatMark.sageBottom) }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .padding(.top, 20)
            if let status = app.modelDownload {
                Label(status, systemImage: status.hasSuffix("ready.") ? "checkmark.circle" : "arrow.down.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }

    // MARK: Pieces

    private var footer: some View {
        HStack {
            if step != .welcome {
                Button("Back") { go(Step(rawValue: step.rawValue - 1)!) }.controlSize(.large)
            }
            Spacer()
            HStack(spacing: 7) {
                ForEach(Step.allCases, id: \.self) { s in
                    Capsule().fill(s == step ? Color.primary : Color.primary.opacity(0.22))
                        .frame(width: s == step ? 18 : 7, height: 7)
                }
            }
            .animation(settle, value: step)
            .accessibilityHidden(true)
            Spacer()
            if step == .done {
                Button("Done", action: finish)
                    .keyboardShortcut(.defaultAction).controlSize(.large).buttonStyle(.borderedProminent).tint(OatMark.sageBottom)
            } else {
                Button(step == .claude || step == .vocabulary ? "Next" : "Continue") { go(Step(rawValue: step.rawValue + 1)!) }
                    .keyboardShortcut(.defaultAction).controlSize(.large).buttonStyle(.borderedProminent).tint(OatMark.sageBottom)
                    .disabled(step == .welcome && !flow.consent)
            }
        }
        .frame(width: 560)
        .padding(.top, 24)
    }

    private func header(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 32, weight: .bold)).tracking(-0.4).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 22)
    }

    /// A rounded group on a solid-enough layer, so text stays legible over the blur.
    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var divider: some View { Divider().padding(.leading, 52) }

    private func row(_ title: String, _ symbol: String, _ detail: String, allowed: Bool, button: String = "Allow\u{2026}",
                     action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(OatMark.sageBottom, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if allowed {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
                    .accessibilityLabel("Allowed")
            } else {
                Button(button, action: action)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .animation(settle, value: allowed)
    }
}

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

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        guard let screen = NSScreen.main else { return }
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
        // The blur materialises rather than snapping in.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.1 : 0.35
            window.animator().alphaValue = 1
        }
    }

    func finish() {
        AppModel.shared.onboarded = true
        guard let window else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; window.animator().alphaValue = 0 }) {
            Task { @MainActor in
                window.orderOut(nil)
                self.window = nil
            }
        }
    }
}
