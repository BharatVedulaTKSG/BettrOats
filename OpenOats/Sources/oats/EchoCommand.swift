import Foundation
import OatsCore

/// `oats echo <meeting-id> [--write]`: runs the echo gate over a Meeting's Mic and System tracks (`.pcm`) and reports
/// how much echo it removed and how much of your own speech it kept. `--write` saves `mic-echo-removed.pcm` beside them.
func echoCommand(_ id: String, write: Bool) throws {
    guard let folder = meetingStore.folder(id: id) else { throw CLIError("No Meeting \(id).") }
    let mic = try pcm(folder.micTrackURL), system = try pcm(folder.systemTrackURL)
    let n = min(mic.count, system.count)
    let gate = EchoGate()
    var cleaned: [Float] = []
    let chunk = 8_000 // feed half-second pieces, like the live transcript
    for start in stride(from: 0, to: n, by: chunk) {
        let end = min(n, start + chunk)
        gate.addSystem(Array(system[start..<end]))
        cleaned += gate.clean(Array(mic[start..<end]))
    }
    cleaned += gate.flush()
    let frame = EchoGate.frame
    let frames = n / frame
    func level(_ a: [Float], _ f: Int) -> Float { EchoGate.rms(a[(f * frame)..<min(a.count, (f + 1) * frame)]) }
    let micL = (0..<frames).map { level(mic, $0) }, sysL = (0..<frames).map { level(system, $0) }
    let outL = (0..<frames).map { f in f * frame < cleaned.count ? level(cleaned, f) : 0 }
    let lag = gate.lag ?? 0
    func corr(_ a: [Float]) -> Float { EchoGate.correlation(Array(a[lag...]), Array(sysL[..<(frames - lag)])) }
    let removed = zip(micL, outL).filter { $0 > 0.003 && $1 == 0 }.count
    let active = micL.filter { $0 > 0.003 }.count
    // You alone: mic clearly active while the System track has been quiet for the last half second.
    let alone = (0..<frames).filter { f in micL[f] > 0.01 && sysL[max(0, f - 25)...f].allSatisfy { $0 < 0.003 } }
    let kept = alone.filter { outL[$0] > 0 }.count
    print(String(format: "%.0f s analysed; learned delay %d ms, echo level %.0f dB", Double(n) / 16_000, lag * 20,
                 20 * log10(Double(max(gate.gain, 1e-4)))))
    print(String(format: "mic frames silenced as echo: %d of %d active (%.0f%%)", removed, active, 100 * Double(removed) / Double(max(1, active))))
    print(String(format: "mic vs System correlation: %.2f before, %.2f after", corr(micL), corr(outL)))
    print(String(format: "your speech while Them is silent: %d of %d frames kept (%.0f%%)", kept, alone.count,
                 100 * Double(kept) / Double(max(1, alone.count))))
    if write {
        let url = folder.url.appendingPathComponent("mic-echo-removed.pcm")
        try Data(cleaned.map { Int16(max(-1, min(1, $0)) * 32767) }.withUnsafeBufferPointer { Data(buffer: $0) }).write(to: url)
        print("wrote \(url.path)")
    }
}

private func pcm(_ url: URL) throws -> [Float] {
    let data = try Data(contentsOf: url)
    return data.withUnsafeBytes { raw in
        (0..<data.count / 2).map { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32768 }
    }
}
