import SwiftUI

/// A 7 × 7 pixel glyph drawn from bitmap rows (`#` lit); unlit cells at 10%.
struct DotGlyph: View {
    let rows: [String]
    var color: Color = Theme.accent
    var opacity = 1.0
    var cell: CGFloat = 3

    static let check = [".......", "......#", ".....#.", "#...#..", ".#.#...", "..#....", "......."]
    static let wave = ["...#...", "...#...", ".#.#.#.", ".#.#.#.", ".#.#.#.", "...#...", "...#..."]
    static let speakers = ["..##...", "..##...", ".......", ".####..", ".####.#", "......#", "....###"]
    static let merge = [".......", "##.....", "..#....", "...####", "..#....", "##.....", "......."]
    static let notes = [".......", "######.", ".......", "####...", ".......", "#####..", "......."]

    var body: some View {
        Canvas { context, _ in
            for (y, row) in rows.enumerated() {
                for (x, bit) in row.enumerated() {
                    let rect = CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell - 0.5, height: cell - 0.5)
                    context.fill(Path(rect), with: .color(color.opacity(bit == "#" ? opacity : 0.1)))
                }
            }
        }
        .frame(width: cell * 7, height: cell * 7)
        .accessibilityHidden(true)
    }
}

/// Five rows of dots with a wave travelling through them; still with Reduce Motion or while the window is inactive.
struct DotWave: View {
    var columns = 32
    @Environment(\.controlActiveState) private var active

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: Motion.reduced || active == .inactive)) { timeline in
            let t = Motion.reduced ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, _ in
                for c in 0..<columns {
                    let x = Double(c)
                    let height = abs(sin(x * 0.42 - t * 3) * cos(x * 0.13 + 0.6 - t * 0.7)) * 2.6
                    for r in 0..<5 {
                        let lit = abs(Double(r - 2)) <= height, d: CGFloat = lit ? 4 : 2.2
                        let rect = CGRect(x: 3 + CGFloat(c) * 6 - d / 2, y: 3 + CGFloat(r) * 6 - d / 2, width: d, height: d)
                        context.fill(Path(ellipseIn: rect), with: .color(lit ? Theme.accent : Theme.ink2.opacity(0.16)))
                    }
                }
            }
        }
        .frame(width: CGFloat(columns) * 6, height: 30)
        .accessibilityHidden(true)
    }
}

/// The mark as dots: `OatLeaves` sampled on an n × n grid, flat accent. With `reveal` it fills in once, ring by ring
/// from the centre (0.6 s, ease-out, once the page has faded in), then stays a still drawing; with Reduce Motion it starts finished. Large sizes
/// only (onboarding); small places keep the leaves.
struct DotMark: View {
    var size: CGFloat = 72
    var n = 15
    @State private var front: Double

    init(size: CGFloat = 72, n: Int = 15, reveal: Bool = false) {
        self.size = size
        self.n = n
        _front = State(initialValue: reveal && !Motion.reduced ? 0 : 1)
    }

    var body: some View {
        DotMarkDrawing(n: n, front: front)
            .frame(width: size, height: size)
            .onAppear { if front < 1 { withAnimation(.easeOut(duration: 0.6).delay(0.25)) { front = 1 } } }
            .accessibilityHidden(true)
    }
}

/// One frame of `DotMark`: dots out to ring `front` (0...1 of the furthest ring) drawn, the ring at the front growing.
struct DotMarkDrawing: View, Animatable {
    let n: Int
    var front: Double
    nonisolated var animatableData: Double {
        get { front }
        set { front = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let g = size.width / CGFloat(n), mid = Double(n - 1) / 2
            let leaves = OatLeaves.cgPath(in: CGRect(origin: .zero, size: size))
            let reach = front * (mid * 2.squareRoot() + 1)
            for r in 0..<n {
                for c in 0..<n {
                    let p = CGPoint(x: (CGFloat(c) + 0.5) * g, y: (CGFloat(r) + 0.5) * g)
                    let grown = min(1, reach - hypot(Double(c) - mid, Double(r) - mid).rounded())
                    guard grown > 0, leaves.contains(p) else { continue }
                    let d = g * 0.76 * grown
                    context.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)), with: .color(Theme.accent))
                }
            }
        }
    }
}

/// A bounded grid of small dots for empty panes. Dots within 62 pt of the pointer swell and take the accent, and
/// settle back when it leaves. Nothing runs without a pointer: it draws only when the pointer moves.
struct DotGrid: View {
    @State private var pointer: CGPoint
    @State private var near: Double

    /// `pointer`: a fixed pointer, for snapshots.
    init(pointer: CGPoint? = nil) {
        _pointer = State(initialValue: pointer ?? .zero)
        _near = State(initialValue: pointer == nil ? 0 : 1)
    }

    var body: some View {
        DotGridDrawing(pointer: pointer, near: near)
            .frame(maxWidth: 324).frame(height: 108)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase {
                    pointer = point
                    if near < 1 { withAnimation(Motion.reduced ? nil : .easeOut(duration: 0.2)) { near = 1 } }
                } else {
                    withAnimation(Motion.reduced ? nil : .easeOut(duration: 0.35)) { near = 0 }
                }
            }
            .accessibilityHidden(true)
    }
}

private struct DotGridDrawing: View, Animatable {
    let pointer: CGPoint
    var near: Double
    nonisolated var animatableData: Double {
        get { near }
        set { near = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let pitch: CGFloat = 12, columns = Int(size.width / pitch), rows = Int(size.height / pitch)
            let x0 = (size.width - CGFloat(columns - 1) * pitch) / 2, y0 = (size.height - CGFloat(rows - 1) * pitch) / 2
            for c in 0..<columns {
                for r in 0..<rows {
                    let p = CGPoint(x: x0 + CGFloat(c) * pitch, y: y0 + CGFloat(r) * pitch)
                    let k = near * max(0, 1 - hypot(p.x - pointer.x, p.y - pointer.y) / 62)
                    let d = 2.2 + 5.8 * k
                    let dot = Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d))
                    context.fill(dot, with: .color(k > 0 ? Theme.accent.opacity(0.2 + 0.8 * k) : Theme.ink3.opacity(0.3)))
                }
            }
        }
    }
}
