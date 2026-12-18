import AVFoundation
import AppKit
import OatsCore
import SwiftUI

/// One timed line of a Meeting file's transcript.
struct TranscriptTurn: Identifiable, Hashable {
    let id: Int
    let time: String
    let speaker: String?
    let text: String
    let continued: Bool

    /// `01:02:03` → 3723.
    var seconds: TimeInterval {
        time.split(separator: ":").reduce(0) { $0 * 60 + (TimeInterval($1) ?? 0) }
    }

    static func parse(_ markdown: String) -> [TranscriptTurn] {
        var turns: [TranscriptTurn] = []
        for block in MeetingFileView.parse(markdown) {
            if case let .turn(time, speaker, text, continued) = block {
                turns.append(TranscriptTurn(id: turns.count, time: time, speaker: speaker, text: text, continued: continued))
            }
        }
        return turns
    }
}

/// What the window shows of a Meeting file: its Notes and its transcript, read once per file change.
struct LoadedMeeting: Equatable {
    let notes: String
    let turns: [TranscriptTurn]
    /// Everyone who speaks, in order of first line; You first when You speak.
    let speakers: [String]

    init(markdown: String) {
        notes = Processing.notes(ofMeetingFile: markdown)
        turns = TranscriptTurn.parse(markdown)
        var seen: [String] = []
        for turn in turns { if let s = turn.speaker, !seen.contains(s) { seen.append(s) } }
        if let you = seen.firstIndex(of: "You") { seen.insert(seen.remove(at: you), at: 0) }
        speakers = seen
    }

    /// You in moss; the other voices each get their own colour, in the order they first speak.
    var tints: [String: Color] {
        var tints: [String: Color] = [:], next = 0
        for speaker in speakers {
            if speaker == "You" { tints[speaker] = Theme.accent; continue }
            if speaker == "Speaker" { tints[speaker] = Theme.ink2; continue }
            tints[speaker] = Theme.voices[next % Theme.voices.count]
            next += 1
        }
        return tints
    }
}

// MARK: Notes

/// The user's own notes, in a plain text editor. Saved a moment after typing stops, and when the Meeting closes.
struct NotesPane<Banner: View>: View {
    let folder: MeetingFolder?
    let editable: Bool
    /// Under the heading, above the notes: "New notes are ready".
    let banner: Banner
    /// The notes typed before Processing, when Processing enhanced them.
    private let original: String?
    @State private var text: String
    @State private var saved: String
    @State private var pending: Task<Void, Never>?
    /// Status feedback beside the heading: "Saved" for a moment after each save, or why it couldn't.
    @State private var status: String?

    init(folder: MeetingFolder?, notes: String, editable: Bool, @ViewBuilder banner: () -> Banner = { EmptyView() }) {
        self.folder = folder
        self.editable = editable
        self.banner = banner()
        original = folder?.readCheckpoint(Processing.userNotes, as: String.self)
        _text = State(initialValue: notes)
        _saved = State(initialValue: notes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            // The banner hangs off the heading, so while it's empty it adds no gap.
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Notes").font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.ink3)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let status {
                        Text(status).font(Theme.meta).foregroundStyle(Theme.ink3).transition(.opacity)
                    }
                }
                .animation(Theme.fade, value: status)
                banner
            }
            .padding(.leading, 5)
            UserNotesSwitch(original: original) { editor }
        }
    }

    private var editor: some View {
        TextEditor(text: $text)
            .font(Theme.reading)
            .foregroundStyle(Theme.ink)
            .lineSpacing(5)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.never)
            .disabled(!editable)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(editable ? "Write notes…" : "No notes.")
                        .font(Theme.reading).foregroundStyle(Theme.ink3)
                        .padding(.leading, 5).allowsHitTesting(false)
                }
            }
            .onChange(of: text) { _, _ in
                pending?.cancel()
                pending = Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    if !Task.isCancelled { save() }
                }
            }
            .onDisappear {
                pending?.cancel()
                save()
            }
            .accessibilityLabel("Notes")
    }

    private func save() {
        guard editable, let folder, text != saved else { return }
        do {
            try Processing.saveNotes(folder, text)
            saved = text
            AppModel.shared.objectWillChange.send() // the sidebar's task pie re-reads the Meeting file
            status = "Saved"
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if status == "Saved" { status = nil }
            }
        } catch {
            status = "Couldn't save"
            Notifier.post("Couldn't save your notes", error.localizedDescription)
        }
    }
}

