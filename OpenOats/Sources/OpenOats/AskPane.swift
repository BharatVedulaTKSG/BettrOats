import OatsCore
import SwiftUI

/// Ask about one Meeting, beside its Notes and Transcript. Continues the Meeting's newest conversation (`chat/*.json`);
/// the `oats ask` child answers and saves each turn. With no Notes backend, only a row that opens Settings › Notes.
struct AskPane: View {
    let folder: MeetingFolder
    /// Who speaks in the Meeting, for the suggested questions.
    let people: [String]
    /// A citation chip was clicked.
    let cite: (Citation) -> Void
    @StateObject private var session = AskSession()
    @ObservedObject private var settings = SettingsModel.shared
    /// The conversation being continued; nil until the first question of a new one.
    @State private var chat: String?
    @State private var turns: [ChatTurn] = []
    /// The question being answered, until the child has saved it with its answer.
    @State private var asking: String?
    @State private var question = ""
    /// The last request sent, for Retry.
    @State private var request: AIRequest?
    @State private var recipes: [Recipe] = []

    private var scope: AIScope { .meeting(folder.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Ask").font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.ink3)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !turns.isEmpty || asking != nil {
                    Button("New Chat", action: newChat)
                        .buttonStyle(.plain).font(Theme.meta.weight(.medium)).foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("ask.newChat")
                        .transition(.opacity)
                }
            }
            .animation(Theme.fade, value: turns.isEmpty && asking == nil)
            if settings.settings.notes.type == .none {
                ChooseNotesBackendRow()
            } else {
                AskConversation(scope: scope, turns: turns, pending: asking, partial: session.text, running: session.running, since: session.started, reading: session.meetings,
                                error: session.error, suggestions: AIRequest.suggestions(people: people), question: $question,
                                ask: ask, cite: cite, retry: retry, cancel: cancel, recipes: recipes, run: run)
            }
        }
        .task(id: folder.id) {
            chat = folder.chats().first
            turns = chat.map(folder.chat) ?? []
            recipes = Recipe.all()
        }
        .onChange(of: session.answer) { _, answer in
            guard let answer, let chat else { return }
            if let id = request?.recipe, recipes.first(where: { $0.id == id })?.output == .clipboard {
                ShareMenuItems.copy(Citation.withoutLabels(answer.text))
            }
            let saved = folder.chat(chat)
            withAnimation(Theme.gentle) {
                turns = saved.isEmpty ? turns + [ChatTurn(role: .user, text: asking ?? ""),
                                                  ChatTurn(role: .assistant, text: answer.text, citations: answer.citations)] : saved
                asking = nil
            }
        }
        .onDisappear { session.cancel() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meeting.askPane")
    }

    private func ask(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !session.running else { return }
        let id = chat ?? ChatTurn.newChatID()
        chat = id
        withAnimation(Theme.gentle) { asking = text }
        question = ""
        send(AIRequest(question: text, scope: scope, chat: id))
    }

    /// Runs a recipe from the "/" picker; the conversation shows its name as the question.
    private func run(_ recipe: Recipe) {
        guard !session.running else { return }
        let id = chat ?? ChatTurn.newChatID()
        chat = id
        withAnimation(Theme.gentle) { asking = recipe.name }
        question = ""
        send(AIRequest(question: "", scope: scope, chat: id, recipe: recipe.id))
    }

    private func send(_ request: AIRequest) {
        self.request = request
        session.ask(request)
    }

    private func retry() {
        guard asking != nil, let request else { return }
        session.ask(request)
    }

    /// Stops the answer and puts the question back in the field.
    private func cancel() {
        session.cancel()
        if request?.recipe == nil { question = asking ?? question }
        withAnimation(Theme.gentle) { asking = nil }
    }

    private func newChat() {
        session.cancel()
        withAnimation(Theme.gentle) {
            chat = nil
            turns = []
            asking = nil
        }
        question = ""
    }
}

