import AppKit
import OatsCore
import SwiftUI

/// After you name someone: carries the name back to past Meetings where they went unnamed (`Processing.flowName`),
/// off the main thread, then says where.
enum NameFlowBack {
    static func start(_ name: String, from folder: MeetingFolder?, store: MeetingStore) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !SpeakerNaming.isNumbered(name) else { return }
        Task.detached(priority: .utility) {
            let changed = Processing.flowName(name, from: folder, in: store.list(), voiceBookURL: VoiceBook.defaultURL)
            guard !changed.isEmpty else { return }
            let titles = changed.compactMap { try? $0.readStatus().title }.prefix(3)
            await MainActor.run {
                Notifier.post("Named \(name) in \(changed.count) more Meeting\(changed.count == 1 ? "" : "s")",
                              titles.joined(separator: ", "))
            }
        }
    }
}

/// Everyone BettrOats knows: the voices it remembers and the names in your Meetings, with what is kept for each.
@MainActor final class PeopleModel: ObservableObject {
    struct Appearance: Hashable { let title: String; let date: Date; let folder: MeetingFolder }

    struct Person: Identifiable, Hashable {
        var id: String { name }
        let name: String
        /// The remembered voice: how many Meetings it was learned from and its size; nil when only named.
        let sightings: Int?
        let signature: Int
        /// The finished Meetings that name them, newest first.
        let meetings: [Appearance]
    }

    @Published private(set) var people: [Person] = []
    let store = ProcessInfo.processInfo.environment["OATS_MEETINGS_DIR"].map { MeetingStore(root: URL(fileURLWithPath: $0)) }
        ?? MeetingStore()

