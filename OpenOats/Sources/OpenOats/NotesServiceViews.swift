import Charts
import OatsCore
import SwiftUI

/// Settings → Notes → Service: the backend, its key (paste, check, replace, copy, remove), the model from the
/// service's own list, a Test that says something useful, and the address tucked under Advanced.
struct NotesServiceSection: View {
    @ObservedObject var model: SettingsModel

    private var config: NotesConfig { model.settings.notes }
    private var preset: Preset<NotesBackendType>? { Preset<NotesBackendType>.all.first { $0.name == config.preset } }
    private var choice: Binding<String> {
        model.choice(\.notes, presets: Preset<NotesBackendType>.all, off: .none, custom: .openAICompatible)
    }

    var body: some View {
        let withKeys = model.presetsWithKeys()
        Section {
            Picker("Backend", selection: choice) {
                Text("None").tag("")
                ForEach(Preset<NotesBackendType>.all, id: \.name) { p in
                    if withKeys.contains(p.name) {
                        Label(p.name, systemImage: "key.fill").tag(p.name)
                    } else {
                        Text(p.name).tag(p.name)
                    }
                }
                Text("Custom server").tag("custom")
            }
            .help("A key icon marks the services you've saved a key for. Each keeps its own key.")
            if config.type != .none {
                if preset == nil {
                    TextField("Address", text: $model.settings.notes.address.orEmpty, prompt: Text("http://localhost:8000/v1"))
                }
                if preset?.needsKey ?? true { KeyRow(model: model, slot: .notes) }
                ModelRow(model: model)
                TestRow(state: model.notesTest, disabled: (preset?.needsKey ?? false) && model.savedKey(.notes) == nil, test: model.testNotes)
                if let preset {
                    DisclosureGroup("Advanced") {
                        TextField("Address", text: $model.settings.notes.address.orEmpty, prompt: Text(preset.address))
                    }
                }
            }
        } header: { Text("Service") } footer: {
            Text(config.type == .none ? "Meetings get a transcript only." : "The transcript is sent to this service. Keys stay in your Keychain.")
                .foregroundStyle(.secondary)
        }
        .onAppear { model.checkKeyIfNeeded(.notes) }
    }
}

/// One saved key, or the way to add one: paste in one click (the provider is spotted from the key's prefix), type it,
/// or open the provider's key page. A saved key shows masked, with what checking it found, and Replace, Copy, Remove.
struct KeyRow: View {
    @ObservedObject var model: SettingsModel
    let slot: KeySlot
    @State private var draft = ""
    @FocusState private var typing: Bool

