import Foundation

/// What BettrOats films while recording, besides the sound (Settings → Screen video). Off by default.
public enum ScreenVideoSource: String, Codable, Sendable, CaseIterable {
    case off
    /// The Teams call window only: never its main window, never the rest of the screen. Nothing without a call window.
    case callWindow
    /// The whole display BettrOats' own windows are left out of (its subtitles and live transcript).
    case wholeScreen
}

/// One stretch of screen video in a Meeting folder's `video/` folder, named after the second of the recording it
/// starts at (`000754.mov` starts 12:34 in). A recording can have several: the call window can close and reopen.
public struct ScreenVideoSegment: Sendable, Equatable, Identifiable {
    public var url: URL
    /// Seconds from the start of the recording.
    public var start: TimeInterval
    public var id: URL { url }

    /// "000754.mov" → 754 s; nil for any other name.
    public static func start(ofName name: String) -> TimeInterval? {
        guard name.hasSuffix(".mov") else { return nil }
        let stem = name.dropLast(4)
        guard !stem.isEmpty, stem.allSatisfy(\.isNumber), let seconds = Int(stem) else { return nil }
        return TimeInterval(seconds)
    }

    public static func name(at start: TimeInterval) -> String { String(format: "%06d.mov", max(0, Int(start.rounded(.down)))) }
}

extension MeetingFolder {
    public var videoFolder: URL { url.appendingPathComponent("video", isDirectory: true) }

    /// The screen video, earliest first.
    public func videoSegments() -> [ScreenVideoSegment] {
        let files = (try? FileManager.default.contentsOfDirectory(at: videoFolder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in ScreenVideoSegment.start(ofName: url.lastPathComponent).map { ScreenVideoSegment(url: url, start: $0) } }
            .sorted { $0.start < $1.start }
    }

    /// Where a stretch starting at `start` goes; the folder is made. Never an existing file: a second stretch in the
    /// same second goes one second later.
    public func newVideoSegmentURL(at start: TimeInterval) throws -> URL {
        try FileManager.default.createDirectory(at: videoFolder, withIntermediateDirectories: true)
        var t = start.rounded(.down)
        while FileManager.default.fileExists(atPath: videoFolder.appendingPathComponent(ScreenVideoSegment.name(at: t)).path) { t += 1 }
        return videoFolder.appendingPathComponent(ScreenVideoSegment.name(at: t))
    }
}
