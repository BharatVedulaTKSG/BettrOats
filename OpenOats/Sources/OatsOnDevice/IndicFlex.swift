import Accelerate
@preconcurrency import CoreML
import Foundation
import OatsCore

/// Indic-Transcribe-Flex (Bodhan AI / AI4Bharat, from NVIDIA Canary-1B-v2) on this Mac, from the public CoreML
/// port at `Muesli-HQ/indic-transcribe-flex-coreml` (INT8 weights, about 1.2 GB, downloaded once). It transcribes
/// up to 30 s of Telugu, Hindi and 25 other Indian languages, in "mixed" script by default: English words stay in
/// English letters, so Tinglish and Hinglish read naturally. Its language check picks the language of a stretch of
/// speech from the ones you allow. Licence: Indic Open Model License v1.0, which asks for the credit in `credit`
/// to be shown in the app, and for no third-party API hosting without Bodhan's approval.
public final class IndicFlex: @unchecked Sendable {
    public static let credit = IndicModelFiles.credit
    public static let repo = "Muesli-HQ/indic-transcribe-flex-coreml"
    /// Files of the INT8 set, as in the repo, and where they go under the model folder.
    static let files: [(remote: String, local: String, bytes: Int64)] = {
        var out: [(String, String, Int64)] = []
        for (name, model, weights) in [("encoder", 1_098_113 as Int64, 814_022_720 as Int64), ("decoder", 544_340, 362_155_616),
                                       ("cross", 71_650, 50_537_536)] {
            let remote = "variants/int8/\(name).mlpackage", local = "coreml/\(name).mlpackage"
            out.append(("\(remote)/Manifest.json", "\(local)/Manifest.json", 617))
            out.append(("\(remote)/Data/com.apple.CoreML/model.mlmodel", "\(local)/Data/com.apple.CoreML/model.mlmodel", model))
            out.append(("\(remote)/Data/com.apple.CoreML/weights/weight.bin", "\(local)/Data/com.apple.CoreML/weights/weight.bin", weights))
        }
        out += [("native-assets/frontend.bin", "native-assets/frontend.bin", 133_184),
                ("native-assets/tokenizer.json", "native-assets/tokenizer.json", 89_425),
                ("Bodhan_AI_Open_Model_License.md", "LICENSE.md", 25_546), ("NOTICE.md", "NOTICE.md", 960)]
        return out
    }()

    public static var defaultDirectory: URL { IndicModelFiles.directory }

    public static func isDownloaded(_ root: URL = defaultDirectory) -> Bool { IndicModelFiles.isDownloaded(root) }

