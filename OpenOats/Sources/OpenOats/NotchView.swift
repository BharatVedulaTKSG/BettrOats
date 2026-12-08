import AppKit
import OatsCore
import SwiftUI

/// The live transcript as an island that grows out of the notch while people speak and tucks back into it when
/// they stop: the same roll-up caption as the subtitles (`CaptionStack`), two rows, the older one dissolving up into
/// the notch. Scroll over it to read back, like the subtitles.
struct NotchView: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var settings: SettingsModel
    /// Fixed lines (the Settings preview); it then stays open.
    var sample: [LiveLine]?
    /// The hardware notch (zero on a Mac without one).
    var notch: CGSize
    @ObservedObject private var scroll = SubtitleScroll.shared
    @ObservedObject private var quiet = SubtitleQuiet.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var style: SubtitleStyle { settings.settings.subtitleStyle }
    static let ear: CGFloat = 10
    /// Off for the offscreen snapshots only: Liquid Glass doesn't draw outside a real screen.
    @MainActor static var glass = true
    static let rows = 2
    static let ghost: CGFloat = 0.6

    /// The open island's width: wide enough for a sentence, never narrower than the notch plus its shoulders.
    static func openWidth(notch: CGSize) -> CGFloat { max(notch.width + 320, 640) }
    /// The notch's height, then the caption's rows; the faded row above them reaches up beside the notch.
    static func openHeight(notch: CGSize, look: CaptionLook) -> CGFloat {
        max(notch.height, 30) + look.column(rows: rows, ghost: ghost) - look.pitch * ghost + 10
    }

    var body: some View {
        let all = sample.map(SubtitleView.identify) ?? session.lines
        let reading = sample == nil && scroll.reading
        let end = reading ? scroll.end(in: all.map(\.id)) : all.count
        let newer = all.count - end
        let lines = reading
            ? Array(all[..<end].suffix(SubtitleView.window))
            : Array(all.filter { sample != nil || !quiet.stale.contains($0.id) }.suffix(SubtitleView.window))
        let open = !lines.isEmpty && (sample != nil || reading || scroll.hovering || !quiet.idle)
        let look = CaptionLook.notch(style)
        let width = open ? Self.openWidth(notch: notch) : notch.width
        let height = open ? Self.openHeight(notch: notch, look: look) : notch.height
        let shape = NotchShape(ear: open ? Self.ear : 0, radius: open ? 22 : notch.height > 0 ? 8 : 0)
        ZStack(alignment: .bottom) {
            Self.blackFade(notch: notch.height, height: height, fade: style.notchFade)
            CaptionStack(lines: lines, look: look, rows: Self.rows, ghost: Self.ghost)
                .padding(.horizontal, Self.ear + 22)
                .padding(.bottom, 10)
                .opacity(open ? 1 : 0)
                .blur(radius: open || reduceMotion ? 0 : 6)
                // Text arrives once the island has mostly opened, and leaves first when it closes.
                .animation(open ? .easeOut(duration: 0.25).delay(0.12) : .easeOut(duration: 0.12), value: open)
            if reading {
                Text(newer == 0 ? "Reading back" : "\(newer) newer").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.white.opacity(0.12), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 6).padding(.trailing, Self.ear + 14)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        // Liquid Glass behind the black, in the island's own outline; dark, so white text reads on it.
        .glassEffect(Self.glass ? .regular.tint(.black.opacity(0.2)) : .identity, in: shape)
        .environment(\.colorScheme, .dark)
        .opacity(open || notch.width > 0 ? 1 : 0)
        // The island grows like a drop leaving the notch: a soft spring, a little give only on opening.
        .animation(reduceMotion ? .easeOut(duration: 0.2) : open ? .spring(duration: 0.5, bounce: 0.18) : .spring(duration: 0.4, bounce: 0),
                   value: open)
        .background(GeometryReader { geo in
            Color.clear.onAppear { report(geo.frame(in: .global), geo) }
                .onChange(of: geo.frame(in: .global)) { _, frame in report(frame, geo) }
        })
        .onChange(of: open, initial: true) { _, open in
            guard sample == nil else { return }
            scroll.visible = open
            SubtitleOverlay.shared.trackPointer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(lines.last.map { "\($0.line.speaker): \($0.line.text)" } ?? "")
    }

    /// Solid black behind the hardware notch, so the island is one with it, then an eased fade to clear over `fade`
    /// of the rest of the island, letting the glass show through below.
    static func blackFade(notch: CGFloat, height: CGFloat, fade: Double) -> some View {
        let start = height > 0 ? min(1, notch / height) : 1
        let end = start + max(0.06, min(1, fade)) * (1 - start)
        // Smoothstep, sampled, so the black has no visible edge where it ends.
        let stops = [Gradient.Stop(color: .black, location: 0), .init(color: .black, location: start)]
            + stride(from: 0.2, through: 1.0, by: 0.2).map { t in
                Gradient.Stop(color: .black.opacity(1 - t * t * (3 - 2 * t)), location: start + (end - start) * t)
            }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    /// The scroll box in window coordinates (origin bottom left), for the overlay's pointer check.
    private func report(_ frame: CGRect, _ geo: GeometryProxy) {
        guard sample == nil else { return }
        guard let height = NSApp.windows.first(where: { $0.contentView is any ScrollHosting })?.contentView?.bounds.height else { return }
        let box = CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
        guard box != scroll.box else { return }
        scroll.box = box
        SubtitleOverlay.shared.trackPointer()
    }
}

/// The island's outline: flush with the top edge, with small inward "ears" where it meets the screen edge (as the
/// notch has) and rounded bottom corners.
struct NotchShape: Shape {
    var ear: CGFloat
    var radius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(ear, radius) }
        set { ear = newValue.first; radius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let e = min(ear, w / 4, h / 2), r = min(radius, (w - 2 * e) / 2, h - e)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: e, y: e), control: CGPoint(x: e, y: 0))
        p.addLine(to: CGPoint(x: e, y: h - r))
        p.addQuadCurve(to: CGPoint(x: e + r, y: h), control: CGPoint(x: e, y: h))
        p.addLine(to: CGPoint(x: w - e - r, y: h))
        p.addQuadCurve(to: CGPoint(x: w - e, y: h - r), control: CGPoint(x: w - e, y: h))
        p.addLine(to: CGPoint(x: w - e, y: e))
        p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - e, y: 0))
        p.closeSubpath()
        return p
    }
}

/// Frosted glass of whatever is behind the window.
struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

extension NSScreen {
    /// The hardware notch's size; zero on a screen without one.
    var notchSize: CGSize {
        guard safeAreaInsets.top > 0, let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea else { return .zero }
        return CGSize(width: frame.width - left.width - right.width, height: safeAreaInsets.top)
    }
}
