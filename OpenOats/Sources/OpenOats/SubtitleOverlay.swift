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
    /// Which display the panel's content is for.
    private var mode: LiveDisplay?
    private var watching: Set<AnyCancellable> = []
    private var hoverTimer: Timer?
    private var pointerMonitor: Any?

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
        guard LiveSession.shared.running, settings.liveDisplay != .window else {
            panel?.orderOut(nil)
            hoverTimer?.invalidate()
            hoverTimer = nil
            if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
            pointerMonitor = nil
            SubtitlePointer.shared.location = nil
            SubtitleScroll.shared.live()
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        let screen = NSScreen.main ?? NSScreen.screens[0]
        if mode != settings.liveDisplay {
            mode = settings.liveDisplay
            panel.contentView = settings.liveDisplay == .notch
                ? ScrollableHostingView(rootView: AnyView(NotchView(session: .shared, settings: .shared, notch: screen.notchSize)))
                : ScrollableHostingView(rootView: AnyView(SubtitleView(session: .shared, settings: .shared)))
        }
        // Above the menu bar for the notch island, which hangs from the top edge.
        panel.level = settings.liveDisplay == .notch ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) : .statusBar
        panel.setFrame(settings.liveDisplay == .notch ? Self.notchFrame(for: settings.subtitleStyle, on: screen)
                                                       : Self.frame(for: settings.subtitleStyle, on: screen), display: true)
        panel.orderFrontRegardless()
        // The pointer is followed as it moves: over other apps by a global monitor, over the subtitles by the hosting
        // view's tracking area. The timer catches subtitles moving under a still pointer and the return to live.
        if hoverTimer == nil {
            hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated { SubtitleOverlay.shared.trackPointer() }
            }
        }
        if pointerMonitor == nil {
            pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { _ in
                MainActor.assumeIsolated { SubtitleOverlay.shared.trackPointer() }
            }
        }
    }

    /// Click-through, except while the pointer is over the subtitles themselves: then they take the scroll wheel (to
    /// read back) and the Back to Live button. Reading back returns to live by itself after a while without scrolling.
    func trackPointer() {
        guard let panel else { return }
        let scroll = SubtitleScroll.shared
        let box = panel.convertToScreen(scroll.box)
        let mouse = NSEvent.mouseLocation
        let over = (scroll.visible || scroll.back > 0) && !scroll.box.isEmpty && box.insetBy(dx: -6, dy: -6).contains(mouse)
        if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
        if scroll.hovering != over { scroll.hovering = over }
        // Where the pointer is in the subtitle box (SwiftUI's top-left origin), for the hole that fades the text under it.
        let local = over ? CGPoint(x: mouse.x - box.minX, y: box.maxY - mouse.y) : nil
        if SubtitlePointer.shared.location != local { SubtitlePointer.shared.location = local }
        if scroll.back > 0, !over, Date().timeIntervalSince(scroll.lastScroll) > 20 { scroll.live() }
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
        panel.becomesKeyOnlyIfNeeded = true
        return panel
    }

    /// Hangs from the top edge, centred on the notch, sized for the open island.
    static func notchFrame(for style: SubtitleStyle, on screen: NSScreen) -> NSRect {
        let notch = screen.notchSize
        let width = NotchView.openWidth(notch: notch) + 40
        let height = NotchView.openHeight(notch: notch, fontSize: CGFloat(min(style.fontSize, 17))) + 30
        return NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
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

/// Reading back through the subtitles: how many lines back from live, and where the subtitle box is (panel
/// coordinates), so the overlay knows when the pointer is over it.
@MainActor
final class SubtitleScroll: ObservableObject {
    static let shared = SubtitleScroll()
    /// Lines back from the newest; 0 = live.
    @Published var back = 0
    @Published var hovering = false
    var box: CGRect = .zero
    /// Whether the subtitles are showing; hidden ones (no new line for a while) let the pointer through.
    var visible = true
    var lastScroll = Date.distantPast
    private var pending: CGFloat = 0
    private var lastStep = Date.distantPast

    /// Wheel or trackpad movement: up reads earlier lines, down comes back towards live. One gesture moves one line:
    /// a wheel notch is one step however fast it spins (macOS accelerates its deltas), a trackpad swipe steps once it
    /// has travelled far enough, and the momentum that keeps a swipe going after the fingers lift is ignored.
    func scroll(_ delta: CGFloat, precise: Bool, momentum: Bool, lines: Int) {
        guard !momentum, delta != 0 else { return }
        lastScroll = Date()
        let step: Int
        if precise {
            if pending != 0, (pending > 0) != (delta > 0) { pending = 0 } // changed direction
            pending += delta
            guard abs(pending) >= 28 else { return }
            step = pending > 0 ? 1 : -1
            pending = 0
        } else {
            // A notch can arrive as several events; take one per 90 ms.
            guard Date().timeIntervalSince(lastStep) > 0.09 else { return }
            step = delta > 0 ? 1 : -1
        }
        lastStep = Date()
        back = min(max(0, lines - 1), max(0, back + step))
    }

    func live() {
        back = 0
        pending = 0
    }
}

/// The pointer over the subtitle box, apart from `SubtitleScroll` so following it redraws only the hover hole.
@MainActor
final class SubtitlePointer: ObservableObject {
    static let shared = SubtitlePointer()
    /// In the subtitle box's coordinates; nil when the pointer is elsewhere.
    @Published var location: CGPoint? {
        didSet { if let location { last = location } }
    }
    /// Where the hole closes when the pointer leaves.
    private(set) var last: CGPoint = .zero
}

/// A hosting view that takes the subtitles' scrolling (so views can find their window).
protocol ScrollHosting {}

/// Passes scroll-wheel and trackpad scrolling over the subtitles (or the notch island) to `SubtitleScroll`.
final class ScrollableHostingView<Content: View>: NSHostingView<Content>, ScrollHosting {
    private var pointerArea: NSTrackingArea?

    /// Mouse moves over the panel, even though it never becomes key, for the hover hole.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        MainActor.assumeIsolated { SubtitleOverlay.shared.trackPointer() }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        MainActor.assumeIsolated { SubtitleOverlay.shared.trackPointer() }
    }

    override func scrollWheel(with event: NSEvent) {
        MainActor.assumeIsolated {
            SubtitleScroll.shared.scroll(event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                         momentum: event.momentumPhase != [], lines: LiveSession.shared.lines.count)
        }
    }
}