    /// Fetches the files that are missing. `progress` gets 0…1 by bytes.
    public static func download(to root: URL = defaultDirectory, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let total = Double(files.map(\.bytes).reduce(0, +))
        var done = 0.0
        for file in files {
            let target = root.appendingPathComponent(file.local)
            if FileManager.default.fileExists(atPath: target.path) {
                done += Double(file.bytes)
                continue
            }
            let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(file.remote)")!
            let (temp, response) = try await URLSession.shared.download(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw IndicFlexError.download(file.remote)
            }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temp, to: target)
            done += Double(file.bytes)
            progress?(done / total)
        }
    }

    struct Tokenizer: Decodable {
        let pieces: [String]
        let special_count: Int
        let eos_id: Int
        let prompts: [String: [Int]]
        let mixed_prompts: [String: [Int]]?
    }

    public enum Script: Sendable { case native, mixed, romanised }

    public struct Result: Sendable {
        public var text: String
        public var language: String
        /// Mean probability of the chosen tokens.
        public var confidence: Double
    }

    private let encoder: MLModel
    private let cross: MLModel
    private let decoder: MLModel
    private let tokenizer: Tokenizer
    private let window: [Float]
    private let filters: [Float]

    /// Loads the models, compiling them on first use (a minute or so, once).
    public init(root: URL = defaultDirectory) async throws {
        func load(_ name: String, units: MLComputeUnits) async throws -> MLModel {
            let compiled = root.appendingPathComponent("coreml/\(name).mlmodelc")
            if !FileManager.default.fileExists(atPath: compiled.path) {
                let temp = try await MLModel.compileModel(at: root.appendingPathComponent("coreml/\(name).mlpackage"))
                try? FileManager.default.removeItem(at: compiled)
                try FileManager.default.moveItem(at: temp, to: compiled)
            }
            let config = MLModelConfiguration()
            config.computeUnits = units
            return try await MLModel.load(contentsOf: compiled, configuration: config)
        }
        // The CPU by default, for all three models. On the GPU, Core ML kept about 100 MB of GPU memory per call and
        // never gave it back, whatever the input length (measured on macOS 27: 40 clips took a process from 2 GB to 6 GB,
        // and a 70-minute recording's `oats draft` reached 9.9 GB). On the CPU the same 40 clips stay near 300 MB and
        // run faster: 0.12 s per second of audio, against 0.19 s on the GPU. The Neural Engine recompiles the encoder for
        // every new audio length (about a minute each). `OATS_INDIC_ENCODER` / `OATS_INDIC_REST` = cpu, gpu, ane or all
        // pick where the encoder / the cross and decoder models run, to compare.
        func units(_ variable: String) -> MLComputeUnits {
            switch ProcessInfo.processInfo.environment[variable] {
            case "ane": .cpuAndNeuralEngine
            case "all": .all
            case "gpu": .cpuAndGPU
            default: .cpuOnly
            }
        }
        encoder = try await load("encoder", units: units("OATS_INDIC_ENCODER"))
        cross = try await load("cross", units: units("OATS_INDIC_REST"))
        decoder = try await load("decoder", units: units("OATS_INDIC_REST"))
        tokenizer = try JSONDecoder().decode(Tokenizer.self, from: Data(contentsOf: root.appendingPathComponent("native-assets/tokenizer.json")))
        let constants = try Data(contentsOf: root.appendingPathComponent("native-assets/frontend.bin"))
        guard constants.count == (400 + 128 * 257) * 4 else { throw IndicFlexError.assets }
        let floats = constants.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        window = Array(floats[0..<400])
        filters = Array(floats[400...])
    }

    /// The language of `samples` among `allowed` (e.g. ["en", "te", "hi"]), with its share of the probability.
    public func identify(_ samples: [Float], among allowed: [String]) throws -> (language: String, probability: Double) {
        try identify(try encode(samples), among: allowed)
    }

    /// Checks the language and, when it's one of `indian` with at least `minimum` probability, transcribes in it,
    /// encoding the audio once for both.
    /// Also reads the audio as English (`english`), so the caller can tell Indian words from this model's own,
    /// sometimes odd, English: English speech gives nearly the same words both times.
    public func readIfIndian(_ samples: [Float], indian: [String], minimum: Double,
                             script: Script = .romanised) throws -> (reading: Result, english: Result)? {
        let acoustic = try encode(samples)
        let found = try identify(acoustic, among: ["en"] + indian)
        guard found.language != "en", found.probability >= minimum else { return nil }
        return (try decode(acoustic, language: found.language, script: script), try decode(acoustic, language: "en", script: .native))
    }

    /// The language check and the reading in each script, for `oats indic --audit`.
    public func inspect(_ samples: [Float], indian: [String])
        throws -> (language: String, probability: Double, mixed: String, romanised: String, english: String) {
        let acoustic = try encode(samples)
        let found = try identify(acoustic, among: ["en"] + indian)
        let language = found.language == "en" ? (indian.first ?? "hi") : found.language
        return (found.language, found.probability, try decode(acoustic, language: language, script: .mixed).text,
                try decode(acoustic, language: language, script: .romanised).text,
                try decode(acoustic, language: "en", script: .native).text)
    }

    private func identify(_ acoustic: Acoustic, among allowed: [String]) throws -> (language: String, probability: Double) {
        let state = decoder.makeState()
        let logits = try step([7, 4, 18], position: 0, acoustic: acoustic, state: state)
        let codes = allowed.filter { tokenizer.prompts[$0] != nil }
        guard !codes.isEmpty else { throw IndicFlexError.language(allowed.joined(separator: ",")) }
        let scores = codes.map { Double(value(logits, row: 2, token: tokenizer.prompts[$0]![3])) }
        let top = scores.max()!
        let exps = scores.map { exp($0 - top) }
        let best = scores.firstIndex(of: top)!
        return (codes[best], exps[best] / exps.reduce(0, +))
    }

    /// Up to 30 s of 16 kHz audio in `language`, written in `script`.
    public func transcribe(_ samples: [Float], language: String, script: Script = .mixed) throws -> Result {
        try decode(try encode(samples), language: language, script: script)
    }

    private func decode(_ acoustic: Acoustic, language: String, script: Script) throws -> Result {
        guard var prompt = tokenizer.prompts[language] else { throw IndicFlexError.language(language) }
        switch script {
        case .native: break
        case .mixed: prompt = tokenizer.mixed_prompts?[language] ?? prompt
        case .romanised: prompt[7] = 10
        }
        let state = decoder.makeState()
        var ids = prompt, position = 0, out: [Int] = [], probabilities: [Double] = []
        for _ in 0..<256 {
            let logits = try step(ids, position: position, acoustic: acoustic, state: state)
            let (next, probability) = best(logits, row: ids.count - 1)
            position += ids.count
            if next == tokenizer.eos_id || next == 2 { break }
            out.append(next)
            probabilities.append(probability)
            ids = [next]
        }
        let text = Self.clean(out.filter { $0 >= tokenizer.special_count && $0 < tokenizer.pieces.count }.map { tokenizer.pieces[$0] }
            .joined().replacingOccurrences(of: "▁", with: " "))
        let confidence = probabilities.isEmpty ? 0 : probabilities.reduce(0, +) / Double(probabilities.count)
        return Result(text: text, language: language, confidence: confidence)
    }

    /// The model sometimes writes "REDACTED" where its training data had personal details masked; it is never what
    /// was said, so it goes, with the spaces it leaves.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[?\bREDACTED\b\]?"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Model steps

    private struct Acoustic {
        let kv: MLMultiArray
        let mask: MLMultiArray
    }

    private func encode(_ samples: [Float]) throws -> Acoustic {
        guard samples.count <= 30 * 16_000 else { throw IndicFlexError.tooLong }
        let (features, frames) = melFeatures(samples)
        let input = padsInput ? Self.padded(features, frames: frames) : (features: features, mask: Array(repeating: 1, count: frames), frames: frames)
        let out = try predict(encoder, ["features": floats(input.features, [1, 128, input.frames]), "mask": ints(input.mask, [1, input.frames])])
        guard let encoded = out.featureValue(for: "encoder")?.multiArrayValue,
              let lengths = out.featureValue(for: "lengths")?.multiArrayValue else { throw IndicFlexError.output("encoder") }
        let length = lengths[0].intValue, t = encoded.shape[1].intValue
        guard let kv = try predict(cross, ["encoder": encoded]).featureValue(for: "cross_kv")?.multiArrayValue else {
            throw IndicFlexError.output("cross_kv")
        }
        return Acoustic(kv: kv, mask: try floats((0..<t).map { $0 < length ? 0 : -10_000 }, [1, 1, 1, t]))
    }

    /// One decoder call: `ids` at `position`, attending causally to everything before (512 cached positions).
    private func step(_ ids: [Int], position: Int, acoustic: Acoustic, state: MLState) throws -> MLMultiArray {
        var mask = [Float](repeating: -10_000, count: ids.count * 512)
        for q in ids.indices { for k in 0...min(511, position + q) { mask[q * 512 + k] = 0 } }
        let out = try predict(decoder, ["ids": ints(ids, [1, ids.count]), "position": ints([position], [1]),
                                        "self_mask": floats(mask, [1, 1, ids.count, 512]), "cross_kv": acoustic.kv,
                                        "cross_mask": acoustic.mask], state: state)
        guard let logits = out.featureValue(for: "logits")?.multiArrayValue else { throw IndicFlexError.output("logits") }
        return logits
    }

    private func value(_ logits: MLMultiArray, row: Int, token: Int) -> Float {
        let offset = row * logits.strides[1].intValue + token * logits.strides[2].intValue
        return logits.dataType == .float16
            ? Float(logits.dataPointer.assumingMemoryBound(to: Float16.self)[offset])
            : logits.dataPointer.assumingMemoryBound(to: Float.self)[offset]
    }

    /// The likeliest token in one row of logits, and its probability.
    private func best(_ logits: MLMultiArray, row: Int) -> (Int, Double) {
        let count = tokenizer.pieces.count
        var row32 = [Float](repeating: 0, count: count)
        for i in 0..<count { row32[i] = value(logits, row: row, token: i) }
        var top: Float = 0, index: vDSP_Length = 0
        vDSP_maxvi(row32, 1, &top, &index, vDSP_Length(count))
        var sum: Float = 0
        for v in row32 { sum += expf(v - top) }
        return (Int(index), Double(1 / sum))
    }

    private func predict(_ model: MLModel, _ inputs: [String: MLMultiArray], state: MLState? = nil) throws -> MLFeatureProvider {
        let provider = try MLDictionaryFeatureProvider(dictionary: inputs.mapValues { MLFeatureValue(multiArray: $0) })
        if let state { return try model.prediction(from: provider, using: state) }
        return try model.prediction(from: provider)
    }

    private func floats(_ values: [Float], _ shape: [Int]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
        values.withUnsafeBufferPointer { array.dataPointer.assumingMemoryBound(to: Float.self).update(from: $0.baseAddress!, count: $0.count) }
        return array
    }

    private func ints(_ values: [Int], _ shape: [Int]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .int32)
        let pointer = array.dataPointer.assumingMemoryBound(to: Int32.self)
        for (i, v) in values.enumerated() { pointer[i] = Int32(v) }
        return array
    }

    // MARK: Features

    /// The encoder's input lengths in feature frames (10 ms each, plus one): 5, 10, 15, 20 and 30 s.
    ///
    /// Core ML keeps a prepared program for each input length it is given. Padding to these lengths, with the padding
    /// masked, keeps that to five: on the CPU, 40 clips of 40 different lengths grew the process by 36 MB with them
    /// and by 107 MB without, at the same speed.
    static let frameBuckets = [5, 10, 15, 20, 30].map { $0 * 100 + 1 }

    /// Tests only: false feeds the encoder each clip's own length, as before the buckets, for comparison.
    var padsInput = true

    /// `features` (128 bands of `frames`, band after band) padded with zeros, each band's normalised mean, to the
    /// shortest bucket that holds them, and the encoder's mask: 1 for each real frame, 0 for padding.
    static func padded(_ features: [Float], frames: Int, bands: Int = 128) -> (features: [Float], mask: [Int], frames: Int) {
        let target = frameBuckets.first { $0 >= frames } ?? frames
        guard target > frames else { return (features, Array(repeating: 1, count: frames), frames) }
        var out = [Float](repeating: 0, count: bands * target)
        for band in 0..<bands {
            out.replaceSubrange(band * target..<band * target + frames, with: features[band * frames..<(band + 1) * frames])
        }
        return (out, Array(repeating: 1, count: frames) + Array(repeating: 0, count: target - frames), target)
    }

    /// The model's log-mel features: pre-emphasis 0.97, a 400-sample window centred every 160 samples in a 512-point
    /// FFT (edges reflected), its 128 mel filters, log, then each band normalised over the clip. Under 1 s is padded
    /// to 1 s, centred.
    func melFeatures(_ input: [Float]) -> (features: [Float], frames: Int) {
        var audio = input
        if audio.count < 16_000 {
            let pad = (16_000 - audio.count) / 2
            audio = [Float](repeating: 0, count: pad) + audio + [Float](repeating: 0, count: 16_000 - audio.count - pad)
        }
        let n = audio.count, frames = n / 160 + 1
        var emphasised = audio
        for i in stride(from: n - 1, to: 0, by: -1) { emphasised[i] = audio[i] - 0.97 * audio[i - 1] }
        let log2n = vDSP_Length(9)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return ([], 0) }
        defer { vDSP_destroy_fftsetup(setup) }
        var power = [Float](repeating: 0, count: 257 * frames)
        var real = [Float](repeating: 0, count: 512), imag = [Float](repeating: 0, count: 512)
        for frame in 0..<frames {
            for i in 0..<512 { real[i] = 0; imag[i] = 0 }
            // The window sits in the middle of the 512-point frame, which is centred on sample frame * 160.
            for j in 0..<400 {
                var s = frame * 160 + j + 56 - 256
                if s < 0 { s = -s }
                if s >= n { s = 2 * n - 2 - s }
                real[j + 56] = emphasised[max(0, min(n - 1, s))] * window[j]
            }
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                    vDSP_fft_zip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                }
            }
            for k in 0..<257 { power[k * frames + frame] = real[k] * real[k] + imag[k] * imag[k] }
        }
        var mel = [Float](repeating: 0, count: 128 * frames)
        vDSP_mmul(filters, 1, power, 1, &mel, 1, 128, vDSP_Length(frames), 257)
        let floor = powf(2, -24)
        for i in mel.indices { mel[i] = logf(mel[i] + floor) }
        for band in 0..<128 {
            let range = band * frames..<(band + 1) * frames
            let mean = mel[range].reduce(0, +) / Float(frames)
            var sum: Float = 0
            for i in range { mel[i] -= mean; sum += mel[i] * mel[i] }
            let std = sqrtf(sum / Float(max(1, frames - 1))) + 1e-5
            for i in range { mel[i] /= std }
        }
        return (mel, frames)
    }
}

public enum IndicFlexError: LocalizedError {
    case download(String), assets, language(String), tooLong, output(String)
    public var errorDescription: String? {
        switch self {
        case .download(let file): "Couldn't download \(file) of the Indian-language model."
        case .assets: "The Indian-language model's files are incomplete. Download it again."
        case .language(let code): "The Indian-language model doesn't know \(code)."
        case .tooLong: "The Indian-language model takes at most 30 s at a time."
        case .output(let name): "The Indian-language model gave no \(name)."
        }
    }
}
