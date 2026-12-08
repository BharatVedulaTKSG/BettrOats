import AppKit
import OatsCore
import SwiftUI

/// The live preview of the Meeting being recorded (ADR 0007): an `oats live <id>` child whose JSON lines arrive here.
/// Finals stay; each track's partial is replaced as it grows and dropped when its final lands.
@MainActor
final class LiveSession: ObservableObject {
    static let windowID = "live"

    @Published private(set) var finals: [LiveLine] = []
    @Published private(set) var partials: [Track: LiveLine] = [:]
    /// Set when the child can't run (an unsupported language, a model that won't load).
    @Published private(set) var problem: String?
    @Published private(set) var meetingID: String?
    @Published private(set) var startedAt: Date?
    @Published private(set) var running = false
    /// Turned off with the switch during a recording (before a screen share, say); lines stop until it's on again.
    @Published private(set) var paused = false
    /// When the last line arrived or changed; the subtitles fade out after a stretch of silence.
    @Published private(set) var lastLineAt = Date.distantPast

    private var child: Process?
    private var buffer = Data()
    /// Each line's id, kept from its first partial to its final so the views never see it leave and come back.
    private var finalIDs: [String] = []
    private var partialIDs: [Track: String] = [:]
    private var nextID = 0

    /// Starts the child for a Meeting that just started recording. Lines already in its `live.jsonl` (none for a new
    /// Meeting) are shown first.
    func start(_ folder: MeetingFolder, startedAt: Date, child process: Process) {
        stop()
        finals = folder.readLiveLines()
        finalIDs = finals.indices.map { "f\($0)" }
        nextID = finals.count
        partials = [:]
        partialIDs = [:]
        problem = nil
        paused = false
        meetingID = folder.id
        self.startedAt = startedAt
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            Task { @MainActor in LiveSession.shared.receive(data) }
        }
        process.terminationHandler = { process in
            let failed = process.terminationReason == .exit && process.terminationStatus != 0
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(separator: "\n").last.map { $0.replacingOccurrences(of: "oats: ", with: "") }
            output.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in LiveSession.shared.ended(process, failed ? message ?? "The live transcript stopped." : nil) }
        }
        do {
            try process.run()
            child = process
            running = true
        } catch {
            problem = "Couldn't start the live transcript: \(error.localizedDescription)"
        }
    }

    /// At Stop: the child exits on its own once the Meeting leaves `recording`, after its last lines. It's killed only
    /// if it hangs, so Processing gets the Neural Engine.
    func finish() {
        paused = false
        guard let child else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak child] in
            if child?.isRunning == true { child?.terminate() }
        }
    }

    func stop() {
        child?.terminate()
        child = nil
        running = false
    }

    /// The switch went off mid-recording: stop transcribing now, keep what's shown.
    func pause() {
        stop()
        partials = [:]
        partialIDs = [:]
        paused = true
    }

    static let shared = LiveSession()

    private func newID() -> String {
        nextID += 1
        return "l\(nextID)"
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if let live = LiveLine.decode(Data(line)) { apply(live) }
        }
    }

    private func apply(_ line: LiveLine) {
        lastLineAt = Date()
        switch line.kind {
        case .partial:
            // An empty partial withdraws the one shown (Mic-track speech that turned out to be an echo of Them).
            if line.text.isEmpty {
                partials[line.track] = nil
                partialIDs[line.track] = nil
            } else {
                if partials[line.track] == nil { partialIDs[line.track] = newID() }
                partials[line.track] = line
            }
        case .final:
            // The final takes over its partial's id: on screen the line just settles.
            var id: String?
            if let partial = partials[line.track], partial.start <= line.end {
                partials[line.track] = nil
                id = partialIDs.removeValue(forKey: line.track)
            }
            finalIDs.append(id ?? newID())
            finals.append(line)
        }
    }

    /// A child that was replaced (paused, then on again) may report after its successor started; that's ignored.
    private func ended(_ process: Process, _ problem: String?) {
        guard child == nil || child === process else { return }
        child = nil
        running = false
        partials = [:]
        partialIDs = [:]
        if let problem { self.problem = problem }
    }

    /// Finals and partials in time order; a partial is the last thing its track said.
    var lines: [(line: LiveLine, id: String)] {
        let all = zip(finals, finalIDs).map { ($0, $1) }
            + partials.map { ($0.value, partialIDs[$0.key] ?? "p\($0.key.rawValue)") }
        return all.sorted { $0.0.start < $1.0.start }.map { (line: $0.0, id: $0.1) }
    }
}

