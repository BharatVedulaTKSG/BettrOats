import Darwin
import Foundation
@testable import OatsOnDevice
import Testing

/// The Indic model's GPU memory across clips of many lengths, on the real model. Opt-in (it loads ~1.2 GB of model
/// and takes minutes): `OATS_INDIC_MEMORY=<16 kHz mono 16-bit PCM file of speech>`, and `OATS_INDIC_PAD=0` to see
/// the unpadded behaviour for comparison. Prints the footprint after each clip.
@Suite struct IndicMemoryTests {
    static let audio = ProcessInfo.processInfo.environment["OATS_INDIC_MEMORY"]
    static let pad = ProcessInfo.processInfo.environment["OATS_INDIC_PAD"] != "0"
    /// "identify": the encoder, cross model and one decoder step only, to tell which part holds on to memory.
    /// `OATS_INDIC_ENCODER` / `OATS_INDIC_REST` (cpu, gpu, ane, all) choose where the models run; the CPU by default.
    static let only = ProcessInfo.processInfo.environment["OATS_INDIC_ONLY"]

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Double(info.phys_footprint) / 1_048_576
    }

    static func samples() throws -> [Float] {
        let data = try Data(contentsOf: URL(fileURLWithPath: audio!))
        return data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Float($0) / 32768 }
    }

    @Test(.enabled(if: audio != nil && IndicFlex.isDownloaded()))
    func memoryStaysFlatAcrossLengths() async throws {
        let speech = try Self.samples()
        let flex = try await IndicFlex()
        flex.padsInput = Self.pad
        // 40 clips, every one a different length between 2 and 28 s, cut from the speech in turn.
        var lengths: [Int] = []
        var rng = SystemRandomNumberGenerator()
        while lengths.count < 40 {
            let n = Int.random(in: 2 * 16_000...28 * 16_000, using: &rng)
            if !lengths.contains(n) { lengths.append(n) }
        }
        var readings: [Double] = []
        var seconds: [Double] = []
        for (i, n) in lengths.enumerated() {
            let began = Date()
            let start = (i * 37_000) % max(1, speech.count - n)
            let clip = Array(speech[start..<min(speech.count, start + n)])
            let result: IndicFlex.Result
            if Self.only == "identify" {
                let found = try flex.identify(clip, among: ["en", "te", "hi"])
                result = IndicFlex.Result(text: "\(found.language) \(found.probability)", language: found.language, confidence: found.probability)
            } else {
                result = try flex.transcribe(clip, language: "en", script: .native)
            }
            seconds.append(Date().timeIntervalSince(began))
            readings.append(Self.footprintMB())
            print(String(format: "clip %2d  %5.1f s  took %5.2f s  footprint %7.0f MB  %@", i + 1, Double(clip.count) / 16_000, seconds.last!, readings.last!,
                         String(result.text.prefix(50))))
        }
        let afterWarmUp = readings[9], end = readings.last!
        let audio = lengths.dropFirst(10).reduce(0, +), took = seconds.dropFirst(10).reduce(0, +)
        print(String(format: "after warm-up: %.1f s of audio in %.1f s (%.2f s per audio s)", Double(audio) / 16_000, took, took / (Double(audio) / 16_000)))
        print(String(format: "pad=%@  after 10 clips %.0f MB, after 40 %.0f MB, growth %.0f MB", Self.pad ? "on" : "off",
                     afterWarmUp, end, end - afterWarmUp))
        #expect(end - afterWarmUp < 300)
    }

    /// Padded and unpadded readings of the same clips say the same thing.
    @Test(.enabled(if: audio != nil && IndicFlex.isDownloaded() && pad))
    func paddingKeepsTheReading() async throws {
        let speech = try Self.samples()
        let flex = try await IndicFlex()
        for (i, seconds) in [3.2, 6.7, 11.4].enumerated() {
            let n = Int(seconds * 16_000), start = i * 60_000
            let clip = Array(speech[start..<min(speech.count, start + n)])
            flex.padsInput = true
            let padded = try flex.transcribe(clip, language: "en", script: .native).text
            flex.padsInput = false
            let plain = try flex.transcribe(clip, language: "en", script: .native).text
            print("\(seconds) s\n  padded:   \(padded)\n  unpadded: \(plain)")
            // Padding may change a word at the clip's cut-off edge; more than that would mean it changes the reading.
            let a = padded.lowercased().split(separator: " "), b = plain.lowercased().split(separator: " ")
            let differing = zip(a, b).filter { $0 != $1 }.count + abs(a.count - b.count)
            #expect(differing <= 1)
        }
    }
}