// MARK: Transcript

/// The transcript as a conversation: each voice's name in its colour, the time on the right.
struct TranscriptPane: View {
    let turns: [TranscriptTurn]
    let tints: [String: Color]
    let query: String
    let menu: MeetingFileView.SpeakerMenu?
    /// The line being heard, and playing from a line; nil when the Meeting has no audio.
    var current: Int?
    var play: ((TranscriptTurn) -> Void)?
    /// Choosing lines to remove: the chosen ones; nil when not choosing.
    var selection: Binding<Set<Int>>? = nil
    /// Starts choosing lines from this one (its context menu); nil when lines can't be removed.
    var startSelecting: ((TranscriptTurn) -> Void)? = nil

    private var shown: [TranscriptTurn] {
        guard !query.isEmpty else { return turns }
        return turns.filter { $0.text.localizedCaseInsensitiveContains(query) || ($0.speaker?.localizedCaseInsensitiveContains(query) ?? false) }
    }

    var body: some View {
        let shown = shown
        LazyVStack(alignment: .leading, spacing: 0) {
            if shown.isEmpty {
                Text(query.isEmpty ? "No transcript." : "Nothing matches “\(query)”.")
                    .font(Theme.ui).foregroundStyle(Theme.ink3).padding(.top, Theme.s4)
            }
            ForEach(shown) { turn in
                TurnRow(turn: turn, header: !query.isEmpty || !turn.continued, tint: tint(turn.speaker), query: query, menu: menu,
                        current: current == turn.id, play: selection == nil ? play.map { play in { play(turn) } } : nil,
                        selected: selection.map { $0.wrappedValue.contains(turn.id) })
                    .modifier(ToggleOnTap(id: turn.id, selection: selection))
                    .contextMenu {
                        if let startSelecting, selection == nil { Button("Remove Lines\u{2026}") { startSelecting(turn) } }
                    }
            }
        }
        .modifier(SelectableText(on: selection == nil))
    }

    private func tint(_ speaker: String?) -> Color { speaker.flatMap { tints[$0] } ?? Theme.ink2 }
}

private struct SelectableText: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.textSelection(.enabled) } else { content.textSelection(.disabled) }
    }
}

/// While choosing lines, a click on a line chooses it (or not); otherwise clicks and text selection work as usual.
private struct ToggleOnTap: ViewModifier {
    let id: Int
    let selection: Binding<Set<Int>>?

    func body(content: Content) -> some View {
        if let selection {
            content.contentShape(Rectangle()).onTapGesture {
                if selection.wrappedValue.contains(id) { selection.wrappedValue.remove(id) } else { selection.wrappedValue.insert(id) }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if selection.wrappedValue.contains(id) { selection.wrappedValue.remove(id) } else { selection.wrappedValue.insert(id) } }
        } else {
            content
        }
    }
}

