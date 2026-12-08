import AppKit
import OatsCore
import SwiftUI

/// `BETTROATS_SNAPSHOTS_ONLY=menu`: the menu bar panel in every state, drawn offscreen in light and dark, with demo
/// data (the Meetings come from `OATS_MEETINGS_DIR`). The panel's own glass is the window's, so here it stands on the
/// window background; everything inside draws as on screen.
@MainActor
enum MenuSnapshots {
    static func run(into folder: URL) async {
        let model = AppModel.shared
        let entries = model.store.entries(notesFolder: model.settings.load().notesFolder)
        let attention = entries.filter { if case .needsAttention = $0.state { true } else { false } }
        let recent = MenuPanel.recent(entries)
        let hotkey = "⌃⌥⌘R"
        let levels: (Track) -> Float = { $0 == .mic ? 0.42 : 0.18 }
        let recording = MenuPanel.State.Recording(title: "Weekly Product Sync with Jane Cooper",
                                                  startedAt: Date().addingTimeInterval(-1427), level: levels)

        let next = CalendarEvent(title: "Keycloak Rollout Check-in", start: Date().addingTimeInterval(11 * 60 + 30),
                                 end: Date().addingTimeInterval(41 * 60), withOthers: true, id: "demo-next",
                                 callLink: URL(string: "https://teams.microsoft.com/l/meetup-join/demo"))
        var idle = MenuPanel.State(hotkey: hotkey, attention: attention, recent: recent, upNext: next)
        idle.selfHotkey = "⌃⌥⌘M"
        let call = MenuPanel.State(callName: "Teams", hotkey: hotkey, recent: recent)
        let live = MenuPanel.State(hotkey: hotkey, recording: recording, live: .init(running: true))
        var alerts = MenuPanel.State(hotkey: hotkey, live: .init(paused: true, problem: "The live transcript stopped: the model didn't load."))
        alerts.recording = recording
        alerts.recording?.muted = true
        alerts.recording?.lowDisk = 640_000_000
        alerts.queue = [.init(id: "q1", label: "Design Crit", active: false)]
        var processing = idle
        processing.attention = []
        processing.queue = [.init(id: "q1", label: "Roadmap Planning", active: true), .init(id: "q2", label: "Design Crit", active: false)]
        var selfRecording = MenuPanel.State(hotkey: hotkey, selfHotkey: "⌃⌥⌘M", live: .init(running: true))
        selfRecording.recording = .init(title: "Self-recording", startedAt: Date().addingTimeInterval(-214), selfRecording: true, level: levels)
        let setup = MenuPanel.State(gate: .setup, hotkey: hotkey)
        let mic = MenuPanel.State(gate: .micDenied, hotkey: hotkey, recent: recent)

        let states: [(String, MenuPanel.State, Bool)] = [
            ("idle", idle, true), ("call", call, true), ("recording", live, true), ("recording-alerts", alerts, false), ("self-recording", selfRecording, true),
            ("processing", processing, true), ("setup", setup, true), ("mic", mic, true),
        ]
        for (name, state, liveOn) in states {
            for (scheme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let panel = MenuPanel(state: state, actions: .none, visible: true,
                                      liveTranscript: .constant(liveOn), liveDisplay: .constant(.subtitles))
                await draw(panel, appearance: appearance, to: folder.appendingPathComponent("menu-\(name)-\(scheme).png"))
            }
        }
        // The real panel, wired to the app (the demo settings and Meetings), as a check on `MenuView` itself.
        await draw(MenuView(model: model), appearance: .aqua, to: folder.appendingPathComponent("menu-app-light.png"))
    }

    private static func draw(_ panel: some View, appearance: NSAppearance.Name, to url: URL) async {
        let root = panel.background(Color(nsColor: .windowBackgroundColor))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 340, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = NSHostingView(rootView: root)
        window.setContentSize(window.contentView!.fittingSize)
        window.orderFront(nil)
        try? await Task.sleep(for: .seconds(0.6))
        window.setContentSize(window.contentView!.fittingSize)
        try? await Task.sleep(for: .seconds(0.3))
        draw(window, to: url)
        window.close()
    }

    private static func draw(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
