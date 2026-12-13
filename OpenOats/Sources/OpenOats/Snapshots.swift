import AppKit
import OatsCore
import ScreenCaptureKit
import SwiftUI

/// `BETTROATS_SNAPSHOTS=<folder>`: photographs the app's own windows for the README, then quits. Run by
/// `scripts/make_screenshots.sh` with demo settings (`OATS_DEFAULTS_SUITE`) and demo Meetings (`OATS_MEETINGS_DIR`),
/// so no real name, folder or transcript appears. Needs the Screen Recording permission.
@MainActor
enum Snapshots {
    static var folder: URL? { ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOTS"].map { URL(fileURLWithPath: $0) } }
    /// For pictures of a Meeting mid-use: the player at this second, the find field holding this text.
    static var seek: TimeInterval? { folder == nil ? nil : ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOT_SEEK"].flatMap(Double.init) }
    static var find: String? { folder == nil ? nil : ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOT_FIND"] }

    static func runIfAsked() {
        guard let folder else { return }
        Task {
            await run(into: folder)
            NSApp.terminate(nil)
        }
    }

    private static func run(into folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOTS_ONLY"] == "menu" { return await MenuSnapshots.run(into: folder) }
        // `BETTROATS_SNAPSHOTS_ONLY=subtitles`: the live subtitles and the notch island over a stand-in desktop,
        // drawn offscreen while a scripted call plays, including frames caught mid-motion.
        if ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOTS_ONLY"] == "subtitles" {
            await SubtitleSnapshots.run(into: folder)
            return
        }
        if ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOTS_ONLY"] == "features" { return await FeatureSnapshots.run(into: folder) }
        if ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOTS_ONLY"] == "notes" { return await NotesSettingsSnapshots.run(into: folder) }
        // `BETTROATS_SNAPSHOTS_ONLY=about`: About and each page of What's New, drawn offscreen.
        if ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOTS_ONLY"] == "about" {
            let about = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 1400), styleMask: [.titled], backing: .buffered, defer: false)
            about.isReleasedWhenClosed = false
            about.contentView = NSHostingView(rootView: AboutView().frame(width: 520, height: 1400))
            about.orderFront(nil)
            await pause(1.5)
            draw(about, to: folder.appendingPathComponent("about.png"))
            about.close()
            for page in WhatsNewView.pages.indices {
                let tour = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
                tour.isReleasedWhenClosed = false
                tour.appearance = NSAppearance(named: .darkAqua)
                tour.contentView = NSHostingView(rootView: WhatsNewView(page: page))
                tour.orderFront(nil)
                await pause(1.2)
                draw(tour, to: folder.appendingPathComponent("whats-new-\(page).png"))
                tour.close()
            }
            return
        }
        // `BETTROATS_SNAPSHOTS_ONLY=meetings`: just the Meetings window, drawn offscreen (no permission needed), wide
        // and narrow. For checking a layout change; the README pictures still come from the screen.
        if ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOTS_ONLY"] == "meetings" {
            AppActions.openMainWindow()
            await pause(2)
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.hasPrefix(AppActions.mainWindowID) == true })
            else { return }
            for (name, size) in [("wide", CGSize(width: 1280, height: 780)), ("narrow", CGSize(width: 860, height: 720))] {
                window.setContentSize(size)
                await pause(1.2)
                draw(window, to: folder.appendingPathComponent("meetings-\(name).png"))
            }
            // The Speakers panel of the first Meeting, in a window of its own.
            if let root = ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"],
               let meeting = MeetingStore(root: URL(fileURLWithPath: root)).list().first,
               let path = try? meeting.readStatus().meetingFile, let text = try? String(contentsOfFile: path, encoding: .utf8) {
                let panel = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
                panel.isReleasedWhenClosed = false
                panel.contentView = NSHostingView(rootView: SpeakersPanel(meeting: LoadedMeeting(markdown: text), folder: meeting, menu: nil)
                    .background(Theme.canvas))
                panel.setContentSize(panel.contentView!.fittingSize)
                panel.orderFront(nil)
                await pause(1)
                draw(panel, to: folder.appendingPathComponent("speakers.png"))
                panel.close()
            }
            // Settings → Speakers.
            let settings = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            settings.isReleasedWhenClosed = false
            settings.contentView = NSHostingView(rootView: SpeakersTab(model: SettingsModel.shared).frame(width: 560, height: 600))
            settings.orderFront(nil)
            await pause(1.5)
            draw(settings, to: folder.appendingPathComponent("settings-speakers.png"))
            settings.close()
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            FileHandle.standardError.write(Data("Snapshots need the Screen Recording permission.\n".utf8))
            return
        }
        await pause(2)
        // Onboarding, over a stand-in desktop so the blur has something to blur.
        let backdrop = Self.backdrop()
        OnboardingPanel.shared.show()
        if let panel = OnboardingPanel.shared.window { backdrop.order(.below, relativeTo: panel.windowNumber) }
        OnboardingPanel.shared.flow.consent = true
        await pause(0.5)
        for step in OnboardingView.Step.allCases {
            OnboardingPanel.shared.flow.step = step
            await pause(step == .welcome ? 7.5 : 6.5) // let the demo call get a few lines in
            if let screen = NSScreen.main {
                // Below the menu bar: the call strip at the top and the subtitles at the bottom are part of the picture.
                // Without the menu bar and the Dock, which belong to whoever runs this.
                await captureArea(screen.visibleFrame, to: folder.appendingPathComponent("onboarding-\(step).png"))
            }
        }
        OnboardingPanel.shared.finish()
        await pause(1)
        // Settings, tab by tab.
        AppActions.openSettings()
        await pause(1.5)
        for tab in SettingsModel.Tab.allCases {
            SettingsModel.shared.settingsTab = tab
            await pause(1)
            if let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }) {
                // Settings doesn't capture on its own; photograph its place on screen, over the stand-in desktop.
                backdrop.order(.below, relativeTo: window.windowNumber)
                await pause(0.3)
                await captureArea(window.frame.insetBy(dx: -24, dy: -24), to: folder.appendingPathComponent("settings-\(tab.rawValue).png"))
            }
        }
        NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true }?.close()
        backdrop.orderOut(nil)
        // The Meetings window, with the demo Meeting.
        AppActions.openMainWindow()
        await pause(2.5)
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.hasPrefix(AppActions.mainWindowID) == true }) {
            await capture(window, to: folder.appendingPathComponent("meetings.png"))
        }
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// A soft stand-in wallpaper.
    private static func backdrop() -> NSWindow {
        let frame = NSScreen.main?.frame ?? .zero
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ZStack {
            LinearGradient(colors: [Color(red: 0.84, green: 0.88, blue: 0.80), Color(red: 0.55, green: 0.66, blue: 0.62)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(red: 0.95, green: 0.83, blue: 0.62)).frame(width: 700).offset(x: -420, y: -260).blur(radius: 40)
            Circle().fill(Color(red: 0.42, green: 0.55, blue: 0.45)).frame(width: 800).offset(x: 480, y: 300).blur(radius: 50)
            RoundedRectangle(cornerRadius: 18).fill(.white.opacity(0.7)).frame(width: 620, height: 400).offset(x: -260, y: 60)
            RoundedRectangle(cornerRadius: 18).fill(.white.opacity(0.5)).frame(width: 520, height: 340).offset(x: 360, y: -120)
        })
        window.orderFront(nil)
        return window
    }

    private static func display() async -> SCDisplay? {
        let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let id = NSScreen.main?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        return content?.displays.first { $0.displayID == id } ?? content?.displays.first
    }

    /// The middle of the screen, where onboarding draws.
    private static func captureCentre(_ size: CGSize, to url: URL) async {
        guard let screen = NSScreen.main else { return }
        await captureArea(CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2,
                                 width: size.width, height: size.height), to: url)
    }

    /// A part of the screen, in AppKit coordinates (origin bottom left).
    private static func captureArea(_ rect: CGRect, to url: URL) async {
        guard let display = await display(), let screen = NSScreen.main else { return }
        let size = rect.size
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: size.width, height: size.height)
        config.width = Int(size.width * 2)
        config.height = Int(size.height * 2)
        config.showsCursor = false
        await save(try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config), to: url)
    }

    private static func capture(_ window: NSWindow, to url: URL) async {
        let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scWindow = content?.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { return }
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * 2)
        config.height = Int(window.frame.height * 2)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        await save(try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: scWindow),
                                                               configuration: config), to: url)
    }

    /// A window as it draws itself, without the screen: materials come out flat, layout and type are exact.
    static func draw(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func save(_ image: CGImage?, to url: URL) async {
        guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? data.write(to: url)
    }
}