private struct TurnRow: View {
    let turn: TranscriptTurn
    let header: Bool
    let tint: Color
    let query: String
    let menu: MeetingFileView.SpeakerMenu?
    let current: Bool
    let play: (() -> Void)?
    /// While choosing lines to remove: whether this one is chosen.
    var selected: Bool? = nil
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: Theme.s2) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15)).foregroundStyle(selected ? Theme.recording : Theme.ink3)
                    .padding(.top, header ? Theme.s4 + 1 : Theme.s2 + 1)
                    .transition(.opacity.combined(with: .move(edge: .leading)))
                    .accessibilityLabel(selected ? "Selected" : "Not selected")
            }
            row
        }
        .background(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous).fill(Theme.recording.opacity(selected == true ? 0.08 : 0))
            .padding(.horizontal, -Theme.s2).padding(.top, header ? Theme.s3 : Theme.s1))
        .animation(Theme.snappy, value: selected)
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: Theme.s1) {
            if header {
                HStack(alignment: .center, spacing: Theme.s2) {
                    if let speaker = turn.speaker { SpeakerLabel(speaker: speaker, time: turn.time, tint: tint, menu: menu) }
                    Spacer(minLength: Theme.s2)
                    time
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
                Text(highlighted).font(Theme.reading).foregroundStyle(Theme.ink).lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !header { time.opacity(hover || current ? 1 : 0) }
            }
        }
        .padding(.vertical, current ? Theme.s1 : 0)
        .padding(.horizontal, Theme.s2)
        .background(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous).fill(tint.opacity(current ? 0.1 : 0)))
        .padding(.horizontal, -Theme.s2)
        .padding(.top, header ? Theme.s4 : Theme.s2)
        .animation(Theme.gentle, value: current)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(Theme.fade, value: hover)
        .accessibilityElement(children: .combine)
    }

    /// The time; with audio, a button that plays from this line (its play glyph shows on hover and while heard).
    @ViewBuilder private var time: some View {
        let label = HStack(spacing: 4) {
            if play != nil {
                Image(systemName: current ? "speaker.wave.2.fill" : "play.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(current ? tint : Theme.ink2)
                    .opacity(hover || current ? 1 : 0)
                    .symbolEffect(.variableColor.iterative, isActive: current && !Theme.reduceMotion)
            }
            Text(MeetingFileView.shortTime(turn.time)).font(Theme.mono).foregroundStyle(current ? tint : Theme.ink3)
        }
        .fixedSize()
        if let play {
            Button(action: play) { label.padding(.horizontal, 6).frame(height: 20).contentShape(Capsule()) }
                .buttonStyle(.plain)
                .background(Capsule().fill(Theme.ink.opacity(hover ? 0.06 : 0)))
                .padding(.trailing, -6)
                .help("Play from \(MeetingFileView.shortTime(turn.time))")
                .accessibilityLabel("Play from \(turn.time)")
        } else {
            label.accessibilityLabel("At \(turn.time)")
        }
    }

    private var highlighted: AttributedString {
        var text = MeetingFileView.inline(turn.text)
        guard !query.isEmpty else { return text }
        var rest = text.startIndex..<text.endIndex
        while let found = text[rest].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[found].backgroundColor = Theme.attention.opacity(0.28)
            rest = found.upperBound..<text.endIndex
        }
        return text
    }
}

/// A speaker's name; when renaming is possible, a menu: rename everywhere, or only this run of lines.
struct SpeakerLabel: View {
    let speaker: String
    let time: String
    let tint: Color
    let menu: MeetingFileView.SpeakerMenu?

    var body: some View {
        if let menu, speaker != "You" {
            Menu {
                Section("Everywhere \(speaker) speaks") {
                    ForEach(menu.names.filter { $0 != speaker }, id: \.self) { name in
                        Button(name) { menu.rename(speaker, name) }
                    }
                    Button("Other Name\u{2026}") { if let name = MeetingFileView.askName(for: speaker) { menu.rename(speaker, name) } }
                }
                Menu("Only These Lines") {
                    ForEach(menu.names.filter { $0 != speaker }, id: \.self) { name in
                        Button(name) { menu.relabel(time, speaker, name) }
                    }
                    Button("Other Name\u{2026}") {
                        if let name = MeetingFileView.askName(for: speaker, onlyHere: true) { menu.relabel(time, speaker, name) }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    name
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.5)
                }
                .foregroundStyle(tint)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Who is this? Rename every line of theirs, or only these lines if two people got the same label.")
            .accessibilityLabel("\(speaker), rename")
        } else {
            name.foregroundStyle(tint)
        }
    }

    private var name: some View { Text(speaker).font(Theme.uiStrong) }
}

// MARK: Speakers

/// Plays a few seconds of a track: hearing a voice is the quickest way to know who it is.
@MainActor final class ClipPlayer: ObservableObject {
    @Published private(set) var playing: String?
    private var player: AVAudioPlayer?
    private var stopper: Task<Void, Never>?