    private var issuer: APIKeys.Issuer? { model.expectedIssuer(slot) }
    private var service: String { model.keyServiceName(slot) }
    private var key: String? { model.savedKey(slot) }
    private var check: KeyCheckState? { model.keyChecks[model.keyAccount(slot)] }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            if model.typingKey == slot {
                typingRow
            } else if let key {
                savedRow(key)
            } else {
                emptyRow
            }
            if let notice = model.keyNotices[slot] { noticeView(notice) }
        }
        .padding(.vertical, Theme.s1)
        .animation(Theme.gentle, value: key)
        .animation(Theme.gentle, value: model.keyNotices[slot])
        .animation(Theme.gentle, value: model.typingKey)
        .task(id: model.keyNotices[slot]) {
            // "Saved" and "Removed" are confirmations; they leave by themselves.
            guard model.keyNotices[slot] == .saved || model.keyNotices[slot] == .removed,
                  (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            model.keyNotices[slot] = nil
        }
    }

    private var emptyRow: some View {
        HStack(alignment: .center, spacing: Theme.s3) {
            badge("key.horizontal", tint: Theme.ink3)
            VStack(alignment: .leading, spacing: 2) {
                Text(slot == .admin ? "Add an Admin key" : "Add your \(service) API key").font(Theme.uiStrong)
                Text(slot == .admin ? "Only an organisation admin can create one. It reads usage and cost, nothing else."
                     : "Copy it from \(service)\u{2019}s console, then paste it here.")
                    .font(Theme.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.s3) {
                    if let url = issuer?.consoleURL {
                        Link(destination: url) { Label("Get a key", systemImage: "arrow.up.right") .labelStyle(TrailingIcon()) }
                            .font(Theme.meta)
                    }
                    Button("Type it instead") { model.typingKey = slot; draft = "" }
                        .buttonStyle(.link).font(Theme.meta)
                }
                .padding(.top, 2)
            }
            Spacer(minLength: Theme.s2)
            Button { model.pasteKey(slot) } label: { Label("Paste Key", systemImage: "doc.on.clipboard") }
                .buttonStyle(PillButtonStyle(small: true))
                .help("Saves the key on your clipboard to the Keychain.")
                .accessibilityIdentifier("settings.\(slot).pasteKey")
        }
    }

    private func savedRow(_ key: String) -> some View {
        HStack(alignment: .center, spacing: Theme.s3) {
            badge(statusSymbol, tint: statusTint)
            VStack(alignment: .leading, spacing: 2) {
                Text(APIKeys.masked(key)).font(Theme.ui.monospaced()).textSelection(.disabled)
                    .accessibilityLabel("\(service) key ending \(String(key.suffix(4)).map(String.init).joined(separator: " "))")
                statusLine
            }
            Spacer(minLength: Theme.s2)
            Button("Replace") { model.pasteKey(slot) }
                .buttonStyle(PillButtonStyle(tint: Theme.ink2, filled: false, small: true))
                .help("Saves the key on your clipboard in place of this one.")
            Button { model.copyKey(slot) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(QuietButtonStyle(square: true)).help("Copy the key")
                .accessibilityLabel("Copy key")
            Button { model.removeKey(slot) } label: { Image(systemName: "trash") }
                .buttonStyle(QuietButtonStyle(square: true)).help("Remove the key from this Mac")
                .accessibilityLabel("Remove key")
        }
    }

    private var typingRow: some View {
        HStack(spacing: Theme.s2) {
            SecureField("\(service) API key", text: $draft, prompt: Text(slot == .admin ? "sk-ant-admin\u{2026}" : issuer == .anthropic ? "sk-ant-\u{2026}" : "Paste or type the key"))
                .textFieldStyle(.roundedBorder).focused($typing)
                .onSubmit(save)
                .onAppear { typing = true }
            Button("Save", action: save).buttonStyle(PillButtonStyle(small: true)).disabled(APIKeys.clean(draft).isEmpty)
            Button("Cancel") { model.typingKey = nil; draft = "" }.buttonStyle(PillButtonStyle(tint: Theme.ink2, filled: false, small: true))
        }
    }

    private func save() {
        model.offerKey(APIKeys.clean(draft), to: slot)
        draft = ""
    }

    private var statusSymbol: String {
        switch check {
        case .failed: "exclamationmark.triangle.fill"
        case .valid: "checkmark.seal.fill"
        default: "key.horizontal.fill"
        }
    }

    private var statusTint: Color {
        switch check {
        case .failed: Theme.attention
        case .valid: Theme.accent
        default: Theme.ink3
        }
    }

    @ViewBuilder private var statusLine: some View {
        Group {
            switch check {
            case .checking:
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Checking with \(service)\u{2026}") }
            case .valid(let found):
                Text(validLine(found))
            case .failed(let message):
                Text(message).foregroundStyle(Theme.attention)
            case nil:
                if slot == .admin {
                    Text("Reads your organisation\u{2019}s usage and cost.")
                } else {
                    Text("Saved in your Keychain.")
                }
            }
        }
        .font(Theme.meta).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
    }

    private func validLine(_ found: KeyCheck) -> String {
        var parts = ["Works"]
        if !found.models.isEmpty { parts.append("reaches \(found.models.count) model\(found.models.count == 1 ? "" : "s")") }
        if let org = found.organization { parts.append("org \u{2026}\(org.suffix(4))") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func badge(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(Theme.uiStrong)
            .foregroundStyle(tint)
            .frame(width: 32, height: 32)
            .background(Circle().fill(tint.opacity(0.12)))
            .contentTransition(.symbolEffect(.replace))
    }

    @ViewBuilder private func noticeView(_ notice: KeyNotice) -> some View {
        switch notice {
        case .saved:
            Label("Saved to your Keychain.", systemImage: "checkmark.circle.fill").font(Theme.meta).foregroundStyle(Theme.accent)
                .transition(Theme.rise)
        case .removed:
            Label("Removed from this Mac.", systemImage: "checkmark.circle").font(Theme.meta).foregroundStyle(.secondary)
                .transition(Theme.rise)
        case .emptyClipboard:
            card("The clipboard has no text. Copy the key first, then press Paste Key.")
        case .notAKey:
            card("That doesn\u{2019}t look like an API key (keys are one long word, like sk-ant-\u{2026}). Copy just the key and try again.")
        case .notAdmin:
            card("That\u{2019}s not an Admin key. Admin keys start with sk-ant-admin.")
        case .adminKey(let key):
            card("That\u{2019}s an Anthropic Admin key. It can\u{2019}t write notes, but it can show your organisation\u{2019}s usage.") {
                Button("Use for Usage") { model.keyNotices[slot] = nil; model.saveKey(key, to: .admin) }
                    .buttonStyle(PillButtonStyle(small: true))
            }
        case .otherService(let key, let other):
            card("That looks like \(article(other.name)) \(other.name) key, not \(service).") {
                if other.preset != nil, canSwitch(to: other) {
                    Button("Switch to \(other.name)") { model.keyNotices[slot] = nil; model.switchAndSave(key, issuer: other, slot: slot) }
                        .buttonStyle(PillButtonStyle(small: true))
                }
                Button("Save Here Anyway") { model.keyNotices[slot] = nil; model.saveKey(key, to: slot) }
                    .buttonStyle(PillButtonStyle(tint: Theme.ink2, filled: false, small: true))
            }
        }
    }

    private func canSwitch(to issuer: APIKeys.Issuer) -> Bool {
        switch slot {
        case .notes: Preset<NotesBackendType>.all.contains { $0.name == issuer.preset }
        case .transcription: Preset<TranscriptionBackendType>.all.contains { $0.name == issuer.preset }
        case .admin: false
        }
    }

    private func article(_ word: String) -> String { "AEIOU".contains(word.prefix(1)) ? "an" : "a" }

    private func card(_ text: String, @ViewBuilder actions: () -> some View = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.attention)
                Text(text).font(Theme.meta).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { model.keyNotices[slot] = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(QuietButtonStyle(square: true)).accessibilityLabel("Dismiss")
            }
            HStack(spacing: Theme.s2) { actions() }
        }
        .padding(Theme.s3)
        .card(Theme.attention, radius: Theme.r2, fill: 0.08)
        .transition(Theme.rise)
    }
}

