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
