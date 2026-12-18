import OatsCore
import SwiftUI

/// One leaf of the mark as a grain: tip up, its base on the origin, `height` tall.
@MainActor func oatGrain(height: CGFloat) -> Path {
    let side = height / 0.6 // the top leaf runs from y 0 to 0.6 of the mark's box
    return Path(OatLeaves.cgPath(in: CGRect(x: -side / 2, y: -side * 0.6, width: side, height: side), only: 0))
}

/// A value pulled toward a target by a spring, stepped by hand so it can be drawn from fixed state.
/// `response` is about the time to get there (s); `damping` 1 is critical, below 1 overshoots.
struct Spring1 {
    var x: Double = 0
    var v: Double = 0

    mutating func step(to target: Double, _ dt: Double, response: Double, damping: Double) {
        let k = pow(2 * .pi / response, 2), c = 4 * .pi * damping / response
        var left = dt
        while left > 0 {
            let h = min(left, 1.0 / 240)
            v += (-k * (x - target) - c * v) * h
            x += v * h
            left -= h
        }
    }
}

/// Your level and the call's as a short row of grains: the left half is your microphone, the right half the call's
/// audio, each leaning outwards as it lifts. One source (a Self-recording) fills the whole row. Each grain rides a
/// slightly bouncy spring, so a loud peak overshoots a touch and settles. Redrawn at 30 Hz only while `running`.
struct OatLevelStrip: View {
    let level: (Track) -> Float
    var split = true
    let running: Bool
    /// A fixed moment for snapshots, `age` seconds after the levels arrived from silence.
    var time: Double?
    var age = 2.0
    @State private var springs = LevelSprings()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !running || time != nil || Motion.reduced)) { context in
            let t = time ?? context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                let grain = oatGrain(height: size.height * 0.92)
                let count = max(2, Int(size.width / 9) / 2 * 2), half = count / 2
                let step = size.width / CGFloat(count)
                let levels = [Track.mic: level(.mic), .system: split ? level(.system) : level(.mic)]
                let targets = (0..<count).map { i in
                    let left = i < half
                    let from = Double(left ? half - 1 - i : i - half) / Double(half) // 0 at the middle
                    let heard = Double(levels[left || !split ? .mic : .system] ?? 0).squareRoot()
                    let wobble = Motion.reduced ? 1 : 0.85 + 0.15 * sin(Double(i) * 1.9 + t * 5)
                    return min(1, max(0, heard * wobble * (1.25 - 0.6 * from)))
                }
                let lifts = Motion.reduced ? targets : time == nil ? springs.step(targets, at: t) : LevelSprings.settled(targets, after: age)
                for i in 0..<count {
                    let left = i < half, lift = min(1.15, max(0, lifts[i]))
                    let x = (CGFloat(i) + 0.5) * step + (left ? -1.5 : 1.5)
                    let transform = CGAffineTransform(translationX: x, y: size.height)
                        .rotated(by: Motion.reduced ? 0 : (left ? -1 : 1) * 0.45 * lift)
                        .scaledBy(x: 0.34 + 0.66 * lift, y: 0.34 + 0.66 * lift)
                    canvas.fill(grain.applying(transform), with: .color(Theme.accent.opacity(0.3 + 0.7 * min(1, lift))))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// One under-damped spring per grain of the level strip (a couple of dozen: nothing to measure).
final class LevelSprings {
    private var lifts: [Spring1] = []
    private var last: Double?

    func step(_ targets: [Double], at t: Double) -> [Double] {
        if lifts.count != targets.count { lifts = targets.map { Spring1(x: $0) } }
        let dt = last.map { min(0.1, max(0, t - $0)) } ?? 0
        last = t
        for i in lifts.indices { lifts[i].step(to: targets[i], dt, response: 0.16, damping: 0.55) }
        return lifts.map(\.x)
    }

    /// From silence, `seconds` after `targets` arrived: deterministic, for snapshots.
    static func settled(_ targets: [Double], after seconds: Double) -> [Double] {
        targets.map { target in
            var s = Spring1()
            s.step(to: target, seconds, response: 0.16, damping: 0.55)
            return s.x
        }
    }
}

/// Notes are ready: six grains fly in on curved paths and land in the mark, which takes the
/// landing with a small thud (1 → 1.06 → 1) and fades. Once, 0.86 s; nothing with Reduce Motion. `at` draws one
/// moment (seconds in) for snapshots.
struct HarvestSweep: View {
    var at: Double?
    var done: () -> Void = {}
    @State private var start = Date()

    static let duration = 0.86
    private static let land = 0.46
    /// Where each grain starts, from the mark, its turn, its bend and its delay.
    private static let grains: [(CGFloat, CGFloat, Double, CGFloat, Double)] = [
        (-64, -16, -0.9, 18, 0), (-44, 18, 0.6, -14, 0.03), (-24, -24, -0.3, 10, 0.06),
        (32, -20, 0.8, -12, 0.02), (52, 14, -0.5, 16, 0.05), (70, -6, 1.1, -20, 0.08),
    ]

    var body: some View {
        Group {
            if let at {
                frame(at)
            } else {
                TimelineView(.animation) { context in frame(context.date.timeIntervalSince(start)) }
            }
        }
        .frame(width: 150, height: 56)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            guard at == nil else { return }
            guard !Motion.reduced else { return done() }
            start = Date()
            try? await Task.sleep(for: .seconds(Self.duration))
            done()
        }
    }

    private func frame(_ e: Double) -> some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let grain = oatGrain(height: 12)
            for (x, y, turn, bend, delay) in Self.grains {
                func at(_ p: Double) -> (CGPoint, Double) {
                    let c = min(1, max(0, p)), eased = c < 0.5 ? 4 * c * c * c : 1 - pow(-2 * c + 2, 3) / 2
                    let s = CGPoint(x: centre.x + x, y: centre.y + y)
                    // A quadratic curve bent sideways off the straight line.
                    let length = max(1, hypot(x, y))
                    let control = CGPoint(x: (s.x + centre.x) / 2 - y / length * bend, y: (s.y + centre.y) / 2 + x / length * bend)
                    let q = CGFloat(eased), r = 1 - q
                    return (CGPoint(x: r * r * s.x + 2 * r * q * control.x + q * q * centre.x,
                                    y: r * r * s.y + 2 * r * q * control.y + q * q * centre.y), eased)
                }
                let p = (e - delay) / (Self.land - 0.08)
                guard p < 1 else { continue }
                let shown = min(1, max(0, p + 0.25) / 0.25)
                let (point, eased) = at(p)
                let transform = CGAffineTransform(translationX: point.x, y: point.y + 6)
                    .rotated(by: turn * (1 - eased))
                    .scaledBy(x: 1 - 0.45 * eased, y: 1 - 0.45 * eased)
                context.fill(grain.applying(transform), with: .color(Theme.accent.opacity(0.85 * shown)))
            }
            let m = e - Self.land
            guard m >= 0 else { return }
            let thud = 1 + 0.15 * exp(-m * 9) * sin(m * 24) - 0.2 * exp(-m * 30)
            let fade = e < Self.duration - 0.16 ? 1 : max(0, (Self.duration - e) / 0.16)
            let side = 16 * thud
            context.fill(Path(OatLeaves.cgPath(in: CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side))),
                         with: .color(Theme.accent.opacity(fade)))
        }
    }
}

/// Meetings whose harvest played this session: it never plays twice for one.
@MainActor enum Harvest {
    static var played: Set<String> = []
}
