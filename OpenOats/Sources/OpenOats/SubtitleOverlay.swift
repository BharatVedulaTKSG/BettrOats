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
    private var pointerMonitor: Any?

    /// Follows the live session and the settings from launch on.
    func follow() {
        guard watching.isEmpty else { return }
        SubtitleQuiet.shared.follow(.shared)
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
        // view's tracking area, and the views call in when the text box changes under a still pointer. Nothing ticks
        // while the subtitles sit idle.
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
        let over = (scroll.visible || scroll.reading) && !scroll.box.isEmpty && box.insetBy(dx: -6, dy: -6).contains(mouse)
        if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
        if scroll.hovering != over { scroll.hovering = over }
        // Where the pointer is in the subtitle view (SwiftUI's top-left origin), for the hole that fades the text under it.
        let canvas = panel.convertToScreen(scroll.canvas)
        let local = over ? CGPoint(x: mouse.x - canvas.minX, y: canvas.maxY - mouse.y) : nil
        if SubtitlePointer.shared.location != local { SubtitlePointer.shared.location = local }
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
        let height = NotchView.openHeight(notch: notch, look: .notch(style)) + 30
        return NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
    }

    /// A band across the bottom (or top) of the visible screen, no wider than a comfortable reading measure, tall
    /// enough for the rows shown while reading back.
    static func frame(for style: SubtitleStyle, on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let look = CaptionLook(style)
        let width = min(visible.width * min(0.95, max(0.3, style.width)), SubtitleView.width(look))
        let height = min(visible.height * 0.6, SubtitleView.height(look, rows: SubtitleView.readingRows(style)) + 40)
        let x = visible.midX - width / 2
        let y = style.position == .bottom ? visible.minY + 56 : visible.maxY - height - 24
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

/// Reading back through the subtitles: which line the reader stopped at, and where the subtitle box is (panel
/// coordinates), so the overlay knows when the pointer is over it.
@MainActor
final class SubtitleScroll: ObservableObject {
    static let shared = SubtitleScroll()
    /// While reading back, the newest line shown, by id: lines that arrive meanwhile don't move the text. nil = live.
    @Published private(set) var anchor: String?
    /// Where that line was, in case it goes (a withdrawn partial).
    private var anchorIndex = 0
    @Published var hovering = false
    var reading: Bool { anchor != nil }
    var box: CGRect = .zero
    /// The subtitle view as a whole (panel coordinates): the hover hole's space.
    var canvas: CGRect = .zero
    /// Whether the subtitles are showing; hidden ones (no new line for a while) let the pointer through.
    var visible = true
    private var pending: CGFloat = 0
    private var lastStep = Date.distantPast
    private var returnTimer: Timer?

    /// Wheel or trackpad movement: up reads earlier lines, down comes back towards live. One gesture moves one line:
    /// a wheel notch is one step however fast it spins (macOS accelerates its deltas), a trackpad swipe steps once it
    /// has travelled far enough, and the momentum that keeps a swipe going after the fingers lift is ignored.
    func scroll(_ delta: CGFloat, precise: Bool, momentum: Bool, ids: [String]) {
        guard !momentum, delta != 0 else { return }
        scheduleReturn()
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
        guard ids.count > 1 else { return }
        let next = end(in: ids) - step
        if next >= ids.count { return live() }
        anchorIndex = max(1, next) - 1
        anchor = ids[anchorIndex]
    }

    /// How many of `ids` to show: all of them live, up to and including the anchor while reading back.
    func end(in ids: [String]) -> Int {
        guard let anchor else { return ids.count }
        if let index = ids.firstIndex(of: anchor) { return index + 1 }
        return min(anchorIndex + 1, ids.count)
    }

    func live() {
        anchor = nil
        pending = 0
        returnTimer?.invalidate()
        returnTimer = nil
    }

    /// Reading back returns to live a minute after the last scroll, and only once the pointer has left the subtitles.
    private func scheduleReturn() {
        returnTimer?.invalidate()
        returnTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { _ in
            MainActor.assumeIsolated {
                let scroll = SubtitleScroll.shared
                guard scroll.reading else { return }
                if scroll.hovering { scroll.scheduleReturn() } else { scroll.live() }
            }
        }
    }
}

/// When the subtitles go quiet: `hideAfter` seconds after the last line arrived or changed. One timer, restarted
/// by each line, instead of a clock ticking while nothing happens. The lines on screen when it went quiet don't
/// come back with the next one: after a pause the subtitles start clean.
@MainActor
final class SubtitleQuiet: ObservableObject {
    static let shared = SubtitleQuiet()
    @Published private(set) var idle = true
    /// Lines left behind by a pause.
    @Published private(set) var stale: Set<String> = []
    private var leaving: Set<String> = []
    private var timer: Timer?
    private var watching: AnyCancellable?

    func follow(_ session: LiveSession) {
        guard watching == nil else { return }
        watching = session.$lastLineAt.removeDuplicates().sink { [weak self] at in self?.heard(at) }
    }

    private func heard(_ at: Date) {
        timer?.invalidate()
        let left = SettingsModel.shared.settings.subtitleStyle.hideAfter - Date().timeIntervalSince(at)
        guard left > 0 else { return quiet() }
        if idle {
            stale.formUnion(leaving)
            leaving = []
            idle = false
        }
        timer = Timer.scheduledTimer(withTimeInterval: left, repeats: false) { _ in
            MainActor.assumeIsolated { SubtitleQuiet.shared.quiet() }
        }
    }

    private func quiet() {
        guard !idle else { return }
        leaving = Set(LiveSession.shared.lines.map(\.id))
        idle = true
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
                                         momentum: event.momentumPhase != [], ids: LiveSession.shared.lines.map(\.id))
        }
    }
}