    func toggle(_ id: String, file: URL, at start: TimeInterval, for length: TimeInterval) {
        if playing == id { return stop() }
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: file) else { return }
        player.currentTime = min(max(0, start), max(0, player.duration - 0.5))
        guard player.play() else { return }
        self.player = player
        playing = id
        stopper = Task { [weak self] in
            try? await Task.sleep(for: .seconds(length))
            if !Task.isCancelled { self?.stop() }
        }
    }

    func stop() {
        stopper?.cancel()
        player?.stop()
        player = nil
        playing = nil
    }
}

/// Name each voice: its colour, a line it said, a clip to hear it, and a field to type who it is.
struct SpeakersPanel: View {
    let meeting: LoadedMeeting
    let folder: MeetingFolder?
    let menu: MeetingFileView.SpeakerMenu?
    @StateObject private var player = ClipPlayer()

    private var others: [String] { meeting.speakers.filter { $0 != "You" } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            HStack(spacing: Theme.s2) {
                Text("Speakers").font(Theme.heading).foregroundStyle(Theme.ink)
                Image(systemName: "info.circle").foregroundStyle(Theme.ink3)
                    .help("Play a clip to hear who it is, then type their name. Every line of theirs is renamed, and the voice is remembered for your next Meetings.")
                    .accessibilityLabel("About naming speakers")
                Spacer()
                Text("\(meeting.speakers.count) \(meeting.speakers.count == 1 ? "person" : "people")")
                    .font(Theme.meta).foregroundStyle(Theme.ink3)
            }
            if others.isEmpty {
                Text("Only you spoke in this Meeting.").font(Theme.ui).foregroundStyle(Theme.ink2)
            }
            ScrollView {
                VStack(spacing: Theme.s2) {
                    ForEach(others, id: \.self) { speaker in
                        SpeakerCard(speaker: speaker, tint: meeting.tints[speaker] ?? Theme.them, lines: lines(of: speaker),
                                    clip: clip(of: speaker), menu: menu, player: player)
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.s4)
        .frame(width: 360)
        .onDisappear { player.stop() }
    }

    private func lines(of speaker: String) -> [TranscriptTurn] { meeting.turns.filter { $0.speaker == speaker } }

    /// Their longest line, and where it plays from: the System track (or the one mixed track of an import).
    private func clip(of speaker: String) -> SpeakerCard.Clip? {
        guard let longest = lines(of: speaker).max(by: { $0.text.count < $1.text.count }) else { return nil }
        let file = folder.flatMap { f in [Track.system, .mixed].lazy.compactMap { f.trackFiles($0).first { $0.pathExtension != "pcm" } }.first }
        let next = meeting.turns.first { $0.id > longest.id && $0.speaker != speaker }?.seconds
        let length = min(10, max(3, (next ?? longest.seconds + 8) - longest.seconds))
        return SpeakerCard.Clip(line: longest.text, file: file, start: longest.seconds, length: length)
    }
}

private struct SpeakerCard: View {
    struct Clip { let line: String; let file: URL?; let start: TimeInterval; let length: TimeInterval }

    let speaker: String
    let tint: Color
    let lines: [TranscriptTurn]
    let clip: Clip?
    let menu: MeetingFileView.SpeakerMenu?
    @ObservedObject var player: ClipPlayer
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(spacing: Theme.s2) {
                Text(initials).font(Theme.eyebrow).foregroundStyle(Theme.onFill)
                    .frame(width: 26, height: 26).background(Circle().fill(tint))
                    .accessibilityHidden(true)
                if menu != nil {
                    TextField("Name", text: $draft)
                        .textFieldStyle(.plain).font(Theme.uiStrong).foregroundStyle(Theme.ink)
                        .focused($editing)
                        .onSubmit(commit)
                        .onExitCommand { draft = speaker; editing = false }
                        .accessibilityLabel("Name of \(speaker)")
                    if let menu, !menu.names.isEmpty {
                        Menu {
                            ForEach(menu.names.filter { $0 != speaker }, id: \.self) { name in
                                Button(name) { menu.rename(speaker, name) }
                            }
                        } label: {
                            Image(systemName: "person.crop.circle.badge.questionmark")
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .foregroundStyle(Theme.ink2)
                        .help("Pick someone from this call or a voice you've named before")
                        .accessibilityLabel("Choose a name for \(speaker)")
                    }
                } else {
                    Text(speaker).font(Theme.uiStrong).foregroundStyle(Theme.ink)
                    Spacer()
                }
                if let clip, let file = clip.file {
                    let playing = player.playing == speaker
                    Button {
                        player.toggle(speaker, file: file, at: clip.start, for: clip.length)
                    } label: {
                        Image(systemName: playing ? "stop.fill" : "play.fill")
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(tint)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(tint.opacity(playing ? 0.22 : 0.12)))
                    }
                    .buttonStyle(.plain)
                    .help(playing ? "Stop" : "Hear \(speaker)")
                    .accessibilityLabel(playing ? "Stop" : "Play a clip of \(speaker)")
                }
            }
            if let clip {
                Text("“\(clip.line)”").font(Theme.meta).italic().foregroundStyle(Theme.ink2).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("\(lines.count) \(lines.count == 1 ? "line" : "lines") · first at \(MeetingFileView.shortTime(lines.first?.time ?? "00:00:00"))")
                .font(Theme.caption).foregroundStyle(Theme.ink3)
        }
        .padding(Theme.s3)
        .card(tint, radius: Theme.r2, fill: 0.12)
        .onAppear { draft = speaker }
        .onChange(of: speaker) { _, new in draft = new }
        .onChange(of: editing) { _, on in if !on { commit() } }
    }

    private var initials: String {
        if let n = speaker.wholeMatch(of: /Speaker (\d+)/)?.1 { return String(n) }
        let words = speaker.split(separator: " ").filter { $0.first?.isLetter == true }
        let letters = words.prefix(2).compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? String(speaker.suffix(1)) : letters.uppercased()
    }

    private func commit() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let menu, !name.isEmpty, name != speaker else { draft = speaker; return }
        menu.rename(speaker, name)
    }
}

