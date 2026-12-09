import Foundation
@testable import OatsOnDevice
import Testing

/// The Indic encoder sees only a few input lengths, so the GPU keeps a few programs rather than one per length.
@Suite struct IndicPaddingTests {
    /// Band b, frame f → b * 1000 + f + 1 (never 0, so padding is easy to tell apart).
    func features(_ frames: Int, bands: Int = 3) -> [Float] {
        (0..<bands).flatMap { b in (0..<frames).map { Float(b * 1000 + $0 + 1) } }
    }

    @Test func padsToTheShortestBucketThatHoldsIt() {
        #expect(IndicFlex.padded(features(101, bands: 1), frames: 101, bands: 1).frames == 501)   // 1 s → 5 s
        #expect(IndicFlex.padded(features(501, bands: 1), frames: 501, bands: 1).frames == 501)   // exactly 5 s
        #expect(IndicFlex.padded(features(502, bands: 1), frames: 502, bands: 1).frames == 1001)
        #expect(IndicFlex.padded(features(1501, bands: 1), frames: 1501, bands: 1).frames == 1501) // a 15 s piece
        #expect(IndicFlex.padded(features(2400, bands: 1), frames: 2400, bands: 1).frames == 3001)
        #expect(IndicFlex.padded(features(3001, bands: 1), frames: 3001, bands: 1).frames == 3001) // 30 s, the most
    }

    @Test func everyLengthUpTo30SecondsMapsToFiveShapes() {
        let shapes = Set((1...3001).map { IndicFlex.padded([Float](repeating: 1, count: $0), frames: $0, bands: 1).frames })
        #expect(shapes == Set(IndicFlex.frameBuckets))
    }

    @Test func eachBandKeepsItsFramesThenZeros() {
        let input = features(300)
        let out = IndicFlex.padded(input, frames: 300, bands: 3)
        #expect(out.frames == 501)
        #expect(out.features.count == 3 * 501)
        for band in 0..<3 {
            let row = Array(out.features[band * 501..<(band + 1) * 501])
            #expect(Array(row[..<300]) == Array(input[band * 300..<(band + 1) * 300]))
            #expect(row[300...].allSatisfy { $0 == 0 })
        }
    }

    @Test func theMaskMarksRealFramesOnly() {
        let out = IndicFlex.padded(features(300, bands: 1), frames: 300, bands: 1)
        #expect(out.mask.count == 501)
        #expect(out.mask.prefix(300).allSatisfy { $0 == 1 })
        #expect(out.mask.dropFirst(300).allSatisfy { $0 == 0 })
    }
}
