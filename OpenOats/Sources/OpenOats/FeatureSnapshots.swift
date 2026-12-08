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
            ("transcript-select", AnyView(transcriptSelecting.frame(width: 560))),
            ("remove-lines", AnyView(RemoveLinesSheet(count: 2, hasAudio: true, remove: { _ in }, cancel: {}))),
        ]
    }

    static var demoMeeting: LoadedMeeting? {
        demoFile.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(LoadedMeeting.init)
    }

    @ViewBuilder static var transcriptSelecting: some View {
        if let meeting = demoMeeting {
            VStack(alignment: .leading) {
                LineSelectionBar(count: 2, remove: {}, done: {})
                TranscriptPane(turns: Array(meeting.turns.prefix(5)), tints: meeting.tints, query: "", menu: nil,
                               selection: .constant([2, 3]), startSelecting: { _ in })
            }
        }
    }

    /// Deletes the oldest demo Meeting into a stand-in Trash inside the demo folder (never the real Trash).
    static func trashOldest(_ folder: URL) async {
        guard let store = demoStore, let window = mainWindow,
              let entry = store.entries(notesFolder: AppModel.shared.settings.load().notesFolder).last else { return }
        let trash = store.root.deletingLastPathComponent().appendingPathComponent("Trash")
        _ = try? store.trash(entry) { url in
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let to = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
        AppModel.shared.objectWillChange.send()
        await pause(1.5)
        draw(window, to: folder.appendingPathComponent("features-recently-deleted.png"))
        await render(AnyView(RecentlyDeletedNote(store: store, version: 0, restored: {}, open: true).frame(width: 296)),
                     to: folder.appendingPathComponent("features-recently-deleted-open.png"))
    }

    /// Steps that drive the main window (select a person, open a prep note…) and photograph it.
    static var steps: [(URL) async -> Void] { [choosePersonStep, trashOldest] }

    /// Snapshots only: shows the Meetings with one person, as a click in People does.
    static let choosePerson = Notification.Name("BettrOats.snapshots.choosePerson")

    static func choosePersonStep(_ folder: URL) async {
        guard let window = mainWindow else { return }
        NotificationCenter.default.post(name: choosePerson, object: "Jane Cooper")
        await pause(1.2)
        draw(window, to: folder.appendingPathComponent("features-people-filter.png"))
        NotificationCenter.default.post(name: choosePerson, object: nil)
        await pause(0.8)
    }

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