/// The subtitle lines: the newest at full strength, older ones above it smaller, fainter and progressively blurred,
/// sliding up as new lines arrive. With `sample` it draws fixed lines (the Settings preview) and never fades out.
/// Scrolled back, it shows earlier lines sharp, with a Back to Live button.
/// The speaker colours of the subtitles, shared with the onboarding demo's waveforms.
enum SubtitleColors {
    static let you = Color(red: 0.55, green: 0.86, blue: 0.68)
    static let them = Color(red: 0.62, green: 0.74, blue: 1.0)
}

struct SubtitleView: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var settings: SettingsModel
    var sample: [LiveLine]?
    /// A look other than the saved one (the onboarding demo keeps a background so it reads over the blur).
    var styleOverride: SubtitleStyle?
    @ObservedObject private var scroll = SubtitleScroll.shared

    private var style: SubtitleStyle { styleOverride ?? settings.settings.subtitleStyle }
    private var back: Int { sample == nil ? scroll.back : 0 }

    var body: some View {
        let all = sample.map { $0.enumerated().map { (line: $0.element, id: "s\($0.offset)") } } ?? session.lines
        let end = max(0, all.count - back)
        let shown = Array(all[..<end].suffix(max(1, style.lines)))
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let fresh = sample != nil || back > 0
                || context.date.timeIntervalSince(session.lastLineAt) < style.hideAfter
            VStack(spacing: CGFloat(style.fontSize) * 0.3) {
                if back > 0 {
                    Text("\(back) line\(back == 1 ? "" : "s") back").font(.system(size: max(11, style.fontSize * 0.45), weight: .semibold))
                        .foregroundStyle(Color(hex: style.textColor).opacity(0.7))
                }
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                    let look = back > 0 ? (blur: 0.0, opacity: 1.0, scale: 1.0) : style.look(age: shown.count - 1 - index)
                    SubtitleLine(line: item.line, style: style)
                        .scaleEffect(look.scale, anchor: .bottom)
                        .blur(radius: look.blur)
                        .opacity(look.opacity)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: CGFloat(style.fontSize) * 0.6)),
                                                removal: .opacity))
                }
            }
            // The oldest line dissolves into the top edge rather than stopping at a hard line.
            .mask(LinearGradient(stops: [.init(color: .black.opacity(back > 0 || shown.count < 3 ? 1 : 0.15), location: 0),
                                         .init(color: .black, location: 0.35)], startPoint: .top, endPoint: .bottom))
            .padding(.horizontal, CGFloat(style.fontSize) * 0.9)
            .padding(.vertical, CGFloat(style.fontSize) * 0.5)
            .background(RoundedRectangle(cornerRadius: CGFloat(style.fontSize) * 0.6, style: .continuous)
                .fill(Color(hex: style.backgroundColor).opacity(max(style.backgroundOpacity, back > 0 ? 0.55 : 0))))
            .overlay(alignment: style.position == .bottom ? .bottomTrailing : .topTrailing) {
                if back > 0 {
                    Button { scroll.live() } label: {
                        Label("Back to Live", systemImage: "arrow.down.to.line").font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(Theme.recording))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .accessibilityHint("Shows the newest lines again")
                } else if scroll.hovering, sample == nil, all.count > shown.count {
                    Text("Scroll for earlier lines").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(hex: style.textColor).opacity(0.6)).padding(8)
                }
            }
            // Hovering fades the text under the pointer so what's beneath shows through; scrolling back closes the hole.
            .mask { HoverHole(radius: max(84, CGFloat(style.fontSize) * 5), open: sample == nil && back == 0) }
            .background(GeometryReader { geo in
                Color.clear.onAppear { if sample == nil { scroll.box = flip(geo.frame(in: .global), geo) } }
                    .onChange(of: geo.frame(in: .global)) { _, frame in if sample == nil { scroll.box = flip(frame, geo) } }
            })
            .opacity(fresh && !shown.isEmpty ? 1 : 0)
            .onChange(of: fresh && !shown.isEmpty, initial: true) { _, showing in if sample == nil { scroll.visible = showing } }
            .animation(Theme.reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.86),
                       value: shown.map(\.id))
            .animation(.easeInOut(duration: 0.6), value: fresh)
            .animation(Theme.snappy, value: back)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: style.position == .bottom ? .bottom : .top)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(shown.last.map { "\($0.line.speaker): \($0.line.text)" } ?? "")
    }
}

