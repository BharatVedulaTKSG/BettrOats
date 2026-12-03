import AppKit
import OatsCore
import SwiftUI

/// The live transcript as an island that grows out of the notch while people speak and tucks back into it when
/// they stop: the newest line, with the one before it softened above. Black (one with the notch) or black melting
/// into frosted glass. Scroll over it to read back, like the subtitles.
struct NotchView: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var settings: SettingsModel
    /// Fixed lines (the Settings preview); it then stays open.
    var sample: [LiveLine]?
    /// The hardware notch (zero on a Mac without one).
    var notch: CGSize
    @ObservedObject private var scroll = SubtitleScroll.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var style: SubtitleStyle { settings.settings.subtitleStyle }
    private var fontSize: CGFloat { CGFloat(min(style.fontSize, 17)) }
    static let ear: CGFloat = 10

    /// The open island's width: wide enough for a sentence, never narrower than the notch plus its shoulders.
    static func openWidth(notch: CGSize) -> CGFloat { max(notch.width + 320, 640) }
    /// Room for two lines under the notch.
    static func openHeight(notch: CGSize, fontSize: CGFloat) -> CGFloat { max(notch.height, 30) + fontSize * 3.4 + 22 }

    var body: some View {
        let all = sample.map { $0.enumerated().map { (line: $0.element, id: "s\($0.offset)") } } ?? session.lines
        let back = sample == nil ? scroll.back : 0
        let end = max(0, all.count - back)
        let shown = Array(all[..<end].suffix(2))
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let fresh = sample != nil || back > 0 || scroll.hovering
                || context.date.timeIntervalSince(session.lastLineAt) < style.hideAfter
            let open = fresh && !shown.isEmpty
            let width = open ? Self.openWidth(notch: notch) : notch.width
            let height = open ? Self.openHeight(notch: notch, fontSize: fontSize) : notch.height
            ZStack(alignment: .bottom) {
                background(open: open)
                VStack(spacing: fontSize * 0.35) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        let age = shown.count - 1 - index
                        let look = back > 0 ? (blur: 0.0, opacity: 0.85, scale: 1.0) : style.look(age: age)
                        line(item.line)
                            .scaleEffect(look.scale, anchor: .bottom)
                            .blur(radius: look.blur)
                            .opacity(look.opacity)
                            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: fontSize * 0.6)), removal: .opacity))
                    }
                }
                .padding(.horizontal, Self.ear + 22)
                .padding(.bottom, 14)
                .opacity(open ? 1 : 0)
                .blur(radius: open || reduceMotion ? 0 : 6)
                // Text arrives once the island has mostly opened, and leaves first when it closes.
                .animation(open ? .easeOut(duration: 0.25).delay(0.12) : .easeOut(duration: 0.12), value: open)
                .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0), value: shown.map(\.id))
                if back > 0 {
                    Text("\(back) back").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.white.opacity(0.12), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, max(notch.height, 26) + 4).padding(.trailing, Self.ear + 14)
                }
            }
            .frame(width: width, height: height)
            .clipShape(NotchShape(ear: open ? Self.ear : 0, radius: open ? 22 : notch.height > 0 ? 8 : 0))
            .opacity(open || notch.width > 0 ? 1 : 0)
            // The island grows like a drop leaving the notch: a soft spring, a little give only on opening.
            .animation(reduceMotion ? .easeOut(duration: 0.2) : open ? .spring(duration: 0.5, bounce: 0.18) : .spring(duration: 0.4, bounce: 0),
                       value: open)
            .background(GeometryReader { geo in
                Color.clear.onAppear { if sample == nil { scroll.box = flipBox(geo.frame(in: .global), geo) } }
                    .onChange(of: geo.frame(in: .global)) { _, frame in if sample == nil { scroll.box = flipBox(frame, geo) } }
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(shown.last.map { "\($0.line.speaker): \($0.line.text)" } ?? "")
    }

    @ViewBuilder private func background(open: Bool) -> some View {
        if style.notchBackground == .glass && open {
            ZStack {
                BehindWindowBlur()
                // Solid where it meets the notch, melting into glass below.
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.42),
                                       .init(color: .black.opacity(0.35), location: 1)], startPoint: .top, endPoint: .bottom)
            }
        } else {
            Color.black
        }
    }

    private func line(_ line: LiveLine) -> some View {
        let speaker = style.showSpeaker
            ? Text("\(line.speaker)  ").foregroundColor(line.track == .mic ? SubtitleColors.you : SubtitleColors.them) : Text("")
        return (speaker + Text(line.text).foregroundColor(Color(hex: style.textColor)))
            .font(.system(size: fontSize, weight: .medium))
            .multilineTextAlignment(.center)
            .lineLimit(1)
            .truncationMode(.head)
            .frame(maxWidth: .infinity)
    }

    /// The scroll box in window coordinates (origin bottom left), for the overlay's pointer check.
    private func flipBox(_ frame: CGRect, _ geo: GeometryProxy) -> CGRect {
        guard let height = NSApp.windows.first(where: { $0.contentView is any ScrollHosting })?.contentView?.bounds.height else { return frame }
        return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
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