/// The speaker colours of the subtitles, shared with the onboarding demo's waveforms.
enum SubtitleColors {
    static let you = Color(red: 0.55, green: 0.86, blue: 0.68)
    static let them = Color(red: 0.62, green: 0.74, blue: 1.0)
}

/// The subtitles: a roll-up caption (`CaptionStack`) in a centred column, newest row at the bottom. They fade in
/// with the first words after a pause and fade out, slowly, once people stop talking. With `sample` it draws fixed
/// lines (the Settings preview, the onboarding demo) and never fades out. Scrolled back, it shows earlier lines on
/// a dimmed background, with a Back to Live button.
struct SubtitleView: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var settings: SettingsModel
    var sample: [LiveLine]?
    /// A look other than the saved one (the onboarding demo keeps a background so it reads over the blur).
    var styleOverride: SubtitleStyle?
    /// With `sample`, for the snapshots: read back this many lines, and open the hover hole at the pointer.
    var sampleBack = 0
    var sampleHover = false
    @ObservedObject private var scroll = SubtitleScroll.shared
    @ObservedObject private var quiet = SubtitleQuiet.shared
    /// The text's height on screen, for the background and the pointer box.
    @State private var textHeight: CGFloat = 0

    private var style: SubtitleStyle { styleOverride ?? settings.settings.subtitleStyle }
    private var reading: Bool { sample == nil ? scroll.reading : sampleBack > 0 }
    /// Lines laid out at once; the rows show the end of them.
    static let window = 8

    /// Sample lines keyed by when and who, not by position, so a demo that drops its oldest lines keeps the rest.
    static func identify(_ lines: [LiveLine]) -> [(line: LiveLine, id: String)] {
        lines.map { (line: $0, id: "s\($0.track.rawValue)\($0.start)") }
    }

    /// Rows shown, and more while reading back.
    static func rows(_ style: SubtitleStyle) -> Int { min(4, max(1, style.lines)) }
    static func readingRows(_ style: SubtitleStyle) -> Int { max(rows(style), 4) }
    static func padding(_ look: CaptionLook) -> CGSize { CGSize(width: (look.size * 0.8).rounded(), height: (look.size * 0.45).rounded()) }
    static func width(_ look: CaptionLook) -> CGFloat { look.measure + (padding(look).width + shadowRoom(look).width) * 2 }
    /// Beyond the padding, so the shadow fits inside the view.
    static func shadowRoom(_ look: CaptionLook) -> CGSize {
        CGSize(width: max(0, look.shadowMargin + 2 - padding(look).width), height: max(0, look.shadowMargin - padding(look).height))
    }
    /// Room above the text for the reading-back controls.
    static let controls: CGFloat = 40
    /// The column, its padding and the controls.
    static func height(_ look: CaptionLook, rows: Int) -> CGFloat {
        look.column(rows: rows, ghost: 0.85) + padding(look).height + shadowRoom(look).height + controls
    }

    var body: some View {
        let all = sample.map(SubtitleView.identify) ?? session.lines
        let end = sample == nil ? scroll.end(in: all.map(\.id)) : max(0, all.count - sampleBack)
        let newer = all.count - end
        let lines = reading
            ? Array(all[..<end].suffix(Self.window))
            : Array(all.filter { sample != nil || !quiet.stale.contains($0.id) }.suffix(Self.window))
        let shown = !lines.isEmpty && (sample != nil || reading || !quiet.idle)
        let look = CaptionLook(style)
        let pad = Self.padding(look)
        let radius = (look.size * 0.6).rounded()
        let backdrop = max(style.backgroundOpacity, reading ? 0.6 : 0)
        let boxHeight = textHeight + pad.height * 2
        CaptionStack(lines: lines, look: look, rows: reading ? Self.readingRows(style) : Self.rows(style)) { height in
            if textHeight != height { textHeight = height }
        }
        .padding(.horizontal, pad.width)
        .padding(.bottom, pad.height)
        .padding(.top, Self.controls)
        // The background hugs the rows the text fills, growing with them, never the empty ones above.
        .background(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                // The pointer box: the text, and the reading-back controls above it.
                Color.clear.frame(height: boxHeight + (reading ? 36 : 0))
                    .background(GeometryReader { geo in
                        Color.clear.onAppear { report(geo.frame(in: .global), geo) }
                            .onChange(of: geo.frame(in: .global)) { _, frame in report(frame, geo) }
                    })
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color(hex: style.backgroundColor).opacity(backdrop))
                    .frame(height: boxHeight)
            }
            .animation(Theme.reduceMotion ? nil : .smooth(duration: CaptionStack.roll * CaptionStack.slowMotion), value: textHeight)
        }
        // Reading back: how far, and the way back, just above the text.
        .overlay(alignment: .bottomTrailing) {
            Group {
                if reading {
                    HStack(spacing: 10) {
                        Text(newer == 0 ? "Reading back" : "\(newer) newer line\(newer == 1 ? "" : "s")")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                        Button { scroll.live() } label: {
                            Label("Back to Live", systemImage: "arrow.down.to.line").font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Capsule().fill(Theme.recording))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows the newest lines again")
                    }
                    .padding(.leading, 10).padding(3)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottomTrailing)))
                } else if scroll.hovering, sample == nil, all.count > lines.count {
                    Text("Scroll for earlier lines").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(look.color.opacity(0.55))
                        .shadow(color: .black.opacity(look.shadow ? 0.6 : 0), radius: 2)
                        .transition(.opacity)
                }
            }
            .padding(.bottom, boxHeight + 6)
            .animation(Theme.reduceMotion ? nil : .smooth(duration: CaptionStack.roll * CaptionStack.slowMotion), value: textHeight)
        }
        // Room for the text's shadow, which the mask below would otherwise cut.
        .padding(.horizontal, Self.shadowRoom(look).width)
        .padding(.bottom, Self.shadowRoom(look).height)
        .background(GeometryReader { geo in
            Color.clear.onAppear { reportCanvas(geo.frame(in: .global), geo) }
                .onChange(of: geo.frame(in: .global)) { _, frame in reportCanvas(frame, geo) }
        })
        // Hovering fades the text under the pointer so what's beneath shows through; scrolling back closes the hole.
        .mask { HoverHole(size: look.size, open: (sample == nil || sampleHover) && !reading) }
        // Fades in quickly with the first words, out slowly when the room goes quiet.
        .opacity(shown ? 1 : 0)
        .animation(shown ? .easeOut(duration: 0.25) : .easeInOut(duration: 1.1), value: shown)
        .animation(Theme.snappy, value: reading)
        .onChange(of: shown, initial: true) { _, showing in
            guard sample == nil else { return }
            scroll.visible = showing
            SubtitleOverlay.shared.trackPointer()
        }
        .frame(maxWidth: Self.width(look))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: style.position == .bottom ? .bottom : .top)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(lines.last.map { "\($0.line.speaker): \($0.line.text)" } ?? "")
    }

    /// The whole view, where the hover hole is drawn.
    private func reportCanvas(_ frame: CGRect, _ geo: GeometryProxy) {
        guard sample == nil else { return }
        let canvas = flip(frame, geo)
        if canvas != scroll.canvas { scroll.canvas = canvas }
    }

    /// The pointer box: where the text is, not the empty rows above it.
    private func report(_ frame: CGRect, _ geo: GeometryProxy) {
        guard sample == nil else { return }
        let box = flip(frame, geo)
        guard box != scroll.box else { return }
        scroll.box = box
        SubtitleOverlay.shared.trackPointer()
    }
}

