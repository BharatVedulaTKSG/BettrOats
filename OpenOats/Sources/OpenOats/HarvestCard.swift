import OatsCore
import SwiftUI

/// The top of the Meetings sidebar: this week's numbers (in the filtered folder, if any), read from the Meeting files
/// off the main thread whenever the list changes. Nothing shows in a week without Meetings.
struct WeeklyHarvestSection: View {
    let store: MeetingStore
    let entries: [MeetingEntry]
    var folder: String? = nil
    @State private var harvest: WeeklyHarvest?

    var body: some View {
        // A VStack, not a Group: modifiers on an empty Group reach no view, so its `.task` would never run.
        VStack(spacing: 0) { if let harvest { HarvestCard(harvest: harvest).transition(Theme.rise) } }
            .animation(Theme.gentle, value: harvest == nil)
            .task(id: entries) { await load() }
            .onChange(of: folder) { Task { await load() } }
    }

    private func load() async {
        let store = store, folder = folder
        harvest = await Task.detached { WeeklyHarvest(library: MeetingLibrary(store: store), folder: folder) }.value
    }
}

/// This week: Meetings, time recorded, open action items, who you met most. Collapses to its title; remembers that.
struct HarvestCard: View {
    let harvest: WeeklyHarvest
    @AppStorage("harvestCardCollapsed") private var collapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            Button { withAnimation(Theme.snappy) { collapsed.toggle() } } label: {
                HStack(spacing: Theme.s2) {
                    Text("This week").font(Theme.eyebrow).textCase(.uppercase).tracking(0.6).foregroundStyle(Theme.ink3)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ink3)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("This week")
            .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
            if !collapsed {
                Grid(alignment: .leading, horizontalSpacing: Theme.s4, verticalSpacing: Theme.s2) {
                    GridRow {
                        stat("\(harvest.meetings)", harvest.meetings == 1 ? "Meeting" : "Meetings")
                        stat(Duration.seconds(harvest.recorded).formatted(.units(allowed: [.hours, .minutes], width: .narrow)), "Recorded")
                    }
                    GridRow {
                        stat("\(harvest.openActions)", "Open items")
                        if let person = harvest.topPerson { stat(person, "Met most") }
                    }
                }
                .transition(.opacity)
                // One grain per Meeting, as many as fit.
                HStack(spacing: 5) {
                    ForEach(0..<min(harvest.meetings, 18), id: \.self) { _ in
                        oatGrain(height: 12).offsetBy(dx: 3, dy: 12).fill(Theme.accent).frame(width: 6, height: 12)
                    }
                }
                .padding(.top, Theme.s1)
                .accessibilityHidden(true)
            }
        }
        .padding(Theme.s3)
        .card(Theme.accent, radius: Theme.r2, fill: 0.06)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(Theme.uiStrong).monospacedDigit().foregroundStyle(Theme.ink).lineLimit(1)
                .contentTransition(Motion.reduced ? .identity : .numericText())
                .animation(Motion.reduced ? nil : .snappy(duration: 0.25), value: value)
            Text(label).font(Theme.caption).foregroundStyle(Theme.ink3)
        }
        .accessibilityElement(children: .combine)
    }
}
