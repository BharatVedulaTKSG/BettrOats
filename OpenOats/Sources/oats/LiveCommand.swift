import Foundation
import OatsCore
import OatsOnDevice

/// `oats live <meeting-id>` (ADR 0007): the live preview of a Meeting being recorded. Tails its track files, prints a
/// `LiveLine` as JSON per line on stdout and appends finals to `live.jsonl`. Exits once the Meeting stops recording,
/// after transcribing what is left. On a Meeting that isn't recording it transcribes the whole tracks once (tests).
/// With `fromEnd` (turned back on mid-Meeting) it starts at what is recorded next, skipping the audio before.
/// With `removeEcho`, the Mic track goes through the echo gate first, so Them heard by the mic isn't shown as You.
func liveCommand(_ id: String, language: String, choice: String?, fromEnd: Bool = false, removeEcho: Bool = true) async throws {
    guard let folder = meetingStore.folder(id: id) else { throw CLIError("No Meeting \(id).") }
    let live = try await LiveTranscriber.load(language: (try? folder.readStatus().language) ?? language, choice: choice,
                                              vocabulary: settings.load().vocabulary,
                                              indianLanguages: settings.load().indianLanguages)
    defer { Task { await live.unload() } }
    if !FileManager.default.fileExists(atPath: folder.liveLinesURL.path) { // turned back on: keep the earlier lines
        FileManager.default.createFile(atPath: folder.liveLinesURL.path, contents: nil)
    }
    let finals = try FileHandle(forWritingTo: folder.liveLinesURL)
    try finals.seekToEnd()
    defer { try? finals.close() }

    var tails = [Track.system: TrackTail(url: folder.systemTrackURL), .mic: TrackTail(url: folder.micTrackURL)]
    if fromEnd {
        for track in [Track.system, .mic] { live.start(at: tails[track]!.skipToEnd(), track: track) }
    }
    /// Recent Them finals, and what Them is saying now, for the echo check on Mic-track lines: without headphones the
    /// mic hears the speakers, and that speech must show as Them only.
    var heard: [LiveLine] = []
    var themNow: LiveLine?
    /// Mic finals wait until the System track is transcribed a little past them, so their Them line exists to compare.
    var waiting: [LiveLine] = []
    var micPartialShown = false
    // Live speaker names and the Meeting's own Vocabulary come from the Teams log the app writes beside the tracks.
    let base = live.vocabulary
    let s = settings.load()
    var signals: [TeamsSnapshot] = []
    var lastSignalsRead = Date.distantPast, lastVocabulary = Date.distantPast
    func refresh() {
        if Date().timeIntervalSince(lastSignalsRead) >= 2 {
            lastSignalsRead = Date()
            if s.teamsSpeakerNames { signals = folder.readTeamsSignals() }
        }
        if s.autoVocabulary, Date().timeIntervalSince(lastVocabulary) >= 10 {
            lastVocabulary = Date()
            live.vocabulary = base.adding(AutoVocabulary.terms(for: folder, voices: VoiceBook.load()))
        }
    }
    /// The person on the other side, when the Teams log makes it clear: alone unmuted, or the speaking ring.
    func named(_ line: LiveLine) -> LiveLine {
        guard line.track == .system, !line.text.isEmpty, !signals.isEmpty else { return line }
        let span = SpeakerSeparation(spans: [.init(speaker: "L", start: line.start, end: max(line.end, line.start + 0.5))])
        var out = line
        out.name = SpeakerNaming.guess(span, signals: signals, voices: VoiceBook())["L"]?.name
        return out
    }
    func write(_ line: LiveLine) {
        let line = named(line)
        let data = line.encodedLine()
        FileHandle.standardOutput.write(data)
        if line.kind == .final { try? finals.write(contentsOf: data) }
    }
    func isEcho(_ line: LiveLine) -> Bool { LiveEcho.isEcho(line, of: heard + (themNow.map { [$0] } ?? [])) }
    func emit(_ lines: [LiveLine]) {
        for line in lines {
            switch (line.track, line.kind) {
            case (.system, .partial):
                themNow = line
                write(line)
            case (.system, .final):
                themNow = nil
                heard.append(line)
                heard.removeAll { $0.end < line.end - 30 }
                write(line)
            case (.mic, .partial):
                if isEcho(line) {
                    // Clear a partial already on screen; an empty partial removes it.
                    if micPartialShown { write(LiveLine(kind: .partial, track: .mic, start: line.start, end: line.end, text: "")) }
                    micPartialShown = false
                } else {
                    micPartialShown = true
                    write(line)
                }
            case (.mic, .final):
                waiting.append(line)
            default:
                write(line)
            }
        }
    }
    /// Lets through the Mic finals the System track has caught up with (all of them with `everything`), minus echoes.
    func release(everything: Bool = false) {
        let caughtUp = live.processedSeconds(.system) - 1.5
        while let line = waiting.first, everything || line.end <= caughtUp {
            waiting.removeFirst()
            if isEcho(line) {
                write(LiveLine(kind: .partial, track: .mic, start: line.start, end: line.end, text: ""))
            } else {
                write(line)
            }
            micPartialShown = false
        }
    }

    let gate = removeEcho ? EchoGate() : nil
    var lastStatusCheck = Date.distantPast
    var recording = true
    while true {
        refresh()
        if Date().timeIntervalSince(lastStatusCheck) >= 1 {
            lastStatusCheck = Date()
            recording = (try? folder.readStatus().state) == .recording
        }
        // System first, so a Mic-track line can be checked against the Them speech it may echo.
        var gotAudio = false
        for track in [Track.system, .mic] {
            var samples = tails[track]!.readNew()
            gotAudio = gotAudio || !samples.isEmpty
            if let gate {
                if track == .system { gate.addSystem(samples) } else { samples = gate.clean(samples) }
            }
            emit(await live.feed(samples, track: track))
        }
        release()
        // Stopped: the Recorder wrote its last samples before leaving `recording`, so one more read gets them all.
        if !recording && !gotAudio { break }
        if recording { try await Task.sleep(for: .milliseconds(100)) }
    }
    if let gate { emit(await live.feed(gate.flush(), track: .mic)) }
    emit(await live.flush())
    release(everything: true)
}
