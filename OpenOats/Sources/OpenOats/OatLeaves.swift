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
