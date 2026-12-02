import AppKit
import Combine
import OatsCore
import SwiftUI

/// The live transcript as movie subtitles (ADR 0007): a click-through panel over every app and Space, full-screen ones
/// included, that never takes focus. It shows while the live transcript runs with Settings → Live → "Subtitles".
@MainActor
final class SubtitleOverlay {
    static let shared = SubtitleOverlay()

    private var panel: NSPanel?
    private var watching: Set<AnyCancellable> = []

    /// Follows the live session and the settings from launch on.
    func follow() {
        guard watching.isEmpty else { return }
        LiveSession.shared.$running.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }.store(in: &watching)
        SettingsModel.shared.$settings.map { [$0.liveDisplay.rawValue, "\($0.subtitleStyle)"] }.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }.store(in: &watching)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).sink { [weak self] _ in
            self?.refresh()
        }.store(in: &watching)
    }

    private func refresh() {
        let settings = SettingsModel.shared.settings
        guard LiveSession.shared.running, settings.liveDisplay == .subtitles else {
            panel?.orderOut(nil)
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.setFrame(Self.frame(for: settings.subtitleStyle, on: NSScreen.main ?? NSScreen.screens[0]), display: true)
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none // left out of screen shares where macOS honours it (see ADR 0007)
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: SubtitleView(session: .shared, settings: .shared))
        return panel
    }

    /// A band across the bottom (or top) of the visible screen, tall enough for the lines at their largest.
    static func frame(for style: SubtitleStyle, on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let width = visible.width * min(0.95, max(0.3, style.width))
        let height = min(visible.height * 0.6, CGFloat(style.lines) * CGFloat(style.fontSize) * 2.8 + 48)
        let x = visible.midX - width / 2
        let y = style.position == .bottom ? visible.minY + 56 : visible.maxY - height - 24
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

/// The subtitle lines: the newest at full strength, older ones above it smaller, fainter and progressively blurred,
/// sliding up as new lines arrive. With `sample` it draws fixed lines (the Settings preview) and never fades out.
struct SubtitleView: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var settings: SettingsModel
    var sample: [LiveLine]?

    private var style: SubtitleStyle { settings.settings.subtitleStyle }

    var body: some View {
        let shown = Array((sample.map { $0.enumerated().map { (line: $0.element, id: "s\($0.offset)") } } ?? session.lines)
            .suffix(max(1, style.lines)))
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let fresh = sample != nil || context.date.timeIntervalSince(session.lastLineAt) < style.hideAfter
            VStack(spacing: CGFloat(style.fontSize) * 0.3) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                    let look = style.look(age: shown.count - 1 - index)
                    SubtitleLine(line: item.line, style: style)
                        .scaleEffect(look.scale, anchor: .bottom)
                        .blur(radius: look.blur)
                        .opacity(look.opacity)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: CGFloat(style.fontSize) * 0.6)),
                                                removal: .opacity))
                }
            }
            .padding(.horizontal, CGFloat(style.fontSize) * 0.9)
            .padding(.vertical, CGFloat(style.fontSize) * 0.5)
            .background(RoundedRectangle(cornerRadius: CGFloat(style.fontSize) * 0.6, style: .continuous)
                .fill(Color(hex: style.backgroundColor).opacity(style.backgroundOpacity)))
            .opacity(fresh && !shown.isEmpty ? 1 : 0)
            .animation(Theme.reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.86),
                       value: shown.map(\.id))
            .animation(.easeInOut(duration: 0.6), value: fresh)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: style.position == .bottom ? .bottom : .top)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(shown.last.map { "\($0.line.speaker): \($0.line.text)" } ?? "")
    }
}

private struct SubtitleLine: View {
    let line: LiveLine
    let style: SubtitleStyle

    var body: some View {
        let speaker = style.showSpeaker ? Text("\(line.speaker)  ").foregroundColor(line.track == .mic ? Self.you : Self.them) : Text("")
        (speaker + Text(line.text).foregroundColor(Color(hex: style.textColor)))
            .font(font)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .truncationMode(.head) // a long line keeps its newest words, like subtitles
            .shadow(color: .black.opacity(style.backgroundOpacity < 0.3 ? 0.8 : 0), radius: 3, y: 1)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var font: Font {
        let weight: Font.Weight = switch style.weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
        guard let family = style.fontFamily else { return .system(size: style.fontSize, weight: weight) }
        return .custom(family, size: style.fontSize).weight(weight)
    }

    /// Speaker colours readable on a dark background, in the You (moss) and Them (blue) family.
    static let you = Color(red: 0.55, green: 0.86, blue: 0.68)
    static let them = Color(red: 0.62, green: 0.74, blue: 1.0)
}

extension Color {
    /// `#RRGGBB`; white when it doesn't parse.
    init(hex: String) {
        let c = SubtitleStyle.rgb(hex) ?? (1, 1, 1)
        self.init(.sRGB, red: c.r, green: c.g, blue: c.b)
    }

    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return SubtitleStyle.hex(r: c.redComponent, g: c.greenComponent, b: c.blueComponent)
    }
}
