import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What was on the shared screen during a call: PNGs of the call window, taken every few seconds while recording and
/// kept only when the picture changed (a new slide, another shared window). They live in the Meeting folder's
/// `screens/` folder, each named after its time in the recording (`000754.png` is 12:34 in).
public struct ScreenSnapshot: Sendable, Equatable, Identifiable {
    public var url: URL
    /// Seconds from the start of the recording.
    public var time: TimeInterval
    public var id: URL { url }

    /// "000754.png" → 754 s; nil for any other name.
    public static func time(ofName name: String) -> TimeInterval? {
        guard name.hasSuffix(".png") else { return nil }
        let stem = name.dropLast(4)
        guard !stem.isEmpty, stem.allSatisfy(\.isNumber), let seconds = Int(stem) else { return nil }
        return TimeInterval(seconds)
    }

    public static func name(at time: TimeInterval) -> String { String(format: "%06d.png", max(0, Int(time.rounded(.down)))) }
}

extension MeetingFolder {
    public var screensFolder: URL { url.appendingPathComponent("screens", isDirectory: true) }

    /// The kept snapshots, earliest first.
    public func screenSnapshots() -> [ScreenSnapshot] {
        let files = (try? FileManager.default.contentsOfDirectory(at: screensFolder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in ScreenSnapshot.time(ofName: url.lastPathComponent).map { ScreenSnapshot(url: url, time: $0) } }
            .sorted { $0.time < $1.time }
    }

    /// Text read off the snapshots for the Notes prompt, one `[HH:MM:SS] text` line each, repeats dropped, at most
    /// `maxChars`; nil when there is none. Read from a `000754.txt` beside each PNG.
    // ponytail: nothing writes the .txt files yet (no OCR runs anywhere); an OCR pass at capture or in `oats` fills them.
    public func screenText(maxChars: Int = 4_000) -> String? {
        var seen = Set<String>(), out = ""
        for snapshot in screenSnapshots() {
            guard let raw = try? String(contentsOf: snapshot.url.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8) else { continue }
            let text = String(raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(maxChars / 4))
            guard !text.isEmpty, seen.insert(text).inserted else { continue }
            let line = "[\(Processing.clock(snapshot.time))] \(text)"
            guard out.count + line.count + 1 <= maxChars else { break }
            out += out.isEmpty ? line : "\n" + line
        }
        return out.isEmpty ? nil : out
    }

    /// Writes `image` as a PNG at `time`; a snapshot already at that second is replaced.
    @discardableResult
    public func saveScreenSnapshot(_ image: CGImage, at time: TimeInterval) throws -> ScreenSnapshot {
        try FileManager.default.createDirectory(at: screensFolder, withIntermediateDirectories: true)
        let url = screensFolder.appendingPathComponent(ScreenSnapshot.name(at: time))
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        try (data as Data).write(to: url, options: .atomic)
        return ScreenSnapshot(url: url, time: time)
    }
}

/// A difference hash: the picture shrunk to 9×8 grey pixels, one bit per pair of neighbours (is the left one
/// brighter?). Near-identical frames (a cursor, a clock, compression noise) differ in a few bits; a new slide in many.
public enum PerceptualHash {
    /// The 64-bit hash of `image`, or nil when it can't be drawn.
    public static func of(_ image: CGImage) -> UInt64? {
        let width = 9, height = 8
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? of(gray: pixels) : nil
    }

    /// The hash of 9×8 grey values, row by row.
    public static func of(gray pixels: [UInt8]) -> UInt64 {
        precondition(pixels.count == 72, "9×8 pixels")
        var hash: UInt64 = 0
        for row in 0..<8 {
            for column in 0..<8 {
                hash <<= 1
                if pixels[row * 9 + column] > pixels[row * 9 + column + 1] { hash |= 1 }
            }
        }
        return hash
    }

    /// How many of the 64 bits differ.
    public static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }
}

/// Decides which captures to keep: the first, then each that differs from the last kept one by more than
/// `threshold` bits of its `PerceptualHash`.
public struct ScreenChangeGate: Sendable {
    public var threshold: Int
    public private(set) var last: UInt64?

    public init(threshold: Int = 6) { self.threshold = threshold }

    /// true (and remembers `hash`) when this capture is new enough to keep.
    public mutating func keep(_ hash: UInt64) -> Bool {
        if let last, PerceptualHash.distance(last, hash) <= threshold { return false }
        last = hash
        return true
    }

    public mutating func reset() { last = nil }
}
