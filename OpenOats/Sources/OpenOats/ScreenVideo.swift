import AppKit
import OatsCore
import ScreenCaptureKit

/// Settings → Screen video: while recording, films the Teams call window or the whole screen into the Meeting folder's
/// `video/` folder, to play back with the call.
///
/// Built to cost next to nothing. It always films a *display* (which WindowServer has drawn anyway); "Call window"
/// keeps only that window, cropped to it. Filming one window on its own (`desktopIndependentWindow`) makes WindowServer
/// draw it a second time for every frame, which measured about twice the GPU work of not filming at all; filming the
/// display measured the same as not filming. ScreenCaptureKit only hands over a frame when the picture changed, at
/// most `fps` a second, and the Mac's media engine encodes it (HEVC), not the CPU or GPU cores.
///
/// A recording can hold several stretches, each its own file named after the second it starts at: the call window
/// can close and reopen, move or change size, and a stream can stop (another display, sleep).
@MainActor
final class ScreenVideo: NSObject, ObservableObject, SCStreamDelegate, SCRecordingOutputDelegate {
    static let shared = ScreenVideo()
    static let fps: Int32 = 5
    /// The longest side of the video, in pixels: enough to read a shared slide, half a Retina screen's width.
    static let maxWidth = 1920
    private static let teams = "com.microsoft.teams2"

    /// What is being filmed right now; nil when nothing is (off, no call window yet, between stretches).
    @Published private(set) var filming: ScreenVideoSource? {
        didSet { if filming != oldValue { AppModel.shared.objectWillChange.send() } } // the menu's recording card shows it
    }

    private var folder: MeetingFolder?
    private var startedAt: Date?
    private var source = ScreenVideoSource.off
    private var timer: Timer?
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    /// What the current stretch films, to notice when the call window moves, changes size or goes.
    private var filmed: Target.Key?
    private var busy = false

    func start(_ folder: MeetingFolder, startedAt: Date) {
        stop()
        let source = AppModel.shared.settings.load().screenVideo
        guard source != .off, Snapshots.folder == nil, ProcessInfo.processInfo.environment["OATS_FAKE_CAPTURE"] != "1" else { return }
        self.folder = folder
        self.startedAt = startedAt
        self.source = source
        tick()
        // Every few seconds: start a stretch when there's something to film, end it when that's gone or moved.
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { ScreenVideo.shared.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        folder = nil
        startedAt = nil
        source = .off
        endStretch()
    }

    private func tick() {
        guard !busy, let folder, source != .off, TeamsRing.allowed else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
                  self.folder == folder else { return }
            let target = Self.target(source, in: content)
            if let filmed, target?.key != filmed { endStretch() } // the call window closed, moved or changed size
            guard stream == nil, let target else { return }
            beginStretch(target, folder: folder)
        }
    }

    private struct Target {
        let display: SCDisplay
        let window: SCWindow?
        let filter: SCContentFilter
        /// The part of the display to film, in its points.
        let rect: CGRect

        struct Key: Equatable {
            let display: CGDirectDisplayID
            let window: CGWindowID?
            let rect: CGRect
        }
        var key: Key { Key(display: display.displayID, window: window?.windowID, rect: rect) }
    }

    /// What to film: the display under the Teams call window with only that window in it, or the main display without
    /// BettrOats' own windows. nil when there is nothing to film (no call window, a minimised one).
    private static func target(_ source: ScreenVideoSource, in content: SCShareableContent) -> Target? {
        switch source {
        case .off:
            return nil
        case .callWindow:
            guard let title = ShareSnapshots.callWindowTitle(),
                  let window = content.windows.first(where: { $0.owningApplication?.bundleIdentifier == teams && $0.title == title }),
                  window.frame.width > 80, window.frame.height > 60,
                  let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: window.frame.midX, y: window.frame.midY)) })
            else { return nil }
            let rect = window.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
                .intersection(CGRect(origin: .zero, size: display.frame.size))
            guard rect.width > 80, rect.height > 60 else { return nil }
            return Target(display: display, window: window, filter: SCContentFilter(display: display, including: [window]), rect: rect)
        case .wholeScreen:
            let main = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == main }) ?? content.displays.first else { return nil }
            let ours = content.applications.filter { $0.processID == getpid() }
            return Target(display: display, window: nil,
                          filter: SCContentFilter(display: display, excludingApplications: ours, exceptingWindows: []),
                          rect: CGRect(origin: .zero, size: display.frame.size))
        }
    }

    private func beginStretch(_ target: Target, folder: MeetingFolder) {
        guard let startedAt, let url = try? folder.newVideoSegmentURL(at: Date().timeIntervalSince(startedAt)) else { return }
        let config = SCStreamConfiguration()
        let scale = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == target.display.displayID }?
            .backingScaleFactor ?? 2
        let pixels = CGSize(width: target.rect.width * scale, height: target.rect.height * scale)
        let fit = min(1, CGFloat(Self.maxWidth) / max(pixels.width, pixels.height))
        // Even sizes: the encoder wants them.
        config.width = Int(pixels.width * fit / 2) * 2
        config.height = Int(pixels.height * fit / 2) * 2
        config.sourceRect = target.rect
        config.minimumFrameInterval = CMTime(value: 1, timescale: Self.fps)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.queueDepth = 3
        config.showsCursor = source == .wholeScreen
        config.capturesAudio = false

        let recording = SCRecordingOutputConfiguration()
        recording.outputURL = url
        recording.outputFileType = .mov
        recording.videoCodecType = .hevc
        let output = SCRecordingOutput(configuration: recording, delegate: self)
        let stream = SCStream(filter: target.filter, configuration: config, delegate: self)
        do { try stream.addRecordingOutput(output) } catch { return }
        self.stream = stream
        self.output = output
        filmed = target.key
        let source = self.source
        Task { @MainActor in
            do {
                try await stream.startCapture()
                if self.stream === stream { filming = source }
            } catch {
                if self.stream === stream { self.stream = nil; self.output = nil; filmed = nil }
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Ends the current stretch; the file is finished when the stream stops.
    private func endStretch() {
        let stream = self.stream
        self.stream = nil
        output = nil
        filmed = nil
        filming = nil
        if let stream { Task { try? await stream.stopCapture() } }
    }

    // MARK: SCStreamDelegate, SCRecordingOutputDelegate

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let id = ObjectIdentifier(stream)
        Task { @MainActor in
            guard let current = self.stream, ObjectIdentifier(current) == id else { return }
            self.stream = nil
            output = nil
            filmed = nil
            filming = nil // the next tick starts a new stretch if there's still something to film
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        let id = ObjectIdentifier(recordingOutput)
        Task { @MainActor in
            guard let current = output, ObjectIdentifier(current) == id else { return }
            endStretch()
        }
    }
}
