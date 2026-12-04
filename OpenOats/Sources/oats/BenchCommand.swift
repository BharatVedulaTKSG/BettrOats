import Foundation
import OatsCore
import OatsOnDevice

/// `oats bench <meeting-id> [--seconds n] [--engine tdt|eou160|eou320|nemotron560|nemotron1120|all]`: replays a
/// recorded Meeting's System track through a live engine as if it were arriving now, and reports how stale the text
/// on screen is (lag), how fast the engine runs, and its word error rate against the after-call transcript.
/// The current engine (`tdt`) gets audio the way the app delivers it today: in 2 s slices, polled every 0.5 s.
/// Streaming engines get 0.1 s slices (what an in-memory feed gives).
func benchCommand(_ id: String, seconds: Double, engines: [String]) async throws {
    guard let folder = meetingStore.folder(id: id), let audio = folder.trackFiles(.system).first else {
        throw CLIError("No Meeting \(id) with a System track.")
    }
    let all = try TrackAudio.samples(of: audio)
    let samples = Array(all.prefix(Int(seconds * 16_000)))
    let duration = Double(samples.count) / 16_000
    let reference = (folder.readCheckpoint(Track.system.rawValue, as: [TimedSegment].self) ?? [])
        .filter { $0.end <= duration }.map(\.text).joined(separator: " ")
    print("Meeting \(id): \(String(format: "%.0f", duration)) s of the System track; reference: \(WordErrorRate.words(reference).count) words\n")
    print("engine         lag p50   lag p90   finals   speed     WER")
    for name in engines {
        let engine: any LiveEngine
        let slice: Double, poll: Double, buffering: Double
        let loadStart = Date()
        if ["tdt", "tdt-old", "tdt-vocab", "tdt-vocab-old"].contains(name) {
            // The -vocab engines use the Vocabulary from Settings, as the app does; -vocab-old boosts every partial.
            let vocabulary = name.hasPrefix("tdt-vocab") ? settings.load().vocabulary : []
            let live = try await LiveTranscriber.load(language: "en", choice: nil, vocabulary: vocabulary)
            if name == "tdt-old" { live.partialSpacing = 16_000 }
            live.boostEverything = name == "tdt-vocab-old"
            engine = live
            // Today: the recorder flushes every 2 s and the live loop polls every 0.5 s. New: 0.25 s slices, no wait.
            slice = name == "tdt-old" ? 2.0 : 0.25
            poll = name == "tdt-old" ? 0.25 : 0
            buffering = 0
        } else if let model = StreamingLiveTranscriber.Model(rawValue: name) {
            engine = try await StreamingLiveTranscriber.load(model)
            slice = 0.1
            poll = 0
            // A chunk is decoded only once it's full.
            buffering = ["eou160": 0.16, "eou320": 0.32, "nemotron560": 0.56, "nemotron1120": 1.12][name] ?? 0
        } else {
            print("\(name): unknown engine"); continue
        }
        let load = Date().timeIntervalSince(loadStart)
        var lags: [Double] = [], finals: [String] = [], compute = 0.0
        let step = Int(slice * 16_000)
        var position = 0
        while position < samples.count {
            let next = min(samples.count, position + step)
            let start = Date()
            let lines = await engine.feed(Array(samples[position..<next]), track: .system)
            let took = Date().timeIntervalSince(start)
            compute += took
            // The slice became available at `next`; the text shows after the poll wait and the compute.
            let shownAt = Double(next) / 16_000 + poll + took
            for line in lines where !line.text.isEmpty {
                // Words in a slice waited for the slice to fill: half of it on average.
                lags.append(shownAt - line.end + slice / 2 + buffering)
                if line.kind == .final { finals.append(line.text) }
            }
            position = next
        }
        for line in await engine.flush() where !line.text.isEmpty { finals.append(line.text) }
        await engine.unload()
        let wer = WordErrorRate.compute(reference: reference, hypothesis: finals.joined(separator: " "))
        lags.sort()
        func pct(_ p: Double) -> String { lags.isEmpty ? "  -  " : String(format: "%5.2f s", lags[min(lags.count - 1, Int(Double(lags.count) * p))]) }
        print(String(format: "%-14@ %@   %@   %6d   %5.1fx    %4.1f%%   (load %.1f s)", name as NSString, pct(0.5), pct(0.9),
                     finals.count, duration / max(compute, 0.001), wer.rate * 100, load))
    }
}

/// `oats bench <meeting-id> --confidence`: how sure Parakeet is, line by line, over a Meeting's System track.
func confidenceCommand(_ id: String, seconds: Double) async throws {
    guard let folder = meetingStore.folder(id: id), let audio = folder.trackFiles(.system).first else {
        throw CLIError("No Meeting \(id) with a System track.")
    }
    let samples = Array(try TrackAudio.samples(of: audio).prefix(Int(seconds * 16_000)))
    let engine = OnDeviceTranscription(language: "en", choice: nil)
    let start = Date()
    let segments = try await engine.transcribe(samples: samples, language: "en")
    await engine.unload()
    let values = segments.compactMap(\.confidence).sorted()
    print("\(segments.count) lines in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
    for edge in stride(from: 0.3, through: 1.0, by: 0.1) {
        let n = values.filter { $0 < edge && $0 >= edge - 0.1 }.count
        print(String(format: "%.1f–%.1f  %4d  %@", edge - 0.1, edge, n, String(repeating: "#", count: n)))
    }
    print(String(format: "below 0.2: %d", values.filter { $0 < 0.2 }.count))
    let words = segments.map { ($0.confidence ?? 1, $0.text.split(separator: " ").count) }
    for threshold in [0.5, 0.6, 0.7, 0.8] {
        let low = words.filter { $0.0 < threshold }
        print(String(format: "under %.1f: %d lines, %d words (%.0f%% of words)", threshold, low.count, low.map(\.1).reduce(0, +),
                     100 * Double(low.map(\.1).reduce(0, +)) / Double(max(1, words.map(\.1).reduce(0, +)))))
    }
}
