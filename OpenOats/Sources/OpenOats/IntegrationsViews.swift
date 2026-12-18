import AppKit
import OatsCore
import SwiftUI

/// One send at a time, done by an `oats send` child that exits when it's done; the app never calls the services
/// itself. Only the chosen integration's secret goes to the child, on stdin.
@MainActor
final class IntegrationSend: ObservableObject {
    enum State: Equatable {
        case idle
        case sending(Integration)
        case sent(Integration, count: Int, link: URL?)
        case failed(Integration, String)
    }

    @Published private(set) var state = State.idle
    private var last: (integration: Integration, meetingID: String, items: [Int]?)?
    private var child: Process?

    func send(_ integration: Integration, meetingID: String, items: [Int]? = nil) {
        guard child == nil else { return }
        last = (integration, meetingID, items)
        state = .sending(integration)
        let output = Pipe(), input = Pipe()
        let process = AppModel.oatsChild(stdout: output)
        process.arguments = ["send", integration.rawValue, meetingID] + (items.map { ["--items", $0.map(String.init).joined(separator: ",")] } ?? [])
        process.standardInput = input
        process.qualityOfService = .userInitiated
        do { try process.run() } catch {
            state = .failed(integration, "Couldn't start sending: \(error.localizedDescription)")
            return
        }
        child = process
        var keys: [String: String] = [:]
        keys[integration.secretAccount] = AppModel.shared.settings.secrets.secret(integration.secretAccount)
        try? input.fileHandleForWriting.write(contentsOf: ((try? JSONEncoder().encode(keys)) ?? Data("{}".utf8)) + Data("\n".utf8))
        try? input.fileHandleForWriting.close()
        Task {
            var result: IntegrationResult?
            do {
                for try await line in output.fileHandleForReading.bytes.lines { result = IntegrationResult(json: line) ?? result }
            } catch {}
            child = nil
            guard let result else { return state = .failed(integration, "Sending stopped before it finished.") }
            if let error = result.error {
                // Retry sends only the action items that didn't go yet.
                if let items, !result.sent.isEmpty { last?.items = items.filter { !result.sent.contains($0) } }
                let done = result.sent.isEmpty ? "" : "Sent \(result.sent.count) of \(items?.count ?? 0), then: "
                state = .failed(integration, done + error)
            } else {
                state = .sent(integration, count: max(result.sent.count, 1), link: result.links.first.flatMap(URL.init(string:)))
            }
        }
    }

    func retry() {
        guard let last else { return }
        send(last.integration, meetingID: last.meetingID, items: last.items)
    }

    func dismiss() { if child == nil { state = .idle } }
}

/// "Send to…" under a finished Meeting's notes: only the integrations set up in Settings, none at all if none are.
/// Webhook and Notion send on the click; Linear and Jira first ask which action items to turn into issues.
struct SendToMenu: View {
    let file: URL?
    let meetingID: String?
    let tasks: Int
    @ObservedObject var sender: IntegrationSend
    @State private var available: [Integration] = []
    @State private var choosing: Integration?
    @State private var items: [String] = []

    var body: some View {
        SendToMenuButton(available: meetingID == nil || file == nil ? [] : available, hasTasks: tasks > 0,
                         sending: { if case .sending = sender.state { true } else { false } }(), choose: choose)
            .task(id: tasks) {
                let store = AppModel.shared.settings
                available = store.load().integrations.configured(secrets: store.secrets)
            }
            .sheet(item: $choosing) { integration in
                ActionItemsSheet(integration: integration, items: items) { chosen in
                    choosing = nil
                    if let meetingID { sender.send(integration, meetingID: meetingID, items: chosen) }
                } cancel: { choosing = nil }
            }
    }

    private func choose(_ integration: Integration) {
        guard let meetingID else { return }
        guard integration.sendsActionItems else { return sender.send(integration, meetingID: meetingID) }
        items = ShareMenuItems.text(of: file)?.actionItems ?? []
        if !items.isEmpty { choosing = integration }
    }
}

/// The menu itself, from plain values.
struct SendToMenuButton: View {
    let available: [Integration]
    let hasTasks: Bool
    let sending: Bool
    let choose: (Integration) -> Void

    var body: some View {
        if !available.isEmpty {
            Menu {
                ForEach(available) { integration in
                    Button(integration.sendsActionItems && !hasTasks ? "\(integration.name) (no action items)" : "\(integration.name)\u{2026}") {
                        choose(integration)
                    }
                    .disabled(integration.sendsActionItems && !hasTasks)
                }
            } label: {
                Label("Send to\u{2026}", systemImage: "paperplane")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(sending)
            .help("Send to…")
            .accessibilityIdentifier("meeting.sendTo")
        }
    }
}

/// Under the buttons: a quiet "Sending to Linear…", then "Sent" with a link, or the error with Retry.
struct SendStatusLine: View {
    let state: IntegrationSend.State
    let retry: () -> Void
    let dismiss: () -> Void

