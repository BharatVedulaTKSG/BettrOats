import AppKit
import EventKit
import OatsCore
import SwiftUI

/// The next meetings on your calendar (with others, from now to the end of tomorrow), read on this Mac with EventKit.
/// Empty without calendar access; nothing is asked for here.
@MainActor final class UpNextModel: ObservableObject {
    static let shared = UpNextModel()
    @Published private(set) var events: [CalendarEvent] = []
    /// Event ids that have prep notes.
    @Published private(set) var prepared: Set<String> = []
    /// Snapshots only: stand-in events instead of the calendar.
    static var demo: [CalendarEvent]?
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    let store = AppModel.shared.store

    func start() {
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { UpNextModel.shared.refresh() } }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { UpNextModel.shared.refresh() }
        }
    }

    func refresh() {
        let now = Date()
        let calendar = Calendar.current
        let end = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: now)) ?? now + 86_400
        // Still upcoming, or on now (started under 10 minutes ago, or not yet over for a long one).
        let fresh = (Self.demo ?? CalendarTitles.events(from: now - 3600, to: end))
            .filter { $0.end > now && $0.start > now - 600 }
            .prefix(4)
        if Array(fresh) != events { events = Array(fresh) }
        let ids = Set(store.preps().map(\.id))
        if ids != prepared { prepared = ids }
    }

    var visible: Bool { !events.isEmpty }
}

/// Up next at the top of the sidebar: the next few meetings, each opening its prep notes.
struct UpNextSection: View {
    @ObservedObject var model: UpNextModel
    let selected: String?
    let open: (CalendarEvent) -> Void

    var body: some View {
        if model.visible {
            VStack(alignment: .leading, spacing: 2) {
                SidebarEyebrow(text: "Up next")
                ForEach(model.events, id: \.id) { event in
                    UpNextRow(event: event, prepared: model.prepared.contains(event.id), selected: selected == event.id) { open(event) }
                }
            }
            .padding(.bottom, Theme.s2)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("meetings.upNext")
        }
    }
}

private struct UpNextRow: View {
    let event: CalendarEvent
    let prepared: Bool
    let selected: Bool
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: Theme.s2) {
                RoundedRectangle(cornerRadius: 1.5).fill(Theme.accent.opacity(0.7)).frame(width: 3).padding(.vertical, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title).font(Theme.uiStrong).foregroundStyle(Theme.ink).lineLimit(1)
                    HStack(spacing: Theme.s1 + 2) {
                        Text(UpNextRow.when(event.start)).monospacedDigit()
                        if event.callLink != nil { Image(systemName: "video").accessibilityLabel("Has a call link") }
                        if prepared {
                            Label("Notes", systemImage: "square.and.pencil").labelStyle(.titleAndIcon).foregroundStyle(Theme.accent)
                        }
                    }
                    .font(Theme.meta).foregroundStyle(Theme.ink2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.s3).padding(.vertical, Theme.s2)
            .background(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous)
                .fill(selected ? Theme.accent.opacity(0.14) : Theme.ink.opacity(hover ? 0.04 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Theme.fade, value: hover)
        .help("Write notes before this meeting; they go into its Meeting when you record it")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// "Now", "in 12 min", "3:30 PM", "Tomorrow 9:00 AM".
    static func when(_ start: Date, now: Date = Date()) -> String {
        let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return "Now" }
        if minutes < 60 { return "in \(minutes) min" }
        let time = start.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(start) ? time : Calendar.current.isDateInTomorrow(start) ? "Tomorrow \(time)" : start.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

/// An upcoming meeting's draft: its time and people, a Join button for its call link, and notes saved as you type.
/// Recording the meeting later makes these notes its own.
struct PrepDetail: View {
    let event: CalendarEvent
    let store: MeetingStore
    @State private var text: String
    @State private var status: String?
    @State private var pending: Task<Void, Never>?

    init(event: CalendarEvent, store: MeetingStore) {
        self.event = event
        self.store = store
        _text = State(initialValue: store.prep(for: event.id)?.notes ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.s2) {
                Text(event.start.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()))
                    .font(Theme.meta).foregroundStyle(Theme.ink2)
                Text(event.title).font(Theme.serifTitle).tracking(-0.3).foregroundStyle(Theme.ink).lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: Theme.s2) {
                    chip(UpNextRow.when(event.start))
                    chip("\(Int(event.end.timeIntervalSince(event.start) / 60)) min")
                    if !event.attendees.isEmpty { chip("\(event.attendees.count + 1) people") }
                    if let link = event.callLink {
                        Button { NSWorkspace.shared.open(link) } label: { Label("Join", systemImage: "video.fill") }
                            .buttonStyle(PillButtonStyle(tint: Theme.accent, filled: false))
                            .help(link.host ?? "")
                    }
                }
                .padding(.top, 2)
            }
            Label("Prep notes: when you record this meeting, they become its notes.", systemImage: "calendar.badge.clock")
                .font(Theme.meta).foregroundStyle(Theme.ink3).padding(.top, Theme.s5)
            HStack(alignment: .firstTextBaseline) {
                Text("Notes").font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.ink3)
                Spacer()
                if let status { Text(status).font(Theme.meta).foregroundStyle(Theme.ink3).transition(.opacity) }
            }
            .padding(.top, Theme.s5).padding(.bottom, Theme.s2)
            .animation(Theme.fade, value: status)
            TextEditor(text: $text)
                .font(Theme.reading).foregroundStyle(Theme.ink).lineSpacing(5)
                .scrollContentBackground(.hidden).scrollIndicators(.never)
                .padding(.leading, -5)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Agenda, questions, what you want out of it…").font(Theme.reading).foregroundStyle(Theme.ink3)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: Theme.measure)
                .accessibilityLabel("Prep notes")
        }
        .padding(.horizontal, Theme.s6).padding(.top, 60).padding(.bottom, Theme.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: text) { _, _ in
            pending?.cancel()
            pending = Task {
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { save() }
            }
        }
        .onDisappear {
            pending?.cancel()
            save()
        }
    }

    private func chip(_ text: String) -> some View {
        Text(text).font(Theme.meta).foregroundStyle(Theme.ink2).monospacedDigit()
            .padding(.horizontal, Theme.s2).frame(height: 22)
            .background(Capsule().fill(Theme.ink.opacity(0.06)))
    }

    private func save() {
        guard (store.prep(for: event.id)?.notes ?? "") != text else { return }
        do {
            try store.savePrep(PrepNote(event: event, notes: text))
            status = "Saved"
            UpNextModel.shared.refresh()
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if status == "Saved" { status = nil }
            }
        } catch {
            status = "Couldn't save"
        }
    }
}
