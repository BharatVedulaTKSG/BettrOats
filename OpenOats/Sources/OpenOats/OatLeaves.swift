import AppKit
import SwiftUI

/// The BettrOats mark: three oat leaves, one up and two to the sides. Same geometry as the app icon
/// (`Icon/make_logo.py`, LEAVES), in a unit box with y down.
struct OatLeaves: Shape {
    /// (base x, base y, tip x, tip y, half-width)
    static let leaves: [(Double, Double, Double, Double, Double)] = [
        (0.500, 0.600, 0.500, 0.000, 0.190),
        (0.455, 0.985, 0.000, 0.580, 0.165),
        (0.545, 0.985, 1.000, 0.580, 0.165),
    ]

    func path(in rect: CGRect) -> Path { Path(Self.cgPath(in: rect)) }

    /// All three leaves, or only leaf `only`.
    static func cgPath(in rect: CGRect, flipped: Bool = false, only: Int? = nil) -> CGPath {
        let path = CGMutablePath()
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        for (i, (bx, by, tx, ty, w)) in leaves.enumerated() where only == nil || only == i {
            let dx = tx - bx, dy = ty - by, length = (dx * dx + dy * dy).squareRoot()
            let nx = -dy / length, ny = dx / length
            func p(_ t: Double, _ s: Double) -> CGPoint {
                let y = by + dy * t + ny * w * s
                return CGPoint(x: origin.x + (bx + dx * t + nx * w * s) * side, y: origin.y + (flipped ? 1 - y : y) * side)
            }
            path.move(to: p(0, 0))
            path.addCurve(to: p(1, 0), control1: p(0.18, 1.25), control2: p(0.70, 1.00))
            path.addCurve(to: p(0, 0), control1: p(0.70, -1.00), control2: p(0.18, -1.25))
            path.closeSubpath()
        }
        return path
    }
}

/// The mark as a status glyph. Idle is the app icon's leaves outlined, recording the same filled,
/// paused the side leaves drooped, Processing outlined with leaves filling in (`filled`).
enum MarkState: CaseIterable { case idle, recording, paused, processing }

extension OatLeaves {
    /// The glyph's leaves to fill and to stroke. `filled` overrides which leaves are filled while Processing.
    static func glyph(_ state: MarkState, in rect: CGRect, flipped: Bool = false, filled: Set<Int> = [0]) -> (fill: CGPath, stroke: CGPath) {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        // Side leaves turn about their base; negative droops them.
        let turn: CGFloat = switch state {
        case .paused: -0.24
        case .idle, .recording, .processing: 0
        }
        let fill = CGMutablePath(), stroke = CGMutablePath()
        for i in 0..<3 {
            var t = CGAffineTransform.identity
            if i > 0 {
                let base = CGPoint(x: origin.x + leaves[i].0 * side, y: origin.y + leaves[i].1 * side)
                t = CGAffineTransform(translationX: base.x, y: base.y).rotated(by: i == 1 ? turn : -turn).translatedBy(x: -base.x, y: -base.y)
            }
            if flipped { t = t.concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 2 * rect.midY)) }
            let leaf = cgPath(in: rect, only: i).copy(using: &t)!
            let filledLeaf = switch state {
            case .idle: false
            case .recording, .paused: true
            case .processing: filled.contains(i)
            }
            (filledLeaf ? fill : stroke).addPath(leaf)
        }
        return (fill, stroke)
    }
}

/// The status glyph in SwiftUI, in the foreground style. Processing fills the leaves one by one, side leaves first, in a
/// loop while `running` (static with Reduce Motion).
struct MarkGlyph: View {
    var state: MarkState
    var running = false

    var body: some View {
        if state == .processing, running, !Motion.reduced {
            TimelineView(.animation(minimumInterval: 0.3)) { context in
                let step = Int(context.date.timeIntervalSinceReferenceDate / 0.3) % 4
                glyph(Set([1, 2, 0].prefix(step)))
            }
        } else {
            glyph([0])
        }
    }

    private func glyph(_ filled: Set<Int>) -> some View {
        Canvas { context, size in
            let paths = OatLeaves.glyph(state, in: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1), filled: filled)
            context.fill(Path(paths.fill), with: .foreground)
            context.stroke(Path(paths.stroke), with: .foreground, style: StrokeStyle(lineWidth: max(1, size.width / 14), lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// The BettrOats mark as in the app icon: white leaves on a sage tile.
struct OatMark: View {
    var size: CGFloat

    static let sageTop = Color(red: 0.667, green: 0.753, blue: 0.624)
    static let sageBottom = Color(red: 0.435, green: 0.549, blue: 0.412)

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(LinearGradient(colors: [Self.sageTop, Self.sageBottom], startPoint: .top, endPoint: .bottom))
            .overlay {
                OatLeaves().fill(.white).frame(width: size * 0.586, height: size * 0.586).offset(y: -size * 0.01)
            }
            .shadow(color: .black.opacity(0.12), radius: size * 0.04, y: size * 0.02)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
