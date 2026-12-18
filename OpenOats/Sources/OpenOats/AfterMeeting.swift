import AppKit
import OatsCore
import SwiftUI

/// Under a finished Meeting's notes: what to do next. Copy the action items (the `- [ ]` tasks in the notes), or draft
/// a follow-up email to the people in the meeting: with a Notes backend the Follow-up email recipe writes it in an
/// `oats ask` child, otherwise (or if that fails) it is built from the notes. The email opens in Mail to review; it is
/// never sent from here.
struct AfterMeetingBar: View {
    let file: URL?
    let date: Date
    let duration: TimeInterval?
    /// The task count shown on the button, from the notes as last loaded (the click reads the saved file).
    let tasks: Int
    /// The Meeting folder's id, for the AI draft; nil drafts from the notes only.
    var meetingID: String? = nil
    @State private var copied = false
    @StateObject private var ask = AskSession()
    @StateObject private var sending = IntegrationSend()
    /// One line under the buttons when the AI draft failed.
    @State private var note: String?

    var body: some View {
        // One row: with titles when the notes pane is wide enough, else icons only (titles in the tooltips).
        VStack(alignment: .leading, spacing: Theme.s1) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.s2) { buttons; Spacer(minLength: 0) }
                HStack(spacing: Theme.s2) { buttons; Spacer(minLength: 0) }.labelStyle(.iconOnly)
            }
            if let note {
                Text(note).font(Theme.meta).foregroundStyle(Theme.ink3).transition(.opacity)
            }
            if sending.state != .idle { SendStatusLine(state: sending.state, retry: sending.retry, dismiss: sending.dismiss) }
        }
        .animation(Theme.gentle, value: ask.running)
        .animation(Theme.fade, value: note)
        .animation(Theme.gentle, value: sending.state)
        .onChange(of: ask.answer) { _, answer in
            guard let answer, let text = ShareMenuItems.text(of: file) else { return }
            let email = Recipe.email(from: answer.text, title: text.title)
            Self.compose(to: recipients(text), subject: email.subject, body: email.body)
        }
        .onChange(of: ask.error) { _, error in
            guard error != nil, let text = ShareMenuItems.text(of: file) else { return }
            note = "AI draft failed. This one is from the notes."
            composeFromNotes(text)
        }
        .onDisappear { ask.cancel() }
        .buttonStyle(PillButtonStyle(tint: Theme.accent, filled: false))
        .labelStyle(.titleAndIcon)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meeting.afterActions")
    }

    @ViewBuilder private var buttons: some View {
        Button(action: copyActionItems) {
            Label(copied ? "Copied" : tasks > 0 ? "Copy \(tasks) action item\(tasks == 1 ? "" : "s")" : "Copy action items",
                  systemImage: copied ? "checkmark" : "checklist")
                .contentTransition(.symbolEffect(.replace))
        }
        .disabled(tasks == 0)
        .help(tasks == 0 ? "Write tasks as “- [ ] …” in the notes to collect them here." : "Copy action items")
        FollowUpEmailButton(drafting: ask.running, draft: draftEmail, cancel: ask.cancel)
            .disabled(file == nil)
        SendToMenu(file: file, meetingID: meetingID, tasks: tasks, sender: sending)
    }

    private func copyActionItems() {
        guard ShareMenuItems.copy(ShareMenuItems.text(of: file)?.actionItemsText) else { return }
        withAnimation(Theme.lively) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Theme.gentle) { copied = false }
        }
    }

    private var sender: String? { NSFullUserName().split(separator: " ").first.map(String.init) }

    private func draftEmail() {
        note = nil
        guard let text = ShareMenuItems.text(of: file) else { return }
        guard let meetingID, AppModel.shared.settings.load().notes.type != .none else { return composeFromNotes(text) }
        ask.ask(AIRequest(question: sender.map { "Sign it from \($0)." } ?? "", scope: .meeting(meetingID), recipe: Recipe.followUpEmailID))
    }

    private func composeFromNotes(_ text: MeetingText) {
        let email = text.followUpEmail(sender: sender)
        Self.compose(to: recipients(text), subject: email.subject, body: email.body)
    }

    private func recipients(_ text: MeetingText) -> [String] {
        let interval = DateInterval(start: text.date ?? date, duration: max(60, duration ?? 1800))
        return CalendarTitles.event(for: interval)?.attendees ?? []
    }

    /// Mail's compose window (or the default mail app through `mailto:`), filled in and left open.
    static func compose(to recipients: [String], subject: String, body: String) {
        if let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: [body]) {
            service.recipients = recipients
            service.subject = subject
            service.perform(withItems: [body])
            return
        }
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = recipients.joined(separator: ",")
        parts.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body)]
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }
}

/// "Draft follow-up email", or while the model writes it, a quiet "Drafting…" with Cancel.
struct FollowUpEmailButton: View {
    let drafting: Bool
    let draft: () -> Void
    let cancel: () -> Void

    var body: some View {
        if drafting {
            HStack(spacing: Theme.s1) {
                Button {} label: {
                    Label { Text("Drafting follow-up email…") } icon: { ProgressView().controlSize(.mini) }
                }
                .disabled(true)
                .accessibilityLabel("Drafting follow-up email")
                Button("Cancel", action: cancel)
                    .buttonStyle(QuietButtonStyle())
                    .foregroundStyle(Theme.ink3)
                    .accessibilityIdentifier("meeting.draftEmail.cancel")
            }
            .transition(.opacity)
        } else {
            Button(action: draft) { Label("Draft follow-up email", systemImage: "envelope") }
                .help("Draft follow-up email")
                .accessibilityIdentifier("meeting.draftEmail")
                .transition(.opacity)
        }
    }
}
