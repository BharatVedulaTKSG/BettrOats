import AppKit
import OatsCore
import SwiftUI

/// Under a finished Meeting's notes: what to do next, without any model. Copy the action items (the `- [ ]` tasks in
/// the notes), or draft a follow-up email to the people in the meeting. The email opens in Mail to review; it is
/// never sent from here.
struct AfterMeetingBar: View {
    let file: URL?
    let date: Date
    let duration: TimeInterval?
    /// The task count shown on the button, from the notes as last loaded (the click reads the saved file).
    let tasks: Int
    @State private var copied = false

    var body: some View {
        // Side by side when the notes pane is wide enough, else stacked.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.s2) { buttons; Spacer(minLength: 0) }
            VStack(alignment: .leading, spacing: Theme.s2) { buttons }
        }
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
        .help(tasks == 0 ? "Write tasks as “- [ ] …” in the notes to collect them here." : "Copy the open tasks in the notes")
        Button(action: draftEmail) { Label("Draft follow-up email", systemImage: "envelope") }
            .help("Opens a new email with the notes and next steps, addressed to the people from the calendar event. Nothing is sent.")
            .disabled(file == nil)
    }

    private func copyActionItems() {
        guard ShareMenuItems.copy(ShareMenuItems.text(of: file)?.actionItemsText) else { return }
        withAnimation(Theme.lively) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Theme.gentle) { copied = false }
        }
    }

    private func draftEmail() {
        guard let text = ShareMenuItems.text(of: file) else { return }
        let email = text.followUpEmail(sender: NSFullUserName().split(separator: " ").first.map(String.init))
        let interval = DateInterval(start: text.date ?? date, duration: max(60, duration ?? 1800))
        let recipients = CalendarTitles.event(for: interval)?.attendees ?? []
        Self.compose(to: recipients, subject: email.subject, body: email.body)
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