/// Label text first, then its icon (for "Get a key ↗").
private struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.title; configuration.icon.imageScale(.small) }
    }
}

/// The model: for Anthropic a menu of the suggested models (with prices) and every model the key reaches; elsewhere
/// a field with the service's own list beside it.
struct ModelRow: View {
    @ObservedObject var model: SettingsModel
    @State private var other = false

    private var config: NotesConfig { model.settings.notes }
    private var preset: Preset<NotesBackendType>? { Preset<NotesBackendType>.all.first { $0.name == config.preset } }
    private var current: String { model.store.resolved(config).model ?? "" }
    private static let otherTag = "\u{0}other"

    var body: some View {
        if config.type == .anthropic {
            VStack(alignment: .leading, spacing: Theme.s1) {
                Picker("Model", selection: anthropicChoice) {
                    Section("Suggested") {
                        ForEach(ClaudeModels.suggested) { s in Text("\(s.name) \u{2014} \(s.note)").tag(s.id) }
                    }
                    let more = model.notesModels.filter { m in !ClaudeModels.suggested.contains { $0.id == m.id } }
                    if !more.isEmpty {
                        Section("All models for this key") {
                            ForEach(more) { m in Text(m.displayName ?? m.id).tag(m.id) }
                        }
                    }
                    if !known(current), !current.isEmpty { Text(current).tag(current) }
                    Divider()
                    Text("Other\u{2026}").tag(Self.otherTag)
                }
                .accessibilityIdentifier("settings.notesModel")
                if other || !known(current) && model.notesModels.isEmpty && !ClaudeModels.suggested.contains(where: { $0.id == current }) {
                    TextField("Model id", text: $model.settings.notes.model.orEmpty, prompt: Text(preset?.model ?? ClaudeModels.default))
                }
                if let price = ClaudeModels.priceLine(current) {
                    Text("\(current) \u{00B7} \(price)").font(Theme.meta).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        } else {
            HStack {
                TextField("Model", text: $model.settings.notes.model.orEmpty, prompt: Text(preset?.model ?? "Server default"))
                let list = model.notesModels
                if !list.isEmpty, list.count <= 400 {
                    Menu {
                        ForEach(list) { m in Button(m.displayName ?? m.id) { model.settings.notes.model = m.id } }
                    } label: { Image(systemName: "list.bullet") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Models this key reaches (\(list.count))")
                }
            }
        }
    }

    private func known(_ id: String) -> Bool {
        ClaudeModels.suggested.contains { $0.id == id } || model.notesModels.contains { $0.id == id }
    }

    private var anthropicChoice: Binding<String> {
        Binding { other ? Self.otherTag : current } set: { tag in
            if tag == Self.otherTag {
                other = true
            } else {
                other = false
                model.settings.notes.model = tag == preset?.model ? nil : tag
            }
        }
    }
}

/// Test, and what it found: the model that answered, how long it took and the tokens, or the problem in plain words.
struct TestRow: View {
    let state: TestState?
    var disabled = false
    let test: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
            Button("Test", action: test).disabled(disabled || state == .running)
                .accessibilityIdentifier("settings.notesTest")
            switch state {
            case .running:
                ProgressView().controlSize(.small)
                Text("Asking for one word\u{2026}").foregroundStyle(.secondary)
            case .passed(let report):
                Label { Text(report.summary).monospacedDigit() } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
                    .foregroundStyle(.secondary).transition(Theme.rise)
            case .failed(let message):
                Label { Text(message).fixedSize(horizontal: false, vertical: true) } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.attention)
                }
                .foregroundStyle(.secondary).transition(Theme.rise)
            case nil:
                EmptyView()
            }
        }
        .font(Theme.meta)
        .animation(Theme.gentle, value: state)
    }
}

