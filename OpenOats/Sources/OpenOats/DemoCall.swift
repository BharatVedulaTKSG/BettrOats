import OatsCore
import SwiftUI

/// The scripted call that plays during onboarding, to show BettrOats working: who is speaking (the waveforms) and
/// the live subtitles, which trail the voice the way real transcription does. Each step has its own short exchange.
@MainActor
final class DemoCall: ObservableObject {
    @Published private(set) var lines: [LiveLine] = []
    @Published private(set) var speaking: Track?
    private var task: Task<Void, Never>?
    /// The whole text of the line being spoken, so an interrupted line can finish instead of vanishing.
    private var pending: String?
    private var clock: TimeInterval = 0

    typealias Script = [(Track, String)]

    static func script(for step: OnboardingView.Step, term: String?) -> Script {
        switch step {
        case .welcome: [
            (.system, "Morning! Are you recording this?"),
            (.mic, "Yes, with BettrOats. It transcribes on my Mac."),
            (.system, "So nothing leaves your laptop?"),
            (.mic, "Nothing, unless I ask Claude about it."),
        ]
        case .permissions: [
            (.system, "How does it hear both of us?"),
            (.mic, "My mic for me, and the call's audio for you."),
            (.system, "And it knows my name from Teams?"),
            (.mic, "It reads who's in the call. Never your chats."),
        ]
        case .claude: [
            (.system, "Can you send me the decisions afterwards?"),
            (.mic, "I'll ask Claude to summarise this call."),
            (.system, "Even what we said last week?"),
            (.mic, "It can search every meeting."),
        ]
        case .vocabulary: [
            (.system, "Will it spell \(term ?? "Keycloak") right?"),
            (.mic, "It's in my vocabulary, so yes."),
        ]
        case .done: [
            (.system, "Looks like you're all set."),
            (.mic, "And it stops recording when the call ends."),
        ]
        }
    }

    /// Plays `script` from the top; a line still being spoken finishes at once.
    func play(_ script: Script) {
        task?.cancel()
        finishLine()
        task = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(550))) != nil else { return }
            for (track, text) in script {
                guard let self, await self.say(text, track) else { return }
                guard (try? await Task.sleep(for: .milliseconds(450))) != nil else { return }
            }
        }
    }

    func stop() {
        task?.cancel()
        finishLine()
    }

    /// One line: the voice starts, words follow a beat later in small chunks, the voice stops, the line turns final.
    private func say(_ text: String, _ track: Track) async -> Bool {
        let reduced = Motion.reduced
        withAnimation(.easeOut(duration: 0.15)) { speaking = track }
        guard (try? await Task.sleep(for: .milliseconds(reduced ? 300 : 600))) != nil else { return false }
        let words = text.split(separator: " ").map(String.init)
        pending = text
        let start = clock
        lines.append(LiveLine(kind: .partial, track: track, start: start, end: start, text: reduced ? text : ""))
        if lines.count > 12 { lines.removeFirst(lines.count - 12) }
        var shown = reduced ? words.count : 0
        // Recognisers emit a word or a few at a time, not letter by letter.
        let chunks = [1, 2, 1, 3, 2, 1, 2]
        var c = 0
        while shown < words.count {
            shown = min(words.count, shown + chunks[c % chunks.count])
            c += 1
            update(words.prefix(shown).joined(separator: " "), final: false)
            guard (try? await Task.sleep(for: .milliseconds(260))) != nil else { return false }
        }
        guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return false }
        withAnimation(.easeOut(duration: 0.35)) { speaking = nil }
        guard (try? await Task.sleep(for: .milliseconds(350))) != nil else { return false }
        update(text, final: true)
        pending = nil
        clock += Double(words.count) * 0.35 + 1
        return true
    }

    private func update(_ text: String, final: Bool) {
        guard var line = lines.last else { return }
        line.text = text
        line.kind = final ? .final : .partial
        line.end = line.start + Double(text.split(separator: " ").count) * 0.35
        lines[lines.count - 1] = line
    }

    private func finishLine() {
        if let pending { update(pending, final: true) }
        pending = nil
        withAnimation(.easeOut(duration: 0.35)) { speaking = nil }
    }
}

/// The call at the top of the screen: you and the other side, each with a waveform that moves while they speak.
struct CallStrip: View {
    @ObservedObject var call: DemoCall

    var body: some View {
        HStack(spacing: 12) {
            Participant(name: "You", initial: "Y", color: SubtitleColors.you, deep: Color(red: 0.27, green: 0.55, blue: 0.40),
                        speaking: call.speaking == .mic)
            Participant(name: "Jane", initial: "J", color: SubtitleColors.them, deep: Color(red: 0.33, green: 0.45, blue: 0.80),
                        speaking: call.speaking == .system)
        }
        .accessibilityHidden(true)
    }
}

private struct Participant: View {
    let name: String, initial: String
    let color: Color
    /// A darker shade, for the avatar and bars on the light backdrop.
    let deep: Color
    let speaking: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(initial).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(deep.gradient, in: Circle())
                .overlay(Circle().strokeBorder(color, lineWidth: speaking ? 2 : 0).padding(-3))
            Text(name).font(.callout.weight(.semibold)).frame(minWidth: 44, alignment: .leading)
            WaveBars(level: speaking ? 1 : 0, color: deep)
                .frame(width: 74, height: 24)
        }
        .padding(.leading, 6).padding(.trailing, 14).padding(.vertical, 6)
        .background(.background.opacity(0.62), in: Capsule())
        .overlay(Capsule().strokeBorder(speaking ? color.opacity(0.8) : .white.opacity(0.5), lineWidth: 1))
        .shadow(color: color.opacity(speaking ? 0.35 : 0), radius: 12, y: 4)
        // The ring, the border and the glow move with the bars: one "speaking" moment.
        .animation(speaking ? .easeOut(duration: 0.15) : .easeOut(duration: 0.35), value: speaking)
    }
}

/// Bars that dance while `level` is up. `level` animates (attack fast, release slower), so speech fades in and out
/// rather than switching; at rest the bars sit still and the timeline pauses.
private struct WaveBars: View, Animatable {
    var level: Double
    let color: Color
    nonisolated var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    private static let count = 14

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: level < 0.01 || Motion.reduced)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2.4) {
                ForEach(0..<Self.count, id: \.self) { i in
                    Capsule().fill(color.opacity(0.35 + 0.65 * level))
                        .frame(width: 3, height: max(3, 24 * height(i, t)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Louder in the middle, uneven over time, like a voice.
    private func height(_ i: Int, _ t: Double) -> Double {
        let x = Double(i)
        let shape = 0.55 + 0.45 * sin(.pi * (x + 0.5) / Double(Self.count))
        guard !Motion.reduced else { return 0.15 + level * 0.55 * shape }
        let wobble = abs(sin(t * (6.3 + x.truncatingRemainder(dividingBy: 4)) + x * 1.7) * 0.7 + sin(t * 2.3 + x * 0.6) * 0.3)
        return 0.14 + level * shape * min(1, wobble) * 0.86
    }
}
