import Foundation
import OatsCore
import OatsOnDevice

/// `oats live <meeting-id>` (ADR 0007): the live preview of a Meeting being recorded. Tails its track files, prints a
/// `LiveLine` as JSON per line on stdout and appends finals to `live.jsonl`. Exits once the Meeting stops recording,
/// after transcribing what is left. On a Meeting that isn't recording it transcribes the whole tracks once (tests).
/// With `fromEnd` (turned back on mid-Meeting) it starts at what is recorded next, skipping the audio before.
func liveCommand(_ id: String, language: String, choice: String?, fromEnd: Bool = false) async throws {
    guard let folder = meetingStore.folder(id: id) else { throw CLIError("No Meeting \(id).") }
    let live = try await LiveTranscriber.load(language: (try? folder.readStatus().language) ?? language, choice: choice)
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
    /// Recent Them finals, for the echo check on Mic-track lines.
    var heard: [LiveLine] = []
    func emit(_ lines: [LiveLine]) {
        for line in lines {
            if line.track == .mic, line.kind == .final, LiveEcho.isEcho(line, of: heard) { continue }
            if line.track == .system, line.kind == .final {
                heard.append(line)
                heard.removeAll { $0.end < line.end - 30 }
            }
            let data = line.encodedLine()
            FileHandle.standardOutput.write(data)
            if line.kind == .final { try? finals.write(contentsOf: data) }
        }
    }

    var lastStatusCheck = Date.distantPast
    var recording = true
    while true {
        if Date().timeIntervalSince(lastStatusCheck) >= 1 {
            lastStatusCheck = Date()
            recording = (try? folder.readStatus().state) == .recording
        }
        // System first, so a Mic-track line can be checked against the Them speech it may echo.
        var gotAudio = false
        for track in [Track.system, .mic] {
            let samples = tails[track]!.readNew()
            gotAudio = gotAudio || !samples.isEmpty
            emit(await live.feed(samples, track: track))
        }
        // Stopped: the Recorder wrote its last samples before leaving `recording`, so one more read gets them all.
        if !recording && !gotAudio { break }
        if recording { try await Task.sleep(for: .milliseconds(500)) }
    }
    emit(await live.flush())
}
