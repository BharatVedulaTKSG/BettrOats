@testable import OatsCore
import Testing

/// The echo gate: Them heard by the mic is silenced, you are kept, including over Them and with headphones.
@Suite struct EchoGateTests {
    /// Deterministic noise.
    struct Noise {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int64(bitPattern: state >> 11) % 2001 - 1000) / 1000
        }
    }

    /// Speech-like audio: bursts of noise 150–600 ms long with gaps, at `level`, for `seconds`.
    static func speech(seconds: Double, level: Float, seed: UInt64) -> [Float] {
        var noise = Noise(state: seed), out: [Float] = []
        let total = Int(seconds * 16_000)
        while out.count < total {
            let on = 2_400 + Int(abs(noise.next()) * 7_200), off = 1_600 + Int(abs(noise.next()) * 6_400)
            out += (0..<on).map { _ in noise.next() * level }
            out += [Float](repeating: 0, count: off)
        }
        return Array(out.prefix(total))
    }

    static func delayed(_ a: [Float], by samples: Int, gain: Float) -> [Float] {
        [Float](repeating: 0, count: samples) + a.dropLast(samples).map { $0 * gain }
    }

    /// Runs the gate in half-second pieces, as the live transcript does.
    static func run(mic: [Float], system: [Float]) -> (gate: EchoGate, out: [Float]) {
        let gate = EchoGate()
        var out: [Float] = []
        for start in stride(from: 0, to: mic.count, by: 8_000) {
            let end = min(mic.count, start + 8_000)
            gate.addSystem(Array(system[start..<end]))
            out += gate.clean(Array(mic[start..<end]))
        }
        return (gate, out + gate.flush())
    }

    static func energy(_ a: ArraySlice<Float>) -> Float { a.reduce(0) { $0 + $1 * $1 } }

    @Test func echoAloneIsSilencedOnceLearned() {
        let them = Self.speech(seconds: 30, level: 0.3, seed: 1)
        let mic = Self.delayed(them, by: 2_400, gain: 0.8) // 150 ms speaker-to-mic, a little quieter
        let (gate, out) = Self.run(mic: mic, system: them)
        #expect(gate.lag.map { abs($0 - 8) <= 2 } == true) // learned ~160 ms
        let after = 10 * 16_000 // after the first lessons
        #expect(Self.energy(out[after...]) < 0.05 * Self.energy(mic[after...]))
    }

    @Test func youAloneIsKept() {
        let you = Self.speech(seconds: 20, level: 0.2, seed: 2)
        let silence = [Float](repeating: 0, count: you.count)
        let (_, out) = Self.run(mic: you, system: silence)
        #expect(Self.energy(out[...]) > 0.99 * Self.energy(you[...]))
    }

    @Test func youTalkingOverThemIsKept() {
        let them = Self.speech(seconds: 30, level: 0.3, seed: 3)
        let echo = Self.delayed(them, by: 2_400, gain: 0.5)
        // From 15 s you talk too, much louder at the mic than the echo of them.
        var you = [Float](repeating: 0, count: them.count)
        let yours = Self.speech(seconds: 15, level: 0.9, seed: 4)
        for i in yours.indices { you[15 * 16_000 + i] = yours[i] }
        let mic = zip(echo, you).map { $0 + $1 }
        let (_, out) = Self.run(mic: mic, system: them)
        let tail = (15 * 16_000)...
        #expect(Self.energy(out[tail]) > 0.8 * Self.energy(you[tail]))
    }

    @Test func withHeadphonesNothingIsRemoved() {
        // Them and you independent, nothing of them at the mic: the gate stands down after learning there's no echo.
        let them = Self.speech(seconds: 30, level: 0.3, seed: 5)
        let you = Self.speech(seconds: 30, level: 0.2, seed: 6)
        let (gate, out) = Self.run(mic: you, system: them)
        #expect(gate.gain < 0.05)
        let after = 10 * 16_000
        #expect(Self.energy(out[after...]) > 0.95 * Self.energy(you[after...]))
    }
}