// MARK: Usage

/// Settings → Notes → Usage: what BettrOats's own Notes requests used (this month, the last 30 days, per Meeting,
/// day by day), with estimated cost, and the organisation's real figures when an Admin key is added.
struct UsageSection: View {
    @ObservedObject var model: SettingsModel
    @State private var hovered: Date?
    @State private var showAll = false

    private var u: UsageSummary { model.usage }

    var body: some View {
        Section {
            if u.allTime.requests == 0 {
                Text("Nothing yet. After your next Meeting\u{2019}s notes are written, their tokens and estimated cost show here.")
                    .font(Theme.meta).foregroundStyle(.secondary)
            } else {
                HStack(spacing: Theme.s2) {
                    StatTile(label: "This month", total: u.thisMonth)
                    StatTile(label: "Last 30 days", total: u.last30Days)
                    if let per = u.perMeeting { StatTile(label: "Per Meeting", total: per, average: true) }
                }
                DailyBars(days: u.days, hovered: $hovered)
                meetingRows
            }
            OrgUsageRow(model: model)
        } header: { Text("Usage") } footer: {
            Text("Counts the notes BettrOats wrote on this Mac. Costs are estimates at each model\u{2019}s list price; your invoice from the service is the real figure.")
                .foregroundStyle(.secondary)
        }
        .onAppear(perform: model.refreshUsage)
    }

    @ViewBuilder private var meetingRows: some View {
        let rows = Array(u.meetings.prefix(showAll ? 8 : 3))
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { m in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.meetingTitles[m.id] ?? m.id).font(Theme.ui).lineLimit(1)
                            Text("\(m.last.formatted(.dateTime.day().month(.abbreviated))) \u{00B7} \(m.models.map(Self.shortModel).joined(separator: ", "))")
                                .font(Theme.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(UsageFormat.tokens(m.total.usage.total)).font(Theme.meta).monospacedDigit().foregroundStyle(.secondary)
                        Text(UsageFormat.cost(m.total)).font(Theme.meta).monospacedDigit().frame(minWidth: 52, alignment: .trailing)
                    }
                    .padding(.vertical, 5)
                    if m.id != rows.last?.id { Divider() }
                }
                if u.meetings.count > 3 {
                    Button(showAll ? "Fewer" : "More Meetings") { withAnimation(Theme.gentle) { showAll.toggle() } }
                        .buttonStyle(.link).font(Theme.meta).padding(.top, 4)
                }
            }
        }
    }

    static func shortModel(_ id: String) -> String {
        ClaudeModels.suggested.first { $0.id == id }?.name.replacingOccurrences(of: "Claude ", with: "") ?? id
    }
}

/// A headline number: tokens, and the estimated cost beneath.
struct StatTile: View {
    let label: String
    let total: UsageSummary.Total
    var average = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(Theme.eyebrow).foregroundStyle(Theme.ink3).tracking(0.4)
            Text(UsageFormat.tokens(total.usage.total)).font(Theme.heading).monospacedDigit().foregroundStyle(Theme.ink)
            Text(UsageFormat.cost(total) + (average ? " each" : "") + " est.").font(Theme.meta).monospacedDigit().foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.s3).padding(.vertical, Theme.s2 + 2)
        .card(Theme.ink3, radius: Theme.r2, fill: 0.05)
        .accessibilityElement(children: .combine)
    }
}

/// Tokens a day for the last 30 days: one quiet bar each, hover for the day's figures.
struct DailyBars: View {
    let days: [UsageSummary.Day]
    @Binding var hovered: Date?

