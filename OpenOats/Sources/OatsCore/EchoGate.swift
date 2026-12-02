import Foundation

/// Removes the other side from the Mic track when there are no headphones: the mic hears the speakers, so Them would
/// be transcribed a second time as You. The System track is exactly what the speakers played, so it is the reference.
///
/// Every 20 ms frame of the mic is compared with the System track's loudness a little earlier (the speaker-to-mic
/// delay, learned from the audio, typically 50–300 ms). A mic frame no louder than the echo that loudness predicts is
/// echo and becomes silence; a frame clearly louder is you, and is kept, even while they talk (double talk). The echo
/// level (room and volume dependent) is learned too. macOS's own voice processing can't do this: it only cancels audio
/// the recording app plays itself, and the call is played by the call app (measured: 0.92 envelope correlation, 0 dB).
///
/// Streaming: feed the System track with `addSystem`, then the same stretch of the Mic track to `clean`, in any chunk
/// sizes, both starting at the same moment.
public final class EchoGate: @unchecked Sendable {
    public static let frame = 320 // 20 ms at 16 kHz
    /// Longest speaker-to-mic delay looked for: 500 ms.
    static let maxLag = 25
    /// Below this the System track is silent (no echo to remove), RMS.
    static let quiet: Float = 0.003
    /// A mic frame must be this many times louder than the predicted echo to count as you (+6 dB).
    static let margin: Float = 2

    private var systemLevels: [Float] = []
    private var systemPending: [Float] = []
    private var micLevels: [Float] = []
    private var micPending: [Float] = []
    /// Learned delay in frames; nil until there was enough speech from Them to measure it.
    public private(set) var lag: Int?
    /// Learned echo level: mic loudness ÷ System loudness for echo alone. Starts pessimistic (as loud as the source).
    public private(set) var gain: Float = 1
    private var ratios: [Float] = []

    public init() {}

    public func addSystem(_ samples: [Float]) {
        systemPending += samples
        let whole = systemPending.count / Self.frame * Self.frame
        for start in stride(from: 0, to: whole, by: Self.frame) { systemLevels.append(Self.rms(systemPending[start..<start + Self.frame])) }
        systemPending.removeFirst(whole)
    }

    /// The Mic track with echo frames silenced. Returns whole frames only; the rest comes with the next call (`flush`).
    public func clean(_ samples: [Float]) -> [Float] {
        micPending += samples
        let whole = micPending.count / Self.frame * Self.frame
        var out = Array(micPending[0..<whole])
        for start in stride(from: 0, to: whole, by: Self.frame) {
            let level = Self.rms(micPending[start..<start + Self.frame])
            micLevels.append(level)
            let index = micLevels.count - 1
            if index % 250 == 249 { learn() } // every 5 s
            let expected = echoLevel(at: index)
            if expected > Self.quiet, level <= Self.margin * gain * expected {
                for k in start..<start + Self.frame { out[k] = 0 }
            }
        }
        micPending.removeFirst(whole)
        return out
    }

    /// What is left of the Mic track at the end, as it is.
    public func flush() -> [Float] {
        defer { micPending = [] }
        return micPending
    }

    /// The loudest System frame in the window the echo of mic frame `index` can come from (a little reverb included).
    private func echoLevel(at index: Int) -> Float {
        let (low, high) = lag.map { (index - $0 - 3, index - $0 + 5) } ?? (index - Self.maxLag, index)
        var loudest: Float = 0
        for i in max(0, low)...max(0, high) where i < systemLevels.count { loudest = max(loudest, systemLevels[i]) }
        return loudest
    }

