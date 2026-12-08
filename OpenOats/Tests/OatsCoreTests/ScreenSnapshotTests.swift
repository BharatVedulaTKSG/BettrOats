import CoreGraphics
import Foundation
import ImageIO
@testable import OatsCore
import Testing

/// Shared-screen snapshots: which captures are kept, and how they're named and listed in a Meeting folder.
@Suite final class ScreenSnapshotTests: Sendable {
    let ws = Workspace()
    deinit { try? FileManager.default.removeItem(at: ws.root) }

    /// A made-up "slide": a light page with dark bars at the given rows, plus an optional cursor dot.
    static func slide(bars: [Int], cursor: CGPoint? = nil, width: Int = 320, height: Int = 200) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.95, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0.15, alpha: 1))
        for (i, row) in bars.enumerated() {
            context.fill(CGRect(x: 20 + i * 30, y: row, width: 120 + i * 40, height: 18))
        }
        if let cursor { context.fillEllipse(in: CGRect(origin: cursor, size: CGSize(width: 3, height: 3))) }
        return context.makeImage()!
    }

    @Test func namesAreTimesInTheRecording() {
        #expect(ScreenSnapshot.name(at: 754.6) == "000754.png")
        #expect(ScreenSnapshot.time(ofName: "000754.png") == 754)
        #expect(ScreenSnapshot.time(ofName: "notes.png") == nil)
        #expect(ScreenSnapshot.time(ofName: "000754.jpg") == nil)
        #expect(ScreenSnapshot.time(ofName: ".png") == nil)
    }

    @Test func hashesSeeASlideChangeButNotACursor() throws {
        let first = try #require(PerceptualHash.of(Self.slide(bars: [150, 110, 70])))
        let cursor = try #require(PerceptualHash.of(Self.slide(bars: [150, 110, 70], cursor: CGPoint(x: 200, y: 40))))
        let next = try #require(PerceptualHash.of(Self.slide(bars: [30, 90, 160])))
        #expect(PerceptualHash.distance(first, cursor) <= 2)
        #expect(PerceptualHash.distance(first, next) > 10)
    }

    @Test func gradientHashIsAllOnesOrZeros() {
        let falling = (0..<8).flatMap { _ in (0..<9).map { UInt8(200 - $0 * 20) } }
        #expect(PerceptualHash.of(gray: falling) == .max)
        #expect(PerceptualHash.of(gray: Array(repeating: 7, count: 72)) == 0)
        #expect(PerceptualHash.distance(.max, 0) == 64)
    }

    @Test func theGateKeepsOnlyChanges() {
        var gate = ScreenChangeGate(threshold: 6)
        let kept = [0, 0b111, 0xFF, 0xFF].map { gate.keep($0) } // 3 bits apart: the same picture; 8: a new one
        #expect(kept == [true, false, true, false])
        gate.reset()
        let again = gate.keep(0xFF)
        #expect(again)
    }

    @Test func savedSnapshotsAreListedInOrder() throws {
        let folder = try ws.store.create(startedAt: Workspace.start)
        try folder.saveScreenSnapshot(Self.slide(bars: [30]), at: 95)
        try folder.saveScreenSnapshot(Self.slide(bars: [90]), at: 12)
        try Data().write(to: folder.screensFolder.appendingPathComponent("stray.txt"))
        let shots = folder.screenSnapshots()
        #expect(shots.map(\.time) == [12, 95])
        #expect(shots.map(\.url.lastPathComponent) == ["000012.png", "000095.png"])
        let source = try #require(CGImageSourceCreateWithURL(shots[0].url as CFURL, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 320)
        #expect(ws.store.list().count == 1, "screens/ lives inside the Meeting folder")
    }

    @Test func theSettingIsOffByDefaultAndSurvivesOldSettings() throws {
        #expect(Settings().shareSnapshots == false)
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"askToRecordCalls":true}"#.utf8))
        #expect(old.shareSnapshots == false)
        var on = Settings()
        on.shareSnapshots = true
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(on)).shareSnapshots)
    }
}