    private var selected: UsageSummary.Day? { hovered.flatMap { h in days.first { Calendar.current.isDate($0.day, inSameDayAs: h) } } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s1) {
            Group {
                if let day = selected {
                    Text("\(day.day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))): \(UsageFormat.tokens(day.total.usage.total)) \u{00B7} \(UsageFormat.cost(day.total)) est. \u{00B7} \(day.total.requests) request\(day.total.requests == 1 ? "" : "s")")
                } else {
                    Text("Tokens per day, last 30 days")
                }
            }
            .font(Theme.caption).foregroundStyle(.secondary).monospacedDigit()
            Chart(days) { day in
                BarMark(x: .value("Day", day.day, unit: .day), y: .value("Tokens", day.total.usage.total), width: .ratio(0.7))
                    .foregroundStyle(Theme.accent.opacity(selected == nil || selected?.day == day.day ? 0.85 : 0.35))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2))
            }
            .chartXSelection(value: $hovered)
            .chartYAxis(.hidden)
            .chartXAxis {
                // Weekly labels that stop short of the right edge, so the last one isn't cut off.
                AxisMarks(values: stride(from: 1, to: max(days.count - 3, 1), by: 7).map { days[$0].day }) { _ in
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated)).font(Theme.caption).foregroundStyle(Theme.ink3)
                }
            }
            .frame(height: 64)
            .accessibilityLabel("Tokens per day for the last 30 days")
        }
    }
}

/// The organisation's own figures from Anthropic, with an Admin key; otherwise the way to add one.
struct OrgUsageRow: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        if model.savedKey(.admin) == nil {
            DisclosureGroup("Your whole organisation\u{2019}s spend") {
                Text("Anthropic shows an organisation\u{2019}s real usage and cost only to an Admin key (sk-ant-admin\u{2026}), not to the key notes use.")
                    .font(Theme.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                KeyRow(model: model, slot: .admin)
            }
        } else {
            VStack(alignment: .leading, spacing: Theme.s2) {
                HStack {
                    Text("Organisation this month").font(Theme.uiStrong)
                    Text("from Anthropic").font(Theme.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { model.refreshOrgUsage() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(QuietButtonStyle(square: true)).help("Refresh").disabled(model.orgUsage == .loading)
                }
                switch model.orgUsage {
                case .loading, nil:
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Asking Anthropic\u{2026}").font(Theme.meta).foregroundStyle(.secondary) }
                case .failed(let message):
                    Text(message).font(Theme.meta).foregroundStyle(Theme.attention)
                case .report(let r):
                    HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
                        Text(String(format: "$%.2f", r.cost)).font(Theme.display).monospacedDigit()
                        Text("\(UsageFormat.tokens(r.tokens))").font(Theme.meta).foregroundStyle(.secondary).monospacedDigit()
                    }
                    ForEach(r.rows.prefix(4)) { row in
                        HStack {
                            Text(row.model).font(Theme.meta).lineLimit(1)
                            Spacer()
                            Text(UsageFormat.tokens(row.tokens)).font(Theme.meta).foregroundStyle(.secondary).monospacedDigit()
                            Text(String(format: "$%.2f", row.cost)).font(Theme.meta).monospacedDigit().frame(minWidth: 52, alignment: .trailing)
                        }
                    }
                    Text(r.refreshed.map { "Complete up to \($0.formatted(.dateTime.day().month(.abbreviated).hour().minute())). Anthropic\u{2019}s figures lag a few hours." }
                         ?? "No data from Anthropic yet for this month.")
                        .font(Theme.caption).foregroundStyle(.secondary)
                }
                KeyRow(model: model, slot: .admin)
            }
            .onAppear { if model.orgUsage == nil { model.refreshOrgUsage() } }
        }
    }
}

enum UsageFormat {
    /// "182K tokens", "1.2M tokens", "640 tokens".
    static func tokens(_ n: Int) -> String {
        let v = Double(n)
        let s = n >= 1_000_000 ? String(format: v >= 10_000_000 ? "%.0fM" : "%.1fM", v / 1_000_000)
            : n >= 1_000 ? String(format: v >= 100_000 ? "%.0fK" : "%.1fK", v / 1_000) : "\(n)"
        return s.replacingOccurrences(of: ".0", with: "") + " tokens"
    }

    /// "≈ $0.84"; "< $0.01" for tiny amounts; "no price" when nothing in it has a known price.
    static func cost(_ t: UsageSummary.Total) -> String {
        if t.requests > 0, t.unpriced == t.requests { return "no price" }
        if t.cost > 0, t.cost < 0.01 { return "< $0.01" }
        return "\u{2248} " + String(format: "$%.2f", t.cost)
    }
}