/// The Live transcript window: time, speaker and text, newest at the bottom, following along unless you scroll up.
struct LiveTranscriptWindow: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var model: AppModel
    @State private var follow = true

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.line.frame(height: 1)
            if let problem = session.problem {
                banner(problem)
            }
            transcript
        }
        .frame(minWidth: 420, minHeight: 320)
        .background(Theme.canvas)
        .background(HiddenFromCapture())
    }

    private var header: some View {
        HStack(spacing: Theme.s3) {
            if session.running {
                LiveDot()
                Text("Live").font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.recording)
            } else if session.paused {
                Image(systemName: "pause.fill").foregroundStyle(Theme.ink2).accessibilityHidden(true)
                Text("Paused").font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.ink2)
                Button("Resume") { SettingsModel.shared.settings.liveTranscript = true }
                    .buttonStyle(PillButtonStyle(tint: Theme.accent, filled: false))
            } else {
                Text(session.finals.isEmpty ? "Live transcript" : "Recording ended")
                    .font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.ink2)
            }
            Spacer()
            if session.running, let startedAt = session.startedAt {
                Text(startedAt, style: .timer).font(Theme.meta.monospacedDigit()).foregroundStyle(Theme.ink2)
            }
            Button { follow.toggle() } label: {
                Image(systemName: follow ? "arrow.down.to.line.compact" : "pause")
            }
            .buttonStyle(QuietButtonStyle(square: true))
            .help(follow ? "Following the conversation. Click to stop scrolling." : "Click to follow the conversation again.")
            if model.recorder != nil {
                Button("Stop") { model.stop() }
                    .buttonStyle(PillButtonStyle(tint: Theme.recording))
            }
        }
        .padding(.horizontal, Theme.s4).padding(.vertical, Theme.s3)
        .padding(.top, Theme.s4) // under the hidden title bar's traffic lights
    }

    private func banner(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.attention)
            Text(text).font(Theme.meta).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.s3).frame(maxWidth: .infinity, alignment: .leading)
        .card(Theme.attention, radius: Theme.r2)
        .padding(Theme.s4)
    }

    private var transcript: some View {
        let lines = session.lines
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if lines.isEmpty {
                        empty
                    }
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, item in
                        let continued = index > 0 && lines[index - 1].line.track == item.line.track
                        LiveRow(line: item.line, continued: continued)
                            .id(item.id)
                            .transition(Theme.rise)
                    }
                    Color.clear.frame(height: Theme.s4).id("end")
                }
                .padding(.horizontal, Theme.s5)
                .frame(maxWidth: Theme.measure + 2 * Theme.s5, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(Theme.gentle, value: lines.map(\.id))
            }
            // Scrolling yourself stops the following, so new lines never pull you away from what you're reading;
            // scrolling back down to the end picks it up again.
            // (Read from the offset, so a mouse wheel counts as well as a trackpad: the offset goes up only when the
            // reader scrolls up, never when lines are added below.)
            .onScrollGeometryChange(for: ScrollSpot.self) { geo in
                ScrollSpot(offset: geo.contentOffset.y, content: geo.contentSize.height,
                           atEnd: geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 32)
            } action: { old, new in
                if new.offset < old.offset - 1, new.content == old.content { follow = false }
                else if new.atEnd, !old.atEnd, !follow { follow = true }
            }
            .onChange(of: lines.map { "\($0.id)\($0.line.text.count)" }) {
                guard follow else { return }
                withAnimation(Theme.gentle) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            Text(session.running ? "Listening…" : "Nothing yet").font(Theme.heading).foregroundStyle(Theme.ink)
            Text(session.running
                ? "Lines appear a few seconds after someone speaks. The Meeting file is written from the full recording after you stop."
                : "Start a recording and the conversation shows up here as it happens.")
                .font(Theme.ui).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Theme.s6)
    }
}

/// Where the Live window's transcript is scrolled to.
private struct ScrollSpot: Equatable {
    var offset: CGFloat
    var content: CGFloat
    var atEnd: Bool
}

/// One line: time and speaker in a narrow gutter, the text at reading size. A partial is quieter, with a caret.
private struct LiveRow: View {
    let line: LiveLine
    let continued: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s4) {
            VStack(alignment: .trailing, spacing: 2) {
                if !continued {
                    Text(line.speaker).font(Theme.eyebrow).textCase(.uppercase).tracking(0.6)
                        .foregroundStyle(MeetingFileView.color(line.speaker))
                }
                Text(Self.time(line.start)).font(Theme.mono).foregroundStyle(Theme.ink3)
            }
            .frame(width: 52, alignment: .trailing)
            (Text(line.text) + Text(line.kind == .partial ? " ▍" : "").foregroundColor(MeetingFileView.color(line.speaker)))
                .font(Theme.reading)
                .foregroundStyle(line.kind == .partial ? Theme.ink2 : Theme.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, continued ? Theme.s2 : Theme.s4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(line.speaker) at \(Self.time(line.start)): \(line.text)\(line.kind == .partial ? ", still speaking" : "")")
    }

    static func time(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// Asks macOS to leave this window out of screen captures and shares (`NSWindow.sharingType = .none`). Apps that capture
/// with ScreenCaptureKit on macOS 15 and later can still include it, which is why the menu bar switch exists.
private struct HiddenFromCapture: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Accessor() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Accessor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.sharingType = .none
        }
    }
}

/// A recording-red dot that breathes while the transcript is live (still with Reduce Motion).
private struct LiveDot: View {
    @State private var on = false

    var body: some View {
        Circle().fill(Theme.recording).frame(width: 8, height: 8)
            .opacity(Theme.reduceMotion ? 1 : (on ? 1 : 0.35))
            .onAppear {
                guard !Theme.reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { on = true }
            }
            .accessibilityHidden(true)
    }
}
