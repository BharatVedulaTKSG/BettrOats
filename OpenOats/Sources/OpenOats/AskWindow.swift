import AppKit
import OatsCore
import SwiftUI

/// Which Meetings the Ask window asks about.
enum AskScope: Hashable {
    case all, thisWeek, person(String), folder(String)

    var scope: AIScope {
        switch self {
        case .all: .all
        case .thisWeek: .thisWeek()
        case let .person(name): AIScope(person: name)
        case let .folder(name): AIScope(folder: name)
        }
    }

    var label: String {
        switch self {
        case .all: "All Meetings"
        case .thisWeek: "This Week"
        case let .person(name): "With \(name)"
        case let .folder(name): "In \(name)"
        }
    }
}

/// Ask across Meetings (⌘K in the Meetings window, or ⋯ in the menu): a scope above a conversation that continues the
/// newest one in `.chats/`. The `oats ask` child answers and saves each turn; nothing runs while no answer is coming.
/// A citation opens its Meeting at that line. With no Notes backend, only a row that opens Settings › Notes.
struct AskWindow: View {
    static let windowID = "ask"
    /// Posted with a `Citation`; the Meetings window opens its Meeting at its line and plays from there.
    static let cite = Notification.Name("BettrOats.ask.cite")

    /// The scope, kept while the window is closed; ⌘K sets it to the Meetings window's filter.
    @MainActor final class Choice: ObservableObject {
        static let shared = Choice()
        @Published var scope = AskScope.all
    }

    /// Opens the window, on `scope` if given.
    @MainActor static func open(_ scope: AskScope? = nil) {
        if let scope { Choice.shared.scope = scope }
        AppActions.openAsk()
    }

    /// Opens the Meetings window on the cited Meeting; a window that is just opening gets the line a moment later.
    @MainActor static func show(_ citation: Citation) {
        let open = NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue.hasPrefix(AppActions.mainWindowID) == true }
        AppModel.shared.selection = citation.meetingID
        AppActions.openMainWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + (open ? 0 : 0.4)) {
            NotificationCenter.default.post(name: cite, object: citation)
        }
    }

    @ObservedObject private var choice = Choice.shared
    @ObservedObject private var settings = SettingsModel.shared
    @StateObject private var session = AskSession()
    @State private var people: [String] = []
    @State private var folders: [String] = []
    @State private var chat: String?
    @State private var turns: [ChatTurn] = []
    @State private var asking: String?
    @State private var question = ""
    @State private var request: AIRequest?
    @State private var recipes: [Recipe] = []

    private var store: MeetingStore { AppModel.shared.store }

    var body: some View {
        let noBackend = settings.settings.notes.type == NotesBackendType.none
        let startOver: (() -> Void)? = canStartOver ? { newChat() } : nil
        AskWindowContent(scope: $choice.scope, people: people, folders: folders, noBackend: noBackend, newChat: startOver) {
            AskConversation(scope: choice.scope.scope, turns: turns, pending: asking, partial: session.text, running: session.running, since: session.started, reading: session.meetings,
                            error: session.error, suggestions: suggestions, question: $question,
                            ask: ask, cite: { AskWindow.show($0) }, retry: retry, cancel: cancel, recipes: recipes, run: run)
        }
        .task { load() }
        .onChange(of: session.answer) { _, answer in answered(answer) }
        .onDisappear { session.cancel() }
    }

    private func load() {
        chat = store.chats().first
        turns = chat.map { store.chat($0) } ?? []
        recipes = Recipe.all()
        let entries = store.entries(notesFolder: AppModel.shared.settings.load().notesFolder)
        people = PeopleIndex.build(entries).map(\.name)
        folders = Folders.all(entries.map(\.folders)).map(\.name)
    }

    /// Shows the conversation as the child saved it.
    private func answered(_ answer: AIAnswer?) {
        guard let answer, let chat else { return }
        if let id = request?.recipe, recipes.first(where: { $0.id == id })?.output == .clipboard {
            ShareMenuItems.copy(Citation.withoutLabels(answer.text))
        }
        let saved = store.chat(chat)
        withAnimation(Theme.gentle) {
            turns = saved.isEmpty ? turns + [ChatTurn(role: .user, text: asking ?? ""),
                                              ChatTurn(role: .assistant, text: answer.text, citations: answer.citations)] : saved
            asking = nil
        }
    }

    private var canStartOver: Bool { !turns.isEmpty || asking != nil }

    private var suggestions: [String] {
        if case let .person(name) = choice.scope { return AIRequest.suggestions(people: [name]) }
        return AIRequest.suggestions(people: [])
    }

    private func ask(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !session.running else { return }
        begin(text, AIRequest(question: text, scope: choice.scope.scope))
    }

    private func run(_ recipe: Recipe) {
        guard !session.running else { return }
        begin(recipe.name, AIRequest(question: "", scope: choice.scope.scope, recipe: recipe.id))
    }

    private func begin(_ shown: String, _ request: AIRequest) {
        var request = request
        let id = chat ?? ChatTurn.newChatID()
        chat = id
        request.chat = id
        withAnimation(Theme.gentle) { asking = shown }
        question = ""
        self.request = request
        session.ask(request)
    }

    private func retry() {
        guard asking != nil, let request else { return }
        session.ask(request)
    }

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