// MARK: Floating controls

/// Find in the transcript, inside the toolbar: the field and the match count. The toolbar's button closes it.
struct SearchField: View {
    @Binding var query: String
    let matches: Int
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Theme.s2) {
            TextField("Find in transcript", text: $query)
                .textFieldStyle(.plain).font(Theme.ui).frame(width: 180)
                .focused($focused)
                .onExitCommand(perform: close)
            if !query.isEmpty {
                Text(matches == 1 ? "1 line" : "\(matches) lines").font(Theme.meta).monospacedDigit().foregroundStyle(Theme.ink3)
                    .fixedSize()
            }
        }
        .padding(.leading, Theme.s3).padding(.trailing, Theme.s1)
        .onAppear { focused = true }
    }
}

/// While recording: the timer and Stop, floating at the foot of the window.
struct RecordingPill: View {
    let since: Date
    let stop: (() -> Void)?
    @State private var pulse = false

    var body: some View {
        HStack(spacing: Theme.s3) {
            Circle().fill(Theme.recording).frame(width: 8, height: 8)
                .opacity(pulse ? 0.35 : 1)
                .animation(Theme.reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }
                .accessibilityHidden(true)
            ElapsedText(since: since).font(Theme.uiStrong).foregroundStyle(Theme.ink)
            if let stop {
                Button("Stop", action: stop).buttonStyle(PillButtonStyle(tint: Theme.recording))
                    .keyboardShortcut(".", modifiers: .command)
            }
        }
        .padding(.leading, Theme.s4).padding(.trailing, stop == nil ? Theme.s4 : 4).frame(height: 40)
        .glassTile(radius: 20)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording")
    }
}