    /// Re-learns the delay (best envelope correlation over the last 10 s) and the echo level (a low percentile of
    /// mic ÷ System while Them is loud, so your own speech over them doesn't inflate it).
    private func learn() {
        let n = micLevels.count, window = min(500, n)
        guard window > 100, systemLevels.count >= n else { return }
        let mic = Array(micLevels[(n - window)...])
        var best: (corr: Float, lag: Int) = (0, 0)
        for candidate in 0...Self.maxLag {
            let sys = (0..<window).map { i -> Float in
                let j = n - window + i - candidate
                return j >= 0 ? systemLevels[j] : 0
            }
            let c = Self.correlation(mic, sys)
            if c > best.corr { best = (c, candidate) }
        }
        guard best.corr > 0.45 else {
            // Them spoke but the mic didn't follow: headphones, no echo. Stand down so talking over Them is kept.
            let themSpoke = systemLevels[max(0, n - window)..<n].filter { $0 > 0.01 }.count > window / 5
            if best.corr < 0.25, themSpoke {
                gain = 0.01
                lag = nil
                ratios = []
            }
            return
        }
        lag = best.lag
        for i in (n - window)..<n {
            let j = i - best.lag
            guard j >= 0, systemLevels[j] > 0.01 else { continue }
            ratios.append(micLevels[i] / systemLevels[j])
        }
        if ratios.count > 3000 { ratios.removeFirst(ratios.count - 3000) }
        guard ratios.count >= 50 else { return }
        gain = min(4, max(0.01, ratios.sorted()[ratios.count * 2 / 5]))
    }

    public static func rms(_ frame: ArraySlice<Float>) -> Float {
        (frame.reduce(0) { $0 + $1 * $1 } / Float(max(1, frame.count))).squareRoot()
    }

    public static func correlation(_ a: [Float], _ b: [Float]) -> Float {
        let ma = a.reduce(0, +) / Float(a.count), mb = b.reduce(0, +) / Float(b.count)
        var num: Float = 0, da: Float = 0, db: Float = 0
        for (x, y) in zip(a, b) {
            num += (x - ma) * (y - mb)
            da += (x - ma) * (x - ma)
            db += (y - mb) * (y - mb)
        }
        return da > 0 && db > 0 ? num / (da * db).squareRoot() : 0
    }
}

extension EchoGate {
    /// Writes the Mic track with echo removed as `echo-removed/mic.pcm` in `folder` (scratch, deleted by Processing; named
    /// like the track, since a track file's name says which track it is), streaming both tracks 10 s at a time.
    public static func clean(mic: URL, system: URL, in folder: URL) throws -> URL {
        let dir = folder.appendingPathComponent("echo-removed", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("mic.pcm")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let writer = try FileHandle(forWritingTo: out)
        defer { try? writer.close() }
        func write(_ samples: [Float]) throws {
            let ints = samples.map { Int16(max(-1, min(1, $0)) * 32767) }
            try ints.withUnsafeBufferPointer { try writer.write(contentsOf: Data(buffer: $0)) }
        }
        let gate = EchoGate()
        if mic.pathExtension == "pcm", system.pathExtension == "pcm" {
            let m = try FileHandle(forReadingFrom: mic), s = try FileHandle(forReadingFrom: system)
            defer { try? m.close(); try? s.close() }
            func floats(_ data: Data) -> [Float] {
                data.withUnsafeBytes { raw in
                    (0..<data.count / 2).map { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32768 }
                }
            }
            while let micData = try m.read(upToCount: 320_000), !micData.isEmpty {
                gate.addSystem(floats((try s.read(upToCount: 320_000)) ?? Data()))
                try write(gate.clean(floats(micData)))
            }
        } else {
            // Kept audio (.m4a) when re-processing: small enough to read whole.
            let m = try TrackAudio.samples(of: mic), s = try TrackAudio.samples(of: system)
            for start in stride(from: 0, to: m.count, by: 160_000) {
                let end = min(m.count, start + 160_000)
                gate.addSystem(start < s.count ? Array(s[start..<min(s.count, end)]) : [])
                try write(gate.clean(Array(m[start..<end])))
            }
        }
        try write(gate.flush())
        return out
    }
}