    var body: some View {
        Group {
            switch state {
            case .idle: EmptyView()
            case .sending(let integration):
                Label { Text("Sending to \(integration.name)\u{2026}") } icon: { ProgressView().controlSize(.mini) }
                    .foregroundStyle(Theme.ink3)
                    .accessibilityLabel("Sending to \(integration.name)")
            case .sent(let integration, let count, let link):
                HStack(spacing: Theme.s2) {
                    Label(integration.sendsActionItems ? "Sent \(count) issue\(count == 1 ? "" : "s") to \(integration.name)" : "Sent to \(integration.name)",
                          systemImage: "checkmark")
                        .foregroundStyle(Theme.accent)
                    if let link {
                        Link(destination: link) { Label("Open", systemImage: "link") }
                            .foregroundStyle(Theme.accent)
                            .help(link.absoluteString)
                            .accessibilityIdentifier("meeting.sendTo.open")
                    }
                    Button("Done", action: dismiss).buttonStyle(.plain).foregroundStyle(Theme.ink3)
                }
            case .failed(_, let message):
                HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
                    Text(message).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                    Button("Retry", action: retry).buttonStyle(.plain).foregroundStyle(Theme.accent).fontWeight(.medium)
                        .accessibilityIdentifier("meeting.sendTo.retry")
                    Button("Dismiss", action: dismiss).buttonStyle(.plain).foregroundStyle(Theme.ink3)
                }
            }
        }
        .font(Theme.meta)
        .frame(minHeight: 28, alignment: .leading)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meeting.sendTo.status")
    }
}

/// Which action items become Linear or Jira issues; all ticked to start with.
struct ActionItemsSheet: View {
    let integration: Integration
    let items: [String]
    let send: (_ chosen: [Int]) -> Void
    let cancel: () -> Void
    @State private var off: Set<Int> = []

    private var chosen: [Int] { items.indices.map { $0 + 1 }.filter { !off.contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s4) {
            Text("Send action items to \(integration.name)").font(Theme.heading).foregroundStyle(Theme.ink)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.s2) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        Toggle(isOn: Binding { !off.contains(i + 1) } set: { on in if on { off.remove(i + 1) } else { off.insert(i + 1) } }) {
                            Text(item).font(Theme.ui).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(minHeight: 28)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                    .buttonStyle(PillButtonStyle(tint: Theme.ink2, filled: false))
                Button(chosen.count == 1 ? "Create 1 Issue" : "Create \(chosen.count) Issues") { send(chosen) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(PillButtonStyle(tint: Theme.accent))
                    .disabled(chosen.isEmpty)
                    .accessibilityIdentifier("sendTo.sheet.create")
            }
        }
        .padding(Theme.s5)
        .frame(width: 420)
        .accessibilityIdentifier("sendTo.sheet")
    }
}

// MARK: Settings

/// Settings › Integrations: the few fields each one needs. Secrets go to the Keychain; nothing is sent from here
/// except Send Test for the webhook.
struct IntegrationsTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var test = IntegrationSend()

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $model.settings.integrations.webhookURL, prompt: Text("https://hooks.example.com/…"))
                    .accessibilityIdentifier("settings.webhook.url")
                IntegrationSecretField(title: "Secret", integration: .webhook, prompt: "Optional")
                Toggle("Include the Transcript", isOn: $model.settings.integrations.webhookTranscript)
                LabeledContent("Test") {
                    Button("Send Test") { test.send(.webhook, meetingID: "test") }
                        .disabled(IntegrationRequests.httpURL(model.settings.integrations.webhookURL) == nil || test.state == .sending(.webhook))
                        .accessibilityIdentifier("settings.webhook.test")
                }
                if test.state != .idle { SendStatusLine(state: test.state, retry: test.retry, dismiss: test.dismiss) }
            } header: { Text("Webhook") } footer: {
                Text("POSTs the Meeting as JSON.").foregroundStyle(.secondary)
            }
            Section {
                IntegrationSecretField(title: "Token", integration: .notion, prompt: "Internal integration secret")
                TextField("Database or page", text: $model.settings.integrations.notionParent, prompt: Text("Its link or id"))
                Picker("Type", selection: $model.settings.integrations.notionParentIsPage) {
                    Text("Database").tag(false)
                    Text("Page").tag(true)
                }
            } header: { Text("Notion") } footer: {
                Text("Share the database or page with your Notion integration first.").foregroundStyle(.secondary)
            }
            Section {
                IntegrationSecretField(title: "API key", integration: .linear, prompt: "Personal API key")
                TextField("Team", text: $model.settings.integrations.linearTeam, prompt: Text("ENG"))
            } header: { Text("Linear") }
            Section {
                TextField("Site", text: $model.settings.integrations.jiraSite, prompt: Text("example.atlassian.net"))
                TextField("Email", text: $model.settings.integrations.jiraEmail, prompt: Text("you@example.com"))
                IntegrationSecretField(title: "API token", integration: .jira, prompt: "Atlassian API token")
                TextField("Project key", text: $model.settings.integrations.jiraProject, prompt: Text("KEY"))
            } header: { Text("Jira") }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings.integrations")
    }
}

/// A secret: typed once, then only "Saved in your Keychain" with Remove.
struct IntegrationSecretField: View {
    let title: String
    let integration: Integration
    let prompt: String
    @State private var saved = false
    @State private var typed = ""

    private var secrets: any SecretStore { AppModel.shared.settings.secrets }

    var body: some View {
        LabeledContent(title) {
            HStack {
                if saved {
                    Text("Saved in your Keychain").foregroundStyle(.secondary)
                    Button("Remove") { store(nil) }
                        .accessibilityIdentifier("settings.\(integration.rawValue).secret.remove")
                } else {
                    SecureField(title, text: $typed, prompt: Text(prompt)).labelsHidden().onSubmit(save)
                        .accessibilityLabel("\(integration.name) \(title)")
                    Button("Save", action: save).disabled(APIKeys.clean(typed).isEmpty)
                        .accessibilityIdentifier("settings.\(integration.rawValue).secret.save")
                }
            }
        }
        .task { saved = secrets.secret(integration.secretAccount) != nil }
    }

    private func save() { store(APIKeys.clean(typed)) }

    private func store(_ value: String?) {
        guard value != "" else { return }
        secrets.setSecret(value, integration.secretAccount)
        typed = ""
        withAnimation(Theme.gentle) { saved = value != nil }
    }
}