/// A conversation drawn from plain values: earlier turns, the question being answered (thinking, then the answer as it
/// streams, or an error with Retry), suggestions while it's empty, and the field. `scope` picks the field's prompt and
/// how citations read: `12:41` about one Meeting, `Pricing review · 12:41` across Meetings.
struct AskConversation: View {
    let scope: AIScope
    let turns: [ChatTurn]
    var pending: String? = nil
    var partial = ""
    var running = false
    /// When the pending question was sent, and how many Meetings it was sent with.
    var since = Date()
    var reading: Int? = nil
    var error: String? = nil
    var suggestions: [String] = []
    @Binding var question: String
    let ask: (String) -> Void
    let cite: (Citation) -> Void
    var retry: () -> Void = {}
    var cancel: () -> Void = {}
    var recipes: [Recipe] = []
    var run: ((Recipe) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.s4) {
                        if turns.isEmpty, pending == nil { suggestionRows.transition(.opacity) }
                        ForEach(Array(turns.enumerated()), id: \.offset) { _, turn in
                            if turn.role == .user { AskQuestion(text: turn.text) } else {
                                AskAnswerView(text: turn.text, citations: turn.citations, scope: scope, cite: cite)
                            }
                        }
                        if let pending {
                            AskQuestion(text: pending)
                            if let error {
                                errorRow(error)
                            } else if partial.isEmpty {
                                thinking
                            } else {
                                AskAnswerView(text: partial, citations: [], scope: scope, cite: cite)
                            }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
                .onChange(of: "\(turns.count)|\(pending ?? "")|\(partial.count)|\(error ?? "")") {
                    withAnimation(Theme.gentle) { proxy.scrollTo("end", anchor: .bottom) }
                }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
            AskField(scope: scope, text: $question, running: running, submit: { ask(question) }, cancel: cancel, recipes: recipes, run: run)
                .zIndex(1)
        }
        .animation(Theme.gentle, value: turns.count)
        .animation(Theme.gentle, value: pending)
    }

    private var suggestionRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(suggestions, id: \.self) { suggestion in
                Button { ask(suggestion) } label: {
                    Text(suggestion).foregroundStyle(Theme.ink2).lineLimit(1)
                }
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("ask.suggestion")
            }
        }
        .padding(.leading, -Theme.s2)
    }

    private var thinking: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            DotWave()
            TimelineView(.periodic(from: since, by: 1)) { timeline in
                let seconds = Int(timeline.date.timeIntervalSince(since))
                HStack(spacing: Theme.s2) {
                    Text(scope.meetingID != nil ? "Reading the Transcript"
                         : reading.map { "Reading \($0) \($0 == 1 ? "Meeting" : "Meetings")" } ?? "Reading your Meetings")
                        .font(Theme.meta).foregroundStyle(Theme.ink3)
                    if seconds >= 1 { Text("\(seconds)s").font(Theme.mono).foregroundStyle(Theme.ink3) }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .transition(.opacity)
    }

    private func errorRow(_ error: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.attention).accessibilityHidden(true)
            Text(error).foregroundStyle(Theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.s2)
            Button("Retry", action: retry).buttonStyle(PillButtonStyle(tint: Theme.attention, filled: false, small: true))
                .accessibilityIdentifier("ask.retry")
        }
        .font(Theme.meta)
        .padding(Theme.s3)
        .card(Theme.attention, radius: Theme.r2)
        .transition(Theme.rise)
    }
}

/// A question asked, set apart from the answers.
struct AskQuestion: View {
    let text: String

    var body: some View {
        Text(text).font(Theme.uiStrong).foregroundStyle(Theme.ink).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Theme.s3).padding(.vertical, Theme.s2)
            .card(Theme.ink, radius: Theme.r2, fill: 0.04)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, Theme.s5)
    }
}

/// An answer, without its `[m1 00:12:41]` labels, and the lines it cites as chips under it.
struct AskAnswerView: View {
    let text: String
    let citations: [Citation]
    let scope: AIScope
    let cite: (Citation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            Text(MeetingFileView.inline(Citation.withoutLabels(text)))
                .font(Theme.ui).foregroundStyle(Theme.ink).lineSpacing(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !citations.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: Theme.s1) {
                        ForEach(Array(citations.enumerated()), id: \.offset) { _, citation in
                            CitationChip(label: label(citation), quote: citation.quote) { cite(citation) }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }

    private func label(_ citation: Citation) -> String {
        let clock = citation.clock ?? ""
        return scope.meetingID == nil ? [citation.title, clock].filter { !$0.isEmpty }.joined(separator: " · ") : clock
    }
}

/// `12:41`: plays the Transcript from the cited line.
struct CitationChip: View {
    let label: String
    let quote: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "play.fill").font(.system(size: 7)).accessibilityHidden(true)
                Text(label).monospacedDigit().lineLimit(1)
            }
            .font(Theme.meta.weight(.medium)).foregroundStyle(Theme.accent)
            .padding(.horizontal, Theme.s2).frame(height: 22)
            .background(Capsule().fill(Theme.accent.opacity(hover ? 0.18 : 0.1)))
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Theme.fade, value: hover)
        .help(quote)
        .accessibilityLabel("Play from \(label)")
        .accessibilityHint(quote)
        .accessibilityIdentifier("ask.citation")
    }
}

/// The question field, with Ask, or Stop while an answer is coming. With `run`, "/" at the start opens the recipe
/// picker above it: type to filter, ↑↓ and Return to run one, Esc to close.
struct AskField: View {
    let scope: AIScope
    @Binding var text: String
    let running: Bool
    let submit: () -> Void
    let cancel: () -> Void
    var recipes: [Recipe] = []
    var run: ((Recipe) -> Void)? = nil
    @FocusState private var focused: Bool
    @State private var highlighted = 0
    /// The text the picker was closed with (Esc); it opens again once the text changes.
    @State private var dismissed: String?

