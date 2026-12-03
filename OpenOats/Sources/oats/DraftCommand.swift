import Foundation
import OatsCore
import OatsOnDevice

/// `oats draft <meeting-id>`: during a recording, transcribes each track in the background as it grows, with the
/// same on-device engine and the same 15 s pieces as the after-call pass, and keeps the result in the Meeting folder
/// (`draft-mic.json`, `draft-system.json`). At Stop, Processing transcribes only what came after the draft, so the
/// Meeting file is ready in seconds. It runs at background priority and exits when the recording ends.
func draftCommand(_ id: String) async throws {
    guard let folder = meetingStore.folder(id: id) else { throw CLIError("No Meeting \(id).") }
    let options = settings.processingOptions()
    guard let engine = options.transcription as? OnDeviceTranscription else { return } // cloud backends: nothing to draft
    let language = (try? folder.readStatus().language) ?? settings.load().meetingLanguage
    var tails = [Track.system: TrackTail(url: folder.systemTrackURL), .mic: TrackTail(url: folder.micTrackURL)]
    var buffers: [Track: [Float]] = [.system: [], .mic: []]
    var drafts: [Track: DraftTranscript] = [:]
    for track in [Track.system, .mic] {
        // Picking up after a restart: skip what the draft already covers.
        if let draft = folder.readDraft(track), draft.cursor > 0 {
            drafts[track] = draft
            _ = tails[track]!.skip(samples: draft.cursor)
        }
    }
    let gate = options.removeEcho ? EchoGate() : nil
    /// Enough audio that a piece boundary falls in a quiet spot, as the after-call pass would choose it.
    let batch = 45 * 16_000
    var lastStatusCheck = Date.distantPast
    while true {
        if Date().timeIntervalSince(lastStatusCheck) >= 2 {
            lastStatusCheck = Date()
            guard (try? folder.readStatus().state) == .recording else { break }
        }
        for track in [Track.system, .mic] {
            var samples = tails[track]!.readNew()
            if let gate { if track == .system { gate.addSystem(samples) } else { samples = gate.clean(samples) } }
            buffers[track]! += samples
            guard buffers[track]!.count >= batch else { continue }
            // Transcribe every whole piece but the last, which may still be growing.
            let pieces = OnDeviceTranscription.pieces(buffers[track]!)
            guard pieces.count >= 2, let consumed = pieces.last?.lowerBound, consumed > 0 else { continue }
            let segments = try await engine.transcribe(samples: Array(buffers[track]![..<consumed]), language: language)
            var draft = drafts[track] ?? DraftTranscript(engine: engine.name)
            let offset = Double(draft.cursor) / 16_000
            draft.engine = engine.name
            draft.segments += segments.map { var s = $0; s.start += offset; s.end += offset; return s }
            draft.cursor += consumed
            buffers[track]!.removeFirst(consumed)
            try folder.writeDraft(draft, track)
            drafts[track] = draft
        }
        try await Task.sleep(for: .seconds(1))
    }
    await engine.unload()
}