    func load() {
        let book = VoiceBook.load()
        var seen: [String: [Appearance]] = [:]
        for folder in store.list() {
            guard let status = try? folder.readStatus(), status.state == .done else { continue }
            let title = status.title ?? status.startedAt.formatted(date: .abbreviated, time: .shortened)
            for name in Set((status.speakerNames ?? [:]).values) where !SpeakerNaming.isNumbered(name) && !TeamsSnapshot.isNotice(name) {
                seen[name, default: []].append(Appearance(title: title, date: status.startedAt, folder: folder))
            }
        }
        let names = Set(book.voices.keys).union(seen.keys)
        people = names.map { name in
            Person(name: name, sightings: book.voices[name]?.samples, signature: book.voices[name]?.embedding.count ?? 0,
                   meetings: (seen[name] ?? []).sorted { $0.date > $1.date })
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func rename(_ old: String, to new: String) throws {
        try Processing.renamePerson(old, to: new, in: store.list(), voiceBookURL: VoiceBook.defaultURL)
        load()
        NameFlowBack.start(new, from: nil, store: store)
    }

    /// Likely the same person as `person`, listed under another name (to offer a merge).
    func duplicate(of person: Person) -> Person? {
        people.first { $0.name != person.name && TeamsSnapshot.samePerson($0.name, person.name) && keeps($0, over: person) }
    }

    /// Of two names for one person, the one to keep: the one with more evidence, else the shorter (untagged) one.
    private func keeps(_ a: Person, over b: Person) -> Bool {
        let wa = (a.sightings ?? 0) + a.meetings.count, wb = (b.sightings ?? 0) + b.meetings.count
        return wa != wb ? wa > wb : a.name.count < b.name.count
    }

    func forget(_ name: String) {
        var book = VoiceBook.load()
        book.forget(name)
        try? book.save()
        load()
    }

    /// Their longest line in the newest Meeting that has their audio.
    func clip(_ person: Person) -> (file: URL, start: TimeInterval, length: TimeInterval)? {
        for meeting in person.meetings {
            guard let path = try? meeting.folder.readStatus().meetingFile,
                  let text = try? String(contentsOfFile: path, encoding: .utf8),
                  let file = [Track.system, .mixed].lazy.compactMap({ meeting.folder.trackFiles($0).first { $0.pathExtension != "pcm" } }).first
            else { continue }
            let turns = TranscriptTurn.parse(text)
            guard let longest = turns.filter({ $0.speaker == person.name }).max(by: { $0.text.count < $1.text.count }) else { continue }
            let next = turns.first { $0.id > longest.id && $0.speaker != person.name }?.seconds
            return (file, longest.seconds, min(10, max(3, (next ?? longest.seconds + 8) - longest.seconds)))
        }
        return nil
    }
}

struct SpeakersTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var people = PeopleModel()
    @StateObject private var player = ClipPlayer()
    @State private var forgetting: PeopleModel.Person?
    @State private var merging: (from: String, into: String)?
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                if people.people.isEmpty {
                    Text("No one yet. Name a speaker in a Meeting and they appear here.").foregroundStyle(.secondary)
                }
                ForEach(Array(people.people.enumerated()), id: \.element.id) { i, person in
                    PersonRow(person: person, tint: Theme.voices[i % Theme.voices.count], player: player,
                              others: people.people.map(\.name).filter { $0 != person.name },
                              duplicate: people.duplicate(of: person)?.name,
                              merge: { into in merging = (person.name, into) },
                              clip: { people.clip(person) },
                              rename: { new in
                                  do { try people.rename(person.name, to: new) } catch { problem = error.localizedDescription }
                                  model.voicesChanged()
                              },
                              forget: { forgetting = person })
                }
            } header: {
                Text("People")
            } footer: {
                Text("A remembered voice is a signature of numbers averaged over the Meetings it was heard in. It holds no audio and no words, and stays on this Mac. Renaming someone here renames them in every Meeting.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                LabeledContent("Remembered voices") {
                    HStack {
                        Text("\(model.rememberedVoices)").monospacedDigit().foregroundStyle(.secondary)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([VoiceBook.defaultURL]) }
                            .disabled(model.rememberedVoices == 0)
                        Button("Forget All\u{2026}", role: .destructive) {
                            model.forgetVoices()
                            people.load()
                        }
                        .disabled(model.rememberedVoices == 0)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            people.load()
            model.voicesChanged()
        }
        .onDisappear { player.stop() }
        .confirmationDialog("Forget \(forgetting?.name ?? "")'s voice?", isPresented: Binding { forgetting != nil } set: { if !$0 { forgetting = nil } }) {
            Button("Forget Voice", role: .destructive) {
                if let person = forgetting { people.forget(person.name) }
                model.voicesChanged()
            }
        } message: {
            Text("BettrOats will no longer recognise them by their voice. Their name stays in your Meetings.")
        }
        .confirmationDialog("Merge \(merging?.from ?? "") into \(merging?.into ?? "")?",
                            isPresented: Binding { merging != nil } set: { if !$0 { merging = nil } }) {
            Button("Merge") {
                if let merging {
                    do { try people.rename(merging.from, to: merging.into) } catch { problem = error.localizedDescription }
                }
                model.voicesChanged()
            }
        } message: {
            Text("Their lines in every Meeting are renamed to \(merging?.into ?? ""), and the two voices become one.")
        }
        .alert(problem ?? "", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {}
    }
}

private struct PersonRow: View {
    let person: PeopleModel.Person
    let tint: Color
    @ObservedObject var player: ClipPlayer
    let others: [String]
    /// Another entry that is likely this person; offered as a one-click merge.
    let duplicate: String?
    let merge: (String) -> Void
    let clip: () -> (file: URL, start: TimeInterval, length: TimeInterval)?
    let rename: (String) -> Void
    let forget: () -> Void
    @State private var draft = ""
    @State private var expanded = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            HStack(spacing: Theme.s3) {
                Text(initials).font(Theme.eyebrow).foregroundStyle(Theme.onFill)
                    .frame(width: 28, height: 28).background(Circle().fill(tint))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    TextField("Name", text: $draft, prompt: Text("Name"))
                        .labelsHidden().multilineTextAlignment(.leading)
                        .textFieldStyle(.plain).font(Theme.uiStrong)
                        .focused($editing)
                        .onSubmit(commit)
                        .onExitCommand { draft = person.name; editing = false }
                        .accessibilityLabel("Name")
                    Text(summary).font(Theme.meta).foregroundStyle(.secondary)
                    if let duplicate {
                        HStack(spacing: Theme.s1) {
                            Image(systemName: "person.2.badge.gearshape").foregroundStyle(Theme.attention)
                            Text("Same person as \(duplicate)?").foregroundStyle(.secondary)
                            Button("Merge") { merge(duplicate) }.buttonStyle(.link)
                        }
                        .font(Theme.meta)
                        .padding(.top, 2)
                    }
                }
                Spacer(minLength: Theme.s2)
                let playing = player.playing == person.name
                Button {
                    if let clip = clip() { player.toggle(person.name, file: clip.file, at: clip.start, for: clip.length) }
                } label: {
                    Image(systemName: playing ? "stop.fill" : "play.fill").contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(tint).frame(width: 28, height: 28)
                        .background(Circle().fill(tint.opacity(playing ? 0.22 : 0.12)))
                }
                .buttonStyle(.plain)
                .disabled(person.meetings.isEmpty)
                .help(person.meetings.isEmpty ? "No Meeting with their audio" : playing ? "Stop" : "Hear \(person.name)")
                .accessibilityLabel(playing ? "Stop" : "Play a clip of \(person.name)")
                Menu {
                    Button(expanded ? "Hide Meetings" : "Show Meetings") { withAnimation(Theme.gentle) { expanded.toggle() } }
                        .disabled(person.meetings.isEmpty)
                    Menu("Merge Into") {
                        ForEach(others, id: \.self) { name in Button(name) { merge(name) } }
                    }
                    .disabled(others.isEmpty)
                    Divider()
                    Button("Forget Voice\u{2026}", role: .destructive, action: forget).disabled(person.sightings == nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More for \(person.name)")
            }
            if expanded {
                VStack(alignment: .leading, spacing: Theme.s1) {
                    ForEach(person.meetings, id: \.self) { meeting in
                        HStack {
                            Text(meeting.title).lineLimit(1)
                            Spacer()
                            Text(meeting.date.formatted(.dateTime.day().month(.abbreviated).hour().minute()))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(Theme.meta)
                    }
                }
                .padding(.leading, 28 + Theme.s3)
                .transition(.opacity)
            }
        }
        .padding(.vertical, 2)
        .onAppear { draft = person.name }
        .onChange(of: person.name) { _, new in draft = new }
        .onChange(of: editing) { _, on in if !on { commit() } }
    }

    /// "Voice from 4 Meetings · in 3 Meetings, last 7 Dec" — what is kept, and where they are named.
    private var summary: String {
        let voice = person.sightings.map { "Voice remembered from \($0) \($0 == 1 ? "Meeting" : "Meetings")" } ?? "No voice remembered"
        guard let last = person.meetings.first else { return voice }
        let count = person.meetings.count
        return "\(voice) · named in \(count) \(count == 1 ? "Meeting" : "Meetings"), last \(last.date.formatted(.dateTime.day().month(.abbreviated)))"
    }

    private var initials: String {
        let letters = person.name.split(separator: " ").filter { $0.first?.isLetter == true }.prefix(2).compactMap(\.first)
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }

    private func commit() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != person.name else { draft = person.name; return }
        rename(name)
    }
}