/// The window's layout from plain values: the scope menu and New Chat above the conversation.
struct AskWindowContent<Conversation: View>: View {
    @Binding var scope: AskScope
    let people: [String]
    let folders: [String]
    var noBackend = false
    /// Nil while the conversation is empty.
    var newChat: (() -> Void)? = nil
    @ViewBuilder let conversation: () -> Conversation

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s3) {
            if noBackend {
                ChooseNotesBackendRow()
            } else {
                HStack(spacing: Theme.s2) {
                    AskScopeMenu(scope: $scope, people: people, folders: folders)
                    Spacer()
                    if let newChat {
                        Button("New Chat", action: newChat)
                            .buttonStyle(.plain).font(Theme.meta.weight(.medium)).foregroundStyle(Theme.accent)
                            .frame(minHeight: 28).contentShape(Rectangle())
                            .accessibilityIdentifier("askWindow.newChat")
                            .transition(.opacity)
                    }
                }
                .animation(Theme.fade, value: newChat == nil)
                conversation()
            }
        }
        .padding(.horizontal, Theme.s5).padding(.top, 40).padding(.bottom, Theme.s4)
        .frame(minWidth: 420, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.canvas)
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askWindow")
    }
}

/// "All Meetings ▾": All, This Week, a folder or a person.
struct AskScopeMenu: View {
    @Binding var scope: AskScope
    let people: [String]
    let folders: [String]

    var body: some View {
        Menu {
            item(.all)
            item(.thisWeek)
            if !folders.isEmpty { Section("In folder") { ForEach(folders, id: \.self) { item(.folder($0), name: $0) } } }
            if !people.isEmpty { Section("With") { ForEach(people, id: \.self) { item(.person($0), name: $0) } } }
        } label: {
            HStack(spacing: Theme.s1 + 2) {
                OatLeaves().fill(Theme.accent).frame(width: 12, height: 12).accessibilityHidden(true)
                Text(scope.label).font(Theme.uiStrong).foregroundStyle(Theme.ink).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ink3).accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(QuietButtonStyle())
        .fixedSize()
        .accessibilityLabel("Ask about")
        .accessibilityValue(scope.label)
        .accessibilityIdentifier("askWindow.scope")
    }

    private func item(_ choice: AskScope, name: String? = nil) -> some View {
        Button { scope = choice } label: {
            let text = name ?? choice.label
            if scope == choice { Label(text, systemImage: "checkmark") } else { Text(text) }
        }
    }
}

/// Settings › Notes › Ask: Find by Meaning has the Notes backend suggest related words for Ask's search. Off by default.
struct FindByMeaningSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Section {
            Toggle("Find by meaning", isOn: $model.settings.findByMeaning)
                .accessibilityIdentifier("settings.findByMeaning")
        } header: { Text("Ask") } footer: {
            Text("When asking across Meetings, also sends your question to your Notes backend to find related words.")
                .foregroundStyle(.secondary)
        }
    }
}