    private var matches: [Recipe] {
        guard run != nil, !running, dismissed != text, let query = Recipe.pickerQuery(text) else { return [] }
        // ponytail: first 8 matches, no scrolling; add a scroll view if people keep dozens of recipes.
        return Array(Recipe.matching(query, in: recipes).prefix(8))
    }

    private func choose(_ recipe: Recipe) {
        text = ""
        run?(recipe)
    }

    private func pickHighlighted() -> KeyPress.Result {
        let matches = matches
        guard !matches.isEmpty else { return .ignored }
        choose(matches[min(highlighted, matches.count - 1)])
        return .handled
    }

    private func move(_ by: Int) -> KeyPress.Result {
        let count = matches.count
        guard count > 0 else { return .ignored }
        highlighted = (min(highlighted, count - 1) + by + count) % count
        return .handled
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: Theme.s1) {
            TextField(scope.meetingID == nil ? "Ask about your Meetings" : "Ask about this Meeting", text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(Theme.ui).foregroundStyle(Theme.ink)
                .lineLimit(1...5)
                .focused($focused)
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.return) { pickHighlighted() }
                .onKeyPress(.escape) {
                    guard !matches.isEmpty else { return .ignored }
                    dismissed = text
                    return .handled
                }
                .onChange(of: text) { highlighted = 0 }
                .onSubmit { if pickHighlighted() == .ignored, !running { submit() } }
                .padding(.vertical, 6)
                .accessibilityIdentifier("ask.field")
            Group {
                if running {
                    Button(action: cancel) { Image(systemName: "stop.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.accent) }
                        .help("Stop").accessibilityLabel("Stop answering").accessibilityIdentifier("ask.cancel")
                } else {
                    Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.accent) }
                        .help("Ask").accessibilityLabel("Ask").accessibilityIdentifier("ask.send")
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .buttonStyle(QuietButtonStyle(square: true))
            .contentTransition(.symbolEffect(.replace))
        }
        .padding(.leading, Theme.s3).padding(.trailing, Theme.s1).padding(.vertical, 2)
        .background {
            // One card: the recipes above a hairline, the field beneath. It grows upward from the field's own frame,
            // so the field stays put and the conversation above is overlapped, not pushed.
            let matches = matches
            GeometryReader { field in
                VStack(spacing: 0) {
                    if !matches.isEmpty {
                        RecipePicker(recipes: matches, highlighted: min(highlighted, matches.count - 1), choose: choose)
                            .transition(.opacity)
                        Theme.line.frame(height: 1)
                    }
                    Color.clear.frame(height: field.size.height)
                }
                .background(RoundedRectangle(cornerRadius: Theme.r3, style: .continuous).fill(Theme.canvas))
                .card(focused && matches.isEmpty ? Theme.accent : Theme.ink, radius: Theme.r3, fill: 0.04)
                .frame(width: field.size.width, height: field.size.height, alignment: .bottom)
            }
            .animation(matches.isEmpty ? nil : .easeOut(duration: 0.12), value: matches.isEmpty)
        }
        .animation(Theme.fade, value: focused)
    }
}

/// The "/" menu's rows: the recipes matching what's typed, the highlighted one raised.
struct RecipePicker: View {
    let recipes: [Recipe]
    let highlighted: Int
    let choose: (Recipe) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(recipes.enumerated()), id: \.element.id) { i, recipe in
                Button { choose(recipe) } label: {
                    HStack(spacing: Theme.s2) {
                        Text(recipe.name).font(i == highlighted ? Theme.uiStrong : Theme.ui)
                            .foregroundStyle(i == highlighted ? Theme.ink : Theme.ink2).lineLimit(1)
                        Spacer(minLength: 0)
                        if i == highlighted { Text("↩").font(Theme.mono).foregroundStyle(Theme.ink3).accessibilityHidden(true) }
                    }
                    .padding(.horizontal, Theme.s3).frame(minHeight: 30)
                    .background(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous).fill(i == highlighted ? Theme.raised : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Run \(recipe.name)")
                .accessibilityAddTraits(i == highlighted ? .isSelected : [])
                .accessibilityIdentifier("ask.recipe")
            }
        }
        .padding(Theme.s1 + 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recipes")
        .accessibilityIdentifier("ask.recipePicker")
    }
}

/// Ask with no Notes backend: a quiet, centred line and a link to Settings › Notes.
struct ChooseNotesBackendRow: View {
    var body: some View {
        VStack(spacing: Theme.s2) {
            Text("Ask needs a Notes backend.").font(Theme.ui).foregroundStyle(Theme.ink3)
            Button("Open Settings") {
                SettingsModel.shared.settingsTab = .notes
                AppActions.openSettings()
            }
            .buttonStyle(.plain).font(Theme.meta.weight(.medium)).foregroundStyle(Theme.accent)
            .accessibilityIdentifier("ask.chooseBackend")
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
