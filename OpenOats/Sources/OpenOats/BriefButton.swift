import AppKit
import OatsCore
import SwiftUI

/// "Brief me" above an upcoming meeting's prep notes: runs the Brief me recipe in an `oats ask` child on the past
/// Meetings with these people, then puts the brief at the top of the notes (replacing an earlier one). Hidden when the
/// Notes backend is None; disabled, with the reason, when there are no earlier Meetings with these people.
struct BriefButton: View {
    let event: CalendarEvent
    let store: MeetingStore
    @Binding var notes: String
    @StateObject private var ask = AskSession()
    @State private var context: Brief.Context?
    @State private var note: String?

    var body: some View {
        if AppModel.shared.settings.load().notes.type != .none {
            BriefMeRow(running: ask.running, reason: reason, note: note, brief: run, cancel: ask.cancel)
                .task(id: event.id) {
                    let event = event, store = store
                    context = await Task.detached { Brief.context(for: event, library: MeetingLibrary(store: store)) }.value
                }
                .onChange(of: ask.answer) { _, answer in
                    guard let answer else { return }
                    notes = Brief.insert(answer.text, into: notes)
                }
                .onChange(of: ask.error) { _, error in note = error.map { "Couldn't write the brief: \($0)" } }
                .onDisappear { ask.cancel() }
        }
    }

    private var reason: String? {
        guard let context else { return "" } // still looking
        return context.meetingIDs.isEmpty ? "No earlier Meetings with these people yet." : nil
    }

    private func run() {
        guard let context, !context.meetingIDs.isEmpty else { return }
        note = nil
        ask.ask(AIRequest(question: context.text, scope: AIScope(meetingIDs: context.meetingIDs), recipe: Brief.recipeID))
    }
}

/// The button itself, from plain values: "Brief me", or "Writing brief…" with Cancel, and a line under it for a
/// reason it can't run or an error.
struct BriefMeRow: View {
    let running: Bool
    var reason: String?
    var note: String?
    let brief: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s1) {
            HStack(spacing: Theme.s1) {
                if running {
                    Button {} label: { Label { Text("Writing brief…") } icon: { ProgressView().controlSize(.mini) } }
                        .disabled(true)
                        .accessibilityLabel("Writing brief")
                    Button("Cancel", action: cancel)
                        .buttonStyle(QuietButtonStyle())
                        .foregroundStyle(Theme.ink3)
                        .accessibilityIdentifier("prep.brief.cancel")
                } else {
                    Button(action: brief) {
                        Label { Text("Brief me") } icon: { OatLeaves().fill(reason == nil ? Theme.accent : Theme.ink).frame(width: 12, height: 12).accessibilityHidden(true) }
                    }
                    .disabled(reason != nil)
                    // Disabled: neutral ink, as other secondary pills, not a faded accent.
                    .buttonStyle(PillButtonStyle(tint: reason == nil ? Theme.accent : Theme.ink, filled: false))
                    .help(reason == nil ? "Writes a brief from earlier Meetings with these people." : "")
                    .accessibilityIdentifier("prep.brief")
                }
            }
            .buttonStyle(PillButtonStyle(tint: Theme.accent, filled: false))
            .labelStyle(.titleAndIcon)
            .frame(minHeight: 28)
            if let line = note ?? (running ? nil : reason), !line.isEmpty {
                Text(line).font(Theme.meta).foregroundStyle(Theme.ink3).transition(.opacity)
            }
        }
        .animation(Theme.gentle, value: running)
        .animation(Theme.fade, value: note)
        .accessibilityElement(children: .contain)
    }
}

/// Settings › Notes: `about-me.md`, added to every AI request. Open creates it with a commented starter if missing.
struct AboutMeSection: View {
    @State private var exists = FileManager.default.fileExists(atPath: AboutMe.url.path)

    var body: some View {
        Section {
            LabeledContent("About you") {
                Button(exists ? "Open" : "Create") {
                    if let url = try? AboutMe.createIfMissing() { NSWorkspace.shared.open(url) }
                    exists = true
                }
                .help("about-me.md, sent with every request to your Notes backend.")
                .accessibilityIdentifier("settings.aboutMe")
            }
        }
    }
}
