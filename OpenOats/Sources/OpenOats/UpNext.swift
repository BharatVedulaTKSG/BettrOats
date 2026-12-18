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
        let fresh = CalendarEvent.upNext(Self.demo ?? CalendarTitles.events(from: now - 3600, to: end), now: now)
        if fresh != events { events = fresh }
        let ids = Set(store.preps().map(\.id))
        if ids != prepared { prepared = ids }
    }

    var visible: Bool { !events.isEmpty }
}

/// Up next at the top of the sidebar: the next few meetings under a day label, each opening its prep notes.
/// Relative times ("in 12 min") and the live meeting's progress refresh every 30 seconds.
struct UpNextSection: View {
    @ObservedObject var model: UpNextModel
    let selected: String?
    let open: (CalendarEvent) -> Void

    var body: some View {
        if model.visible {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 2) {
                    SidebarEyebrow(text: "Up next")
                    ForEach(Array(model.events.enumerated()), id: \.element.id) { i, event in
                        if i == 0 || !Calendar.current.isDate(event.start, inSameDayAs: model.events[i - 1].start) {
                            Text(UpNextRow.day(event.start, now: context.date))
                                .font(Theme.caption.weight(.medium)).foregroundStyle(Theme.ink3)
                                .padding(.horizontal, Theme.s3).padding(.top, i == 0 ? 0 : Theme.s2).padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)
                        }
                        UpNextRow(event: event, now: context.date, prepared: model.prepared.contains(event.id),
                                  selected: selected == event.id) { open(event) }
                    }
                }
            }
            .padding(.bottom, Theme.s2)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("meetings.upNext")
        }
    }
}

/// One upcoming meeting: its time (and how soon), the title on up to two lines, then who and where.
/// The bar on the left says how close it is: faint while it's hours away, full within 15 minutes, and filling
/// downwards while it's on. Join appears from 10 minutes before until it ends.
struct UpNextRow: View {
    let event: CalendarEvent
    let now: Date
    let prepared: Bool
    let selected: Bool
    let open: () -> Void
    @State private var hover = false

    private var minutesAway: Double { event.start.timeIntervalSince(now) / 60 }
    private var live: Bool { event.start <= now && event.end > now }
    private var soon: Bool { !live && minutesAway <= 15 }
    private var joinable: Bool { event.callLink != nil && (live || minutesAway <= 10) }
    private var progress: Double {
        guard live else { return 0 }
        return min(1, max(0.04, now.timeIntervalSince(event.start) / event.end.timeIntervalSince(event.start)))
    }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.s2) {
            Button(action: open) {
                HStack(alignment: .top, spacing: Theme.s2) {
                    bar
                    VStack(alignment: .leading, spacing: 3) {
                        timeLine
                        Text(event.title.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(Theme.uiStrong).foregroundStyle(Theme.ink).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        if !details.isEmpty || prepared { detailLine }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if joinable, let link = event.callLink {
                Button { NSWorkspace.shared.open(link) } label: { Label("Join", systemImage: "video.fill").labelStyle(TightLabel()) }
                    .buttonStyle(PillButtonStyle(tint: Theme.accent, small: true))
                    .help("Join on \(CalendarEvent.callProvider(for: link) ?? link.host ?? "the call link")")
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .padding(.horizontal, Theme.s3).padding(.vertical, Theme.s2)
        .background(RoundedRectangle(cornerRadius: Theme.r2, style: .continuous)
            .fill(selected ? Theme.accent.opacity(0.14) : Theme.ink.opacity(hover ? 0.04 : 0)))
        .onHover { hover = $0 }
        .animation(Theme.fade, value: hover)
        .animation(Theme.gentle, value: joinable)
        .contextMenu {
            Button("Prep Notes", action: open)
            if let link = event.callLink {
                Button("Join Call") { NSWorkspace.shared.open(link) }
                Button("Copy Call Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link.absoluteString, forType: .string)
                }
            }
        }
        .help("Write notes before this meeting; they go into its Meeting when you record it")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(event.title), \(accessibleTime)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var bar: some View {
        Capsule().fill(Theme.ink.opacity(live ? 0.1 : 0))
            .overlay(alignment: .top) {
                GeometryReader { geo in
                    Capsule().fill(Theme.accent.opacity(live || soon ? 1 : 0.4))
                        .frame(height: live ? geo.size.height * progress : geo.size.height)
                }
            }
            .frame(width: 3).padding(.vertical, 2)
            .animation(Theme.gentle, value: progress)
            .accessibilityHidden(true)
    }

    /// "9:00 – 9:30 AM"; within the hour "in 12 min · 4:06 PM"; while it's on, "Now · 24 min left".
    private var timeLine: some View {
        HStack(spacing: Theme.s1 + 2) {
            if let near = nearLabel {
                Text(near).fontWeight(.semibold).foregroundStyle(Theme.accent)
                if !live { Text(event.start.formatted(date: .omitted, time: .shortened)).foregroundStyle(Theme.ink2) }
            } else {
                Text(UpNextRow.range(event)).foregroundStyle(Theme.ink2)
            }
        }
        .font(Theme.meta).monospacedDigit().lineLimit(1)
    }

    private var nearLabel: String? {
        if live {
            let left = Int((event.end.timeIntervalSince(now) / 60).rounded(.up))
            return "Now · \(left) min left"
        }
        return minutesAway < 60 ? "in \(max(1, Int(minutesAway.rounded(.up)))) min" : nil
    }

    private var details: [(String, String)] {
        var out: [(String, String)] = []
        if !event.attendees.isEmpty { out.append(("person.2.fill", "\(event.attendees.count + 1)")) }
        if let link = event.callLink { out.append(("video.fill", CalendarEvent.callProvider(for: link) ?? "Call")) }
        return out
    }

    private var detailLine: some View {
        HStack(spacing: Theme.s2) {
            ForEach(details, id: \.0) { symbol, text in
                Label(text, systemImage: symbol).labelStyle(TightLabel())
            }
            if prepared {
                Label("Notes", systemImage: "square.and.pencil").labelStyle(TightLabel()).foregroundStyle(Theme.accent)
            }
        }
        .font(Theme.caption).foregroundStyle(Theme.ink3).lineLimit(1)
    }

    private var accessibleTime: String {
        let range = UpNextRow.range(event)
        return nearLabel.map { "\(range), \($0)" } ?? "\(UpNextRow.day(event.start, now: now)), \(range)"
    }

    /// "9:00 – 9:30 AM".
    static func range(_ event: CalendarEvent) -> String {
        (event.start..<max(event.end, event.start)).formatted(.interval.hour().minute())
    }

    /// "Today", "Tomorrow", or "Thursday".
    static func day(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide))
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

/// An icon and its text a hair apart, for a dense metadata line.
private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon.imageScale(.small); configuration.title }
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
            BriefButton(event: event, store: store, notes: $text).padding(.top, Theme.s3)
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
