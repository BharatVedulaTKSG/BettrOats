import AppKit
import OatsCore
import SwiftUI

/// `BETTROATS_SNAPSHOTS_ONLY=subtitles` (see `Snapshots`): plays a scripted call (demo names only) into the subtitles
/// and the notch island, drawn offscreen, and saves stills plus frames caught in the middle of the motion: a word
/// fading in, the rows rolling up, the hover hole, reading back.
@MainActor
enum SubtitleSnapshots {
    /// What the stand-in stage shows; the script changes it as the call goes on.
    final class Stage: ObservableObject {
        @Published var lines: [LiveLine] = []
        @Published var style = SubtitleStyle()
        @Published var back = 0
        @Published var hover = false
    }

    static func run(into folder: URL) async {
        let stage = Stage()
        let size = CGSize(width: 1000, height: 320)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 40, y: 40), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: StageView(stage: stage).frame(width: size.width, height: size.height))
        window.orderFront(nil)
        await pause(0.8)
        var shot = 0
        func draw(_ name: String) {
            shot += 1
            Snapshots.draw(window, to: folder.appendingPathComponent(String(format: "subtitles-%02d-%@.png", shot, name)))
        }

        // Jane opens: the first words fade in where they land.
        await speak(stage, .system, "Jane Cooper", "Morning everyone, let's go through the launch checklist before Friday.") { chunk in
            if chunk == 1 { await pause(0.08); draw("first-words-fading-in") }
        }
        await pause(0.5)
        draw("first-line-final")
        // You answer: a new turn starts a new row with a quiet name.
        await speak(stage, .mic, nil, "Sounds good. I finished the onboarding screens last night.") { chunk in
            if chunk == 2 { await pause(0.12); draw("new-turn") }
        }
        await pause(0.5)
        // Marcus talks long enough to fill rows: the caption rolls up a row at a time. Frames along the way.
        var rolled = 0
        await speak(stage, .system, "Marcus Lee", "Great, can you share a demo on Thursday so design can sign off on the Keycloak login flow, and then we ship it to the pilot customers?") { chunk in
            guard rolled < 3, chunk >= 3 else { return }
            for t in [0.05, 0.15, 0.3] {
                await pause(t == 0.05 ? 0.05 : t - (t == 0.15 ? 0.05 : 0.15))
                draw("rolling-\(chunk)-at-\(Int(t * 1000))ms")
            }
            rolled += 1
        }
        await pause(0.8)
        draw("settled")
        // The pointer over the words opens a hole to what's beneath.
        let look = CaptionLook(stage.style)
        let height = SubtitleView.height(look, rows: SubtitleView.rows(stage.style))
        SubtitlePointer.shared.location = CGPoint(x: look.measure * 0.42,
                                                  y: height - SubtitleView.shadowRoom(look).height - SubtitleView.padding(look).height - look.pitch * 1.2)
        stage.hover = true
        await pause(0.6)
        draw("hover-hole")
        stage.hover = false
        SubtitlePointer.shared.location = nil
        await pause(0.5)
        // Reading back two lines.
        stage.back = 2
        await pause(0.7)
        draw("reading-back")
        stage.back = 0
        await pause(0.6)
        // Slow motion (8x), for checking the motion frame by frame: words fading in, then the rows rolling up.
        stage.lines = Array(stage.lines.prefix(1))
        await pause(0.8)
        CaptionStack.slowMotion = 8
        stage.lines.append(LiveLine(kind: .partial, track: .mic, start: 50, end: 51, text: "Sounds good.", name: nil))
        for fraction in [0.0, 0.25, 0.5, 1.0] {
            await pause(fraction == 0 ? 0.03 : 0.25 * CaptionStack.fadeIn * 8)
            draw("slow-fade-\(Int(fraction * 100))pct")
        }
        await pause(0.5)
        stage.lines[1].text = "Sounds good. I finished the onboarding screens last night, and the Keycloak login flow passed QA this morning."
        for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
            await pause(fraction == 0 ? 0.03 : 0.25 * CaptionStack.roll * 8)
            draw("slow-roll-\(Int(fraction * 100))pct")
        }
        // The recogniser rewriting the end of the line it already showed: "last" becomes "last night," while new
        // words arrive. The rewritten word must change in place, at full strength, while only the new ones fade.
        stage.lines[1].text = "Sounds good. I finished the onboarding screens last"
        await pause(4)
        stage.lines[1].text = "Sounds good. I finished the onboarding screens last night, and the"
        for fraction in [0.0, 0.5] {
            await pause(fraction == 0 ? 0.03 : 0.5 * CaptionStack.fadeIn * 8)
            draw("slow-rewrite-\(Int(fraction * 100))pct")
        }
        CaptionStack.slowMotion = 1
        await pause(0.5)
        // Without a background (text and a shadow only); the backing above hugs the rows that have text.
        stage.style.backgroundOpacity = 0
        stage.lines = []
        await pause(0.3)
        await speak(stage, .system, "Jane Cooper", "One more thing: the release notes.") { _ in }
        await pause(0.6)
        draw("no-background-one-row")
        await speak(stage, .mic, nil, "I'll draft them today and share the link in the channel.") { _ in }
        await pause(0.8)
        draw("no-background-two-turns")
        window.close()

        // The notch island, over the top of a stand-in desktop (without its glass, which only draws on a screen).
        NotchView.glass = false
        let notch = CGSize(width: 190, height: 32)
        let notchStage = Stage()
        notchStage.lines = stage.lines
        let islandSize = CGSize(width: NotchView.openWidth(notch: notch) + 80, height: 150)
        let island = NSWindow(contentRect: CGRect(origin: CGPoint(x: 40, y: 400), size: islandSize), styleMask: .borderless, backing: .buffered, defer: false)
        island.isReleasedWhenClosed = false
        island.contentView = NSHostingView(rootView: ZStack(alignment: .top) {
            Desktop()
            NotchView(session: .shared, settings: .shared, sample: notchStage.lines, notch: notch)
        }.frame(width: islandSize.width, height: islandSize.height))
        island.orderFront(nil)
        await pause(1)
        let saved = SettingsModel.shared.settings.subtitleStyle
        for fade in [0.55, 0.15] {
            SettingsModel.shared.settings.subtitleStyle.notchFade = fade
            await pause(0.6)
            Snapshots.draw(island, to: folder.appendingPathComponent("notch-island-fade-\(Int(fade * 100)).png"))
        }
        SettingsModel.shared.settings.subtitleStyle = saved
        island.close()
    }

    /// One line as a recogniser delivers it: a few words at a time as a partial, then the final. `chunk` is called
    /// after each partial lands (1-based), so the caller can draw frames mid-motion.
    private static func speak(_ stage: Stage, _ track: Track, _ name: String?, _ text: String, chunk: (Int) async -> Void) async {
        let words = text.split(separator: " ").map(String.init)
        let start = Double(stage.lines.count) * 4
        let index = stage.lines.count
        var shown = 0, n = 0
        let sizes = [2, 3, 2, 3, 2, 3]
        while shown < words.count {
            shown = min(words.count, shown + sizes[n % sizes.count])
            n += 1
            // Like Parakeet, a partial's last word often lacks the punctuation the next update gives it.
            var said = Array(words.prefix(shown))
            if shown < words.count, let last = said.last { said[said.count - 1] = last.trimmingCharacters(in: .punctuationCharacters) }
            let line = LiveLine(kind: .partial, track: track, start: start, end: start + Double(shown) * 0.35,
                                text: said.joined(separator: " "), name: name)
            if stage.lines.count > index { stage.lines[index] = line } else { stage.lines.append(line) }
            await chunk(n)
            await pause(0.5)
        }
        stage.lines[index].kind = .final
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(max(0, seconds))) }

    private struct StageView: View {
        @ObservedObject var stage: Stage

        var body: some View {
            ZStack(alignment: .bottom) {
                Desktop()
                SubtitleView(session: .shared, settings: .shared, sample: stage.lines, styleOverride: stage.style,
                             sampleBack: stage.back, sampleHover: stage.hover)
                    .padding(.bottom, 20)
            }
        }
    }

    /// A busy stand-in screen: a shared slide with lines of text, so the subtitles have something to sit on.
    private struct Desktop: View {
        var body: some View {
            ZStack {
                LinearGradient(colors: [Color(red: 0.84, green: 0.88, blue: 0.80), Color(red: 0.55, green: 0.66, blue: 0.62)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RoundedRectangle(cornerRadius: 14).fill(.white.opacity(0.85))
                    .padding(.horizontal, 90).padding(.vertical, 24)
                Color.clear.overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Launch checklist").font(.system(size: 30, weight: .bold)).foregroundStyle(.black.opacity(0.8))
                    ForEach(["Onboarding screens signed off", "Keycloak login flow tested", "Release notes drafted",
                             "Pilot customers invited", "Support rota for launch week"], id: \.self) { item in
                        Text("•  \(item)").font(.system(size: 20)).foregroundStyle(.black.opacity(0.65))
                    }
                }
                .padding(.horizontal, 130).padding(.vertical, 50)
                }
                .clipped()
            }
        }
    }
}
