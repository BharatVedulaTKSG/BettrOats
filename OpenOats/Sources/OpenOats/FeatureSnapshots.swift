import AppKit
import OatsCore
import SwiftUI

/// `BETTROATS_SNAPSHOTS_ONLY=features`: offscreen pictures of the Meetings window's newer pieces (sidebar sections,
/// share menu, after-meeting actions, call prompts, onboarding pages, screen snapshots), drawn from demo data so no real
/// name or transcript appears. No permission needed; nothing is captured from the screen.
@MainActor
enum FeatureSnapshots {
    static func run(into folder: URL) async {
        // `BETTROATS_SNAPSHOTS_APPEARANCE=light|dark`: draw everything without a `-light`/`-dark` suffix in that appearance.
        if let look = ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOTS_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
        }
        // `BETTROATS_SNAPSHOTS_PIECES=oat,onboarding`: only the pieces and steps whose names contain one of these, for
        // quick iteration.
        let only = ProcessInfo.processInfo.environment["BETTROATS_SNAPSHOTS_PIECES"]?.split(separator: ",").map(String.init)
        let wanted = { (name: String) in only?.contains(where: name.contains) ?? true }
        for (name, view) in pieces where wanted(name) {
            await render(view, to: folder.appendingPathComponent("features-\(name).png"), dark: appearance(name))
        }
        let chosen = steps.filter { wanted($0.0) }
        guard !chosen.isEmpty else { return }
        UpNextModel.demo = demoEvents
        if let store = demoStore, let first = demoEvents.first {
            try? store.savePrep(PrepNote(event: first, notes: "- Is the realm cut-over still on for Friday?\n- [ ] Ask Jane for the rollback plan"))
        }
        AppActions.openMainWindow()
        await pause(2)
        if let window = mainWindow {
            window.setContentSize(CGSize(width: 1280, height: 820))
            await pause(1.2)
            if only == nil { draw(window, to: folder.appendingPathComponent("features-meetings.png")) }
        }
        for (_, step) in chosen { await step(folder) }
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
            ("regenerate-menu", AnyView(VStack(alignment: .leading, spacing: 4) { RegenerateNotesItems(current: "stand-up") { _ in } }
                .frame(width: 240, alignment: .leading))),
            ("new-notes", AnyView(NewNotesRow(use: {}, keep: {}))),
            ("your-notes", AnyView(UserNotesSwitch(original: "- Keycloak cut-over Friday?\n- Ask Jane about rollback", mine: true) {
                Text("Enhanced") }.frame(width: 420, height: 160, alignment: .topLeading))),
            ("enhanced-notes", AnyView(UserNotesSwitch(original: "- Keycloak cut-over Friday?") {
                Text("## Summary\n\nJane Cooper confirmed the Keycloak cut-over for Friday.").font(Theme.reading)
            }.frame(width: 420, height: 160, alignment: .topLeading))),
            ("templates-settings", AnyView(Form { TemplatesSection(model: .shared) }.formStyle(.grouped).frame(width: 520, height: 470))),
            ("ask-answer", AnyView(askConversation(pending: nil).frame(width: 340, height: 480))),
            ("ask-thinking", AnyView(askConversation(pending: "When does the Keycloak cut-over happen?").frame(width: 340, height: 480))),
            ("ask-empty", AnyView(AskConversation(scope: .meeting("demo"), turns: [], suggestions: AIRequest.suggestions(people: ["You", "Jane Cooper"]),
                                                  question: .constant(""), ask: { _ in }, cite: { _ in }).frame(width: 340, height: 220))),
            ("ask-no-backend", AnyView(ChooseNotesBackendRow().frame(width: 300))),
            ("ask-recipe-picker", AnyView(AskField(scope: .meeting("demo"), text: .constant("/"), running: false, submit: {}, cancel: {},
                                                   recipes: Recipe.builtIns, run: { _ in })
                .frame(width: 340).padding(.top, 240).frame(height: 300, alignment: .bottom))),
            ("ask-recipe-picker-filtered", AnyView(AskField(scope: .meeting("demo"), text: .constant("/w"), running: false, submit: {}, cancel: {},
                                                            recipes: Recipe.builtIns, run: { _ in })
                .frame(width: 340).padding(.top, 120).frame(height: 180, alignment: .bottom))),
            ("recipes-settings", AnyView(Form { RecipesSection() }.formStyle(.grouped).frame(width: 520, height: 360))),
            ("ask-window", AnyView(askAcross().frame(width: 520, height: 560))),
            ("ask-window-no-backend", AnyView(AskWindowContent(scope: .constant(.all), people: [], folders: [], noBackend: true) { EmptyView() }
                .frame(width: 520, height: 160))),
            ("brief-me", AnyView(BriefMeRow(running: false, brief: {}, cancel: {}).frame(width: 420, alignment: .leading))),
            ("brief-me-running", AnyView(BriefMeRow(running: true, brief: {}, cancel: {}).frame(width: 420, alignment: .leading))),
            ("brief-me-no-meetings", AnyView(BriefMeRow(running: false, reason: "No earlier Meetings with these people yet.", brief: {}, cancel: {})
                .frame(width: 420, alignment: .leading))),
            ("prep-with-brief", AnyView(Text(Brief.insert("- **Jane Cooper** owns the Keycloak realm cut-over, set for Friday.\n- Open: rollback plan from Marcus Lee.",
                                                          into: "Agenda\n- Confirm cut-over date"))
                .font(Theme.reading).foregroundStyle(Theme.ink).frame(width: 420, alignment: .topLeading).padding())),
            ("about-me-settings", AnyView(Form { AboutMeSection() }.formStyle(.grouped).frame(width: 520, height: 120))),
            ("claude-settings", AnyView(Form { ClaudeSection(model: .shared) }.formStyle(.grouped).frame(width: 520, height: 220))),
            ("send-to-menu", AnyView(VStack(alignment: .leading, spacing: 4) {
                ForEach(Integration.allCases) { i in Button("\(i.name)\u{2026}") {} }
            }.buttonStyle(QuietButtonStyle()).frame(width: 200, alignment: .leading))),
            ("send-to-button", AnyView(SendToMenuButton(available: Integration.allCases, hasTasks: true, sending: false) { _ in }
                .buttonStyle(PillButtonStyle(tint: Theme.accent, filled: false)).labelStyle(.titleAndIcon).frame(width: 420, alignment: .leading))),
            ("send-to-sending", AnyView(SendStatusLine(state: .sending(.linear), retry: {}, dismiss: {}).frame(width: 420, alignment: .leading))),
            ("send-to-sent", AnyView(SendStatusLine(state: .sent(.notion, count: 1, link: URL(string: "https://www.notion.so/example")), retry: {}, dismiss: {})
                .frame(width: 420, alignment: .leading))),
            ("send-to-failed", AnyView(SendStatusLine(state: .failed(.jira, IntegrationError.status(.jira, 401, nil).localizedDescription), retry: {}, dismiss: {})
                .frame(width: 420, alignment: .leading))),
            ("send-to-sheet", AnyView(ActionItemsSheet(integration: .linear, items: ["Jane Cooper to send the Keycloak rollback plan",
                                                                                       "Marcus Lee to book the cut-over window"], send: { _ in }, cancel: {}))),
            ("find-by-meaning-settings", AnyView(Form { FindByMeaningSection(model: .shared) }.formStyle(.grouped).frame(width: 520, height: 140))),
            ("integrations-settings", AnyView(IntegrationsTab(model: .shared).frame(width: 560, height: 600))),
            ("follow-up-drafting", AnyView(HStack(spacing: Theme.s2) { FollowUpEmailButton(drafting: true, draft: {}, cancel: {}) }
                .buttonStyle(PillButtonStyle(tint: Theme.accent, filled: false)).labelStyle(.titleAndIcon).frame(width: 420, alignment: .leading))),
        ] + oatPieces + ["dark", "light"].flatMap(designPieces)
    }

    /// Processing steps, the "/" picker in place, Ask reading, and the sidebar's task pies, in one appearance.
    static func designPieces(_ look: String) -> [(String, AnyView)] {
        let rows = (demoStore?.entries(notesFolder: AppModel.shared.settings.load().notesFolder) ?? []).prefix(4).enumerated().map { i, entry in
            var entry = entry
            entry.tasks = [MeetingText.Tasks(done: 1, total: 2), .init(done: 1, total: 4), .init(done: 2, total: 2), nil][i]
            return entry
        }
        return [
            ("processing-steps-queued-\(look)", AnyView(ProcessingSteps(done: []).frame(width: 360))),
            ("processing-steps-first-\(look)", AnyView(ProcessingSteps(done: [], since: .now - 8).frame(width: 360))),
            ("processing-steps-last-\(look)", AnyView(ProcessingSteps(done: [.transcribe, .speakers, .merge], since: .now - 8).frame(width: 360))),
            ("ask-recipe-picker-pane-\(look)", AnyView(askConversation(pending: nil, question: "/").frame(width: 340, height: 480))),
            ("ask-recipe-picker-pane-filtered-\(look)", AnyView(askConversation(pending: nil, question: "/w").frame(width: 340, height: 480))),
            ("ask-recipe-picker-window-\(look)", AnyView(askAcross(question: "/").frame(width: 520, height: 560))),
            ("ask-thinking-across-\(look)", AnyView(AskConversation(scope: .all, turns: [], pending: "When does the Keycloak cut-over happen?", running: true,
                                                                    since: .now - 4, reading: 3, question: .constant(""), ask: { _ in }, cite: { _ in })
                .frame(width: 340, height: 220))),
            ("ask-thinking-one-\(look)", AnyView(askConversation(pending: "When does the Keycloak cut-over happen?").frame(width: 340, height: 480))),
            ("sidebar-pies-\(look)", AnyView(VStack(spacing: 2) {
                ForEach(Array(rows.enumerated()), id: \.0) { i, entry in MeetingRow(entry: entry, recent: true, selected: i == 0, focused: false) }
            }.padding(Theme.s3).frame(width: 296).background(Theme.sidebar))),
        ]
    }

    /// A canned conversation about the demo call: one answer with citations, and optionally a question being answered.
    static func askConversation(pending: String?, question: String = "") -> some View {
        let cites = [Citation(meetingID: "demo", title: "Weekly Product Sync", time: 761, quote: "The pricing tiers are wrong."),
                     Citation(meetingID: "demo", title: "Weekly Product Sync", time: 770, quote: "I'll redo the tiers this week.")]
        let turns = [ChatTurn(role: .user, text: "Summarize the decisions"),
                     ChatTurn(role: .assistant, text: "- **Pricing:** Jane Cooper wants new tiers [m1 00:12:41].\n- **Owner:** you redo them this week [m1 00:12:50].",
                              citations: cites)]
        return AskConversation(scope: .meeting("demo"), turns: turns, pending: pending, running: pending != nil, since: .now - 4,
                               question: .constant(question), ask: { _ in }, cite: { _ in }, recipes: Recipe.builtIns, run: { _ in })
    }

    /// The Ask window with a canned answer across Meetings: chips read `Meeting title · 12:41`.
    static func askAcross(question: String = "") -> some View {
        let cites = [Citation(meetingID: "a", title: "Keycloak planning", time: 190, quote: "The Keycloak realm cut-over happens on March 14."),
                     Citation(meetingID: "b", title: "Retro", time: 300, quote: "The realm work went well.")]
        let turns = [ChatTurn(role: .user, text: "When is the Keycloak cut-over?"),
                     ChatTurn(role: .assistant, text: "On **March 14**, as Alex Morgan said in planning [m5 00:03:10]. The retro called the realm work a success [m1 00:05:00].",
                              citations: cites)]
        return AskWindowContent(scope: .constant(.all), people: ["Jane Cooper", "Marcus Lee", "Alex Morgan"], folders: ["Customers", "Platform"],
                                newChat: {}) {
            AskConversation(scope: .all, turns: turns, question: .constant(question), ask: { _ in }, cite: { _ in }, recipes: Recipe.builtIns, run: { _ in })
        }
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
    static var steps: [(String, (URL) async -> Void)] {
        [("people-filter", choosePersonStep), ("search", searchStep), ("folders", foldersStep), ("new-notes-meeting", newNotesStep),
         ("up-next-prep", openPrepStep), ("recently-deleted", trashOldest), ("onboarding-pages", onboardingStep),
         ("sample-meeting", sampleStep), ("screens", screensStep), ("ask-meeting", askStep)]
    }

    /// Snapshots only: opens the Ask pane beside the Transcript.
    static let openAsk = Notification.Name("BettrOats.snapshots.openAsk")

    static func askStep(_ folder: URL) async {
        guard let window = mainWindow else { return }
        NotificationCenter.default.post(name: openAsk, object: nil)
        await pause(1.5)
        draw(window, to: folder.appendingPathComponent("features-ask-meeting.png"))
    }

    /// Snapshots only: types into the sidebar's search field.
    static let searchFor = Notification.Name("BettrOats.snapshots.searchFor")

    static func searchStep(_ folder: URL) async {
        guard let window = mainWindow else { return }
        NotificationCenter.default.post(name: searchFor, object: "export")
        await pause(1.5)
        draw(window, to: folder.appendingPathComponent("features-search.png"))
        NotificationCenter.default.post(name: searchFor, object: nil)
        await pause(0.8)
    }

    /// Regenerated Notes waiting beside edited ones in the demo call: the "New notes are ready" row above its Notes.
    static func newNotesStep(_ folder: URL) async {
        guard let store = demoStore, let window = mainWindow,
              let entry = store.entries(notesFolder: AppModel.shared.settings.load().notesFolder)
                  .first(where: { $0.title == "Weekly Product Sync" }), let meeting = entry.folder else { return }
        try? meeting.writeCheckpoint("notes", Notes(title: nil, markdown: "## Updates\n\n- Jane Cooper: Keycloak upgrade done"))
        try? Processing.saveNotes(meeting, "- Ship Thursday if the export fix lands\n- [ ] Marcus Lee: move export to a background job")
        _ = try? meeting.updateStatus { $0.newNotes = true }
        AppModel.shared.selection = nil
        await pause(0.5)
        AppModel.shared.selection = entry.id
        await pause(1.5)
        draw(window, to: folder.appendingPathComponent("features-new-notes-meeting.png"))
        _ = try? meeting.updateStatus { $0.newNotes = nil }
    }

    static let chooseFolder = Notification.Name("BettrOats.snapshots.chooseFolder")

    /// Files two demo Meetings in folders and shows the filter chip and the Add to Folder menu's rows.
    static func foldersStep(_ folder: URL) async {
        guard let store = demoStore, let window = mainWindow else { return }
        let entries = store.entries(notesFolder: AppModel.shared.settings.load().notesFolder)
        for (entry, names) in zip(entries, [["Product"], ["Product", "Customers"]]) {
            if let meeting = entry.folder { try? store.setFolders(names, for: meeting) }
        }
        AppModel.shared.objectWillChange.send()
        await pause(0.8)
        NotificationCenter.default.post(name: chooseFolder, object: "Product")
        await pause(1.2)
        draw(window, to: folder.appendingPathComponent("features-folders.png"))
        NotificationCenter.default.post(name: chooseFolder, object: nil)
        await pause(0.8)
        await render(AnyView(HStack { FolderFilterChip(name: "Product") {}; PersonFilterChip(name: "Jane Cooper") {} }),
                     to: folder.appendingPathComponent("features-folder-chip.png"))
    }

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

    /// Onboarding's pages, each light and dark, hosted in an ordinary screen-sized window.
    static func onboardingStep(_ folder: URL) async {
        for step in OnboardingView.Step.allCases {
            for dark in [false, true] {
            let flow = OnboardingFlow()
            flow.step = step
            flow.consent = true
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            if dark { window.appearance = NSAppearance(named: .darkAqua) }
            window.contentView = NSHostingView(rootView: OnboardingView(model: .shared, flow: flow, finish: {}))
            window.orderFront(nil)
            await pause(2)
            draw(window, to: folder.appendingPathComponent("features-onboarding-\(String(describing: step))-\(dark ? "dark" : "light").png"))
            window.close()
            }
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

    /// `dark` nil: the system appearance.
    static func render(_ view: AnyView, to url: URL, dark: Bool? = nil) async {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        if let dark { window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }
        let host = NSHostingView(rootView: view.padding(Theme.s5).background(Theme.canvas))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderFront(nil)
        await pause(1)
        draw(window, to: url)
        window.close()
    }

    /// A piece named `…-dark` draws dark, `…-light` light, anything else in the system appearance.
    static func appearance(_ name: String) -> Bool? { name.hasSuffix("-dark") ? true : name.hasSuffix("-light") ? false : nil }

    static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    static func draw(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

extension FeatureSnapshots {
    /// The oat mark, alive: each drawn still, from fixed values.
    static var oatPieces: [(String, AnyView)] {
        let levels: (Track) -> Float = { $0 == .mic ? 0.42 : 0.18 }
        let harvest = AnyView(HarvestCard(harvest: WeeklyHarvest(meetings: 6, recorded: 15_300, openActions: 4, topPerson: "Jane Cooper"))
            .frame(width: 264))
        let folders = AnyView(VStack(alignment: .leading, spacing: Theme.s3) {
            ForEach(["Hiring", "Q4 plans", "Customers", "Ideas"], id: \.self) { name in
                HStack(spacing: Theme.s3) {
                    Image(nsImage: OatTexture.swatch(name))
                    FolderFilterChip(name: name) {}
                    FolderBand(name: name).frame(width: 240)
                }
            }
        })
        return [
            ("empty-no-meetings-light", AnyView(EmptyMeetings(hotkey: "⌃⌥R", start: {}).frame(width: 700, height: 520))),
            ("empty-no-meetings-dark", AnyView(EmptyMeetings(hotkey: "⌃⌥R", start: {}).frame(width: 700, height: 520))),
            ("empty-no-meetings-pointer-light", AnyView(EmptyMeetings(hotkey: "⌃⌥R", start: {}, pointer: CGPoint(x: 206, y: 50)).frame(width: 700, height: 520))),
            ("empty-no-meetings-pointer-dark", AnyView(EmptyMeetings(hotkey: "⌃⌥R", start: {}, pointer: CGPoint(x: 206, y: 50)).frame(width: 700, height: 520))),
            ("empty-no-selection-light", AnyView(VStack(spacing: Theme.s5) { DotGrid(); Text("Select a Meeting").font(Theme.ui).foregroundStyle(Theme.ink3) }
                .frame(width: 560, height: 400))),
            ("empty-no-selection-dark", AnyView(VStack(spacing: Theme.s5) { DotGrid(); Text("Select a Meeting").font(Theme.ui).foregroundStyle(Theme.ink3) }
                .frame(width: 560, height: 400))),
            ("dot-mark-light", AnyView(HStack(spacing: Theme.s6) { DotMark(size: 128); DotMark() })),
            ("dot-mark-dark", AnyView(HStack(spacing: Theme.s6) { DotMark(size: 128); DotMark() })),
            ("dot-mark-reveal-dark", AnyView(HStack(spacing: Theme.s6) {
                ForEach([0.2, 0.45, 0.7], id: \.self) { DotMarkDrawing(n: 15, front: $0).frame(width: 128, height: 128) }
            })),
            ("transcript-current-light", transcriptCurrent),
            ("transcript-current-dark", transcriptCurrent),
            ("mark-states", AnyView(HStack(spacing: Theme.s5) {
                ForEach(MarkState.allCases, id: \.self) { state in
                    VStack(spacing: Theme.s2) {
                        Image(nsImage: MenuBarLabel.icon(state)).renderingMode(.template).foregroundStyle(Theme.ink)
                        MarkGlyph(state: state).foregroundStyle(Theme.accent).frame(width: 48, height: 48)
                        Text(String(describing: state)).font(Theme.caption).foregroundStyle(Theme.ink3)
                    }
                }
            })),
            ("level-strip", AnyView(OatLevelStrip(level: levels, running: false, time: 0).frame(width: 220, height: 18))),
            // A loud peak caught at the spring's overshoot, about 0.1 s after it arrived.
            ("level-strip-peak", AnyView(OatLevelStrip(level: { $0 == .mic ? 0.85 : 0.5 }, running: false, time: 0, age: 0.096)
                .frame(width: 220, height: 18))),
            ("level-strip-self", AnyView(OatLevelStrip(level: levels, split: false, running: false, time: 0).frame(width: 220, height: 18))),
            ("level-strip-quiet", AnyView(OatLevelStrip(level: { _ in 0 }, running: false, time: 0).frame(width: 220, height: 18))),
            // Hiring, Q4 plans, Customers and Ideas pick beam, grains, cells and swell.
            ("folder-textures-light", folders),
            ("folder-textures-dark", folders),
            ("harvest-card-light", harvest),
            ("harvest-card-dark", harvest),
            ("harvest-sweep-flight", AnyView(HarvestSweep(at: 0.24))),
            ("harvest-sweep-landing", AnyView(HarvestSweep(at: 0.52))),
            ("harvest-sweep-mark", AnyView(HarvestSweep(at: 0.66))),
        ]
    }

    /// Five lines of the demo Transcript with the third being heard.
    static var transcriptCurrent: AnyView {
        guard let meeting = demoMeeting else { return AnyView(EmptyView()) }
        let turns = Array(meeting.turns.prefix(5))
        return AnyView(TranscriptPane(turns: turns, tints: meeting.tints, query: "", menu: nil, current: turns[min(2, turns.count - 1)].id, play: { _ in })
            .frame(width: 560))
    }
}
