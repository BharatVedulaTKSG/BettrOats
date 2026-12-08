import AppKit
import OatsCore
import SwiftUI

/// `BETTROATS_SNAPSHOTS_ONLY=features`: offscreen pictures of the Meetings window's newer pieces (sidebar sections,
/// share menu, after-meeting actions, call prompts, onboarding pages, screen snapshots), drawn from demo data so no real
/// name or transcript appears. No permission needed; nothing is captured from the screen.
@MainActor
enum FeatureSnapshots {
    static func run(into folder: URL) async {
        AppActions.openMainWindow()
        await pause(2)
        if let window = mainWindow {
            window.setContentSize(CGSize(width: 1280, height: 820))
            await pause(1.2)
            draw(window, to: folder.appendingPathComponent("features-meetings.png"))
        }
        for (name, view) in pieces {
            await render(view, to: folder.appendingPathComponent("features-\(name).png"))
        }
        for step in steps { await step(folder) }
    }

    /// Standalone views, each in its own window.
    static var pieces: [(String, AnyView)] {
        [
            // The share section of the ⋯ menu, laid out as menu rows.
            ("share-menu", AnyView(VStack(alignment: .leading, spacing: 0) { ShareMenuItems(file: demoFile) }
                .buttonStyle(QuietButtonStyle()).frame(width: 240))),
            ("after-meeting", AnyView(AfterMeetingBar(file: demoFile, date: .now, duration: 1800, tasks: 2).frame(width: 420))),
            ("after-meeting-narrow", AnyView(AfterMeetingBar(file: demoFile, date: .now, duration: 1800, tasks: 2).frame(width: 300))),
        ]
    }

    /// Steps that drive the main window (select a person, open a prep note…) and photograph it.
    static var steps: [(URL) async -> Void] { [] }

    static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix(AppActions.mainWindowID) == true }
    }

    static var demoStore: MeetingStore? {
        ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"].map { MeetingStore(root: URL(fileURLWithPath: $0)) }
    }

    /// The demo Meeting file with the most notes, for pieces that show one Meeting.
    static var demoFile: URL? {
        demoStore?.list().compactMap { try? $0.readStatus().meetingFile }.map(URL.init(fileURLWithPath:))
            .max { (try? String(contentsOf: $0, encoding: .utf8).count) ?? 0 < (try? String(contentsOf: $1, encoding: .utf8).count) ?? 0 }
    }

    static func render(_ view: AnyView, to url: URL) async {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view.padding(Theme.s5).background(Theme.canvas))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderFront(nil)
        await pause(1)
        draw(window, to: url)
        window.close()
    }

    static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    static func draw(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
