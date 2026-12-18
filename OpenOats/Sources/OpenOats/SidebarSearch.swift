import OatsCore
import SwiftUI

/// The sidebar's search field: words to find in every Meeting's title, Notes and Transcript. Esc or ✕ clears it.
struct SidebarSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: Theme.s1 + 2) {
            Image(systemName: "magnifyingglass").font(Theme.meta).foregroundStyle(Theme.ink3).accessibilityHidden(true)
            TextField("Search all Meetings", text: $text)
                .textFieldStyle(.plain).font(Theme.ui).foregroundStyle(Theme.ink)
                .onExitCommand { text = "" }
                .accessibilityIdentifier("meetings.search")
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3) }
                    .buttonStyle(.plain).help("Clear (Esc)").accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, Theme.s2).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: Theme.r1, style: .continuous).fill(Theme.ink.opacity(0.06)))
    }
}

/// What the search found, in place of the meeting list: each Meeting with its best lines, best first. A click opens
/// the Meeting at that line.
struct SearchResults: View {
    let query: String
    /// The Meetings searched: the list as filtered by person and folder.
    let entries: [MeetingEntry]
    let selected: MeetingEntry.ID?
    /// The Meeting to open, and the second of the line when it's a Transcript line.
    let open: (MeetingEntry.ID, TimeInterval?) -> Void

    struct Found: Identifiable {
        let id: String
        let title: String
        let date: Date
        let lines: [MeetingSearch.Passage]
        let more: Int
    }

    @State private var found: [Found] = []
    /// The query `found` answers; nil while the first search runs.
    @State private var answered: String?

    static let linesPerMeeting = 4

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.s3) {
                if answered != nil, found.isEmpty {
                    Text("Nothing matches “\(query)”.").font(Theme.meta).foregroundStyle(Theme.ink3)
                        .padding(.horizontal, Theme.s3).padding(.top, Theme.s3)
                }
                ForEach(found) { meeting in
                    VStack(alignment: .leading, spacing: 1) {
                        Button { open(meeting.id, nil) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(meeting.title).font(Theme.uiStrong).foregroundStyle(Theme.ink).lineLimit(1)
                                Text(meeting.date.formatted(date: .abbreviated, time: .shortened)).font(Theme.caption).foregroundStyle(Theme.ink3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.s3).padding(.vertical, Theme.s1 + 2)
                            .background(RoundedRectangle(cornerRadius: Theme.r1, style: .continuous)
                                .fill(meeting.id == selected ? Theme.accent.opacity(0.14) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        ForEach(meeting.lines) { line in
                            Button { open(meeting.id, line.seconds) } label: { SearchLine(line: line) }.buttonStyle(.plain)
                        }
                        if meeting.more > 0 {
                            Text("\(meeting.more) more").font(Theme.caption).foregroundStyle(Theme.ink3)
                                .padding(.leading, Theme.s3).padding(.top, 2)
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.s3).padding(.bottom, Theme.s4)
        }
        .task(id: "\(query)|\(entries.count)") {
            // Wait for a pause in typing, then read and score off the main thread.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let query = query, entries = entries
            let passages = await Task.detached(priority: .userInitiated) {
                MeetingSearch.passages(query, in: MeetingSearch.documents(entries), limit: 80)
            }.value
            guard !Task.isCancelled else { return }
            found = MeetingSearch.grouped(passages).map { group in
                let lines = group.passages.filter { $0.text != group.title || $0.line != nil }
                return Found(id: group.meetingID, title: group.title, date: group.date,
                             lines: Array(lines.prefix(Self.linesPerMeeting)), more: max(0, lines.count - Self.linesPerMeeting))
            }
            answered = query
        }
        .accessibilityIdentifier("meetings.search.results")
    }
}

/// One found line: its time (or a note mark for a line of the Notes), who said it, and the text.
private struct SearchLine: View {
    let line: MeetingSearch.Passage
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
            Group {
                if let time = line.time {
                    Text(time.hasPrefix("00:") ? String(time.dropFirst(3)) : time).monospacedDigit()
                } else {
                    Image(systemName: "note.text").accessibilityLabel("In the notes")
                }
            }
            .font(Theme.caption).foregroundStyle(Theme.accent).frame(width: 44, alignment: .leading)
            (Text(line.speaker.map { "\($0): " } ?? "").foregroundStyle(Theme.ink3) + Text(line.text).foregroundStyle(Theme.ink2))
                .font(Theme.meta).lineLimit(2).multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.s3).padding(.vertical, Theme.s1)
        .background(RoundedRectangle(cornerRadius: Theme.r1, style: .continuous).fill(Theme.ink.opacity(hover ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}
