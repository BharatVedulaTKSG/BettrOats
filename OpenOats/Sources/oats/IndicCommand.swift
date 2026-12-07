import Foundation
import OatsCore
import OatsOnDevice

/// `oats indic --download` fetches the Indian-language model (Indic-Transcribe-Flex, about 1.2 GB) once, printing
/// progress; `oats indic <audio> [--language te] [--allow en,te,hi]` checks the language and transcribes up to
/// 30 s, in mixed script.
func indicCommand(_ args: [String]) async throws {
    guard #available(macOS 15, *) else { throw CLIError("The Indian-language model needs macOS 15 or later.") }
    if args.contains("--download") {
        try await IndicFlex.download { p in
            FileHandle.standardError.write(Data(String(format: "\rDownloading the Indian-language model… %3.0f%%", p * 100).utf8))
        }
        FileHandle.standardError.write(Data("\n".utf8))
        print("ready")
        return
    }
    if let at = args.firstIndex(of: "--audit"), at + 1 < args.count {
        return try await indicAudit(args[at + 1], track: args.contains("mic") ? .mic : .system,
                                    out: args.firstIndex(of: "--out").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil })
    }
    guard let path = args.first(where: { !$0.hasPrefix("--") && !["en", "te", "hi"].contains($0) && !$0.contains(",") }) else {
        throw CLIError("usage: oats indic --download | oats indic <audio> [--language te] [--allow en,te,hi]")
    }
    let value = { (flag: String) in args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
    let samples = Array(try TrackAudio.samples(of: URL(fileURLWithPath: path)).prefix(30 * 16_000))
    var start = Date()
    let flex = try await IndicFlex()
    print(String(format: "loaded in %.1f s", Date().timeIntervalSince(start)))
    start = Date()
    let allowed = (value("--allow") ?? "en,te,hi").split(separator: ",").map(String.init)
    let language: String
    if let fixed = value("--language") { language = fixed } else {
        let found = try flex.identify(samples, among: allowed)
        print(String(format: "language %@ (%.2f) in %.2f s", found.language, found.probability, Date().timeIntervalSince(start)))
        language = found.language
    }
    start = Date()
    let result = try flex.transcribe(samples, language: language)
    print(String(format: "%.1f s of audio in %.2f s, confidence %.2f", Double(samples.count) / 16_000, Date().timeIntervalSince(start), result.confidence))
    print(result.text)
}

/// `oats indic --audit <meeting-id> [mic] [--out file.tsv]`: every line of a Meeting's track that was routed to the
/// Indic model, or that Parakeet was unsure of, read again from the audio: Parakeet's reading, the language check,
/// the mixed-script and romanised readings, and whether the router would now keep it as an Indian language. Rows go
/// to `--out` (they hold the call's words, so keep the file local); the summary counts go to stdout.
func indicAudit(_ id: String, track: Track, out: String?) async throws {
    guard #available(macOS 15, *) else { throw CLIError("The Indian-language model needs macOS 15 or later.") }
    guard let folder = meetingStore.folder(id: id), let audio = folder.trackFiles(track).first,
          let segments = folder.readCheckpoint(track.rawValue, as: [TimedSegment].self) else {
        throw CLIError("No Meeting \(id) with a transcribed \(track.rawValue) track.")
    }
    let languages = settings.load().indianLanguages.isEmpty ? ["te", "hi"] : settings.load().indianLanguages
    let samples = try TrackAudio.samples(of: audio)
    let parakeet = OnDeviceTranscription(language: "en", vocabulary: [], indianLanguages: [])
    let known = settings.load().vocabulary + AutoVocabulary.terms(for: folder, voices: VoiceBook.load())
    let flex = try await IndicFlex()
    var rows = ["start\tend\twas\twas_text\tparakeet\tconf\tlid\tp\tmixed\tromanised\tenglish\tnow"]
    var wasIndian = 0, nowIndian = 0, flippedToEnglish = 0, flippedToIndian = 0, checked = 0
    for segment in segments {
        let routed = segment.language != nil
        guard routed || IndicRouter.suspect(segment.text, confidence: segment.confidence ?? 1) else { continue }
        let from = max(0, Int((segment.start - 0.2) * 16_000)), to = min(samples.count, Int((segment.end + 0.3) * 16_000))
        guard to - from >= 8_000, to - from <= 30 * 16_000 else { continue }
        checked += 1
        let clip = Array(samples[from..<to])
        let padded = clip + [Float](repeating: 0, count: max(0, 16_000 - clip.count))
        let heard = (try? await parakeet.transcribe(samples: padded, language: "en")) ?? []
        let text = heard.map(\.text).joined(separator: " ")
        let confidence = heard.compactMap(\.confidence).reduce(0, +) / Double(max(1, heard.count))
        let look = try flex.inspect(clip, indian: languages)
        // Every row here was already checked in the real pass, so only the language decision is re-made.
        let now = look.language != "en"
            && look.probability >= IndicRouter.minimumProbability
            && IndicRouter.isIndian(look.romanised, english: [text, IndicRouter.englishOnly(look.english)] + known)
        if routed { wasIndian += 1 }
        if now { nowIndian += 1 }
        if routed && !now { flippedToEnglish += 1 }
        if !routed && now { flippedToIndian += 1 }
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        rows.append([String(format: "%.1f", segment.start), String(format: "%.1f", segment.end), segment.language ?? "en",
                     clean(segment.text), clean(text), String(format: "%.2f", confidence), look.language,
                     String(format: "%.2f", look.probability), clean(look.mixed), clean(look.romanised), clean(look.english), now ? "indian" : "english"]
            .joined(separator: "\t"))
    }
    if let out { try rows.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) }
    print("\(id) \(track.rawValue): \(segments.count) lines, \(checked) checked; Indian before \(wasIndian), now \(nowIndian) "
          + "(\(flippedToEnglish) back to English, \(flippedToIndian) newly Indian)")
}
