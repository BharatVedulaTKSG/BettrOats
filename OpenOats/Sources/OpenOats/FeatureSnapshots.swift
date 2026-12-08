import AppKit
import OatsCore
import SwiftUI

/// `BETTROATS_SNAPSHOTS_ONLY=features`: offscreen pictures of the Meetings window's newer pieces (sidebar sections,
/// share menu, after-meeting actions, call prompts, onboarding pages, screen snapshots), drawn from demo data so no real
/// name or transcript appears. No permission needed; nothing is captured from the screen.
@MainActor
enum FeatureSnapshots {
    static func run(into folder: URL) async {
        UpNextModel.demo = demoEvents
        if let store = demoStore, let first = demoEvents.first {
            try? store.savePrep(PrepNote(event: first, notes: "- Is the realm cut-over still on for Friday?\n- [ ] Ask Jane for the rollback plan"))
        }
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
            ("prompt-calendar", AnyView(CallPromptCard(kind: .calendar(demoEvents[0]), record: {}, later: {}, mute: {}))),
            ("prompt-call", AnyView(CallPromptCard(kind: .call(CallApp.named("com.microsoft.teams2")!), record: {}, later: {}, mute: {}))),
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
    static var steps: [(URL) async -> Void] { [choosePersonStep, openPrepStep, trashOldest, onboardingStep, sampleStep, screensStep] }

    /// Made-up upcoming meetings for Up next: one on now, one soon, a copy of the first from a second calendar (shown
    /// once), and two tomorrow, one with a long title.
    static let demoEvents: [CalendarEvent] = {
        let now = Date(), calendar = Calendar.current
        let tomorrow = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: 1, to: now)!)!
        let standUp = now - 6 * 60
        return [
            CalendarEvent(title: "Keycloak migration stand-up", start: standUp, end: standUp + 30 * 60, withOthers: true, id: "demo-1",
                          callLink: URL(string: "https://teams.microsoft.com/l/meetup-join/demo"), attendees: ["jane@example.com", "marcus@example.com"]),
            CalendarEvent(title: "Keycloak migration stand-up", start: standUp, end: standUp + 30 * 60, withOthers: true, id: "demo-1-copy"),
            CalendarEvent(title: "Release checklist", start: now + 8 * 60, end: now + 38 * 60, withOthers: true, id: "demo-3",
                          callLink: URL(string: "https://acme.zoom.us/j/123"), attendees: ["alex@example.com", "jane@example.com", "marcus@example.com"]),
            CalendarEvent(title: "Design review with Jane Cooper", start: tomorrow, end: tomorrow + 1800, withOthers: true, id: "demo-2",
                          attendees: ["jane@example.com"]),
            CalendarEvent(title: "Quarterly planning: roadmap, hiring and the onboarding redesign for the next release",
                          start: tomorrow + 5400, end: tomorrow + 9000, withOthers: true, id: "demo-4",
                          callLink: URL(string: "https://meet.google.com/abc-defg-hij"),
                          attendees: (1...7).map { "person\($0)@example.com" }),
        ]
    }()

    static let openPrep = Notification.Name("BettrOats.snapshots.openPrep")

    static func openPrepStep(_ folder: URL) async {
        guard let window = mainWindow else { return }
        NotificationCenter.default.post(name: openPrep, object: demoEvents[0])
        await pause(1.2)
        draw(window, to: folder.appendingPathComponent("features-up-next-prep.png"))
        NotificationCenter.default.post(name: openPrep, object: nil)
        await pause(0.8)
    }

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

    /// Onboarding's permissions and done pages, hosted in an ordinary window (no screen-wide blur).
    static func onboardingStep(_ folder: URL) async {
        for step in [OnboardingView.Step.permissions, .done] {
            let flow = OnboardingFlow()
            flow.step = step
            flow.consent = true
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 720), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: OnboardingView(model: .shared, flow: flow, finish: {}).background(Theme.canvas))
            window.orderFront(nil)
            await pause(1.6)
            draw(window, to: folder.appendingPathComponent("features-onboarding-\(step == .done ? "done" : "permissions").png"))
            window.close()
        }
    }

    /// The sample Meeting onboarding ends on, open in the main window.
    static func sampleStep(_ folder: URL) async {
        guard let store = demoStore, let window = mainWindow,
              let sample = try? SampleMeeting.install(in: store, notesFolder: AppModel.shared.settings.load().notesFolder) else { return }
        AppModel.shared.objectWillChange.send()
        await pause(0.8)
        AppModel.shared.selection = sample.id
        await pause(1.5)
        draw(window, to: folder.appendingPathComponent("features-sample-meeting.png"))
    }

    /// Shared-screen snapshots: made-up slides (drawn here, nothing captured) put in the demo call's `screens/`.
    static func screensStep(_ folder: URL) async {
        guard let store = demoStore, let window = mainWindow,
              let entry = store.entries(notesFolder: AppModel.shared.settings.load().notesFolder)
                  .first(where: { $0.title == "Weekly Product Sync" }), let meeting = entry.folder else { return }
        let slides: [(TimeInterval, String, [String])] = [
            (0, "Weekly Product Sync", ["Agenda", "Release status", "Export timeouts"]),
            (4, "Release status", ["Keycloak upgrade: done", "Login flow: passed QA", "Ship date: Thursday"]),
            (9, "Export timeouts", ["Big workspaces time out", "Move export to a background job", "Owner: Marcus Lee"]),
            (14, "Next steps", ["Export fix by Wednesday", "Confirm the release window"]),
        ]
        for (time, title, bullets) in slides {
            let slide = VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.system(size: 34, weight: .bold))
                ForEach(bullets, id: \.self) { Text("•  \($0)").font(.system(size: 22)) }
                Spacer()
                Text("Jane Cooper is presenting").font(.system(size: 14)).opacity(0.6)
            }
            .foregroundStyle(Color.black.opacity(0.85)).padding(40)
            .frame(width: 800, height: 450, alignment: .topLeading).background(Color(red: 0.96, green: 0.95, blue: 0.92))
            let renderer = ImageRenderer(content: slide)
            renderer.scale = 2
            if let image = renderer.cgImage { try? meeting.saveScreenSnapshot(image, at: time) }
        }
        AppModel.shared.selection = nil
        await pause(0.5)
        AppModel.shared.selection = entry.id
        await pause(2)
        draw(window, to: folder.appendingPathComponent("features-screens.png"))
        await render(AnyView(ScreenStrip(shots: meeting.screenSnapshots(), time: 10, open: { _ in }).frame(width: 620)),
                     to: folder.appendingPathComponent("features-screens-strip.png"))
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
