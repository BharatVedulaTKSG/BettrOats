import AppKit
import OatsCapture
import OatsCore
import ScreenCaptureKit

/// With "Keep shared-screen snapshots" on: while recording, every 10 s, a picture of the Teams *call* window (never
/// its main window, never the screen), kept in the Meeting folder's `screens/` only when it changed (`ScreenChangeGate`).
/// Needs Screen Recording (asked for by the Settings toggle) and Accessibility (to find the call window by title).
@MainActor
final class ShareSnapshots {
    static let shared = ShareSnapshots()
    static let interval: TimeInterval = 10
    private static let teams = "com.microsoft.teams2"

    private var timer: Timer?
    private var folder: MeetingFolder?
    private var startedAt: Date?
    private var gate = ScreenChangeGate()
    private var busy = false

    func start(_ folder: MeetingFolder, startedAt: Date) {
        stop()
        guard AppModel.shared.settings.load().shareSnapshots, Snapshots.folder == nil else { return }
        self.folder = folder
        self.startedAt = startedAt
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { _ in
            MainActor.assumeIsolated { ShareSnapshots.shared.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        folder = nil
        startedAt = nil
        gate.reset()
    }

    /// The Teams call window's title, from the window titles Teams exposes; nil with no call window. The main window
    /// ("Chat | …", "Calendar | …") never qualifies (`CallTitle`).
    static func callWindowTitle() -> String? {
        guard TeamsWindows.allowed else { return nil }
        return TeamsWindows.titles().first { CallTitle.from(teamsWindowTitles: [$0]) != nil }
    }

    private func tick() {
        guard !busy, let folder, let startedAt, TeamsRing.allowed, AppModel.shared.settings.load().shareSnapshots,
              let title = Self.callWindowTitle() else { return }
        busy = true
        let t = Date().timeIntervalSince(startedAt)
        Task { @MainActor in
            defer { busy = false }
            guard let image = await Self.capture(title: title), let hash = PerceptualHash.of(image),
                  self.folder == folder, gate.keep(hash) else { return }
            try? folder.saveScreenSnapshot(image, at: t)
        }
    }

    /// The window owned by Teams with exactly this title, at up to 1600 px wide; nil when it's gone or off screen.
    private static func capture(title: String) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { $0.owningApplication?.bundleIdentifier == teams && $0.title == title }),
              window.frame.width > 80, window.frame.height > 60 else { return nil }
        let config = SCStreamConfiguration()
        let scale = min(2, 1600 / window.frame.width)
        config.width = Int(window.frame.width * scale)
        config.height = Int(window.frame.height * scale)
        config.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window),
                                                           configuration: config)
    }
}