/// A soft hole in the subtitles' mask that follows the pointer: the text under it fades to almost nothing, with a
/// feathered edge. It grows in from smaller when the pointer arrives and shrinks away where it left.
private struct HoverHole: View {
    @ObservedObject private var pointer = SubtitlePointer.shared
    let radius: CGFloat
    let open: Bool

    var body: some View {
        let shown = open && pointer.location != nil
        ZStack {
            Rectangle().fill(.black)
            Circle()
                .fill(RadialGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.35),
                                             .init(color: .black.opacity(0), location: 1)],
                                     center: .center, startRadius: 0, endRadius: radius))
                .frame(width: radius * 2, height: radius * 2)
                .scaleEffect(shown ? 1 : 0.4)
                .opacity(shown ? 0.95 : 0)
                .position(pointer.location ?? pointer.last)
                .blendMode(.destinationOut)
                .animation(Theme.reduceMotion ? nil : .interactiveSpring(response: 0.22, dampingFraction: 0.86),
                           value: pointer.location ?? pointer.last)
                .animation(Theme.reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9),
                           value: shown)
        }
        .compositingGroup()
        .allowsHitTesting(false)
    }
}

/// SwiftUI's global frame has its origin at the top left; AppKit's window coordinates at the bottom left.
@MainActor private func flip(_ frame: CGRect, _ geo: GeometryProxy) -> CGRect {
    guard let height = NSApp.windows.first(where: { $0.contentView is any ScrollHosting })?.contentView?.bounds.height else { return frame }
    return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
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
    static let you = SubtitleColors.you
    static let them = SubtitleColors.them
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
