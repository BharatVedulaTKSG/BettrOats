import AppKit
import OatsCore
import SwiftUI

/// `BETTROATS_SNAPSHOTS_ONLY=notes`: Settings → Notes (the key card in each state, the Model menu, Test, Usage),
/// drawn offscreen in borderless windows placed far off every screen. Demo data only: a made-up key held in memory
/// (never written to the Keychain), demo Meetings and a demo usage log in the stand-in Meetings folder, and no
/// network request. Needs `OATS_DEFAULTS_SUITE` and `OATS_MEETINGS_DIR` pointing at a demo store.
@MainActor
enum NotesSettingsSnapshots {
    static let demoKey = "sk-ant-api03-DEMO-not-a-real-key-0000000000000000000000-7f3a"
    static let demoAdminKey = "sk-ant-admin01-DEMO-not-a-real-key-000000000000000000-c41e"
    static let demoOtherKey = "sk-or-v1-DEMO0000000000000000000000000000000000000000"

    static func run(into folder: URL) async {
        guard ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"] != nil,
              ProcessInfo.processInfo.environment["OATS_DEFAULTS_SUITE"] != nil else {
            FileHandle.standardError.write(Data("Notes snapshots need OATS_MEETINGS_DIR and OATS_DEFAULTS_SUITE (demo data).\n".utf8))
            return
        }
        let model = SettingsModel.shared
        model.settings.notesFolder = AppModel.shared.store.root.deletingLastPathComponent().appendingPathComponent("Notes")
        seedDemoMeetings()
        model.settings.notes = NotesConfig(type: .anthropic, model: "claude-sonnet-5-5", preset: "Anthropic")
        let notesAccount = model.keyAccount(.notes), adminAccount = model.keyAccount(.admin)
        model.keyCacheRead.formUnion([notesAccount, adminAccount])

        // 1. No key yet, then an OpenRouter key pasted by mistake.
        model.keyCache = [:]
        model.keyChecks = [:]
        await render(service(model), width: 560, to: folder.appendingPathComponent("notes-key-empty.png"))
        model.keyNotices[.notes] = .otherService(key: demoOtherKey, issuer: .openRouter)
        await render(service(model), width: 560, to: folder.appendingPathComponent("notes-key-other-service.png"))
        model.keyNotices[.notes] = .adminKey(key: demoAdminKey)
        await render(service(model), width: 560, to: folder.appendingPathComponent("notes-key-admin-pasted.png"))
        model.keyNotices = [:]

        // 2. A saved, checked key; Test passed; usage from the demo log; the organisation's figures.
        model.keyCache = [notesAccount: demoKey, adminAccount: demoAdminKey]
        model.keyChecks[notesAccount] = .valid(KeyCheck(models: demoModels, organization: "org-demo-00000000-5e1b"))
        model.notesTest = .passed(TestReport(model: "claude-sonnet-5-5", seconds: 1.3, usage: TokenUsage(input: 21, output: 4)))
        model.orgUsage = .report(AnthropicOrgUsage.Report(
            start: Calendar.current.dateInterval(of: .month, for: .now)?.start ?? .now,
            rows: [.init(model: "claude-sonnet-5-5", cost: 18.42, tokens: 6_310_000), .init(model: "claude-opus-5-5", cost: 9.75, tokens: 1_420_000),
                   .init(model: "claude-haiku-5-5", cost: 0.31, tokens: 2_050_000)],
            refreshed: Date().addingTimeInterval(-3 * 3600)))
        model.refreshUsage()
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            await render(NotesTab(model: model), width: 560, height: 1500, appearance: appearance,
                         to: folder.appendingPathComponent("notes-tab-\(name).png"))
        }
        // 3. A failed Test, said plainly.
        model.notesTest = .failed(ServiceProblem.explain(CloudError.http(backend: "Anthropic", status: 400,
                                                                          message: "Your credit balance is too low to access the Anthropic API."),
                                                         service: "Anthropic", model: "claude-sonnet-5-5"))
        model.keyChecks[notesAccount] = .failed(ServiceProblem.explain(CloudError.invalidKey(backend: "Anthropic"), service: "Anthropic", model: nil))
        await render(service(model), width: 560, to: folder.appendingPathComponent("notes-key-problems.png"))
    }

    static func service(_ model: SettingsModel) -> some View {
        Form { NotesServiceSection(model: model) }.formStyle(.grouped).scrollDisabled(true)
    }

    static let demoModels: [ModelInfo] = [
        ModelInfo(id: "claude-opus-5-5", displayName: "Claude Opus 5.5"),
        ModelInfo(id: "claude-sonnet-5-5", displayName: "Claude Sonnet 5.5"),
        ModelInfo(id: "claude-haiku-5-5", displayName: "Claude Haiku 5.5"),
        ModelInfo(id: "claude-fable-5-2", displayName: "Claude Fable 5.2"),
        ModelInfo(id: "claude-opus-5", displayName: "Claude Opus 5"),
        ModelInfo(id: "claude-sonnet-5", displayName: "Claude Sonnet 5"),
    ]

    /// Demo Meetings and a month of demo usage beside them, made fresh each run.
    static func seedDemoMeetings() {
        let store = AppModel.shared.store
        let ledger = UsageLedger()
        try? FileManager.default.removeItem(at: ledger.url)
        let titles = ["Weekly Product Sync", "Design Review with Jane Cooper", "Hiring Loop: Backend", "Roadmap Planning",
                      "1:1 with Marcus Lee", "Self-recording: launch ideas", "Customer Call: Onboarding", "Sprint Retro"]
        let models = ["claude-sonnet-5-5", "claude-sonnet-5-5", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5",
                      "claude-sonnet-5-5", "claude-opus-5-5", "claude-sonnet-5-5"]
        for (i, title) in titles.enumerated() {
            let when = Calendar.current.date(byAdding: .day, value: -(i * 3 + 1), to: .now)!.addingTimeInterval(-3600)
            guard let folder = try? store.create(startedAt: when) else { continue }
            _ = try? folder.updateStatus { $0.title = title; $0.state = .done; $0.duration = Double(1800 + i * 300) }
            let input = 9_000 + i * 2_300, output = 1_100 + i * 140
            ledger.append(UsageRecord(date: when.addingTimeInterval(2000), meeting: folder.id, service: "anthropic", model: models[i],
                                      usage: TokenUsage(input: input, output: output), seconds: 14))
            if i % 3 == 0 {
                ledger.append(UsageRecord(date: when.addingTimeInterval(1990), meeting: folder.id, purpose: .vocabulary, service: "anthropic",
                                          model: models[i], usage: TokenUsage(input: input / 2, output: 60), seconds: 4))
            }
        }
        ledger.append(UsageRecord(date: .now.addingTimeInterval(-600), purpose: .test, service: "anthropic", model: "claude-sonnet-5-5",
                                  usage: TokenUsage(input: 21, output: 4), seconds: 1.3))
        AppModel.shared.objectWillChange.send()
    }

    /// Draws `view` in a borderless window far off every screen, so nothing appears on the screen of whoever runs this.
    static func render(_ view: some View, width: CGFloat, height: CGFloat? = nil, appearance: NSAppearance.Name = .aqua, to url: URL) async {
        let root = view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor))
        let window = NSWindow(contentRect: CGRect(x: -40_000, y: -40_000, width: width, height: height ?? 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: root.environment(\.solidGlass, true))
        window.contentView = host
        if height == nil { window.setContentSize(CGSize(width: width, height: min(host.fittingSize.height, 1600))) }
        window.setFrameOrigin(CGPoint(x: -40_000, y: -40_000))
        window.orderFront(nil)
        try? await Task.sleep(for: .seconds(0.8))
        if height == nil { window.setContentSize(CGSize(width: width, height: min(host.fittingSize.height, 1600))) }
        try? await Task.sleep(for: .seconds(0.4))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.close()
    }
}