/// Time since `since`, ticking each second; the digits roll unless Reduce Motion is on.
struct ElapsedText: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { timeline in
            let text = MenuPanel.elapsed(since: since, now: timeline.date)
            Text(text).monospacedDigit()
                .contentTransition(Motion.reduced ? .identity : .numericText())
                .animation(Motion.reduced ? nil : .snappy(duration: 0.25), value: text)
        }
    }
}

/// Processing as its steps: done ones ticked, the running one in semibold with its glyph and how long it has run,
/// the rest dim. `since` nil: no step has begun (queued), so none runs.
struct ProcessingSteps: View {
    let done: [MeetingStatus.Step]
    var writesNotes = true
    var since: Date?
    var now = Date()

    private static let steps: [(MeetingStatus.Step, String, [String])] = [
        (.transcribe, "Transcribe", DotGlyph.wave), (.speakers, "Name speakers", DotGlyph.speakers),
        (.merge, "Merge tracks", DotGlyph.merge), (.notes, "Write Notes", DotGlyph.notes),
    ]

    var body: some View {
        let steps = Self.steps.filter { writesNotes || $0.0 != .notes }
        let running = since == nil ? nil : steps.first { !done.contains($0.0) }?.0
        VStack(alignment: .leading, spacing: 0) {
            ForEach(steps, id: \.0) { step, name, glyph in
                let finished = done.contains(step), current = step == running
                HStack(spacing: Theme.s4) {
                    DotGlyph(rows: finished ? DotGlyph.check : glyph, color: current ? Theme.accent : Theme.ink2,
                             opacity: current ? 1 : finished ? 0.7 : 0.3)
                    Text(name).font(current ? Theme.uiStrong : Theme.ui).foregroundStyle(current ? Theme.ink : finished ? Theme.ink2 : Theme.ink3)
                    Spacer(minLength: Theme.s4)
                    if current, let since {
                        Text(Duration.seconds(max(0, now.timeIntervalSince(since))).formatted(.time(pattern: .minuteSecond)))
                            .font(Theme.mono).foregroundStyle(Theme.accent)
                    }
                }
                .frame(height: 38)
                .accessibilityElement(children: .combine)
                .accessibilityValue(finished ? "Done" : current ? "In progress" : "Waiting")
            }
        }
        .frame(width: 280)
        .animation(Theme.gentle, value: done)
    }
}

/// A Meeting's action items at a glance: a ring with a wedge for the share ticked, a quiet ring with a tick when all
/// are, and "1 of 2" beside it when `count`.
struct TasksPie: View {
    let tasks: MeetingText.Tasks
    var count = false

    var body: some View {
        let share = Double(tasks.done) / Double(max(1, tasks.total)), all = tasks.done == tasks.total
        HStack(spacing: Theme.s2) {
            if count { Text("\(tasks.done) of \(tasks.total)").font(Theme.meta).monospacedDigit().foregroundStyle(Theme.ink3).fixedSize() }
            Canvas { context, size in
                let mid = CGPoint(x: size.width / 2, y: size.height / 2), tint = all ? Theme.ink3 : Theme.accent
                context.stroke(Path(ellipseIn: CGRect(origin: .zero, size: size).insetBy(dx: 0.7, dy: 0.7)), with: .color(tint), lineWidth: 1.3)
                if all {
                    var tick = Path()
                    tick.addLines([CGPoint(x: mid.x - 2.8, y: mid.y + 0.2), CGPoint(x: mid.x - 0.8, y: mid.y + 2.2), CGPoint(x: mid.x + 3, y: mid.y - 2)])
                    context.stroke(tick, with: .color(tint), style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                } else if share > 0 {
                    var wedge = Path()
                    wedge.move(to: mid)
                    wedge.addArc(center: mid, radius: size.width / 2 - 3, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * share), clockwise: false)
                    wedge.closeSubpath()
                    context.fill(wedge, with: .color(tint))
                }
            }
            .frame(width: 14, height: 14)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tasks.done) of \(tasks.total) action items done")
    }
}