/// A soft hole in the subtitles' mask that follows the pointer: the text under it fades away, and the fade eases out
/// over a wide, feathered edge (a near-Gaussian falloff, not a disc with a rim). It is wider than tall, like the
/// lines it parts, so it uncovers a strip of what's beneath without hiding the rows above and below. It grows in from
/// smaller when the pointer arrives, trails the pointer by a hair (so it glides rather than jitters) and shrinks away
/// where the pointer left.
private struct HoverHole: View {
    @ObservedObject private var pointer = SubtitlePointer.shared
    let size: CGFloat
    let open: Bool

    /// exp(-3x²) sampled: full at the centre, half by about 0.5, gone at the edge.
    private static let falloff: [Gradient.Stop] = stride(from: 0.0, through: 1.0, by: 0.1).map { x in
        .init(color: .black.opacity(x >= 1 ? 0 : exp(-3 * x * x) * (1 - x * x * x)), location: x)
    }

    var body: some View {
        let shown = open && pointer.location != nil
        let radius = max(90, size * 5)
        ZStack {
            Rectangle().fill(.black)
            Ellipse()
                .fill(RadialGradient(stops: Self.falloff, center: .center, startRadius: 0, endRadius: radius))
                .frame(width: radius * 2, height: radius * 2)
                .scaleEffect(x: 1.45, y: 0.75)
                .scaleEffect(shown ? 1 : 0.55)
                .opacity(shown ? 0.97 : 0)
                .position(pointer.location ?? pointer.last)
                .blendMode(.destinationOut)
                .animation(Theme.reduceMotion ? nil : .interactiveSpring(response: 0.24, dampingFraction: 0.92),
                           value: pointer.location ?? pointer.last)
                .animation(Theme.reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.4, dampingFraction: 0.95),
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
